# Phase 2 Report — `rustpush` Engine Integration

**Branch:** `unitedbubbles/phase-2-rustpush` (based on Phase 1 commit `2713d66`)
**Status:** Complete — reworked to remove all direct-registration / user-supplied cert-file assumptions and align `RelayConfig` with `OpenBubbles/openbubbles-app` against `ValidationRelay-plus` (relay protocol untouched). **Live Apple/PNR registration was intentionally NOT executed from this VM.** See [§5 Relay-Protocol Gap Analysis](#5-relay-protocol-gap-analysis-deviceactivation) and [§6 Untested / Remaining for Live Testing](#6-untested--remaining-for-live-testing).

---

## 1. Correction: Relay-Based Registration (No User-Supplied FairPlay Certs)

Earlier Phase 2 / 2b commits wrongly assumed users needed to supply FairPlay certificate files and enabled `rustpush`'s direct-macOS `macos-validation-data` feature (`open-absinthe`). That was removed completely.

### Where the Direct-Registration / Cert-File Assumption Had Spread (All Fixed)
| File | What Was Wrong | What Changed |
| --- | --- | --- |
| [`rust/Cargo.toml`](rust/Cargo.toml) | Enabled `features = ["macos-validation-data", "remote-anisette-v3"]`, pulling in `open-absinthe` (direct-macOS path) | Switched to `default-features = false, features = ["remote-anisette-v3"]` |
| [`scripts/fetch_rustpush.sh`](scripts/fetch_rustpush.sh) | Added `FAIRPLAY_CERTS_DIR` override and printed a note telling users to supply keys for live registration | Removed `FAIRPLAY_CERTS_DIR` and prompt; matches `OpenBubbles/openbubbles-app/.github/workflows/build.yml` directly (populates `certs/fairplay/*` from `rustpush`'s own in-repo `certs/legacy-fairplay/`) |
| [`rust/src/runtime.rs`](rust/src/runtime.rs) | Used `protocol_version: 1640` and SHA-256-derived `udid` | Matched `OpenBubbles/openbubbles-app`'s `config_from_relay`: `protocol_version: 1660`, random 32-byte uppercase hex `udid` persisted in `push_state.plist`, unused `sha2` removed; relay-reported identity (including `ValidationRelay-plus`'s Mac identity) is passed through unmodified |
| [`rust/src/api/engine.rs`](rust/src/api/engine.rs) | 5 occurrences: doc comment on `rp_register_with_relay` and error messages in `finish_and_activate_users`, `rp_begin_apple_id_registration`, `rp_get_push_token_hex`, `rp_register_phone_sms`, `rp_register_phone_smsless` referenced "real FairPlay certs" | Replaced all 5 with accurate relay-based wording |
| [`lib/src/rust/api/engine.dart`](lib/src/rust/api/engine.dart) | Regenerated doc comment mirrored `engine.rs` | Regenerated via `flutter_rust_bridge_codegen` |
| [`lib/app/layouts/settings/pages/server/engine_settings_panel.dart`](lib/app/layouts/settings/pages/server/engine_settings_panel.dart) | 3 UI strings (SMS PNR dialog, SMS-less PNR dialog, not-registered status line) told users real FairPlay certs were required | Replaced all 3 with relay-based wording while keeping the spare-account risk warning and **Report as Mac = ON** / HTTPS base URL guidance |
| `PHASE_2_REPORT.md` | Documented `FAIRPLAY_CERTS_DIR` and told users to supply FairPlay keys | Rewritten here to reflect the relay-only architecture and document the exact upstream gap below without asking for certs |

Audit verification after cleanup:
`rg -ni "FAIRPLAY_CERTS|macos-validation-data|real.*fairplay|extracted cert" scripts/ rust/src/ rust/Cargo.toml lib/ test/` → **zero matches**.

---

## 2. Licensing & Compliance Notice

- `OpenBubbles/rustpush` is licensed under **Server Side Public License v1 (SSPL v1)** (`third_party/rustpush/LICENSE`), with `LICENSE.exceptions` granted **only to OpenBubbles**. Submodule and companion-repo license details are recorded in [`THIRD_PARTY_LICENSES.md`](THIRD_PARTY_LICENSES.md).
- After pausing to report this blocker, the user explicitly approved proceeding with `OpenBubbles/rustpush` under SSPL v1.
- BlueBubbles' **Apache-2.0** [`LICENSE`](LICENSE) is preserved untouched.
- **`ehmo/imsg`** is licensed under `MITNC-1.0` (covering code, prose, research, and docs); zero code or documentation from `ehmo/imsg` was read or copied. The Diagnostics page is an original design.

---

## 3. Summary of Phase 2 Implementation

- **Fetch & Android build:** [`scripts/fetch_rustpush.sh`](scripts/fetch_rustpush.sh) pins `OpenBubbles/rustpush` `3d95df568f137bae4226ab21474db2d50e2a5379` (PR #36 mutex fixes + PR #43 UTF-16 tapback `amrln`), initializes recursive submodules over HTTPS, and mirrors `OpenBubbles/openbubbles-app/.github/workflows/build.yml`. [`scripts/build_rustpush_android.sh`](scripts/build_rustpush_android.sh) builds `libunitedbubbles_rustpush.so` via `cargo-ndk` (API 26, NDK `28.2.13676358`, release) into `android/app/src/main/jniLibs/<abi>/` without editing `android/app/build.gradle`.
- **Rust FFI bridge (`flutter_rust_bridge` 2.13.0):**
  - [`rust/src/runtime.rs`](rust/src/runtime.rs): encrypted `SoftwareKeystore` (`SoftwareEncryptor` + `0600` `keystore.key`), persistent state plists/JSON, `build_relay_config` (`protocol_version: 1660`, random 32-byte uppercase hex `udid`), `start_im_session` (`APSConnection` + `IMClient` + abortable inbound receive loop), `try_restore_cloud_messages`, and X.509 `not_before`/`not_after` parser (`extract_cert_validity_ms`).
  - [`rust/src/api/types.rs`](rust/src/api/types.rs), [`rust/src/api/tapback.rs`](rust/src/api/tapback.rs), [`rust/src/api/relay.rs`](rust/src/api/relay.rs), [`rust/src/api/engine.rs`](rust/src/api/engine.rs): flat FRB DTOs, UTF-16 tapback span calculation, relay probe (`RelayConfig::get_versions`), interactive Apple ID + 2FA (`rp_begin_apple_id_registration`, `rp_submit_2fa_code`), SMS PNR (`rp_get_sms_gateway`, `rp_get_push_token_hex`, `rp_register_phone_sms`), SMS-less PNR (`rp_register_phone_smsless`), send/receive parity, CloudKit `rp_sync_history`, MMCS `rp_download_attachment`, and 10s-timeout `rp_loopback_self_test`.
  - Generated bindings committed under `lib/src/rust/`, `rust/src/frb_generated.rs`, and `rust/Cargo.lock`.
- **Dart transport & Settings UI:**
  - [`account_engine_config.dart`](lib/services/transport/account_engine_config.dart), [`tapback_span.dart`](lib/services/transport/tapback_span.dart), [`rustpush_bridge_client.dart`](lib/services/transport/rustpush_bridge_client.dart), [`rustpush_native_bridge.dart`](lib/services/transport/rustpush_native_bridge.dart), [`rustpush_transport.dart`](lib/services/transport/rustpush_transport.dart), [`engine_diagnostics.dart`](lib/services/transport/engine_diagnostics.dart).
  - [`engine_settings_panel.dart`](lib/app/layouts/settings/pages/server/engine_settings_panel.dart) (per-account engine picker, relay signer config with `ValidationRelay-plus` note, interactive Apple ID + 2FA, SMS PNR, SMS-less PNR — all gated behind risk-acknowledgment checkboxes) and [`diagnostics_panel.dart`](lib/app/layouts/settings/pages/misc/diagnostics_panel.dart).
  - Wired into [`startup_tasks.dart`](lib/helpers/backend/startup_tasks.dart), [`services.dart`](lib/services/services.dart), and [`settings_items_list.dart`](lib/app/layouts/settings/widgets/search/settings_items_list.dart).
- **Invariants preserved:** Dart package name (`bluebubbles`), `applicationId`, Firebase / `google-services` config, and `android/app/build.gradle` are untouched. No remote pushes performed. `TRANSPORT_MAP.md` needed no corrections in Phase 2.

---

## 4. Verification Results (Post-Correction)

| Check | Result |
| --- | --- |
| Audit grep for `FAIRPLAY_CERTS` / `macos-validation-data` / `real.*fairplay` / `extracted cert` | **CLEAN** (0 matches in `scripts/`, `rust/src/`, `rust/Cargo.toml`, `lib/`, `test/`) |
| `flutter_rust_bridge_codegen generate --no-build-runner` | Exit `0` (`Done!`) |
| `cargo test --manifest-path rust/Cargo.toml --lib` | **9/9 passed** (5 tapback + 4 runtime, incl. `generates_uppercase_64_hex_udid`) |
| `./scripts/build_rustpush_android.sh arm64-v8a` | Exit `0` (1m 52s) — `libunitedbubbles_rustpush.so` (`33M` release, no `open-absinthe`) + `librustls_platform_verifier.so` (`624K`) |
| `flutter analyze --no-pub --no-fatal-infos` | Exit `0` — **0 errors, 0 warnings** (`893` pre-existing `info` hints) |
| `flutter test --no-pub` | **92/92 passed** |
| `flutter build apk --debug --flavor prod --no-pub` | Exit `0` (65.8s) — `build/app/outputs/flutter-apk/app-prod-debug.apk` (`290M`) |
| `unzip -l app-prod-debug.apk` | Confirmed `lib/arm64-v8a/libunitedbubbles_rustpush.so` (`23,113,680` B compressed) and `lib/arm64-v8a/librustls_platform_verifier.so` (`365,360` B) packaged |

---

## 5. Relay-Protocol Gap Analysis (`deviceActivation`)

Checking `third_party/rustpush`, `OpenBubbles/openbubbles-app` (`rust/src/api/api.rs` and `.github/workflows/build.yml`), and `mkitchingh/ValidationRelay-plus` (`ValidationRelay/Relay.swift`) surfaced one genuine protocol boundary worth recording explicitly — **without** adding any cert-file workaround or modifying the relay protocol:

- **What works over the relay today:**
  - `RelayConfig::get_versions` (`third_party/rustpush/src/relay.rs:44`) → `POST {host}/api/v1/bridge/get-version-info` returns `{"versions": {...}}` (with `ValidationRelay-plus`'s Mac identity when **Report as Mac** is ON — passed through untouched).
  - `RelayConfig::generate_validation_data` (`third_party/rustpush/src/relay.rs:147`) → `POST {host}/api/v1/bridge/get-validation-data` returns runtime on-device validation data `{"data": "<base64>"}`, used by `login_apple_delegates` (`auth.rs:402`) and `register` (`ids/user.rs:1104`).
- **What the relay does NOT currently serve:**
  - **Operation:** `albert.apple.com/deviceservices/deviceActivation?device=MacOS` FairPlay signing inside `APSConnectionResource::generate()` (`third_party/rustpush/src/aps.rs:1430`) → `activate()` (`third_party/rustpush/src/activation.rs:67-141`).
  - **Why:** `activation.rs:108-115` unconditionally signs `activation_info_xml` locally using `FAIRPLAY_KEYS` (`include_bytes!("../certs/fairplay/<name>.{crt,pem}")`) even when `os_config` is `RelayConfig`. `OpenBubbles/openbubbles-app` does the exact same thing — its own `build.yml` populates `certs/fairplay/*` from `rustpush`'s in-repo `certs/legacy-fairplay/fairplay.{crt,pem}` (`CN=160D3FA1-C7D5-4F85-8448-C5CA3C811155`, `Apple iPhone Device CA`, `notBefore=Oct 11 2021`, `notAfter=Oct 11 2024`, added in `rustpush` commit `828cd18`).
  - Meanwhile, `ValidationRelay-plus` handles `activate` by returning a static iMac13,1 `Serial` metadata block (no CSR/activation XML input, no FairPlay signature output) and handles `sign-data` by returning an empty `{}` dictionary.
- **What the relay would need to expose if `albert.apple.com` rejects the in-repo `legacy-fairplay` chain during live testing:**
  - Either extend `activate` to accept the CSR / `activation_info_xml` and return `{fair_play_cert_chain, fair_play_signature}` (or the signed `DeviceCertificate`) generated on the iPhone at runtime, or implement `sign-data` to return a valid runtime FairPlay signature + certificate chain.
  - Because `ValidationRelay-plus` and the relay protocol are kept **untouched** per spec, UnitedBubbles uses the exact same `OpenBubbles/openbubbles-app` build setup and never asks the user for cert files.

---

## 6. Untested / Remaining for Live Testing

> **Warning:** Before attempting any live Apple ID or PNR registration, use a **spare Apple ID / test setup**. Apple can flag, rate-limit, or lock accounts used with unofficial clients.

1. **`ValidationRelay-plus` setup on device:** Keep **Report as Mac = ON** and enter the matching **HTTPS base URL** (e.g. `https://registration-relay.beeper.com` or `https://registration-relay.jjtech.dev`), not the `/api/v1/provider` WebSocket path.
2. **Live `albert.apple.com` activation result:** Whether Apple accepts `rustpush`'s in-repo `certs/legacy-fairplay/fairplay.{crt,pem}` chain on a live activation request cannot be tested without contacting Apple (see [§5](#5-relay-protocol-gap-analysis-deviceactivation)).
3. **SMS / EAP-AKA PNR capture on Android:** Automatic on-device **SMS PNR** (`REG-REQ`/`REG-RESP`) collection is now implemented (see [§7](#7-phase-2c-automatic-sms-pnr-collection--onboarding-entry-point)). **SMS-less EAP-AKA** remains manual because Android restricts `TelephonyManager.getIccAuthentication` to carrier-privileged apps.
4. **Live runtime verification:** APS connection, inbound push delivery, Apple ID + 2FA, live carrier silent-SMS PNR send/receive, CloudKit sync, MMCS download, loopback confirmation, and `armeabi-v7a`/`x86_64` ABIs remain untested on physical hardware/emulator.

---

## 7. Phase 2c: Automatic SMS PNR Collection & Onboarding Entry Point

- **Android native collector:** [`PnrSmsHandler.kt`](android/app/src/main/kotlin/com/bluebubbles/messaging/services/system/PnrSmsHandler.kt) (dispatched via [`MethodCallHandler.kt`](android/app/src/main/kotlin/com/bluebubbles/messaging/services/backend_ui_interop/MethodCallHandler.kt)):
  - `pnr-get-sim-info`: reads active SIM MCC/MNC, carrier name, subscription ID (dual-SIM aware), and phone number when permitted.
  - `pnr-sms-send-and-wait`: optionally sends `REG-REQ?v=3;t=<HEX>;r=<ID>` via `SmsManager` (with API 31+ `getSystemService` / `FLAG_IMMUTABLE` support and explicit send-error reporting) and listens on `DATA_SMS_RECEIVED` (scheme `sms`, all ports), `SMS_RECEIVED`, and `content://sms/inbox` fallback for `REG-RESP?...` (handling binary header prefixes and wrapped hex signatures).
  - `pnr-sms-scan-inbox` & `pnr-sms-cancel`: 10-minute inbox import fallback and clean receiver teardown.
- **Manifest permissions:** [`AndroidManifest.xml`](android/app/src/main/AndroidManifest.xml) declares optional `SEND_SMS`, `RECEIVE_SMS`, `READ_SMS`, `READ_PHONE_STATE`, and `READ_PHONE_NUMBERS` (`android.hardware.telephony` remains `required="false"`). `applicationId`, Firebase config, and `android/app/build.gradle` remain untouched.
- **Dart helper & UI:** [`pnr_sms_helper.dart`](lib/services/transport/pnr_sms_helper.dart) (exported from [`services.dart`](lib/services/services.dart)) and updated SMS PNR dialog in [`engine_settings_panel.dart`](lib/app/layouts/settings/pages/server/engine_settings_panel.dart) with **Detect SIM** (plus dual-SIM dropdown), **Send & Auto-Capture**, **Listen Only**, **Scan Inbox**, **Cancel Capture**, and live status feedback while preserving the risk-acknowledgment gate.
- **Onboarding entry point:** [`welcome_page.dart`](lib/app/layouts/setup/pages/welcome/welcome_page.dart) now exposes **Set up Direct iMessage (rustpush)** opening `EngineSettingsPanel`, plus **Continue with rustpush** once switched to `rustpush` (calling `SetupService.finishWithoutServerSync()` in [`setup_service.dart`](lib/services/backend/setup/setup_service.dart)).
- **Post-change verification:**
  - `flutter test --no-pub`: **104/104 passed** (including 12 new tests in [`pnr_sms_helper_test.dart`](test/services/transport/pnr_sms_helper_test.dart))
  - `flutter analyze --no-pub --no-fatal-infos`: exit `0` (**0 errors, 0 warnings**; `897` info hints)
  - `flutter build apk --debug --flavor prod --no-pub`: exit `0` (45.3s, `app-prod-debug.apk`, `290M`)
