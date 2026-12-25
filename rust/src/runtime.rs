use std::path::{Path, PathBuf};
use std::sync::{Arc, OnceLock};
use std::time::{SystemTime, UNIX_EPOCH};

use anyhow::{Context, Result};
use keystore::init_keystore;
use keystore::software::{SoftwareEncryptor, SoftwareKeystore, SoftwareKeystoreState};
use openssl::asn1::Asn1Time;
use openssl::x509::X509;
use rand::RngCore;
use rustpush::cloud_messages::CloudMessagesClient;
use rustpush::cloudkit::{CloudKitClient, CloudKitState};
use rustpush::keychain::{KeychainClient, KeychainClientState};
use rustpush::{
    default_provider, APSConnection, APSConnectionResource, APSState, AppleAccount,
    ArcAnisetteClient, ConversationData, DebugMutex, DebugRwLock, DefaultAnisetteProvider,
    IDSNGMIdentity, IDSUser, IMClient, Message, MessageInst, MessagePart, OSConfig,
    PersistAccountData, ReactMessageType, RelayConfig, TokenProvider, TokenProviderState,
    MADRID_SERVICE,
};
use serde::{Deserialize, Serialize};
use tokio::sync::{broadcast, Mutex};
use tokio::task::JoinHandle;
use uuid::Uuid;

use crate::api::types::{
    RpEvent, RpGroupInfo, RpIncomingAttachment, RpMessagePayload, RpReceiptPayload,
    RpSessionConfig, RpTypingPayload,
};

pub const SESSION_FILE: &str = "session.json";
pub const PUSH_STATE_FILE: &str = "push_state.plist";
pub const KEYSTORE_FILE: &str = "keystore.plist";
pub const KEYSTORE_KEY_FILE: &str = "keystore.key";
pub const ID_CACHE_FILE: &str = "id_cache.plist";
pub const ANISETTE_DIR: &str = "anisette";
pub const CLOUDKIT_STATE_FILE: &str = "cloudkit.plist";
pub const KEYCHAIN_STATE_FILE: &str = "trustedpeers.plist";
pub const ACCOUNT_STATE_FILE: &str = "account.plist";
pub const TOKEN_STATE_FILE: &str = "token_provider.plist";
const DEFAULT_GROUP_NAME: &str = "";

#[derive(Debug, Clone, Default, Serialize, Deserialize)]
pub struct PersistedSessionMeta {
    pub is_registered: bool,
    pub handles: Vec<String>,
    pub apple_id: Option<String>,
    pub relay_host: Option<String>,
    pub relay_code: Option<String>,
    pub beeper_token: Option<String>,
    pub cert_not_before_ms: Option<i64>,
    pub cert_not_after_ms: Option<i64>,
    pub key_created_at_ms: Option<i64>,
    pub last_registration_at_ms: Option<i64>,
}

#[derive(Clone, Serialize, Deserialize)]
pub struct SavedPushState {
    pub push: APSState,
    pub users: Vec<IDSUser>,
    pub identity: IDSNGMIdentity,
    pub dev_uuid: String,
    pub udid: String,
}

pub struct PendingAppleLogin {
    pub account: Arc<DebugMutex<AppleAccount<DefaultAnisetteProvider>>>,
    pub anisette: ArcAnisetteClient<DefaultAnisetteProvider>,
    pub os_config: Arc<RelayConfig>,
    pub aps_conn: APSConnection,
    pub dev_uuid: String,
    pub udid: String,
}

pub struct EngineState {
    pub config: Option<RpSessionConfig>,
    pub meta: PersistedSessionMeta,
    pub saved_push: Option<SavedPushState>,
    pub im_client: Option<Arc<IMClient>>,
    pub aps_conn: Option<APSConnection>,
    pub cloud_messages: Option<Arc<CloudMessagesClient<DefaultAnisetteProvider>>>,
    pub pending_login: Option<PendingAppleLogin>,
    pub aps_task: Option<JoinHandle<()>>,
    pub connected: bool,
}

