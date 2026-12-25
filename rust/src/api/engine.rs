use std::fs::File;
use std::path::PathBuf;
use std::sync::Arc;
use std::time::{Duration, Instant};

use anyhow::{Context, Result};
use base64::engine::general_purpose::STANDARD as B64;
use base64::Engine;
use plist::Data;
use rustpush::cloud_messages::CloudMessageType;
use rustpush::cloudkit::CloudKitState;
use rustpush::keychain::KeychainClientState;
use rustpush::{
    authenticate_apple, authenticate_phone, authenticate_smsless, default_provider,
    get_gateways_for_mccmnc, login_apple_delegates, register, APSConnectionResource, AppleAccount,
    Attachment, AttachmentType, AuthPhone, ChangeParticipantMessage, DebugMutex, EditMessage,
    IMClient, IDSNGMIdentity, IndexedMessagePart, LoginDelegate, LoginState, MMCSFile, Message,
    MessageInst, MessagePart, MessageParts, MessageType, NormalMessage, OSConfig,
    ReactMessage, ReactMessageType, RenameMessage, UnsendMessage, MADRID_SERVICE,
};
use sha2::{Digest, Sha256};
use tokio::sync::broadcast;
use uuid::Uuid;

use crate::api::tapback::{calculate_tapback_utf16_length, decode_reaction_command};
use crate::api::types::{
    RpAttachmentInput, RpAuthOutcome, RpCarrierGatewayInfo, RpEvent, RpGroupInfo, RpHistoryPage,
    RpLoopbackResult, RpMessagePayload, RpPnrSmsRequest, RpPnrSmslessRequest,
    RpRegistrationStatus, RpSendResult, RpSessionConfig,
};
use crate::frb_generated::StreamSink;
use crate::runtime::{
    build_conversation, build_relay_config, collect_handles, decode_hex, encode_hex_upper,
    ensure_keystore_initialized, extract_user_cert_window, load_meta, load_saved_push, now_ms,
    runtime, save_meta, save_push_state, start_im_session, try_restore_cloud_messages,
    EngineState, PendingAppleLogin, SavedPushState, ACCOUNT_STATE_FILE, ANISETTE_DIR,
    CLOUDKIT_STATE_FILE, KEYCHAIN_STATE_FILE,
};

fn require_active_client(state: &EngineState) -> Result<(Arc<IMClient>, String)> {
    let client = state
        .im_client
        .clone()
        .context("No active rustpush IMClient session; register and connect first")?;
    let sender = state
        .meta
        .handles
        .first()
        .cloned()
        .context("No registered handle available on this account")?;
    Ok((client, sender))
}

fn status_from_state(state: &EngineState) -> RpRegistrationStatus {
    RpRegistrationStatus {
        is_registered: state.meta.is_registered,
        handles: state.meta.handles.clone(),
        apple_id: state.meta.apple_id.clone(),
        relay_host: state.meta.relay_host.clone(),
        cert_not_before_ms: state.meta.cert_not_before_ms,
        cert_not_after_ms: state.meta.cert_not_after_ms,
        key_created_at_ms: state.meta.key_created_at_ms,
        last_registration_at_ms: state.meta.last_registration_at_ms,
        aps_connected: state.connected && state.im_client.is_some(),
    }
}

async fn finish_and_activate_users(
    state_dir: String,
    os_config: Arc<rustpush::RelayConfig>,
    aps_conn: rustpush::APSConnection,
    mut users: Vec<rustpush::IDSUser>,
    dev_uuid: String,
    udid: String,
    apple_id: Option<String>,
) -> Result<RpRegistrationStatus> {
    let identity = IDSNGMIdentity::new().context("Failed to generate IDS NGM identity")?;
    let services = &[&MADRID_SERVICE];
    let aps_state = aps_conn.state.read().await.clone();

    register(os_config.as_ref(), &aps_state, services, &mut users, &identity)
        .await
        .context("IDS registration failed (check real FairPlay certs and relay config)")?;

    let saved = SavedPushState {
        push: aps_state.clone(),
        users: users.clone(),
        identity,
        dev_uuid,
        udid,
    };
    save_push_state(&state_dir, &saved)?;

    let handles = collect_handles(&users);
    let (cert_nb, cert_na) = extract_user_cert_window(&users);
    let now = now_ms();

    let (next_aps, client, recv_task) =
        start_im_session(state_dir.clone(), os_config.clone(), saved.clone()).await?;
    let cloud_messages = try_restore_cloud_messages(&state_dir, os_config.clone(), &aps_state).await;

    let status = {
        let mut guard = runtime().state.lock().await;
        if let Some(old_task) = guard.aps_task.take() {
            old_task.abort();
        }
        guard.saved_push = Some(saved);
        guard.aps_conn = Some(next_aps);
        guard.im_client = Some(client);
        guard.cloud_messages = cloud_messages;
        guard.aps_task = Some(recv_task);
        guard.connected = true;
        guard.pending_login = None;
        guard.meta.is_registered = true;
        guard.meta.handles = handles;
        if let Some(aid) = apple_id {
            guard.meta.apple_id = Some(aid);
        }
        guard.meta.relay_host = Some(os_config.host.clone());
        guard.meta.relay_code = Some(os_config.code.clone());
        guard.meta.beeper_token = os_config.beeper_token.clone();
        guard.meta.cert_not_before_ms = cert_nb;
        guard.meta.cert_not_after_ms = cert_na;
        guard.meta.key_created_at_ms = cert_nb.or(Some(now));
        guard.meta.last_registration_at_ms = Some(now);
        let meta_clone = guard.meta.clone();
        let status = status_from_state(&guard);
        drop(guard);
        save_meta(&state_dir, &meta_clone)?;
        status
    };

    let _ = runtime().events_tx.send(RpEvent::connection(true, false, None));
    Ok(status)
}

