# Third-Party Licenses & Notices

UnitedBubbles is built on **BlueBubbles** and optionally integrates **OpenBubbles/rustpush** (Phase 2).

## BlueBubbles (`bluebubbles-app`)
- License: **Apache License 2.0** (see [`LICENSE`](LICENSE))
- Upstream: `https://github.com/BlueBubblesApp/bluebubbles-app`

## OpenBubbles/rustpush (`rust/` bridge + `third_party/rustpush`)
- License: **Server Side Public License v1 (SSPL v1)** (`third_party/rustpush/LICENSE`)
- Special exception (`third_party/rustpush/LICENSE.exceptions`): granted **only to OpenBubbles**, NOT to third-party forks or downstream distributions.
- Pinned upstream commit: `3d95df568f137bae4226ab21474db2d50e2a5379`
- Fetch script: [`scripts/fetch_rustpush.sh`](scripts/fetch_rustpush.sh)
- Recursive submodule licenses (at pinned commit):
  - `OpenBubbles/apple-private-apis` (`b8598d2c1656ae73fbe0f1be1b18222ea7cadb0a`): **MPL-2.0**
  - `OpenBubbles/OpenAbsinthe-Stub` (`1f8dc73a311e7b4d94a868972a6816c8a2c14e44`): No license file present
  - `OpenBubbles/quinn` (`bb2c42e08d2f8073cb3c377bab2ab29f5615ea3e`): **Apache-2.0**
  - `OpenBubbles/rtc` (`875896651675726ed2edc68a7030f1bc7e88b88e`): **Apache-2.0**
  - `OpenBubbles/rustls` (`cdb821cfb642143526cda6ba73f7f64762a7fea7`): `NOASSERTION`
  - `OpenBubbles/rustls-platform-verifier` (`2c5b3b01add8a2b3361858d897fd890d62d0ad2d`): **Apache-2.0**
- Note: `OpenBubbles/relayserver` (referenced for existing relay protocol documentation only, not bundled) has no license file present.
- Note: UnitedBubbles does **not** copy code or documentation from `ehmo/imsg` (`MITNC-1.0`).