impl Default for EngineState {
    fn default() -> Self {
        Self {
            config: None,
            meta: PersistedSessionMeta::default(),
            saved_push: None,
            im_client: None,
            aps_conn: None,
            cloud_messages: None,
            pending_login: None,
            aps_task: None,
            connected: false,
        }
    }
}

pub struct EngineRuntime {
    // Never hold this lock across network `.await` calls to avoid lock inversion.
    pub state: Mutex<EngineState>,
    pub events_tx: broadcast::Sender<RpEvent>,
}

pub fn runtime() -> &'static EngineRuntime {
    static RT: OnceLock<EngineRuntime> = OnceLock::new();
    RT.get_or_init(|| {
        let (tx, _) = broadcast::channel(512);
        EngineRuntime {
            state: Mutex::new(EngineState::default()),
            events_tx: tx,
        }
    })
}

pub fn now_ms() -> i64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_millis() as i64)
        .unwrap_or(0)
}

pub fn ensure_keystore_initialized(state_dir: &str) -> Result<()> {
    static KEYSTORE_INIT: OnceLock<Result<(), String>> = OnceLock::new();
    let dir = PathBuf::from(state_dir);
    let init_res = KEYSTORE_INIT.get_or_init(|| {
        if let Err(e) = std::fs::create_dir_all(&dir) {
            return Err(format!("Failed to create keystore dir: {e}"));
        }
        let key_path = dir.join(KEYSTORE_KEY_FILE);
        let key_bytes: [u8; 32] = if key_path.exists() {
            match std::fs::read(&key_path) {
                Ok(raw) if raw.len() == 32 => {
                    let mut arr = [0u8; 32];
                    arr.copy_from_slice(&raw);
                    arr
                }
                _ => {
                    let mut arr = [0u8; 32];
                    rand::thread_rng().fill_bytes(&mut arr);
                    let _ = write_private_file(&key_path, &arr);
                    arr
                }
            }
        } else {
            let mut arr = [0u8; 32];
            rand::thread_rng().fill_bytes(&mut arr);
            if let Err(e) = write_private_file(&key_path, &arr) {
                return Err(format!("Failed to persist keystore key: {e}"));
            }
            arr
        };

        let ks_path = dir.join(KEYSTORE_FILE);
        let initial_state: SoftwareKeystoreState = plist::from_file(&ks_path).unwrap_or_default();
        init_keystore(SoftwareKeystore {
            state: std::sync::RwLock::new(initial_state),
            update_state: Box::new(move |state| {
                let _ = plist::to_file_xml(&ks_path, state);
            }),
            encryptor: SoftwareEncryptor(key_bytes),
        });
        Ok(())
    });
    init_res
        .as_ref()
        .map(|_| ())
        .map_err(|e| anyhow::anyhow!("{e}"))
}

#[cfg(unix)]
fn write_private_file(path: &Path, data: &[u8]) -> std::io::Result<()> {
    use std::io::Write;
    use std::os::unix::fs::OpenOptionsExt;
    let mut file = std::fs::OpenOptions::new()
        .create(true)
        .write(true)
        .truncate(true)
        .mode(0o600)
        .open(path)?;
    file.write_all(data)
}

#[cfg(not(unix))]
fn write_private_file(path: &Path, data: &[u8]) -> std::io::Result<()> {
    std::fs::write(path, data)
}

pub fn load_meta(state_dir: &str) -> PersistedSessionMeta {
    let path = PathBuf::from(state_dir).join(SESSION_FILE);
    let Ok(bytes) = std::fs::read(&path) else {
        return PersistedSessionMeta::default();
    };
    serde_json::from_slice(&bytes).unwrap_or_default()
}

pub fn save_meta(state_dir: &str, meta: &PersistedSessionMeta) -> Result<()> {
    let path = PathBuf::from(state_dir).join(SESSION_FILE);
    if let Some(parent) = path.parent() {
        std::fs::create_dir_all(parent)?;
    }
    let data = serde_json::to_vec_pretty(meta)?;
    std::fs::write(&path, data)?;
    Ok(())
}

