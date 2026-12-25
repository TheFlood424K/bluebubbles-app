# Phase 2 Report — `rustpush` Engine Integration

**Branch:** `unitedbubbles/phase-2-rustpush` (based on Phase 1 commit `2713d66`)
**Status:** Complete (full `rustpush` lifecycle wired in Rust & Dart — keystore persistence, APS receive loop, X.509 cert timestamps, Apple ID + 2FA, SMS PNR, SMS-less carrier-entitlement PNR, CloudKit history sync, MMCS attachment download, loopback confirmation, per-account engine picker, Diagnostics UI, tests, and `arm64-v8a` APK build verified). **Live Apple/PNR registration was intentionally NOT executed from this VM** — see [Untested / Remaining for Live Testing](#untested--remaining-for-live-testing).

---

## 1. Licensing & Compliance Notice

Before writing code on Phase 2, upstream inspection confirmed that `OpenBubbles/rustpush` is **not** Apache-2.0:
- `OpenBubbles/rustpush` is licensed under **Server Side Public License v1 (SSPL v1)** (`third_party/rustpush/LICENSE`).
- `third_party/rustpush/LICENSE.exceptions` grants a special carve-out **only to OpenBubbles**, not to downstream forks.
- Submodule and companion-repo license details are recorded in [`THIRD_PARTY_LICENSES.md`](THIRD_PARTY_LICENSES.md).
- After pausing to report this blocker, the user explicitly approved **Option 1**: proceed with `OpenBubbles/rustpush` under SSPL v1.
- BlueBubbles' **Apache-2.0** [`LICENSE`](LICENSE) is preserved untouched.
- **`ehmo/imsg`** is licensed under `MITNC-1.0` (covering code, prose, research, and docs); zero code or documentation from `ehmo/imsg` was read or copied. The Diagnostics page is an original design.

---

## 2. What Changed

### Reproducible `rustpush` Fetch & Android Build
- [`scripts/fetch_rustpush.sh`](scripts/fetch_rustpush.sh): Clones `OpenBubbles/rustpush` at pinned commit `3d95df568f137bae4226ab21474db2d50e2a5379` (includes PR #36 mutex ordering fixes and PR #43 UTF-16 tapback `amrln` fix), initializes recursive submodules over HTTPS (rewriting `git@github.com:`), and supports `FAIRPLAY_CERTS_DIR=/path/to/keys` for local real FairPlay activation keys (otherwise falls back to upstream CI legacy placeholders from `certs/legacy-fairplay/fairplay.{crt,pem}`).
- [`scripts/build_rustpush_android.sh`](scripts/build_rustpush_android.sh): Builds `libunitedbubbles_rustpush.so` via `cargo-ndk` (API 26, NDK `28.2.13676358`, release profile) into `android/app/src/main/jniLibs/<abi>/` without modifying `android/app/build.gradle`.
- [`.gitignore`](.gitignore): Ignores `/third_party/rustpush/`, `/rust/target/`, `/android/app/src/main/jniLibs/*/libunitedbubbles_rustpush.so`, and `/android/app/src/main/jniLibs/*/librustls_platform_verifier.so`.

### Rust FFI Bridge (`flutter_rust_bridge` 2.13.0)
- [`flutter_rust_bridge.yaml`](flutter_rust_bridge.yaml) + [`pubspec.yaml`](pubspec.yaml) (`flutter_rust_bridge: 2.13.0`, package name `bluebubbles` unchanged).
- [`rust/Cargo.toml`](rust/Cargo.toml) (`unitedbubbles_rustpush`, `SSPL-1.0`, `[patch.crates-io]` for `rustpush`'s forked `quinn 0.11.7`, plus `keystore`, `rand`, `sha2`).
- [`rust/src/lib.rs`](rust/src/lib.rs), [`rust/src/api/mod.rs`](rust/src/api/mod.rs): Module roots (`runtime` kept outside `api/` so FRB never binds internal types).
- [`rust/src/runtime.rs`](rust/src/runtime.rs):
  - Encrypted `SoftwareKeystore` (`SoftwareEncryptor` + `0600` 32-byte `keystore.key` + `keystore.plist`), initialized once per process.
  - Persistent `session.json`, `push_state.plist`, `id_cache.plist`, `cloudkit.plist`, `trustedpeers.plist`, `account.plist`, and `token_provider.plist` under `<state_dir>/`.
  - `build_relay_config` reusing `RelayConfig::get_versions` (populates `udid` cleanly so `get_udid()` never panics).
  - `start_im_session`: opens `APSConnectionResource::new`, creates `IMClient::new` with key-rotation persistence callback, spawns abortable background task reading `messages_cont` → `IMClient::handle` → `map_message_inst_to_event` → `events_tx`.
  - `try_restore_cloud_messages`: restores `CloudKitClient` + `KeychainClient` + `CloudMessagesClient` when Apple ID/MobileMe state is present.
  - `extract_cert_validity_ms` / `extract_user_cert_window`: parses real X.509 `not_before` / `not_after` UTC timestamps via `openssl::x509::X509`.
  - 3 Rust unit tests (`extracts_x509_cert_validity_window`, `hex_round_trip`, `maps_text_typing_receipt_and_group_events`).
- [`rust/src/api/types.rs`](rust/src/api/types.rs): Flat FRB DTOs (no `freezed`/`build_runner` needed), including `RpCarrierGatewayInfo`, `RpAuthOutcome`, `RpPnrSmsRequest`, and `RpPnrSmslessRequest`.
- [`rust/src/api/tapback.rs`](rust/src/api/tapback.rs): Exact UTF-16 tapback span calculation (`calculate_tapback_utf16_length`) matching `rustpush/src/imessage/messages.rs:2237`, plus `decode_reaction_command` and 5 Rust unit tests.
- [`rust/src/api/relay.rs`](rust/src/api/relay.rs): Reuses `rustpush::RelayConfig::get_versions` against `/api/v1/bridge/get-version-info` (existing protocol unchanged).
- [`rust/src/api/engine.rs`](rust/src/api/engine.rs):
  - Real `rp_init`, `rp_connect` (restores saved session + starts APS loop), `rp_disconnect`, `rp_shutdown`, `rp_get_registration_status` (returns real X.509 cert timestamps).
  - Interactive Apple ID registration (`rp_begin_apple_id_registration`, `rp_submit_2fa_code`, `rp_register_with_relay`) handling `LoggedIn`, `Needs2FAVerification`, `NeedsDevice2FA`, `NeedsSMS2FA`, `NeedsExtraStep` and persisting CloudKit/Keychain state.
  - **Phone Number Registration (PNR):** `rp_get_sms_gateway` (`get_gateways_for_mccmnc`), `rp_get_push_token_hex` (opens/reuses APNs connection for silent-SMS `REG-REQ`), `rp_register_phone_sms` (`authenticate_phone` + `AuthPhone` + `register`), and `rp_register_phone_smsless` (`authenticate_smsless` + `EntitlementsResponse` via `serde_json` + `register`).
  - Parity send/receive: text, attachments (MMCS upload), reactions (UTF-16 tapback spans), edits, unsend, replies, typing, read receipts/mark unread, group rename, participant changes.
  - Real CloudKit `rp_sync_history` (`CloudMessagesClient::sync_chats` + `sync_messages`) and `rp_download_attachment` (`Attachment::get_attachment` with serialized `AttachmentType`).
  - `rp_loopback_self_test` waits up to 10s for echoed GUID or receipt on `events_tx`.
- Generated bindings committed under `lib/src/rust/`, `rust/src/frb_generated.rs`, and `rust/Cargo.lock`.

### Dart Transport & Account Engine Layer
- [`lib/services/transport/account_engine_config.dart`](lib/services/transport/account_engine_config.dart): `TransportEngineKind`, `AccountEngineConfig` (~90-day key-age helpers), `AccountEngineStore` (`SharedPreferences`, default remains `bluebubbles`).
- [`lib/services/transport/tapback_span.dart`](lib/services/transport/tapback_span.dart): Pure Dart UTF-16 tapback span helper and reaction command mapping.
- [`lib/services/transport/rustpush_bridge_client.dart`](lib/services/transport/rustpush_bridge_client.dart): Abstract `RustpushBridgeClient` + DTOs (`RustpushAuthOutcome`, `SmsGatewayInfo`, etc.).
- [`lib/services/transport/rustpush_native_bridge.dart`](lib/services/transport/rustpush_native_bridge.dart): Production `NativeRustpushBridgeClient` wrapping all generated FRB functions; degrades gracefully when `libunitedbubbles_rustpush.so` is absent.
- [`lib/services/transport/rustpush_transport.dart`](lib/services/transport/rustpush_transport.dart): `RustpushTransport` implementing `MessagingTransport` (`serverSupport == null`, accurate direct-engine `TransportCapabilities`, typed `TransportEvent` mapping), plus `registerRustpushTransport` and `switchTransportEngine`.
- [`lib/services/transport/engine_diagnostics.dart`](lib/services/transport/engine_diagnostics.dart): Original passive health-check runner (`PASS`/`WARN`/`FAIL`/`SKIP`) covering active engine, native bridge load state, registration status, relay signer HTTP probe (`/api/v1/bridge/get-version-info`), key age (~90-day window: pass <60d, warn 60–89d, fail ≥90d), and connection/APS state.
- [`lib/helpers/backend/startup_tasks.dart`](lib/helpers/backend/startup_tasks.dart), [`lib/services/services.dart`](lib/services/services.dart): Engine selection and exports.

### Settings UI
- [`lib/app/layouts/settings/pages/server/engine_settings_panel.dart`](lib/app/layouts/settings/pages/server/engine_settings_panel.dart):
  - Per-account engine picker (`BlueBubbles Server` / `rustpush`) + add/switch account profiles.
  - Relay signer URL / pairing code / optional `X-Beeper-Access-Token` fields with `ValidationRelay-plus` note (keep **Report as Mac = ON** and enter HTTPS base URL, not `/api/v1/provider`).
  - **Register Apple ID** (interactive 2FA dialog), **Register Phone (SMS)** (MCC/MNC gateway lookup + APNs push token fetch + base64 `REG-RESP` signatures), and **Register Phone (SMS-less)** (entitlements host + base64 carrier signature) — all gated behind explicit risk-acknowledgment checkboxes.
- [`lib/app/layouts/settings/pages/misc/diagnostics_panel.dart`](lib/app/layouts/settings/pages/misc/diagnostics_panel.dart): Health checks, remediation hints, copyable report, confirmation-gated loopback self-test.
- [`lib/app/layouts/settings/widgets/search/settings_items_list.dart`](lib/app/layouts/settings/widgets/search/settings_items_list.dart): Searchable tiles for **Engine & Accounts** and **Engine Diagnostics**.
- Updated [`lib/app/layouts/settings/pages/server/CLAUDE.md`](lib/app/layouts/settings/pages/server/CLAUDE.md) and [`lib/app/layouts/settings/pages/misc/CLAUDE.md`](lib/app/layouts/settings/pages/misc/CLAUDE.md).

### Tests
- [`test/services/rustpush_transport_test.dart`](test/services/rustpush_transport_test.dart): 10 tests (UTF-16 tapback spans, reaction commands, `AccountEngineConfig` + 90-day math, `RustpushTransport` capabilities/parity/event mapping, interactive 2FA + SMS/SMS-less PNR bridge contract, `EngineDiagnosticsRunner`).
- `rust/src/api/tapback.rs` (5 tests) + `rust/src/runtime.rs` (3 tests) = **8 Rust tests**.

### `ValidationRelay-plus` Compatibility Notes
- Verified against `mkitchingh/ValidationRelay-plus`:
  - Matches `get-version-info` (`{"versions": {...}}`), `get-validation-data` (`{"data": "<base64>"}`), `Authorization: Bearer <code>`, and optional `X-Beeper-Access-Token`.
  - **Required setting:** keep **Report as Mac = ON** (matches `rustpush`'s hardcoded `device_class: "MacOS"` / `product_type: "iMac13,1"` in `third_party/rustpush/src/relay.rs`).
  - Enter the matching **HTTPS base URL** (e.g. `https://registration-relay.beeper.com` or `https://registration-relay.jjtech.dev`), not the `/api/v1/provider` WebSocket endpoint.

### Invariants Preserved
- Dart package name remains `bluebubbles`.
- `applicationId`, Firebase / `google-services` config, and `android/app/build.gradle` are untouched.
- No remote pushes performed.
- `TRANSPORT_MAP.md`: no corrections needed in Phase 2.

---

## 3. Verification Results

| Check | Result |
| --- | --- |
| `flutter_rust_bridge_codegen generate --no-build-runner` | Exit `0` (`Done!`) |
| `cargo test --manifest-path rust/Cargo.toml --lib` | **8/8 passed** (5 tapback + 3 runtime) |
| `./scripts/build_rustpush_android.sh arm64-v8a` | Exit `0` (1m 02s incremental) — `libunitedbubbles_rustpush.so` (`33M` release) + `librustls_platform_verifier.so` (`624K`) |
| `flutter analyze --no-pub --no-fatal-infos` | Exit `0` — **0 errors, 0 warnings** (`893` pre-existing `info` hints) |
| `flutter test --no-pub` | **92/92 passed** |
| `flutter build apk --debug --flavor prod --no-pub` | Exit `0` (89.5s) — `build/app/outputs/flutter-apk/app-prod-debug.apk` (`290M`) |
| `unzip -l app-prod-debug.apk` | Confirmed `lib/arm64-v8a/libunitedbubbles_rustpush.so` (23,145,016 B compressed) and `lib/arm64-v8a/librustls_platform_verifier.so` (365,360 B) packaged |

---

## 4. Untested / Remaining for Live Testing

> **Warning:** Before attempting any live Apple ID or PNR registration, use a **spare Apple ID / test setup**. Apple can flag, rate-limit, or lock accounts used with unofficial clients.

1. **Real FairPlay activation keys required at build time:** Open builds use the upstream CI placeholder certs (`certs/legacy-fairplay/fairplay.{crt,pem}`). Pass `FAIRPLAY_CERTS_DIR=/path/to/keys ./scripts/fetch_rustpush.sh` (or place them in `third_party/rustpush/certs/fairplay/`) before rebuilding `libunitedbubbles_rustpush.so` for real Apple APNs activation.
2. **SMS / EAP-AKA PNR acquisition on Android:** `rustpush` now handles gateway lookup (`rp_get_sms_gateway`), APNs token retrieval (`rp_get_push_token_hex`), and IDS authentication (`rp_register_phone_sms`, `rp_register_phone_smsless`). Sending/intercepting carrier silent SMS (`REG-REQ`/`REG-RESP`) or carrier EAP-AKA entitlement challenges is external to `rustpush` and requires carrier-level Android telephony integration or an external helper supplying the base64 signature(s).
3. **Live Apple end-to-end testing:** APS connection, inbound push delivery, Apple ID + 2FA, PNR, CloudKit history sync, MMCS attachment download, and loopback confirmation have not been tested against live Apple servers from this VM.
4. **Additional Android ABIs:** Only `arm64-v8a` was built and packaged here. Run `./scripts/build_rustpush_android.sh arm64-v8a,armeabi-v7a,x86_64` when targeting 32-bit ARM or x86_64 emulators.
5. **On-device runtime UI smoke test:** No Android emulator/device is available in this VM.