async fn finish_apple_delegates(
    state_dir: String,
    pending: PendingAppleLogin,
    apple_id: String,
) -> Result<RpRegistrationStatus> {
    let delegates = {
        let account = pending.account.lock().await;
        login_apple_delegates(
            &account,
            None,
            pending.os_config.as_ref(),
            &[LoginDelegate::IDS, LoginDelegate::MobileMe],
        )
        .await
        .context("Failed to fetch Apple IDS/MobileMe delegates")?
    };
    let ids_delegate = delegates
        .ids
        .context("Apple did not return an IDS delegate token")?;
    let user = authenticate_apple(ids_delegate, pending.os_config.as_ref())
        .await
        .context("IDS Apple ID authentication failed")?;

    // Persist CloudKit/Keychain/account state when MobileMe delegate is available
    // so CloudKit history sync works across restarts.
    if let Some(mobileme) = delegates.mobileme {
        let account = pending.account.lock().await;
        if let Some(persisted) = account.persisted.as_ref() {
            let dir = PathBuf::from(&state_dir);
            let _ = std::fs::create_dir_all(&dir);
            let dsid = persisted.dsid.to_string();
            let adsid = persisted.adsid.clone();
            let _ = plist::to_file_xml(dir.join(ACCOUNT_STATE_FILE), persisted);
            let ck_state = CloudKitState::new(dsid.clone());
            let _ = plist::to_file_xml(dir.join(CLOUDKIT_STATE_FILE), &ck_state);
            if let Some(kc_state) = KeychainClientState::new(dsid, adsid, &mobileme) {
                let _ = plist::to_file_xml(dir.join(KEYCHAIN_STATE_FILE), &kc_state);
            }
        }
    }

    finish_and_activate_users(
        state_dir,
        pending.os_config,
        pending.aps_conn,
        vec![user],
        pending.dev_uuid,
        pending.udid,
        Some(apple_id),
    )
    .await
}

pub async fn rp_init(config: RpSessionConfig) -> Result<()> {
    ensure_keystore_initialized(&config.state_dir)?;
    let mut meta = load_meta(&config.state_dir);
    let saved_push = load_saved_push(&config.state_dir);

    if config.relay_host.is_some() {
        meta.relay_host = config.relay_host.clone();
    }
    if config.relay_code.is_some() {
        meta.relay_code = config.relay_code.clone();
    }
    if config.beeper_token.is_some() {
        meta.beeper_token = config.beeper_token.clone();
    }
    if config.apple_id.is_some() {
        meta.apple_id = config.apple_id.clone();
    }

    if let Some(saved) = saved_push.as_ref() {
        let handles = collect_handles(&saved.users);
        if !handles.is_empty() {
            meta.handles = handles;
            meta.is_registered = true;
        }
        let (nb, na) = extract_user_cert_window(&saved.users);
        if nb.is_some() {
            meta.cert_not_before_ms = nb;
            meta.key_created_at_ms = meta.key_created_at_ms.or(nb);
        }
        if na.is_some() {
            meta.cert_not_after_ms = na;
        }
    }

    save_meta(&config.state_dir, &meta)?;

    let mut guard = runtime().state.lock().await;
    guard.config = Some(config);
    guard.meta = meta;
    guard.saved_push = saved_push;
    Ok(())
}

pub async fn rp_shutdown() -> Result<()> {
    let mut guard = runtime().state.lock().await;
    if let Some(task) = guard.aps_task.take() {
        task.abort();
    }
    guard.im_client = None;
    guard.aps_conn = None;
    guard.cloud_messages = None;
    guard.pending_login = None;
    guard.connected = false;
    drop(guard);
    let _ = runtime().events_tx.send(RpEvent::connection(false, false, None));
    Ok(())
}

pub async fn rp_event_stream(sink: StreamSink<RpEvent>) -> Result<()> {
    let mut rx = runtime().events_tx.subscribe();
    while let Ok(event) = rx.recv().await {
        if sink.add(event).is_err() {
            break;
        }
    }
    Ok(())
}