pub fn load_saved_push(state_dir: &str) -> Option<SavedPushState> {
    let path = PathBuf::from(state_dir).join(PUSH_STATE_FILE);
    plist::from_file(&path).ok()
}

pub fn save_push_state(state_dir: &str, saved: &SavedPushState) -> Result<()> {
    let path = PathBuf::from(state_dir).join(PUSH_STATE_FILE);
    if let Some(parent) = path.parent() {
        std::fs::create_dir_all(parent)?;
    }
    plist::to_file_xml(&path, saved).context("Failed to persist push_state.plist")
}

/// Extracts `(not_before_ms, not_after_ms)` UTC epoch milliseconds from a DER X.509 cert.
pub fn extract_cert_validity_ms(cert_der: &[u8]) -> (Option<i64>, Option<i64>) {
    let Ok(x509) = X509::from_der(cert_der) else {
        return (None, None);
    };
    let Ok(epoch) = Asn1Time::from_unix(0) else {
        return (None, None);
    };
    let not_before = epoch
        .as_ref()
        .diff(x509.not_before())
        .ok()
        .map(|d| (d.days as i64 * 86_400 + d.secs as i64) * 1000);
    let not_after = epoch
        .as_ref()
        .diff(x509.not_after())
        .ok()
        .map(|d| (d.days as i64 * 86_400 + d.secs as i64) * 1000);
    (not_before, not_after)
}

/// Pulls certificate validity timestamps from the first IDS registration cert (or auth cert).
pub fn extract_user_cert_window(users: &[IDSUser]) -> (Option<i64>, Option<i64>) {
    let Some(user) = users.first() else {
        return (None, None);
    };
    if let Some(reg) = user.registration.values().next() {
        let window = extract_cert_validity_ms(&reg.id_keypair.cert);
        if window.0.is_some() || window.1.is_some() {
            return window;
        }
    }
    extract_cert_validity_ms(&user.auth_keypair.cert)
}

pub fn collect_handles(users: &[IDSUser]) -> Vec<String> {
    let mut handles = Vec::new();
    for user in users {
        for reg in user.registration.values() {
            for h in &reg.handles {
                if !handles.contains(h) {
                    handles.push(h.clone());
                }
            }
        }
    }
    handles
}

pub fn generate_udid() -> String {
    let mut udid = [0u8; 32];
    rand::thread_rng().fill_bytes(&mut udid);
    encode_hex_upper(&udid)
}

pub fn encode_hex_upper(bytes: &[u8]) -> String {
    bytes.iter().map(|b| format!("{b:02X}")).collect()
}

pub fn decode_hex(input: &str) -> Result<Vec<u8>> {
    let cleaned: String = input.chars().filter(|c| !c.is_whitespace() && *c != ':').collect();
    if cleaned.len() % 2 != 0 {
        anyhow::bail!("Hex string has odd length");
    }
    (0..cleaned.len())
        .step_by(2)
        .map(|i| u8::from_str_radix(&cleaned[i..i + 2], 16).context("Invalid hex byte"))
        .collect()
}

/// Builds a `RelayConfig` against the existing relay signer protocol
/// (`POST {host}/api/v1/bridge/get-version-info` and `/get-validation-data`),
/// matching `OpenBubbles/openbubbles-app`'s `config_from_relay`.
///
/// The identity returned by the relay (including Mac identity reported by
/// `ValidationRelay-plus`) is passed through unmodified.
pub async fn build_relay_config(
    host: &str,
    code: &str,
    beeper_token: &Option<String>,
    dev_uuid: Option<String>,
    udid: Option<String>,
) -> Result<(Arc<RelayConfig>, String, String)> {
    let trimmed_host = host.trim().trim_end_matches('/').to_string();
    let trimmed_code = code.trim().to_string();
    if trimmed_host.is_empty() || trimmed_code.is_empty() {
        anyhow::bail!("Relay host and code are required");
    }
    let version = RelayConfig::get_versions(&trimmed_host, &trimmed_code, beeper_token)
        .await
        .context("Relay get-version-info request failed")?;
    let dev_uuid = dev_uuid.unwrap_or_else(|| Uuid::new_v4().to_string());
    let udid = udid.unwrap_or_else(generate_udid);
    let config = Arc::new(RelayConfig {
        version,
        icloud_ua: "com.apple.iCloudHelper/282 CFNetwork/1408.0.4 Darwin/22.5.0".to_string(),
        aoskit_version: "com.apple.AOSKit/282 (com.apple.accountsd/113)".to_string(),
        dev_uuid: dev_uuid.clone(),
        protocol_version: 1660,
        host: trimmed_host,
        code: trimmed_code,
        beeper_token: beeper_token.clone(),
        udid: Some(udid.clone()),
    });
    Ok((config, dev_uuid, udid))
}

