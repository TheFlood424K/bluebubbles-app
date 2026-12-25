# UnitedBubbles

UnitedBubbles is an Android-only, multi-engine iMessage client forked from [BlueBubbles](https://github.com/BlueBubblesApp/bluebubbles-app). It keeps the BlueBubbles UI and adds a pluggable `MessagingTransport` architecture so you can choose between a classic BlueBubbles Mac server or direct iMessage via [`OpenBubbles/rustpush`](https://github.com/OpenBubbles/rustpush) + an existing iPhone validation relay.

> **Warning:** Direct `rustpush` registration contacts Apple servers directly. Apple can flag, rate-limit, or lock accounts or phone numbers used with unofficial clients — always test with a spare Apple ID / test setup.

---

## Supported Messaging Engines

| Engine | How It Works | Status |
| --- | --- | --- |
| **BlueBubbles Server** | Connects to an always-on BlueBubbles Mac server over HTTP, Socket.IO, and FCM (`BlueBubblesTransport`). | Implemented (Phase 1) |
| **`rustpush` (iPhone Relay)** | Direct iMessage via `OpenBubbles/rustpush` (SSPL v1) over `flutter_rust_bridge`, using a jailbroken iPhone running [`ValidationRelay-plus`](https://github.com/mkitchingh/ValidationRelay-plus) (with **Report as Mac = ON** and its HTTPS base URL). | Implemented (Phase 2 — pending live hardware testing) |
| **`rustpush` (Mac-Hardware-Info)** | One-time Mac hardware ID export (`OABS` QR/code). | UI placeholder only — deferred (requires an open-source replacement for closed-source `open-absinthe`) |

---

## Current Capabilities (Phases 0–2)

- **Transport Abstraction (`MessagingTransport`):** All messaging, sync, typing, read receipts, reactions, edits, unsends, and group actions route through typed `TransportEvent`s and `TransportCapabilities`.
- **Per-Account Engine Picker & Onboarding:** Switch engines per account in **Settings → Engine & Accounts** or directly from the onboarding welcome screen.
- **Direct iMessage (`rustpush`) Parity & Sync:** Encrypted local keystore, persistent APS push loop, Apple ID + 2FA, automatic Android SMS PNR (`REG-REQ` / `REG-RESP`) code collection, manual SMS-less PNR, UTF-16 tapbacks, attachments (MMCS), CloudKit history sync, and a Diagnostics page (registration, relay signer, ~90-day key age, loopback self-test).

---

## Building for Android

1. Fetch and build `rustpush` for `arm64-v8a` (requires Rust toolchain, `cargo-ndk`, and Android NDK `28.2.13676358`):
   ```bash
   ./scripts/fetch_rustpush.sh
   ./scripts/build_rustpush_android.sh arm64-v8a
   ```
2. Build the `prod` debug APK:
   ```bash
   flutter build apk --debug --flavor prod
   ```

See [`TRANSPORT_MAP.md`](TRANSPORT_MAP.md), [`PHASE_1_REPORT.md`](PHASE_1_REPORT.md), and [`PHASE_2_REPORT.md`](PHASE_2_REPORT.md) for architecture details and verification status.

---

## Upstream Attribution & Licenses

- **BlueBubbles** is licensed under the **Apache License 2.0** — see [`LICENSE`](LICENSE).
- **`OpenBubbles/rustpush`** is licensed under **SSPL v1** (`third_party/rustpush/LICENSE`). See [`THIRD_PARTY_LICENSES.md`](THIRD_PARTY_LICENSES.md) for third-party component license details.

