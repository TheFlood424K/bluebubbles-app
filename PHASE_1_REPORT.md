# Phase 1 Report — Transport Adapter Refactor

**Branch:** `unitedbubbles/phase-1-transport-adapter` (branched from `unitedbubbles/phase-0` at `fe0d4ec`)  
**Scope:** Introduce `MessagingTransport` + `BlueBubblesTransport` behind `TransportSvc` with no behavior change, zero direct `HttpSvc`/`SocketSvc` code references outside `lib/services/transport/` and `lib/services/network/`, typed `TransportEvent` consumption in `ActionHandler`, and `TransportCapabilities`-based UI gating.

---

## 1. What Changed

### New Transport Layer (`lib/services/transport/`, exported from `lib/services/services.dart`)
- `messaging_transport.dart` — defines:
  - `TransportConnectionState` (`disconnected`, `connecting`, `connected`, `reconnecting`, `error`)
  - `TransportEventSource` (`realtime`, `push`, `apiResponse`)
  - `TransportCapabilities` (immutable value type with `==`, `hashCode`, `none()`)
  - Payload DTOs: `MessagePartPayload`, `OutgoingAttachmentPayload`, `AppMessagePayload`, `SyncPage<T>`, `TransportMessageResult`
  - Sealed `TransportEvent` hierarchy: `MessageReceivedEvent`, `MessageUpdatedEvent`, `MessageSendErrorEvent`, `ChatReadStatusChangedEvent`, `TypingIndicatorEvent`, `GroupUpdatedEvent`, `GroupIconChangedEvent`, `AliasesRemovedEvent`, `IncomingFaceTimeEvent`, `FaceTimeStatusChangedEvent`, `FindMyLocationEvent`, `ConnectionStateChangedEvent`
  - `MessagingTransport` interface (lifecycle/stream, send, reactions/stickers, polls, edits/unsends, read receipts, typing, group/chat ops, sync/media fetch, optional `serverSupport`)
- `server_transport_support.dart` — defines `ServerTransportSupport` for BlueBubbles-Mac-server-specific APIs (setup/OAuth, backups, server admin, Firebase/FCM, iCloud, Find My, FaceTime, Genmoji/sticker libraries, scheduled messages, font download, raw event ingestion). Direct engines (`rustpush`, RCS) return `null`.
- `transport_service.dart` — GetIt accessors: `TransportSvc`, `TransportCaps`, `ServerTransportSvc`.
- `bluebubbles_transport.dart` — `BlueBubblesTransport` implementing `MessagingTransport` and `ServerTransportSupport`, wrapping `HttpService`, `SocketService`, and native push event ingestion, plus `registerBlueBubblesTransport({bool withSocket = false})` for isolate startup.