pub async fn rp_connect() -> Result<()> {
    let (state_dir, relay_host, relay_code, beeper_token, saved) = {
        let guard = runtime().state.lock().await;
        if guard.connected && guard.im_client.is_some() {
            return Ok(());
        }
        let state_dir = guard
            .config
            .as_ref()
            .map(|c| c.state_dir.clone())
            .context("rp_init must be called before rp_connect")?;
        let saved = guard
            .saved_push
            .clone()
            .or_else(|| load_saved_push(&state_dir))
            .context("No saved IDS registration found. Register via relay signer first.")?;
        let relay_host = guard
            .meta
            .relay_host
            .clone()
            .context("Relay host not configured")?;
        let relay_code = guard
            .meta
            .relay_code
            .clone()
            .context("Relay pairing code not configured")?;
        let beeper_token = guard.meta.beeper_token.clone();
        (state_dir, relay_host, relay_code, beeper_token, saved)
    };

    let (os_config, _, _) = build_relay_config(
        &relay_host,
        &relay_code,
        &beeper_token,
        Some(saved.dev_uuid.clone()),
        Some(saved.udid.clone()),
    )
    .await?;

    let aps_state = saved.push.clone();
    let (aps_conn, client, recv_task) =
        start_im_session(state_dir.clone(), os_config.clone(), saved.clone()).await?;
    let cloud_messages = try_restore_cloud_messages(&state_dir, os_config, &aps_state).await;

    let (cert_nb, cert_na) = extract_user_cert_window(&saved.users);
    let handles = collect_handles(&saved.users);
    {
        let mut guard = runtime().state.lock().await;
        if let Some(old) = guard.aps_task.take() {
            old.abort();
        }
        guard.saved_push = Some(saved);
        guard.aps_conn = Some(aps_conn);
        guard.im_client = Some(client);
        guard.cloud_messages = cloud_messages;
        guard.aps_task = Some(recv_task);
        guard.connected = true;
        if !handles.is_empty() {
            guard.meta.handles = handles;
            guard.meta.is_registered = true;
        }
        if cert_nb.is_some() {
            guard.meta.cert_not_before_ms = cert_nb;
        }
        if cert_na.is_some() {
            guard.meta.cert_not_after_ms = cert_na;
        }
    }
    let _ = runtime().events_tx.send(RpEvent::connection(true, false, None));
    Ok(())
}

pub async fn rp_disconnect() -> Result<()> {
    let mut guard = runtime().state.lock().await;
    if let Some(task) = guard.aps_task.take() {
        task.abort();
    }
    guard.im_client = None;
    guard.aps_conn = None;
    guard.cloud_messages = None;
    guard.connected = false;
    drop(guard);
    let _ = runtime().events_tx.send(RpEvent::connection(false, false, None));
    Ok(())
}

pub async fn rp_get_registration_status() -> Result<RpRegistrationStatus> {
    let mut guard = runtime().state.lock().await;
    if let Some(saved) = guard.saved_push.as_ref() {
        let (nb, na) = extract_user_cert_window(&saved.users);
        if nb.is_some() {
            guard.meta.cert_not_before_ms = nb;
        }
        if na.is_some() {
            guard.meta.cert_not_after_ms = na;
        }
    }
    Ok(status_from_state(&guard))
}

/// Starts or completes live Apple ID registration through the existing relay
/// signer protocol (`ValidationRelay-plus` / JJTech / Beeper compatible).
///
/// Always requires a spare Apple ID warning acknowledgment in the UI and real
/// FairPlay activation keys compiled into `third_party/rustpush/certs/fairplay/`.
pub async fn rp_register_with_relay(
    apple_id: String,
    password: String,
    relay_host: String,
    relay_code: String,
    beeper_token: Option<String>,
    two_factor_code: Option<String>,
) -> Result<RpRegistrationStatus> {
    let outcome = rp_begin_apple_id_registration(
        apple_id,
        password,
        relay_host,
        relay_code,
        beeper_token,
        two_factor_code,
    )
    .await?;
    if let Some(status) = outcome.registration_status {
        return Ok(status);
    }
    anyhow::bail!("{}: {}", outcome.status, outcome.message)
}

