use anyhow::{Context, Result};
use rustpush::RelayConfig;
use serde_json::Value;

use crate::api::types::RpRelayVersionInfo;

/// Probes the existing TaeHagen / OpenBubbles relay signer protocol:
/// `POST {host}/api/v1/bridge/get-version-info`
/// (`Authorization: Bearer {code}`, optional `X-Beeper-Access-Token`).
///
/// Does NOT contact Apple servers or modify any protocol framing.
pub async fn rp_probe_relay(
    host: String,
    code: String,
    beeper_token: Option<String>,
) -> Result<RpRelayVersionInfo> {
    let trimmed_host = host.trim().trim_end_matches('/');
    let trimmed_code = code.trim();
    if trimmed_host.is_empty() || trimmed_code.is_empty() {
        anyhow::bail!("Relay host and code are required");
    }

    // Reuse rustpush::RelayConfig::get_versions directly for parity with upstream.
    let versions = RelayConfig::get_versions(trimmed_host, trimmed_code, &beeper_token)
        .await
        .context("Relay get-version-info request failed")?;
    let raw: Value = serde_json::to_value(&versions)?;
    Ok(RpRelayVersionInfo {
        software_build_id: raw.get("software_build_id").and_then(Value::as_str).unwrap_or_default().to_string(),
        software_name: raw.get("software_name").and_then(Value::as_str).unwrap_or_default().to_string(),
        software_version: raw.get("software_version").and_then(Value::as_str).unwrap_or_default().to_string(),
        serial_number: raw.get("serial_number").and_then(Value::as_str).unwrap_or_default().to_string(),
        hardware_version: raw.get("hardware_version").and_then(Value::as_str).unwrap_or_default().to_string(),
        unique_device_id: raw.get("unique_device_id").and_then(Value::as_str).unwrap_or_default().to_string(),
    })
}
