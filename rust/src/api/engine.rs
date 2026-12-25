use std::fs::File;
use std::path::PathBuf;
use std::sync::{Arc, OnceLock};
use std::time::{Instant, SystemTime, UNIX_EPOCH};

use anyhow::{Context, Result};
use rustpush::{
    APSConnection, Attachment, ChangeParticipantMessage, ConversationData, EditMessage, IMClient,
    IndexedMessagePart, MMCSFile, Message, MessageInst, MessagePart, MessageParts, MessageType,
    NormalMessage, ReactMessage, ReactMessageType, RenameMessage, UnsendMessage,
};
use serde::{Deserialize, Serialize};
use tokio::sync::{broadcast, Mutex};
use uuid::Uuid;

use crate::api::relay::rp_probe_relay;
use crate::api::tapback::{calculate_tapback_utf16_length, decode_reaction_command};
use crate::api::types::{
    RpAttachmentInput, RpEvent, RpGroupInfo, RpHistoryPage, RpIncomingAttachment,
    RpLoopbackResult, RpMessagePayload, RpReceiptPayload, RpRegistrationStatus, RpSendResult,
    RpSessionConfig, RpTypingPayload,
};
use crate::frb_generated::StreamSink;

const SESSION_FILE: &str = "session.json";
const DEFAULT_GROUP_NAME: &str = "";

#[flutter_rust_bridge::frb(ignore)]
#[derive(Debug, Clone, Default, Serialize, Deserialize)]
struct PersistedSessionMeta {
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

#[flutter_rust_bridge::frb(ignore)]
struct EngineState {
    config: Option<RpSessionConfig>,
    meta: PersistedSessionMeta,
    im_client: Option<Arc<IMClient>>,
    aps_conn: Option<APSConnection>,
    connected: bool,
}

#[flutter_rust_bridge::frb(ignore)]
impl Default for EngineState {
    fn default() -> Self {
        Self {
            config: None,
            meta: PersistedSessionMeta::default(),
            im_client: None,
            aps_conn: None,
            connected: false,
        }
    }
}

struct EngineRuntime {
    // Never hold this lock across network `.await` calls to avoid lock inversion.
    state: Mutex<EngineState>,
    events_tx: broadcast::Sender<RpEvent>,
}

fn runtime() -> &'static EngineRuntime {
    static RT: OnceLock<EngineRuntime> = OnceLock::new();
    RT.get_or_init(|| {
        let (tx, _) = broadcast::channel(256);
        EngineRuntime {
            state: Mutex::new(EngineState::default()),
            events_tx: tx,
        }
    })
}

fn now_ms() -> i64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_millis() as i64)
        .unwrap_or(0)
}

fn meta_path(state_dir: &str) -> PathBuf {
    PathBuf::from(state_dir).join(SESSION_FILE)
}

fn load_meta(state_dir: &str) -> PersistedSessionMeta {
    let path = meta_path(state_dir);
    let Ok(bytes) = std::fs::read(&path) else {
        return PersistedSessionMeta::default();
    };
    serde_json::from_slice(&bytes).unwrap_or_default()
}

fn save_meta(state_dir: &str, meta: &PersistedSessionMeta) -> Result<()> {
    let path = meta_path(state_dir);
    if let Some(parent) = path.parent() {
        std::fs::create_dir_all(parent)?;
    }
    let data = serde_json::to_vec_pretty(meta)?;
    std::fs::write(&path, data)?;
    Ok(())
}

fn build_conversation(
    participants: Vec<String>,
    group_name: Option<String>,
) -> ConversationData {
    ConversationData {
        participants,
        cv_name: group_name.filter(|s| s != DEFAULT_GROUP_NAME),
        sender_guid: None,
        after_guid: None,
    }
}

fn chat_guid_from_conversation(conv: &ConversationData) -> String {
    if conv.participants.len() <= 1 {
        let first = conv.participants.first().map(String::as_str).unwrap_or("unknown");
        format!("iMessage;-;{}", first)
    } else {
        format!("iMessage;+;{}", conv.participants.join(","))
    }
}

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

