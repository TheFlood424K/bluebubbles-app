# settings/pages/misc/ — Miscellaneous Settings Panels

## Files

| File | Purpose |
|------|---------|
| `about_panel.dart` | App version, credits, links to GitHub and privacy policy |
| `logging_panel.dart` | View and export saved log files |
| `live_logging_panel.dart` | Real-time scrolling log output (debug mode) |
| `misc_panel.dart` | Miscellaneous tweaks: haptics, URL handling, Smart Reply, send-on-enter |
| `soft_deleted_chats_panel.dart` | View/restore chats that were soft-deleted locally |
| `troubleshoot_panel.dart` | Diagnostics: reset DB, clear cache, resync, force notification reregister |
| `diagnostics_panel.dart` | Engine diagnostics: registration, relay signer status, key age (~90-day window), connection, loopback self-test |
| `cache_tuning_panel.dart` | `CacheService` tuning: automatic purge levels, per-cache opt-out, purge now, live memory + last purge report |

## Related
- Logger: `lib/utils/logger/logger.dart`
- Settings router: `../CLAUDE.md`