/// Interactive Apple ID registration returning explicit 2FA state transitions.
pub async fn rp_begin_apple_id_registration(
    apple_id: String,
    password: String,
    relay_host: String,
    relay_code: String,
    beeper_token: Option<String>,
    two_factor_code: Option<String>,
) -> Result<RpAuthOutcome> {
    let state_dir = {
        let guard = runtime().state.lock().await;
        guard
            .config
            .as_ref()
            .map(|c| c.state_dir.clone())
            .context("rp_init must be called before registration")?
    };
    ensure_keystore_initialized(&state_dir)?;

    let (os_config, dev_uuid, udid) =
        build_relay_config(&relay_host, &relay_code, &beeper_token, None, None).await?;

    let (aps_conn, aps_err) = APSConnectionResource::new(os_config.clone(), None).await;
    if let Some(err) = aps_err {
        return Err(anyhow::anyhow!(
            "Relay verified, but APNs activation failed (ensure real FairPlay certs are installed): {err}"
        ));
    }

    let aps_state = aps_conn.state.read().await.clone();
    let gsa_info = os_config.get_gsa_config(&aps_state, false);
    let anisette = default_provider(gsa_info.clone(), PathBuf::from(&state_dir).join(ANISETTE_DIR));
    let acc_path = PathBuf::from(&state_dir).join(ACCOUNT_STATE_FILE);

    let mut account = AppleAccount::new_with_anisette(
        gsa_info,
        anisette.clone(),
        None,
        Box::new(move |updated| {
            let _ = plist::to_file_xml(&acc_path, updated);
        }),
    )
    .context("Failed to initialize AppleAccount")?;

    let pass_hash = Sha256::digest(password.as_bytes());
    let mut login_state = account
        .login_email_pass(&apple_id, &pass_hash)
        .await
        .context("Apple ID login failed")?;

    if let Some(code) = two_factor_code.filter(|c| !c.trim().is_empty()) {
        if matches!(login_state, LoginState::Needs2FAVerification | LoginState::NeedsDevice2FA) {
            login_state = account
                .verify_2fa(code.trim().to_string())
                .await
                .context("2FA verification failed")?;
        }
    }

    let pending = PendingAppleLogin {
        account: Arc::new(DebugMutex::new(account)),
        anisette,
        os_config,
        aps_conn,
        dev_uuid,
        udid,
    };

    match login_state {
        LoginState::LoggedIn => {
            let status = finish_apple_delegates(state_dir, pending, apple_id).await?;
            Ok(RpAuthOutcome {
                status: "registered".to_string(),
                message: format!("Registered {} handle(s)", status.handles.len()),
                extra_step_url: None,
                registration_status: Some(status),
            })
        }
        LoginState::Needs2FAVerification => {
            let mut guard = runtime().state.lock().await;
            guard.meta.apple_id = Some(apple_id);
            guard.pending_login = Some(pending);
            Ok(RpAuthOutcome {
                status: "needs_2fa".to_string(),
                message: "Enter the 6-digit Apple 2FA verification code to finish registration."
                    .to_string(),
                extra_step_url: None,
                registration_status: None,
            })
        }
        LoginState::NeedsDevice2FA => {
            let _ = pending.account.lock().await.send_2fa_to_devices().await;
            let mut guard = runtime().state.lock().await;
            guard.meta.apple_id = Some(apple_id);
            guard.pending_login = Some(pending);
            Ok(RpAuthOutcome {
                status: "needs_device_2fa".to_string(),
                message: "A 2FA prompt was sent to your Apple devices. Submit the 6-digit code."
                    .to_string(),
                extra_step_url: None,
                registration_status: None,
            })
        }
        LoginState::NeedsSMS2FA | LoginState::NeedsSMS2FAVerification(_) => {
            let mut guard = runtime().state.lock().await;
            guard.meta.apple_id = Some(apple_id);
            guard.pending_login = Some(pending);
            Ok(RpAuthOutcome {
                status: "needs_sms_2fa".to_string(),
                message: "SMS 2FA is required for this Apple ID.".to_string(),
                extra_step_url: None,
                registration_status: None,
            })
        }
        LoginState::NeedsExtraStep(url) => Ok(RpAuthOutcome {
            status: "needs_extra_step".to_string(),
            message: "Apple requires an additional verification step in browser.".to_string(),
            extra_step_url: Some(url),
            registration_status: None,
        }),
        LoginState::NeedsLogin => anyhow::bail!("Apple requested login again; check credentials."),
    }
}

/// Submits a 6-digit 2FA code for an in-progress `rp_begin_apple_id_registration`.
pub async fn rp_submit_2fa_code(code: String) -> Result<RpAuthOutcome> {
    let (state_dir, apple_id, pending) = {
        let mut guard = runtime().state.lock().await;
        let state_dir = guard
            .config
            .as_ref()
            .map(|c| c.state_dir.clone())
            .context("rp_init must be called first")?;
        let apple_id = guard.meta.apple_id.clone().unwrap_or_default();
        let pending = guard
            .pending_login
            .take()
            .context("No pending Apple ID 2FA session")?;
        (state_dir, apple_id, pending)
    };

    let next_state = {
        let mut account = pending.account.lock().await;
        account
            .verify_2fa(code.trim().to_string())
            .await
            .context("2FA code rejected by Apple")?
    };

    match next_state {
        LoginState::LoggedIn => {
            let status = finish_apple_delegates(state_dir, pending, apple_id).await?;
            Ok(RpAuthOutcome {
                status: "registered".to_string(),
                message: format!("Registered {} handle(s)", status.handles.len()),
                extra_step_url: None,
                registration_status: Some(status),
            })
        }
        other => {
            let mut guard = runtime().state.lock().await;
            guard.pending_login = Some(pending);
            anyhow::bail!("2FA did not complete login (next state: {other:?})")
        }
    }
}

/// Looks up Apple's silent-SMS PNR gateway number for the given MCC/MNC (e.g. `310260`).
pub async fn rp_get_sms_gateway(mccmnc: String) -> Result<RpCarrierGatewayInfo> {
    let carrier = get_gateways_for_mccmnc(mccmnc.trim())
        .await
        .context("Carrier gateway lookup failed")?;
    Ok(RpCarrierGatewayInfo {
        mccmnc: mccmnc.trim().to_string(),
        gateway: carrier.gateway,
    })
}