/// Starts `APSConnection`, `IMClient`, and the background inbound receive loop.
pub async fn start_im_session(
    state_dir: String,
    os_config: Arc<RelayConfig>,
    saved: SavedPushState,
) -> Result<(APSConnection, Arc<IMClient>, JoinHandle<()>)> {
    let (aps_conn, aps_err) =
        APSConnectionResource::new(os_config.clone(), Some(saved.push.clone())).await;
    if let Some(err) = aps_err {
        return Err(anyhow::anyhow!("APNs connection failed: {err}"));
    }

    let persist_dir = state_dir.clone();
    let shared_saved = Arc::new(std::sync::Mutex::new(saved.clone()));
    let shared_saved_cb = shared_saved.clone();
    let cache_path = PathBuf::from(&state_dir).join(ID_CACHE_FILE);
    let services = &[&MADRID_SERVICE];

    let client = Arc::new(
        IMClient::new(
            aps_conn.clone(),
            saved.users.clone(),
            saved.identity.clone(),
            services,
            cache_path,
            os_config,
            Box::new(move |updated_users| {
                if let Ok(mut guard) = shared_saved_cb.lock() {
                    guard.users = updated_users;
                    let _ = save_push_state(&persist_dir, &guard);
                }
            }),
        )
        .await,
    );

    let mut sub = aps_conn.messages_cont.subscribe();
    let recv_client = client.clone();
    let recv_task = tokio::spawn(async move {
        let own_handles = recv_client.identity.get_handles().await;
        loop {
            match sub.recv().await {
                Ok(msg) => match recv_client.handle(msg).await {
                    Ok(Some(inst)) => {
                        if let Some(event) = map_message_inst_to_event(inst, &own_handles) {
                            let _ = runtime().events_tx.send(event);
                        }
                    }
                    Ok(None) => {}
                    Err(e) => {
                        log::warn!("rustpush inbound handle error: {e}");
                    }
                },
                Err(broadcast::error::RecvError::Lagged(_)) => continue,
                Err(broadcast::error::RecvError::Closed) => {
                    let _ = runtime().events_tx.send(RpEvent::connection(
                        false,
                        false,
                        Some("APS stream closed".to_string()),
                    ));
                    break;
                }
            }
        }
    });

    Ok((aps_conn, client, recv_task))
}