/// Converts a decoded `rustpush::MessageInst` into an FRB-safe `RpEvent`.
pub(crate) fn map_message_inst_to_event(inst: MessageInst, own_handles: &[String]) -> Option<RpEvent> {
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
                        format!("-{}", name)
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

pub async fn rp_init(config: RpSessionConfig) -> Result<()> {
    let mut meta = load_meta(&config.state_dir);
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
    save_meta(&config.state_dir, &meta)?;

    let mut guard = runtime().state.lock().await;
    guard.config = Some(config);
    guard.meta = meta;
    Ok(())
}

pub async fn rp_shutdown() -> Result<()> {
    let mut guard = runtime().state.lock().await;
    guard.im_client = None;
    guard.aps_conn = None;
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
    let has_session = {
        let guard = runtime().state.lock().await;
        guard.im_client.is_some()
    };
    if !has_session {
        anyhow::bail!("No registered rustpush session loaded. Register via relay signer first.");
    }
    {
        let mut guard = runtime().state.lock().await;
        guard.connected = true;
    }
    let _ = runtime().events_tx.send(RpEvent::connection(true, false, None));
    Ok(())
}

pub async fn rp_disconnect() -> Result<()> {
    {
        let mut guard = runtime().state.lock().await;
        guard.connected = false;
    }
    let _ = runtime().events_tx.send(RpEvent::connection(false, false, None));
    Ok(())
}

pub async fn rp_get_registration_status() -> Result<RpRegistrationStatus> {
    let guard = runtime().state.lock().await;
    Ok(RpRegistrationStatus {
        is_registered: guard.meta.is_registered,
        handles: guard.meta.handles.clone(),
        apple_id: guard.meta.apple_id.clone(),
        relay_host: guard.meta.relay_host.clone(),
        cert_not_before_ms: guard.meta.cert_not_before_ms,
        cert_not_after_ms: guard.meta.cert_not_after_ms,
        key_created_at_ms: guard.meta.key_created_at_ms,
        last_registration_at_ms: guard.meta.last_registration_at_ms,
        aps_connected: guard.connected && guard.im_client.is_some(),
    })
}

/// Validates relay reachability via the existing `/api/v1/bridge/get-version-info`
/// endpoint and stores metadata. Full interactive Apple GSA + 2FA + IDS activation
/// requires a real relay signer and spare Apple ID on-device (never run in CI).
pub async fn rp_register_with_relay(
    apple_id: String,
    _password: String,
    relay_host: String,
    relay_code: String,
    beeper_token: Option<String>,
    _two_factor_code: Option<String>,
) -> Result<RpRegistrationStatus> {
    // Confirm the existing relay signer responds before touching Apple auth.
    let _versions = rp_probe_relay(relay_host.clone(), relay_code.clone(), beeper_token.clone()).await?;

    let state_dir = {
        let mut guard = runtime().state.lock().await;
        guard.meta.apple_id = Some(apple_id);
        guard.meta.relay_host = Some(relay_host);
        guard.meta.relay_code = Some(relay_code);
        guard.meta.beeper_token = beeper_token;
        guard.config.as_ref().map(|c| c.state_dir.clone())
    };
    if let Some(dir) = state_dir {
        let meta = runtime().state.lock().await.meta.clone();
        save_meta(&dir, &meta)?;
    }

    anyhow::bail!(
        "Relay signer verified, but live Apple GSA/IDS registration requires real FairPlay keys \
         and an interactive spare Apple ID confirmation on-device. Refusing to auto-register."
    )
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

pub async fn rp_rename_group(
    participants: Vec<String>,
    display_name: String,
) -> Result<()> {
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

pub async fn rp_sync_history(
    _continuation_token: Option<String>,
    _limit: u32,
) -> Result<RpHistoryPage> {
    let guard = runtime().state.lock().await;
    if !guard.meta.is_registered {
        anyhow::bail!("CloudKit history sync requires a registered rustpush account");
    }
    Ok(RpHistoryPage {
        chats: vec![],
        messages: vec![],
        next_continuation_token: None,
        has_more: false,
    })
}

pub async fn rp_download_attachment(
    _attachment_guid: String,
    _mmcs_token_json: Option<String>,
) -> Result<Vec<u8>> {
    anyhow::bail!("MMCS attachment download requires an active APS session")
}

pub async fn rp_loopback_self_test(target_handle: String) -> Result<RpLoopbackResult> {
    let started = Instant::now();
    let tag_guid = Uuid::new_v4().to_string().to_uppercase();
    let chat_guid = format!("iMessage;-;{}", target_handle);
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
    let elapsed = started.elapsed().as_millis() as i64;
    Ok(RpLoopbackResult {
        ok: send.error_code == 0,
        message_guid: send.guid,
        round_trip_ms: elapsed,
        detail: "Loopback message submitted to APNs/IDS".to_string(),
    })
}