/// Activates/reuses an APNs connection via the relay signer and returns its
/// push token in uppercase hex (needed for SMS-based PNR `REG-REQ` payloads).
pub async fn rp_get_push_token_hex(
    relay_host: String,
    relay_code: String,
    beeper_token: Option<String>,
) -> Result<String> {
    let state_dir = {
        let guard = runtime().state.lock().await;
        guard
            .config
            .as_ref()
            .map(|c| c.state_dir.clone())
            .context("rp_init must be called first")?
    };
    ensure_keystore_initialized(&state_dir)?;

    let existing_token = {
        let guard = runtime().state.lock().await;
        if let Some(conn) = guard.aps_conn.as_ref() {
            Some(conn.get_token().await)
        } else {
            None
        }
    };
    if let Some(tok) = existing_token {
        return Ok(encode_hex_upper(&tok));
    }

    let (os_config, _, _) =
        build_relay_config(&relay_host, &relay_code, &beeper_token, None, None).await?;
    let (aps_conn, aps_err) = APSConnectionResource::new(os_config, None).await;
    if let Some(err) = aps_err {
        return Err(anyhow::anyhow!(
            "Failed to obtain APNs push token (real FairPlay certs required): {err}"
        ));
    }
    let token = aps_conn.get_token().await;
    {
        let mut guard = runtime().state.lock().await;
        guard.aps_conn = Some(aps_conn);
    }
    Ok(encode_hex_upper(&token))
}

/// Completes SMS-based Phone Number Registration (PNR) via `rustpush::authenticate_phone`.
pub async fn rp_register_phone_sms(req: RpPnrSmsRequest) -> Result<RpRegistrationStatus> {
    let state_dir = {
        let guard = runtime().state.lock().await;
        guard
            .config
            .as_ref()
            .map(|c| c.state_dir.clone())
            .context("rp_init must be called before PNR")?
    };
    ensure_keystore_initialized(&state_dir)?;

    let (os_config, dev_uuid, udid) =
        build_relay_config(&req.relay_host, &req.relay_code, &req.beeper_token, None, None).await?;

    let existing_aps = {
        let guard = runtime().state.lock().await;
        guard.aps_conn.clone()
    };
    let aps_conn = match existing_aps {
        Some(conn) => conn,
        None => {
            let (conn, err) = APSConnectionResource::new(os_config.clone(), None).await;
            if let Some(e) = err {
                return Err(anyhow::anyhow!(
                    "APNs activation failed (ensure real FairPlay certs are installed): {e}"
                ));
            }
            conn
        }
    };

    let push_token = decode_hex(&req.push_token_hex).context("Invalid push_token_hex")?;
    let mut sigs: Vec<Data> = Vec::with_capacity(req.signatures_b64.len());
    for raw in &req.signatures_b64 {
        let trimmed = raw.trim();
        if trimmed.is_empty() {
            continue;
        }
        let bytes = B64
            .decode(trimmed)
            .context("Invalid base64 signature in signatures_b64")?;
        sigs.push(bytes.into());
    }
    if sigs.is_empty() {
        anyhow::bail!("At least one base64 carrier REG-RESP signature is required");
    }

    let user = authenticate_phone(
        req.phone_number.trim(),
        AuthPhone {
            push_token: push_token.into(),
            sigs,
        },
        os_config.as_ref(),
    )
    .await
    .context("Phone number SMS authentication failed")?;

    finish_and_activate_users(state_dir, os_config, aps_conn, vec![user], dev_uuid, udid, None)
        .await
}

/// Completes SMS-less carrier-entitlement PNR via `rustpush::authenticate_smsless`.
pub async fn rp_register_phone_smsless(req: RpPnrSmslessRequest) -> Result<RpRegistrationStatus> {
    let state_dir = {
        let guard = runtime().state.lock().await;
        guard
            .config
            .as_ref()
            .map(|c| c.state_dir.clone())
            .context("rp_init must be called before PNR")?
    };
    ensure_keystore_initialized(&state_dir)?;

    let (os_config, dev_uuid, udid) =
        build_relay_config(&req.relay_host, &req.relay_code, &req.beeper_token, None, None).await?;

    let (aps_conn, aps_err) = APSConnectionResource::new(os_config.clone(), None).await;
    if let Some(e) = aps_err {
        return Err(anyhow::anyhow!(
            "APNs activation failed (ensure real FairPlay certs are installed): {e}"
        ));
    }

    let entitlements: rustpush::EntitlementsResponse = serde_json::from_value(serde_json::json!({
        "phone": {
            "phone-number": req.phone_number.trim(),
            "signature": req.signature_b64.trim(),
        },
        "host": req.entitlements_host.trim(),
    }))
    .context("Failed to encode SMS-less phone entitlement payload")?;
    let user = authenticate_smsless(
        &entitlements.phone,
        &entitlements.host,
        os_config.as_ref(),
        &aps_conn,
    )
    .await
    .context("SMS-less phone number authentication failed")?;

    finish_and_activate_users(state_dir, os_config, aps_conn, vec![user], dev_uuid, udid, None)
        .await
}

