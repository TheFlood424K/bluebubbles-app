use serde::{Deserialize, Serialize};

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct RpRelayVersionInfo {
    pub software_build_id: String,
    pub software_name: String,
    pub software_version: String,
    pub serial_number: String,
    pub hardware_version: String,
    pub unique_device_id: String,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct RpRegistrationStatus {
    pub is_registered: bool,
    pub handles: Vec<String>,
    pub apple_id: Option<String>,
    pub relay_host: Option<String>,
    pub cert_not_before_ms: Option<i64>,
    pub cert_not_after_ms: Option<i64>,
    pub key_created_at_ms: Option<i64>,
    pub last_registration_at_ms: Option<i64>,
    pub aps_connected: bool,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct RpAttachmentInput {
    pub guid: String,
    pub file_path: String,
    pub file_name: String,
    pub mime_type: String,
    pub uti: Option<String>,
    pub is_audio_message: bool,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct RpIncomingAttachment {
    pub guid: String,
    pub file_name: String,
    pub mime_type: String,
    pub total_bytes: u64,
    pub uti: Option<String>,
    pub mmcs_token_json: Option<String>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct RpSendResult {
    pub guid: String,
    pub chat_guid: String,
    pub timestamp_ms: i64,
    pub text: Option<String>,
    pub subject: Option<String>,
    pub reply_to_guid: Option<String>,
    pub reply_to_part_index: Option<i32>,
    pub effect_id: Option<String>,
    pub associated_message_guid: Option<String>,
    pub associated_message_type: Option<String>,
    pub associated_message_emoji: Option<String>,
    pub error_code: i32,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct RpLoopbackResult {
    pub ok: bool,
    pub message_guid: String,
    pub round_trip_ms: i64,
    pub detail: String,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct RpGroupInfo {
    pub chat_guid: String,
    pub participants: Vec<String>,
    pub group_name: Option<String>,
    pub icon_changed: bool,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct RpMessagePayload {
    pub guid: String,
    pub chat_guid: String,
    pub participants: Vec<String>,
    pub group_name: Option<String>,
    pub sender: String,
    pub is_from_me: bool,
    pub timestamp_ms: i64,
    pub text: Option<String>,
    pub subject: Option<String>,
    pub reply_to_guid: Option<String>,
    pub reply_to_part_index: Option<i32>,
    pub effect_id: Option<String>,
    pub associated_message_guid: Option<String>,
    pub associated_message_type: Option<String>,
    pub associated_message_emoji: Option<String>,
    pub is_edit: bool,
    pub is_unsend: bool,
    pub edit_part: u64,
    pub attachments: Vec<RpIncomingAttachment>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct RpHistoryPage {
    pub chats: Vec<RpGroupInfo>,
    pub messages: Vec<RpMessagePayload>,
    pub next_continuation_token: Option<String>,
    pub has_more: bool,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub enum RpEventKind {
    Message,
    Receipt,
    Typing,
    Group,
    Connection,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct RpReceiptPayload {
    pub chat_guid: String,
    pub message_guid: String,
    pub is_read: bool,
    pub is_delivered: bool,
    pub timestamp_ms: i64,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct RpTypingPayload {
    pub chat_guid: String,
    pub is_typing: bool,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct RpConnectionPayload {
    pub connected: bool,
    pub reconnecting: bool,
    pub error: Option<String>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct RpEvent {
    pub kind: RpEventKind,
    pub message: Option<RpMessagePayload>,
    pub receipt: Option<RpReceiptPayload>,
    pub typing: Option<RpTypingPayload>,
    pub group: Option<RpGroupInfo>,
    pub connection: Option<RpConnectionPayload>,
}

impl RpEvent {
    pub(crate) fn message(payload: RpMessagePayload) -> Self {
        Self { kind: RpEventKind::Message, message: Some(payload), receipt: None, typing: None, group: None, connection: None }
    }
    pub(crate) fn receipt(payload: RpReceiptPayload) -> Self {
        Self { kind: RpEventKind::Receipt, message: None, receipt: Some(payload), typing: None, group: None, connection: None }
    }
    pub(crate) fn typing(payload: RpTypingPayload) -> Self {
        Self { kind: RpEventKind::Typing, message: None, receipt: None, typing: Some(payload), group: None, connection: None }
    }
    pub(crate) fn group(payload: RpGroupInfo) -> Self {
        Self { kind: RpEventKind::Group, message: None, receipt: None, typing: None, group: Some(payload), connection: None }
    }
    pub(crate) fn connection(connected: bool, reconnecting: bool, error: Option<String>) -> Self {
        Self {
            kind: RpEventKind::Connection,
            message: None,
            receipt: None,
            typing: None,
            group: None,
            connection: Some(RpConnectionPayload { connected, reconnecting, error }),
        }
    }
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct RpSessionConfig {
    pub account_id: String,
    pub state_dir: String,
    pub relay_host: Option<String>,
    pub relay_code: Option<String>,
    pub beeper_token: Option<String>,
    pub apple_id: Option<String>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct RpCarrierGatewayInfo {
    pub mccmnc: String,
    pub gateway: String,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct RpAuthOutcome {
    /// One of: "registered", "needs_2fa", "needs_device_2fa", "needs_sms_2fa", "needs_extra_step"
    pub status: String,
    pub message: String,
    pub extra_step_url: Option<String>,
    pub registration_status: Option<RpRegistrationStatus>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct RpPnrSmsRequest {
    pub phone_number: String,
    pub relay_host: String,
    pub relay_code: String,
    pub beeper_token: Option<String>,
    pub push_token_hex: String,
    pub signatures_b64: Vec<String>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct RpPnrSmslessRequest {
    pub phone_number: String,
    pub signature_b64: String,
    pub entitlements_host: String,
    pub relay_host: String,
    pub relay_code: String,
    pub beeper_token: Option<String>,
}