/// Restores `CloudMessagesClient` if `cloudkit.plist`, `trustedpeers.plist`, and
/// `account.plist` exist in `state_dir`.
pub async fn try_restore_cloud_messages(
    state_dir: &str,
    os_config: Arc<RelayConfig>,
    aps_state: &APSState,
) -> Option<Arc<CloudMessagesClient<DefaultAnisetteProvider>>> {
    let dir = PathBuf::from(state_dir);
    let ck_state: CloudKitState = plist::from_file(dir.join(CLOUDKIT_STATE_FILE)).ok()?;
    let kc_state: KeychainClientState = plist::from_file(dir.join(KEYCHAIN_STATE_FILE)).ok()?;
    let persisted_account: PersistAccountData =
        plist::from_file(dir.join(ACCOUNT_STATE_FILE)).ok()?;
    let token_state: TokenProviderState =
        plist::from_file(dir.join(TOKEN_STATE_FILE)).unwrap_or_default();

    let anisette = default_provider(
        os_config.get_gsa_config(aps_state, false),
        dir.join(ANISETTE_DIR),
    );
    let acc_path = dir.join(ACCOUNT_STATE_FILE);
    let account = AppleAccount::new_with_anisette(
        os_config.get_gsa_config(aps_state, false),
        anisette.clone(),
        Some(persisted_account),
        Box::new(move |updated| {
            let _ = plist::to_file_xml(&acc_path, updated);
        }),
    )
    .ok()?;
    let account = Arc::new(DebugMutex::new(account));

    let tok_path = dir.join(TOKEN_STATE_FILE);
    let token_provider = TokenProvider::new(
        account,
        os_config.clone(),
        token_state,
        Box::new(move |updated| {
            let _ = plist::to_file_xml(&tok_path, updated);
        }),
    );

    let cloudkit = Arc::new(CloudKitClient {
        state: DebugRwLock::new(ck_state),
        anisette: anisette.clone(),
        config: os_config.clone(),
        token_provider: token_provider.clone(),
    });

    let kc_path = dir.join(KEYCHAIN_STATE_FILE);
    let keychain = Arc::new(KeychainClient {
        anisette,
        token_provider,
        state: DebugRwLock::new(kc_state),
        config: os_config,
        update_state: Box::new(move |updated| {
            let _ = plist::to_file_xml(&kc_path, updated);
        }),
        container: tokio::sync::Mutex::new(None),
        security_container: tokio::sync::Mutex::new(None),
        client: cloudkit.clone(),
    });

    Some(Arc::new(CloudMessagesClient::new(cloudkit, keychain)))
}

pub fn build_conversation(participants: Vec<String>, group_name: Option<String>) -> ConversationData {
    ConversationData {
        participants,
        cv_name: group_name.filter(|s| s != DEFAULT_GROUP_NAME),
        sender_guid: None,
        after_guid: None,
    }
}

pub fn chat_guid_from_conversation(conv: &ConversationData) -> String {
    if conv.participants.len() <= 1 {
        let first = conv.participants.first().map(String::as_str).unwrap_or("unknown");
        format!("iMessage;-;{first}")
    } else {
        format!("iMessage;+;{}", conv.participants.join(","))
    }
}