pub async fn rp_send_text(
    chat_guid: String,
    temp_guid: String,
    participants: Vec<String>,
    text: String,
    group_name: Option<String>,
    subject: Option<String>,
    effect_id: Option<String>,
    reply_to_guid: Option<String>,
    reply_to_part_index: Option<i32>,
) -> Result<RpSendResult> {
    let (client, sender) = {
        let guard = runtime().state.lock().await;
        require_active_client(&guard)?
    };
    let mut normal = NormalMessage::new(text.clone(), MessageType::IMessage);
    normal.subject = subject.clone();
    normal.effect = effect_id.clone();
    normal.reply_guid = reply_to_guid.clone();
    normal.reply_part = reply_to_part_index.map(|i| i.to_string());

    let mut inst = MessageInst::new(
        build_conversation(participants, group_name),
        &sender,
        Message::Message(normal),
    );
    inst.id = temp_guid.clone();
    let _job = client.send(&mut inst).await?;

    Ok(RpSendResult {
        guid: inst.id,
        chat_guid,
        timestamp_ms: now_ms(),
        text: Some(text),
        subject,
        reply_to_guid,
        reply_to_part_index,
        effect_id,
        associated_message_guid: None,
        associated_message_type: None,
        associated_message_emoji: None,
        error_code: 0,
    })
}

pub async fn rp_send_attachments(
    chat_guid: String,
    temp_guid: String,
    participants: Vec<String>,
    attachments: Vec<RpAttachmentInput>,
    group_name: Option<String>,
    subject: Option<String>,
    effect_id: Option<String>,
    reply_to_guid: Option<String>,
    reply_to_part_index: Option<i32>,
) -> Result<RpSendResult> {
    let (client, sender) = {
        let guard = runtime().state.lock().await;
        require_active_client(&guard)?
    };

    let mut parts = Vec::with_capacity(attachments.len());
    for (idx, input) in attachments.iter().enumerate() {
        let file_for_prepare = File::open(&input.file_path)
            .with_context(|| format!("Failed to open attachment {}", input.file_path))?;
        let prepared = MMCSFile::prepare_put(file_for_prepare).await?;
        let file_for_upload = File::open(&input.file_path)?;
        let uti = input.uti.clone().unwrap_or_else(|| "public.data".to_string());
        let att = Attachment::new_mmcs(
            &client.conn,
            &prepared,
            file_for_upload,
            &input.mime_type,
            &uti,
            &input.file_name,
            |_, _| {},
        )
        .await?;
        parts.push(IndexedMessagePart {
            part: MessagePart::Attachment(att),
            idx: Some(idx),
            ext: None,
        });
    }

    let mut normal = NormalMessage::new(String::new(), MessageType::IMessage);
    normal.parts = MessageParts(parts);
    normal.subject = subject.clone();
    normal.effect = effect_id.clone();
    normal.reply_guid = reply_to_guid.clone();
    normal.reply_part = reply_to_part_index.map(|i| i.to_string());
    normal.voice = attachments.iter().any(|a| a.is_audio_message);

    let mut inst = MessageInst::new(
        build_conversation(participants, group_name),
        &sender,
        Message::Message(normal),
    );
    inst.id = temp_guid;
    let _job = client.send(&mut inst).await?;

    Ok(RpSendResult {
        guid: inst.id,
        chat_guid,
        timestamp_ms: now_ms(),
        text: None,
        subject,
        reply_to_guid,
        reply_to_part_index,
        effect_id,
        associated_message_guid: None,
        associated_message_type: None,
        associated_message_emoji: None,
        error_code: 0,
    })
}

pub async fn rp_send_reaction(
    chat_guid: String,
    participants: Vec<String>,
    target_message_guid: String,
    target_message_text: String,
    associated_message_type_code: i32,
    part_index: Option<i32>,
    emoji: Option<String>,
    group_name: Option<String>,
) -> Result<RpSendResult> {
    let (client, sender) = {
        let guard = runtime().state.lock().await;
        require_active_client(&guard)?
    };
    let (reaction, enable) = decode_reaction_command(associated_message_type_code, emoji.clone())
        .context("Unsupported tapback command code")?;
    let _utf16_len = calculate_tapback_utf16_length(target_message_text.clone(), part_index);

    let react = ReactMessage {
        to_uuid: target_message_guid.clone(),
        to_part: part_index.map(|p| p.max(0) as u64),
        reaction: ReactMessageType::React { reaction, enable },
        to_text: target_message_text,
        embedded_profile: None,
    };

    let mut inst = MessageInst::new(
        build_conversation(participants, group_name),
        &sender,
        Message::React(react),
    );
    let _job = client.send(&mut inst).await?;

    Ok(RpSendResult {
        guid: inst.id,
        chat_guid,
        timestamp_ms: now_ms(),
        text: None,
        subject: None,
        reply_to_guid: None,
        reply_to_part_index: None,
        effect_id: None,
        associated_message_guid: Some(target_message_guid),
        associated_message_type: Some(associated_message_type_code.to_string()),
        associated_message_emoji: emoji,
        error_code: 0,
    })
}