### Core Pipeline & Startup Migration
- `lib/services/network/socket_service.dart` — replaced direct `MessageHandlerSvc.handleEvent(...)` / `EventDispatcherSvc.emit(...)` bindings with an injectable `onEvent` callback consumed by `BlueBubblesTransport`.
- `lib/services/backend/action_handler.dart` — converted `ActionHandler` to subscribe to `TransportSvc.events` via `attachToTransport(...)` and dispatch through an exhaustive `switch (event)` in `handleTransportEvent(TransportEvent)`.
- `lib/helpers/backend/startup_tasks.dart` — replaced `_initHttpService()` and direct `SocketService` registration with `_initTransport()` across all 4 startup paths (main, `GlobalIsolate`, `IncrementalSyncIsolate`, `DartWorker`).
- `lib/services/backend/actions/send_message_actions.dart` — routed all 6 send actions (`sendTextMessage`, `sendTapback`, `sendMultipartMessage`, `sendMultiAttachmentMessage`, `sendAppMessage`, `sendAttachmentMessage`) through `TransportSvc`, returning `result.toEnvelope()`.
- `lib/services/backend/outgoing_message_handler.dart` — routed `_sendSticker` and `_sendPollVote` through `TransportSvc.sendSticker` / `TransportSvc.votePoll`.
- `lib/services/backend/actions/chat_actions.dart` — routed `markAllChatsRead`, `markChatReadUnread`, `startTyping`, `stopTyping` through `TransportSvc`.
- `lib/services/backend/incoming_message_handler.dart` — replaced `SocketSvc` / `SocketService` checks in `_armCatchUp` with `TransportSvc` / `MessagingTransport` and routed group photo lookup through `ServerTransportSvc`.
- `lib/services/backend/java_dart_interop/method_channel_handlers.dart` — routed `_handleSocketEvent` through `ServerTransportSvc?.ingestRawEvent(...)` and `_handleNewServerUrl` restart through `TransportSvc.reconnect()`.
- `lib/services/ui/message/messages_service.dart` — routed `createPoll`, `addPollOption`, `editMessage`, `unsendMessage` through `TransportSvc` (and query fallback through `ServerTransportSvc`).
- `lib/services/ui/chat/chats_service.dart`, `lib/database/io/chat.dart`, `lib/database/html/chat.dart` — routed `getChatCount`, `fetchChat`, `fetchChats`, `fetchChatMessages`, `markRead`, `markUnread`, `getIcon` through `TransportSvc`.
- `lib/services/ui/name_and_photo_sharing_service.dart` — routed `shouldShareContact` / `shareContact` through `TransportSvc` and `getAccountContact` through `ServerTransportSvc`.
- `lib/services/backend/sync/{full_sync_manager,chat_sync_manager,handle_sync_manager,incremental_sync_manager}.dart` — routed counts, chat/message/handle queries, and participant fetches through `TransportSvc`.
- `lib/services/backend/sync/{send_later_reconciler,server_v2_migrations}.dart` — routed `fetchOne` calls through `ServerTransportSvc` (preserving `SendLaterReconciler.lookUp` test signature and `ServerRefusal` 404 semantics).
- `lib/app/layouts/chat_creator/{chat_creator_controller,chat_creator}.dart` — routed `createChat` and `fetchChatMessages` through `TransportSvc`.
- `lib/app/layouts/conversation_details/**` (`add_participant`, `contact_tile`, `change_name`, `chat_options`, `material_chat_options`, `chat_photo_actions`) — routed participant add/remove, leave, rename, and group icon set/remove through `TransportSvc`.
- `lib/app/layouts/conversation_view/widgets/header/header_widgets.dart` — routed manual mark read/unread through `TransportSvc`, and migrated `ConnectionIndicator` to `TransportSvc.connectionStateRx` / `getTransportIndicatorColor`.
- `lib/app/layouts/conversation_view/widgets/messages_view_components.dart` — routed Notify Anyway through `TransportSvc.notifyAnyway`.
- `lib/app/layouts/conversation_view/widgets/message/popup/message_popup.dart` — routed sticker download through `TransportSvc.downloadAttachment`.
- All remaining server-only / setup / OAuth / backup / Find My / FaceTime / Genmoji / sticker library / scheduling / settings / helper / lifecycle / `main.dart` / `isolate_actions.dart` callers migrated to `TransportSvc` / `ServerTransportSvc`.
- Removed unused imports left by the migration (`dio`, `get_it`, `http_service.dart`).

### `TransportCapabilities` UI Gating
- `SettingsService._saveServerDetails` now calls `TransportSvc.refreshCapabilities()` when registered.
- `BlueBubblesTransport` reactively refreshes `capabilitiesRx` on Private API toggle changes.
- Replaced UI `SettingsSvc.serverDetails` / `enablePrivateAPI` / `privateAPIAttachmentSend` / `privateSubjectLine` / `privateManualMarkAsRead` checks with `TransportSvc.capabilities.*` across: `conversation_view.dart`, `messages_view.dart`, `message_part_row.dart`, `message_popup_holder.dart`, `message_popup.dart`, `send_effect_picker.dart`, `attachment_actions.dart`, `sticker_library_dialog.dart`, `text_field_attachment_picker.dart`, `conversation_text_field.dart`, `text_field_component.dart`, `keyboard_shortcut_handler.dart`, `interactive_holder.dart`, `conversation_list/widgets/header/header_widgets.dart`, `conversation_view/widgets/header/header_widgets.dart`, `material_participants_section.dart`, `participants_list.dart`, `material_chat_header.dart`, `chat_info.dart`, `chat_photo_actions.dart`, `material_chat_options.dart`, `chat_options.dart`, and `facetime_call.dart`.
- Left `private_api_panel.dart`, `private_api_tile.dart`, `settings_items_list.dart`, `connection_panel_helpers.dart`, and `server_management_panel.dart` on `SettingsSvc.serverDetails` / `enablePrivateAPI` where they specifically display or edit BlueBubbles Mac server settings.

