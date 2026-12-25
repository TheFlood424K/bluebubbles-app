# Phase 2 Report — `rustpush` Engine Integration

**Branch:** `unitedbubbles/phase-2-rustpush` (based on Phase 1 commit `2713d66`)
**Status:** Complete (bridge, transport, per-account engine picker, Diagnostics UI, tests, and `arm64-v8a` APK build verified; live Apple/relay end-to-end registration intentionally NOT attempted and still requires interactive on-device wiring — see [Untested / Remaining for Live Testing](#untested--remaining-for-live-testing)).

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
- [`scripts/fetch_rustpush.sh`](scripts/fetch_rustpush.sh): Clones `OpenBubbles/rustpush` at pinned commit `3d95df568f137bae4226ab21474db2d50e2a5379` (includes PR #36 mutex ordering fixes and PR #43 UTF-16 tapback `amrln` fix), initializes recursive submodules over HTTPS (rewriting `git@github.com:`), and copies the upstream CI legacy FairPlay placeholder certs (`certs/legacy-fairplay/fairplay.{crt,pem}` → `certs/fairplay/*`, matching `OpenBubbles/rustpush/.github/workflows/build.yml`).
- [`scripts/build_rustpush_android.sh`](scripts/build_rustpush_android.sh): Builds `libunitedbubbles_rustpush.so` via `cargo-ndk` (API 26, NDK `28.2.13676358`, release profile) into `android/app/src/main/jniLibs/<abi>/` without modifying `android/app/build.gradle`.
- [`.gitignore`](.gitignore): Ignores `/third_party/rustpush/`, `/rust/target/`, `/android/app/src/main/jniLibs/*/libunitedbubbles_rustpush.so`, and `/android/app/src/main/jniLibs/*/librustls_platform_verifier.so`.

### Rust FFI Bridge (`flutter_rust_bridge` 2.13.0)
- [`flutter_rust_bridge.yaml`](flutter_rust_bridge.yaml) + [`pubspec.yaml`](pubspec.yaml) (`flutter_rust_bridge: 2.13.0`, package name `bluebubbles` unchanged).
- [`rust/Cargo.toml`](rust/Cargo.toml) (`unitedbubbles_rustpush`, `SSPL-1.0`, `[patch.crates-io]` for `rustpush`'s forked `quinn 0.11.7`).
- [`rust/src/lib.rs`](rust/src/lib.rs), [`rust/src/api/mod.rs`](rust/src/api/mod.rs): Module roots.
- [`rust/src/api/types.rs`](rust/src/api/types.rs): Flat FRB DTOs (avoids adding `freezed`/`build_runner` to `pubspec.yaml`).
- [`rust/src/api/tapback.rs`](rust/src/api/tapback.rs): Exact UTF-16 tapback span calculation (`calculate_tapback_utf16_length`) matching `rustpush/src/imessage/messages.rs:2237` (whole-message `None` → `u64::MAX`, part-scoped `utf16_len.max(1)`), plus `decode_reaction_command`. Includes 5 Rust unit tests.
- [`rust/src/api/relay.rs`](rust/src/api/relay.rs): Reuses `rustpush::RelayConfig::get_versions` against the existing `/api/v1/bridge/get-version-info` protocol (no protocol redesign).
- [`rust/src/api/engine.rs`](rust/src/api/engine.rs): Thread-safe runtime state (locks never held across `.await`), `MessageInst` → `RpEvent` mapping, send text/attachments/reactions/edit/unsend/typing/read-receipt/mark-unread/group-rename/participants/loopback-self-test, and guarded `rp_register_with_relay`.
- Generated bindings committed under `lib/src/rust/` and `rust/src/frb_generated.rs` plus `rust/Cargo.lock`.

### Dart Transport & Account Engine Layer
- [`lib/services/transport/account_engine_config.dart`](lib/services/transport/account_engine_config.dart): `TransportEngineKind` (`bluebubbles` / `rustpush`), `AccountEngineConfig` (key age / ~90-day re-sign window helpers), and `AccountEngineStore` persisted in `SharedPreferences`. Default account stays `bluebubbles` with zero behavior change for existing installs.
- [`lib/services/transport/tapback_span.dart`](lib/services/transport/tapback_span.dart): Pure Dart UTF-16 tapback span helper (`calculateTapbackSpan`, `TapbackSpan.formatAssociatedKey`) and `reactionToTapbackCommand` / `tapbackCommandToReaction`.
- [`lib/services/transport/rustpush_bridge_client.dart`](lib/services/transport/rustpush_bridge_client.dart): Abstract `RustpushBridgeClient` contract and DTOs decoupling `RustpushTransport` from native FFI for unit testing.
- [`lib/services/transport/rustpush_native_bridge.dart`](lib/services/transport/rustpush_native_bridge.dart): Production `NativeRustpushBridgeClient` wrapping generated FRB bindings; degrades gracefully (`isNativeAvailable == false`) if `libunitedbubbles_rustpush.so` is absent.
- [`lib/services/transport/rustpush_transport.dart`](lib/services/transport/rustpush_transport.dart): `RustpushTransport` implementing `MessagingTransport` (`serverSupport == null`, accurate direct-engine `TransportCapabilities`, parity operations, typed `TransportEvent` mapping), plus `registerRustpushTransport` and `switchTransportEngine`.
- [`lib/services/transport/engine_diagnostics.dart`](lib/services/transport/engine_diagnostics.dart): Original passive health-check runner (`PASS` / `WARN` / `FAIL` / `SKIP`) for active engine, native bridge load state, registration status, relay signer HTTP probe (`/api/v1/bridge/get-version-info`), key age (~90-day re-sign window: pass <60d, warn 60–89d, fail ≥90d), and connection/APS state, plus plain-text report formatter.
- [`lib/helpers/backend/startup_tasks.dart`](lib/helpers/backend/startup_tasks.dart): `_initTransport()` selects `RustpushTransport` or `BlueBubblesTransport` based on `AccountEngineStore.activeAccount()`.
- [`lib/services/services.dart`](lib/services/services.dart): Exports the new transport files.

### Settings UI
- [`lib/app/layouts/settings/pages/server/engine_settings_panel.dart`](lib/app/layouts/settings/pages/server/engine_settings_panel.dart): Per-account profile list (add/switch), BlueBubbles Server vs `rustpush` engine picker, relay signer URL/pairing code/optional `X-Beeper-Access-Token` fields, read-only relay probe button, key-age status, and a mandatory **Apple ID Risk Warning** dialog requiring an explicit spare-Apple-ID checkbox before invoking live registration.
- [`lib/app/layouts/settings/pages/misc/diagnostics_panel.dart`](lib/app/layouts/settings/pages/misc/diagnostics_panel.dart): Original Engine Diagnostics panel with `PASS`/`WARN`/`FAIL`/`SKIP` badges, remediation hints, copyable report, passive checks, and on-demand loopback self-test send gated by confirmation dialog.
- [`lib/app/layouts/settings/widgets/search/settings_items_list.dart`](lib/app/layouts/settings/widgets/search/settings_items_list.dart): Added searchable tiles for **Engine & Accounts** and **Engine Diagnostics**.
- Updated [`lib/app/layouts/settings/pages/server/CLAUDE.md`](lib/app/layouts/settings/pages/server/CLAUDE.md) and [`lib/app/layouts/settings/pages/misc/CLAUDE.md`](lib/app/layouts/settings/pages/misc/CLAUDE.md).

### Tests
- [`test/services/rustpush_transport_test.dart`](test/services/rustpush_transport_test.dart): 9 new tests covering UTF-16 tapback spans (incl. surrogate-pair emoji), reaction command round-trips, `AccountEngineConfig` persistence & 90-day window math, `RustpushTransport` capabilities/parity calls/event mapping, and `EngineDiagnosticsRunner` checks (including stubbed relay HTTP probe).
- `rust/src/api/tapback.rs`: 5 Rust unit tests for UTF-16 length clamping and reaction command decoding.

### Invariants Preserved
- Dart package name remains `bluebubbles`.
- `applicationId` and Firebase / `google-services` config are unchanged.
- `android/app/build.gradle` diff is 0 lines.
- No remote pushes performed.
- `TRANSPORT_MAP.md`: no corrections needed in Phase 2 (Phase 1 §5 audit notes remain accurate).

---

## 3. Verification Results

| Check | Result |
| --- | --- |
| `./scripts/fetch_rustpush.sh` | Exit `0` — pinned `3d95df5`, recursive submodules over HTTPS, legacy CI certs |
| `cargo ndk -t arm64-v8a -P 26 check --features remote-anisette-v3 --lib` (scratch `rustpush`) | Exit `0` (28.45s) |
| `flutter_rust_bridge_codegen generate --no-build-runner` | Exit `0` (`Done!`) |
| `cargo test --manifest-path rust/Cargo.toml --lib` | **5/5 passed** (0 failed) |
| `./scripts/build_rustpush_android.sh arm64-v8a` | Exit `0` (6m 31s) — `libunitedbubbles_rustpush.so` (`19M` release) + `librustls_platform_verifier.so` (`624K`) |
| `flutter analyze --no-pub --no-fatal-infos` | Exit `0` — **0 errors, 0 warnings** (`893` pre-existing `info` hints) |
| `flutter test --no-pub` | **91/91 passed** (82 from Phase 1 + 9 new Phase 2 tests) |
| `flutter build apk --debug --flavor prod --no-pub` | Exit `0` (344.4s) — `build/app/outputs/flutter-apk/app-prod-debug.apk` (`290M`) |
| `unzip -l app-prod-debug.apk` | Confirmed `lib/arm64-v8a/libunitedbubbles_rustpush.so` (13,312,656 B) and `lib/arm64-v8a/librustls_platform_verifier.so` (365,360 B) packaged |

Note on toolchain installed in VM: Rust targets `aarch64-linux-android`, `armv7-linux-androideabi`, `x86_64-linux-android`; `cargo-ndk 4.1.2`; `flutter_rust_bridge_codegen 2.13.0`; `cargo-expand`; `protobuf-compiler` (`protoc 3.21.12`).

---

## 4. Untested / Remaining for Live Testing

> **Warning:** Before attempting any live `rustpush` registration, use a **spare Apple ID**. Apple can flag, rate-limit, or lock accounts used with unofficial clients.

1. **Interactive Apple GSA / 2FA / IDS activation:** `rp_register_with_relay` verifies the existing relay signer via `/api/v1/bridge/get-version-info` and persists relay metadata, but intentionally refuses to execute live Apple activation until real FairPlay device activation keys and an interactive on-device spare-Apple-ID flow are supplied.
2. **Live `APSConnection` / `IMClient` background receive loop:** `map_message_inst_to_event` and all `IMClient::send` parity paths are implemented and compiled against `OpenBubbles/rustpush`, but live `APSConnection::new` + background receive task wiring, X.509 `not_before`/`not_after` certificate timestamp extraction, and keystore persistence require a live registered session to execute and verify.
3. **CloudKit history sync & MMCS attachment download:** `rp_sync_history` and `rp_download_attachment` currently return explicit errors when no live APS/CloudKit session is active; `CloudMessagesClient` pagination and MMCS download need integration testing with a live spare account.
4. **Additional Android ABIs:** Only `arm64-v8a` was built and packaged in this pass. Run `./scripts/build_rustpush_android.sh arm64-v8a,armeabi-v7a,x86_64` when targeting 32-bit ARM or x86_64 emulators.
5. **On-device runtime UI smoke test:** No Android emulator/device is available in this VM, so `EngineSettingsPanel`, `DiagnosticsPanel`, dynamic engine switching, and native `.so` `dlopen` behavior have not been exercised at runtime.
6. **Known upstream `rustpush` deadlock warning:** Pinned commit `3d95df5` includes PR #36 (mutex ordering fixes); our `rust/src/api/engine.rs` also avoids holding the session `Mutex` across `.await` network calls.