/// Converts a decoded `rustpush::MessageInst` into an FRB-safe `RpEvent`.
pub fn map_message_inst_to_event(inst: MessageInst, own_handles: &[String]) -> Option<RpEvent> {
    let sender = inst.sender.clone().unwrap_or_default();
    let is_from_me = own_handles.iter().any(|h| h == &sender);
    let conv = inst.conversation.unwrap_or(ConversationData {
        participants: if sender.is_empty() {
            vec![]
        } else {
            vec![sender.clone()]
        },
        cv_name: None,
        sender_guid: None,
        after_guid: None,
    });
    let chat_guid = chat_guid_from_conversation(&conv);
    let timestamp_ms = inst.sent_timestamp as i64;

    match inst.message {
        Message::Delivered => Some(RpEvent::receipt(RpReceiptPayload {
            chat_guid,
            message_guid: inst.id,
            is_read: false,
            is_delivered: true,
            timestamp_ms,
        })),
        Message::Read | Message::MessageReadOnDevice => Some(RpEvent::receipt(RpReceiptPayload {
            chat_guid,
            message_guid: inst.id,
            is_read: true,
            is_delivered: true,
            timestamp_ms,
        })),
        Message::MarkUnread => Some(RpEvent::receipt(RpReceiptPayload {
            chat_guid,
            message_guid: inst.id,
            is_read: false,
            is_delivered: true,
            timestamp_ms,
        })),
        Message::Typing(is_typing, _) => Some(RpEvent::typing(RpTypingPayload {
            chat_guid,
            is_typing,
        })),
        Message::RenameMessage(rename) => Some(RpEvent::group(RpGroupInfo {
            chat_guid,
            participants: conv.participants,
            group_name: Some(rename.new_name),
            icon_changed: false,
        })),
        Message::ChangeParticipants(change) => Some(RpEvent::group(RpGroupInfo {
            chat_guid,
            participants: change.new_participants,
            group_name: conv.cv_name,
            icon_changed: false,
        })),
        Message::IconChange(_) => Some(RpEvent::group(RpGroupInfo {
            chat_guid,
            participants: conv.participants,
            group_name: conv.cv_name,
            icon_changed: true,
        })),
        Message::Message(normal) => {
            let attachments = normal
                .parts
                .0
                .iter()
                .filter_map(|p| match &p.part {
                    MessagePart::Attachment(a) => Some(RpIncomingAttachment {
                        guid: format!("{}_{}", inst.id, a.part),
                        file_name: a.name.clone(),
                        mime_type: a.mime.clone(),
                        total_bytes: a.get_size() as u64,
                        uti: Some(a.uti_type.clone()),
                        mmcs_token_json: serde_json::to_string(&a.a_type).ok(),
                    }),
                    _ => None,
                })
                .collect();
            let text = normal.parts.raw_text();
            Some(RpEvent::message(RpMessagePayload {
                guid: inst.id,
                chat_guid,
                participants: conv.participants,
                group_name: conv.cv_name,
                sender,
                is_from_me,
                timestamp_ms,
                text: if text.is_empty() { None } else { Some(text) },
                subject: normal.subject,
                reply_to_guid: normal.reply_guid,
                reply_to_part_index: normal.reply_part.and_then(|s| s.parse::<i32>().ok()),
                effect_id: normal.effect,
                associated_message_guid: None,
                associated_message_type: None,
                associated_message_emoji: None,
                is_edit: false,
                is_unsend: false,
                edit_part: 0,
                attachments,
            }))
        }
        Message::React(react) => {
            let (assoc_type, assoc_emoji) = match react.reaction {
                ReactMessageType::React { reaction, enable } => {
                    let (name, em) = match reaction {
                        rustpush::Reaction::Heart => ("love", None),
                        rustpush::Reaction::Like => ("like", None),
                        rustpush::Reaction::Dislike => ("dislike", None),
                        rustpush::Reaction::Laugh => ("laugh", None),
                        rustpush::Reaction::Emphasize => ("emphasize", None),
                        rustpush::Reaction::Question => ("question", None),
                        rustpush::Reaction::Emoji(e) => ("emoji", Some(e)),
                        rustpush::Reaction::Sticker { .. } => ("sticker", None),
                    };
                    let formatted = if enable {
                        name.to_string()
                    } else {
                        format!("-{name}")
                    };
                    (Some(formatted), em)
                }
                ReactMessageType::Extension { .. } => (None, None),
            };
            Some(RpEvent::message(RpMessagePayload {
                guid: inst.id,
                chat_guid,
                participants: conv.participants,
                group_name: conv.cv_name,
                sender,
                is_from_me,
                timestamp_ms,
                text: Some(react.to_text),
                subject: None,
                reply_to_guid: None,
                reply_to_part_index: None,
                effect_id: None,
                associated_message_guid: Some(react.to_uuid),
                associated_message_type: assoc_type,
                associated_message_emoji: assoc_emoji,
                is_edit: false,
                is_unsend: false,
                edit_part: react.to_part.unwrap_or(0),
                attachments: vec![],
            }))
        }
        Message::Edit(edit) => Some(RpEvent::message(RpMessagePayload {
            guid: edit.tuuid,
            chat_guid,
            participants: conv.participants,
            group_name: conv.cv_name,
            sender,
            is_from_me,
            timestamp_ms,
            text: Some(edit.new_parts.raw_text()),
            subject: None,
            reply_to_guid: None,
            reply_to_part_index: None,
            effect_id: None,
            associated_message_guid: None,
            associated_message_type: None,
            associated_message_emoji: None,
            is_edit: true,
            is_unsend: false,
            edit_part: edit.edit_part,
            attachments: vec![],
        })),
        Message::Unsend(unsend) => Some(RpEvent::message(RpMessagePayload {
            guid: unsend.tuuid,
            chat_guid,
            participants: conv.participants,
            group_name: conv.cv_name,
            sender,
            is_from_me,
            timestamp_ms,
            text: None,
            subject: None,
            reply_to_guid: None,
            reply_to_part_index: None,
            effect_id: None,
            associated_message_guid: None,
            associated_message_type: None,
            associated_message_emoji: None,
            is_edit: false,
            is_unsend: true,
            edit_part: unsend.edit_part,
            attachments: vec![],
        })),
        _ => None,
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use openssl::asn1::Asn1Time;
    use openssl::bn::BigNum;
    use openssl::hash::MessageDigest;
    use openssl::pkey::PKey;
    use openssl::rsa::Rsa;
    use openssl::x509::{X509Builder, X509NameBuilder};
    use rustpush::{NormalMessage, RenameMessage, MessageType};

    #[test]
    fn extracts_x509_cert_validity_window() {
        let rsa = Rsa::generate(1024).unwrap();
        let pkey = PKey::from_rsa(rsa).unwrap();
        let mut name = X509NameBuilder::new().unwrap();
        name.append_entry_by_text("CN", "UnitedBubbles Test").unwrap();
        let name = name.build();
        let mut builder = X509Builder::new().unwrap();
        builder.set_version(2).unwrap();
        let serial = BigNum::from_u32(1).unwrap().to_asn1_integer().unwrap();
        builder.set_serial_number(&serial).unwrap();
        builder.set_subject_name(&name).unwrap();
        builder.set_issuer_name(&name).unwrap();
        builder.set_pubkey(&pkey).unwrap();
        builder.set_not_before(&Asn1Time::days_from_now(0).unwrap()).unwrap();
        builder.set_not_after(&Asn1Time::days_from_now(90).unwrap()).unwrap();
        builder.sign(&pkey, MessageDigest::sha256()).unwrap();
        let der = builder.build().to_der().unwrap();

        let (nb, na) = extract_cert_validity_ms(&der);
        let nb = nb.expect("not_before");
        let na = na.expect("not_after");
        let diff_days = (na - nb) / (86_400 * 1000);
        assert_eq!(diff_days, 90);
    }

    #[test]
    fn hex_round_trip() {
        let bytes = [0x0A, 0x1B, 0xFF, 0x00];
        let hex = encode_hex_upper(&bytes);
        assert_eq!(hex, "0A1BFF00");
        assert_eq!(decode_hex("0a:1b ff 00").unwrap(), bytes);
    }

    #[test]
    fn generates_uppercase_64_hex_udid() {
        let udid = generate_udid();
        assert_eq!(udid.len(), 64);
        assert!(udid.chars().all(|c| c.is_ascii_hexdigit() && !c.is_ascii_lowercase()));
    }

    #[test]
    fn maps_text_typing_receipt_and_group_events() {
        let conv = ConversationData {
            participants: vec!["+15551234".to_string()],
            cv_name: None,
            sender_guid: None,
            after_guid: None,
        };
        let mut msg = MessageInst::new(
            conv.clone(),
            "+15551234",
            Message::Message(NormalMessage::new("hi".to_string(), MessageType::IMessage)),
        );
        msg.id = "M1".to_string();
        let ev = map_message_inst_to_event(msg, &[]).unwrap();
        assert_eq!(ev.message.unwrap().text.as_deref(), Some("hi"));

        let typing = MessageInst::new(conv.clone(), "+15551234", Message::Typing(true, None));
        assert!(map_message_inst_to_event(typing, &[]).unwrap().typing.unwrap().is_typing);

        let read = MessageInst::new(conv.clone(), "+15551234", Message::Read);
        assert!(map_message_inst_to_event(read, &[]).unwrap().receipt.unwrap().is_read);

        let rename = MessageInst::new(
            conv,
            "+15551234",
            Message::RenameMessage(RenameMessage { new_name: "Crew".to_string() }),
        );
        assert_eq!(
            map_message_inst_to_event(rename, &[]).unwrap().group.unwrap().group_name.as_deref(),
            Some("Crew")
        );
    }
}