pub async fn rp_edit_message(
    chat_guid: String,
    participants: Vec<String>,
    message_guid: String,
    part_index: i32,
    new_text: String,
    group_name: Option<String>,
) -> Result<RpSendResult> {
    let (client, sender) = {
        let guard = runtime().state.lock().await;
        require_active_client(&guard)?
    };
    let edit = EditMessage {
        tuuid: message_guid.clone(),
        edit_part: part_index.max(0) as u64,
        new_parts: MessageParts(vec![IndexedMessagePart {
            part: MessagePart::Text(new_text.clone(), Default::default()),
            idx: Some(part_index.max(0) as usize),
            ext: None,
        }]),
    };
    let mut inst = MessageInst::new(
        build_conversation(participants, group_name),
        &sender,
        Message::Edit(edit),
    );
    let _job = client.send(&mut inst).await?;

    Ok(RpSendResult {
        guid: message_guid,
        chat_guid,
        timestamp_ms: now_ms(),
        text: Some(new_text),
        subject: None,
        reply_to_guid: None,
        reply_to_part_index: None,
        effect_id: None,
        associated_message_guid: None,
        associated_message_type: None,
        associated_message_emoji: None,
        error_code: 0,
    })
}

pub async fn rp_unsend_message(
    chat_guid: String,
    participants: Vec<String>,
    message_guid: String,
    part_index: i32,
    group_name: Option<String>,
) -> Result<RpSendResult> {
    let (client, sender) = {
        let guard = runtime().state.lock().await;
        require_active_client(&guard)?
    };
    let unsend = UnsendMessage {
        tuuid: message_guid.clone(),
        edit_part: part_index.max(0) as u64,
    };
    let mut inst = MessageInst::new(
        build_conversation(participants, group_name),
        &sender,
        Message::Unsend(unsend),
    );
    let _job = client.send(&mut inst).await?;

    Ok(RpSendResult {
        guid: message_guid,
        chat_guid,
        timestamp_ms: now_ms(),
        text: None,
        subject: None,
        reply_to_guid: None,
        reply_to_part_index: None,
        effect_id: None,
        associated_message_guid: None,
        associated_message_type: None,
        associated_message_emoji: None,
        error_code: 0,
    })
}

pub async fn rp_send_typing(
    participants: Vec<String>,
    is_typing: bool,
    group_name: Option<String>,
) -> Result<()> {
    let (client, sender) = {
        let guard = runtime().state.lock().await;
        require_active_client(&guard)?
    };
    let mut inst = MessageInst::new(
        build_conversation(participants, group_name),
        &sender,
        Message::Typing(is_typing, None),
    );
    let _job = client.send(&mut inst).await?;
    Ok(())
}

pub async fn rp_send_read_receipt(
    participants: Vec<String>,
    message_guid: Option<String>,
    mark_unread: bool,
) -> Result<()> {
    let (client, sender) = {
        let guard = runtime().state.lock().await;
        require_active_client(&guard)?
    };
    let msg = if mark_unread {
        Message::MarkUnread
    } else {
        Message::Read
    };
    let mut inst = MessageInst::new(build_conversation(participants, None), &sender, msg);
    if let Some(guid) = message_guid {
        inst.id = guid;
    }
    let _job = client.send(&mut inst).await?;
    Ok(())
}

pub async fn rp_rename_group(participants: Vec<String>, display_name: String) -> Result<()> {
    let (client, sender) = {
        let guard = runtime().state.lock().await;
        require_active_client(&guard)?
    };
    let mut inst = MessageInst::new(
        build_conversation(participants, Some(display_name.clone())),
        &sender,
        Message::RenameMessage(RenameMessage {
            new_name: display_name,
        }),
    );
    let _job = client.send(&mut inst).await?;
    Ok(())
}

pub async fn rp_change_participants(
    new_participants: Vec<String>,
    group_version: u64,
) -> Result<Vec<String>> {
    let (client, sender) = {
        let guard = runtime().state.lock().await;
        require_active_client(&guard)?
    };
    let mut inst = MessageInst::new(
        build_conversation(new_participants.clone(), None),
        &sender,
        Message::ChangeParticipants(ChangeParticipantMessage {
            new_participants: new_participants.clone(),
            group_version,
        }),
    );
    let _job = client.send(&mut inst).await?;
    Ok(new_participants)
}