### Tests & Documentation
- Added `test/services/transport_events_test.dart` (8 unit tests covering `BlueBubblesTransport.ingestRawEvent` and `TransportCapabilities` value semantics).
- Updated `TRANSPORT_MAP.md` (§5) with all Phase 1 audit corrections.

---

## 2. Corrections Flagged in `TRANSPORT_MAP.md`

1. The Phase 0 map omitted ~40 non-messaging `HttpSvc`/`SocketSvc` call sites (setup, OAuth, server management, backups, Find My, FaceTime, sticker/genmoji libraries, contacts, `main.dart`, `LifecycleService`, `IncomingMessageHandler._armCatchUp`, `ConnectionIndicator`, `messages_service.dart:1959`). Added under `ServerTransportSupport` and documented in `TRANSPORT_MAP.md` §5.
2. `Message.toMap()` reads ObjectBox `dbAttachments`, not raw JSON attachments, so `MessagingTransport` uses `TransportMessageResult` (`message`, `attachments`, optional `chat`, optional lossless `rawData`) for isolate/sync fidelity.
3. `addParticipant` and `removeParticipant` return `Future<Chat?>` (echoed updated chat).
4. Added `GroupIconChangedEvent`, `FindMyLocationEvent`, `IncomingFaceTimeEvent`, `FaceTimeStatusChangedEvent`, `ConnectionStateChangedEvent` to `TransportEvent`.
5. Added `supportsExtendedFeatures` and `supportsSearch` to `TransportCapabilities` to match exact BlueBubbles UI gate semantics (edit/unsend/emoji/sticker display gates do not require `enablePrivateAPI`).
6. `ServerTransportSupport.headers` is typed `Map<String, String>`.
7. `IncrementalSyncManager.buildRowIdWhereArgs` uses strictly-greater-than (`ROWID > :startRowId`) with optional `<= :endRowId` only when `endRowId > startRowId`.

---

## 3. Verification Performed

- **Zero-leak check:**
  - `rg -n '\b(HttpSvc|HttpService|SocketSvc|SocketService)\b' lib/ --glob '!*.md' --glob '!lib/services/network/**' --glob '!lib/services/transport/**' | grep -v ':\s*//'` → **0 matches**.
  - `rg -n 'handleEvent\(' lib/ test/ | grep -v 'global_isolate.dart'` → **0 matches**.
- **Static analysis:** `flutter analyze --no-pub --no-fatal-infos` → **exit 0** (0 errors, 0 warnings; pre-existing info-level lints unchanged).
- **Test suite:** `flutter test --no-pub` → **82/82 passed** (74 existing + 8 new transport tests).
  - *Environment note:* installed `libgtk-3-dev libx11-dev libxi-dev` in this Linux VM so `cnativeapi`'s host native-assets build hook could run during `flutter test`.
- **Android prod build:** `flutter build apk --debug --flavor prod --no-pub` → **exit 0** (`build/app/outputs/flutter-apk/app-prod-debug.apk`, 58.0s).

---

## 4. Untested / Requires Live BlueBubbles Server

- End-to-end runtime verification on a physical Android device or emulator against a live BlueBubbles Mac server (text/multipart/attachment/chunked/multi-attachment sends, `tempGuid → realGuid` race, tapbacks, sticker tapbacks, placed stickers, poll create/vote/add-option, edits, unsends, typing indicators, read/unread receipts, group operations, full & incremental sync, FCM/UnifiedPush/`SocketIOForegroundService` background ingress, notification inline reply, `ConnectionIndicator`, OAuth/setup, backups, Find My, FaceTime).
- Desktop and web targets were not built (Android-only scope).
- Note: `MethodChannelHandlers` still routes `_handleNewMessage` / `_handleUpdatedMessage` push payloads directly to `IncomingMsgHandler.handle` (skipping `ActionHandler`) to preserve exact existing push-copy gap-fill and catch-up behavior; migrating that path can be done if desired when Phase 2 introduces a second push ingress.
- Note: `lib/app/layouts/settings/pages/scheduling/*` and `conversation_text_field.dart:334` (server-scheduled messages) still use `ServerTransportSvc!.message.*Scheduled` because server-side scheduling is a BlueBubbles-server feature (not yet on `MessagingTransport`).