/// Syncs chats and messages from iCloud Messages in CloudKit when the session
/// was registered with an Apple ID / MobileMe delegate.
pub async fn rp_sync_history(
    continuation_token: Option<String>,
    _limit: u32,
) -> Result<RpHistoryPage> {
    let (cm, own_handles) = {
        let guard = runtime().state.lock().await;
        let cm = guard.cloud_messages.clone().context(
            "CloudKit Messages client unavailable (requires Apple ID login with MobileMe delegate)",
        )?;
        (cm, guard.meta.handles.clone())
    };

    let token_bytes = match continuation_token.as_deref() {
        Some(t) if !t.trim().is_empty() => Some(B64.decode(t.trim()).context("Invalid continuation token")?),
        _ => None,
    };

    let (_chat_token, raw_chats, _) = cm
        .sync_chats(token_bytes.clone())
        .await
        .context("CloudKit sync_chats failed")?;
    let (next_msg_token, raw_messages, _) = cm
        .sync_messages(token_bytes)
        .await
        .context("CloudKit sync_messages failed")?;

    let chats = raw_chats
        .into_values()
        .flatten()
        .map(|c| RpGroupInfo {
            chat_guid: c.guid,
            participants: c.participants.into_iter().map(|p| p.uri).collect(),
            group_name: c.display_name,
            icon_changed: false,
        })
        .collect();

    let messages = raw_messages
        .into_values()
        .flatten()
        .filter_map(|m| match m.message {
            CloudMessageType::Message {
                reaction: _,
                proto,
                proto2,
                proto3: _,
                proto4,
            } => {
                // Convert Apple epoch (2001-01-01) ns -> Unix epoch ms.
                let unix_ms = (m.time / 1_000_000) + 978_307_200_000;
                let is_from_me = own_handles.iter().any(|h| h == &m.sender);
                Some(RpMessagePayload {
                    guid: m.guid,
                    chat_guid: m.chat_id,
                    participants: vec![],
                    group_name: None,
                    sender: m.sender,
                    is_from_me,
                    timestamp_ms: unix_ms,
                    text: proto.text,
                    subject: proto.subject,
                    reply_to_guid: proto2.and_then(|p| p.reply),
                    reply_to_part_index: None,
                    effect_id: proto.effect,
                    associated_message_guid: proto.associated_message_guid,
                    associated_message_type: proto.associated_message_type.map(|t| t.to_string()),
                    associated_message_emoji: proto4.and_then(|p| p.associated_message_emoji),
                    is_edit: false,
                    is_unsend: false,
                    edit_part: 0,
                    attachments: vec![],
                })
            }
            _ => None,
        })
        .collect();

    let has_more = !next_msg_token.is_empty();
    let next_continuation_token = if has_more {
        Some(B64.encode(&next_msg_token))
    } else {
        None
    };

    Ok(RpHistoryPage {
        chats,
        messages,
        next_continuation_token,
        has_more,
    })
}

/// Downloads an inline or MMCS attachment payload using the active APNs session.
pub async fn rp_download_attachment(
    attachment_guid: String,
    mmcs_token_json: Option<String>,
) -> Result<Vec<u8>> {
    let raw = mmcs_token_json
        .context("Missing MMCS descriptor JSON for attachment download")?;
    let a_type: AttachmentType =
        serde_json::from_str(&raw).context("Invalid AttachmentType descriptor JSON")?;
    let client = {
        let guard = runtime().state.lock().await;
        guard
            .im_client
            .clone()
            .context("No active rustpush session for MMCS download")?
    };

    let att = Attachment {
        a_type,
        part: 0,
        uti_type: "public.data".to_string(),
        mime: "application/octet-stream".to_string(),
        name: attachment_guid,
        iris: false,
    };
    let mut out = Vec::new();
    att.get_attachment(&client.conn, &mut out, |_, _| {})
        .await
        .context("MMCS attachment download failed")?;
    Ok(out)
}

/// Sends a uniquely tagged loopback message to `target_handle` and waits up to
/// 10 seconds for an inbound echo or receipt on the APS event stream.
pub async fn rp_loopback_self_test(target_handle: String) -> Result<RpLoopbackResult> {
    let started = Instant::now();
    let tag_guid = Uuid::new_v4().to_string().to_uppercase();
    let chat_guid = format!("iMessage;-;{target_handle}");
    let mut rx = runtime().events_tx.subscribe();

    let send = rp_send_text(
        chat_guid,
        tag_guid.clone(),
        vec![target_handle],
        format!("[UnitedBubbles loopback {}]", &tag_guid[..8]),
        None,
        None,
        None,
        None,
        None,
    )
    .await?;

    let confirmed = tokio::time::timeout(Duration::from_secs(10), async {
        loop {
            match rx.recv().await {
                Ok(ev) => {
                    if let Some(m) = ev.message.as_ref() {
                        if m.guid == send.guid {
                            return true;
                        }
                    }
                    if let Some(r) = ev.receipt.as_ref() {
                        if r.message_guid == send.guid {
                            return true;
                        }
                    }
                }
                Err(broadcast::error::RecvError::Lagged(_)) => continue,
                Err(broadcast::error::RecvError::Closed) => return false,
            }
        }
    })
    .await
    .unwrap_or(false);

    let elapsed = started.elapsed().as_millis() as i64;
    Ok(RpLoopbackResult {
        ok: send.error_code == 0,
        message_guid: send.guid,
        round_trip_ms: elapsed,
        detail: if confirmed {
            "Loopback round-trip confirmed via APNs/IDS".to_string()
        } else {
            "Submitted to APNs/IDS (no echo received within 10s)".to_string()
        },
    })
}
