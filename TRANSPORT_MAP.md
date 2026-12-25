# BlueBubbles Transport Map (UnitedBubbles Phase 0)

Android-focused map of how this fork (`bluebubbles-app`, Flutter/Dart) currently communicates with the BlueBubbles Mac server. Desktop and web paths are excluded except where they share code with Android.

> **Key finding:** All outbound actions go over **HTTP (`Dio`)** via `HttpService` (`HttpSvc`). `SocketService` (Socket.IO) is **receive-only** (aside from a `get-fcm-client` heartbeat ack every 30s). On Android, real-time events arrive through **both** the Dart Socket.IO connection (while alive) and native push (`BlueBubblesFirebaseMessagingService` / `UnifiedPushReceiver` / `SocketIOForegroundService`) via `DartWorkManager` → `MethodChannel`.

---

## 1. Outgoing Message Entry Points & Call Chains

### 1.1 Standard Queued Send Pipeline (`OutgoingMessageHandler`)

Most message sends enter `OutgoingMsgHandler.queue(...)` (`lib/services/backend/outgoing_message_handler.dart`):

```text
Entry point
  → OutgoingMsgHandler.queue(OutgoingQueueItem)
      → _ensureTempGuid(item)               // assigns "temp-XXXXXXXX" if missing
      → _prepItemWithRetry(item)            // writes temp Message/Attachment to ObjectBox + MessagesSvc + ChatsSvc
      → _queues[chat.guid]                  // per-chat serial FIFO queue (chats run in parallel)
      → _processChat() → _settleItem() → _dispatchItem()
          → sendMessage() / sendMultipart() / sendAttachment() / sendMultiAttachment() / sendAppMessage()
          → _sendWithRace()                 // races HTTP response against incoming socket echo carrying tempGuid
              → SendMessageInterface.<method>()       (lib/services/backend/interfaces/send_message_interface.dart)
                  → isIsolate ? SendMessageActions.<method>()
                              : GlobalIsolate.send(IsolateRequestType.<method>, data)
                      → SendMessageActions.<method>() (lib/services/backend/actions/send_message_actions.dart)
                          → HttpSvc.message.<endpoint>()  (lib/services/network/api/message_api.dart)
                              → Dio POST /api/v1/... or /api/v2/...
              → (Exception) Sticker & Poll Vote bypass SendMessageInterface and call HttpSvc directly on the main isolate:
                  • _sendSticker()  → HttpSvc.sticker.send()    (POST /api/v2/message/sticker)
                  • _sendPollVote() → HttpSvc.message.votePoll() (POST /api/v2/message/poll/:guid/vote)
```

On success (whichever arrives first between HTTP response and socket echo), `_matchMessageWithExisting()` (and `_matchAttachmentWithExisting()`) swaps `tempGuid → realGuid` via `Message.replaceMessage()` → `MessageInterface.replaceMessage()` → `GlobalIsolate` → ObjectBox, then calls `MessagesSvc(chat.guid).updateMessage(real, oldGuid: temp)` and `ChatsSvc.updateChatLatestMessage()`.

#### All Entry Points into `OutgoingMsgHandler`

| Action | Entry Point (file & method) | Queue Item | Interface / Action | HTTP Endpoint |
|---|---|---|---|---|
| Composer text / subject / reply / effect | `lib/app/layouts/conversation_view/widgets/message/send_animation.dart` → `SendAnimation.send()` (registered as `controller.sendFunc`; triggered by `send_button.dart` / `send_effect_picker.dart`) | `OutgoingMessage` | `SendMessageInterface.sendTextMessage` → `SendMessageActions.sendTextMessage` | `POST /api/v1/message/text` |
| Composer rich text (mentions, styles, text effects) | `lib/app/layouts/conversation_view/widgets/message/send_animation.dart` → `SendAnimation.send()` (when `attributedBody.isNotEmpty`) | `OutgoingMultipartMessage` | `SendMessageInterface.sendMultipartMessage` → `SendMessageActions.sendMultipartMessage` | `POST /api/v1/message/multipart` |
| Composer single attachment / voice note | `lib/app/layouts/conversation_view/widgets/message/send_animation.dart` → `SendAnimation.send()` | `OutgoingAttachment` | `SendMessageInterface.sendAttachmentMessage` → `SendMessageActions.sendAttachmentMessage` | `POST /api/v1/message/attachment` or `/api/v1/message/attachment/chunk` (v2, >20 MB) |
| Composer multi-attachment | `lib/app/layouts/conversation_view/widgets/message/send_animation.dart` → `SendAnimation.send()` (when `canSendAttachmentsTogether`) | `OutgoingMultiAttachment` | `SendMessageInterface.sendMultiAttachmentMessage` → `SendMessageActions.sendMultiAttachmentMessage` | `POST /api/v1/attachment/upload` (per file) + `POST /api/v1/message/multipart` |
| Share location (`vlocation`) | `lib/utils/share.dart` (line ~238) | `OutgoingAttachment` | `SendMessageInterface.sendAttachmentMessage` | `POST /api/v1/message/attachment` |
| Smart reply pill (two sites) | `lib/app/layouts/conversation_view/pages/messages_view.dart` (line ~955), `lib/app/layouts/conversation_view/widgets/messages_view_components.dart` (line ~200) | `OutgoingMessage` | `SendMessageInterface.sendTextMessage` | `POST /api/v1/message/text` |
| Android notification inline reply | `InternalIntentReceiver.kt` (`"ReplyChat"`) → `DartWorkManager` → `lib/services/backend/java_dart_interop/method_channel_handlers.dart` (`_handleReplyChat`, line ~267) | `OutgoingMessage` | `SendMessageInterface.sendTextMessage` | `POST /api/v1/message/text` |
| Poll question (sent before creating poll) | `lib/services/ui/message/messages_service.dart` (`_sendPollQuestion`, line ~1599) | `OutgoingMessage` | `SendMessageInterface.sendTextMessage` | `POST /api/v1/message/text` |
| Desktop notification reply (non-Android, noted for completeness) | `lib/services/backend/notifications/notifications_service.dart` (`_handleDesktopMessageInteraction`, lines ~623, ~654) | `OutgoingMessage` / `OutgoingReaction` | `SendMessageInterface.sendTextMessage` / `sendTapback` | `POST /api/v1/message/text` / `/react` |
| Tapback / emoji tapback (add/remove) | `lib/app/layouts/conversation_view/widgets/message/popup/message_popup_holder.dart` (`sendTapback`, line ~158; invoked from `message_popup.dart`) | `OutgoingReaction` | `SendMessageInterface.sendTapback` → `SendMessageActions.sendTapback` | `POST /api/v1/message/react` |
| Sticker tapback (add/remove) | `lib/app/layouts/conversation_view/widgets/message/popup/message_popup.dart` (lines ~293, ~327) → `OutgoingMsgHandler.queueStickerTapback()` | `OutgoingReaction` (with `sticker`) | Direct in `_sendSticker()` (no `SendMessageInterface`) | `POST /api/v2/message/sticker` |
| Placed sticker on bubble | `lib/app/layouts/conversation_view/widgets/message/attachment/sticker_drop_target.dart` (line ~59) → `OutgoingMsgHandler.queuePlacedSticker()` | `OutgoingReaction` (with `sticker`) | Direct in `_sendSticker()` (no `SendMessageInterface`) | `POST /api/v2/message/sticker` |
| Poll vote | `lib/app/layouts/conversation_view/widgets/message/interactive/poll_bubble.dart` (line ~117) → `OutgoingMsgHandler.queuePollVote()` | `OutgoingReaction` (`POLL_VOTE`) | Direct in `_sendPollVote()` (no `SendMessageInterface`) | `POST /api/v2/message/poll/:guid/vote` |
| App balloon (OpenPigeon game turn) | `lib/services/backend/java_dart_interop/open_pigeon_service.dart` (`sendGame`, line ~246) | `OutgoingAppMessage` | `SendMessageInterface.sendAppMessage` → `SendMessageActions.sendAppMessage` | `POST /api/v2/message/app` |
| Retry failed message / attachment / game | `lib/services/ui/message/messages_service.dart` (`retryFailedMessage`, lines ~1399–1427) | `OutgoingAppMessage` / `OutgoingMultiAttachment` / `OutgoingAttachment` / `OutgoingMessage` (`isRetry: true`) | Same as original type | Same as original type |
| Retry failed reaction / sticker | `lib/app/layouts/conversation_view/widgets/message/shared/message_error_helper.dart` (lines ~127, ~138, ~148) | `OutgoingReaction` (or `queuePlacedSticker` / `queueStickerTapback`) | Same as original type | Same as original type |

### 1.2 Direct HTTP Send/Mutation Paths (Bypass `OutgoingMessageHandler` & `SendMessageInterface`)

These call `HttpSvc.*` directly on the main isolate and must also be routed through the transport adapter:

| Operation | Entry Point | Call Chain | HTTP Endpoint |
|---|---|---|---|
| Edit message part | UI → `MessagesSvc(chatGuid).editMessage(message, partIndex, newText)` (`lib/services/ui/message/messages_service.dart:1622`) | Optimistic `MessageState` update → `HttpSvc.message.edit()` → feeds response into `IncomingMsgHandler.handle(MessageSource.apiResponse)` | `POST /api/v1/message/:guid/edit` |
| Unsend (retract) message part | UI → `MessagesSvc(chatGuid).unsendMessage(message, partIndex)` (`lib/services/ui/message/messages_service.dart:1704`) | Optimistic `MessageState` update → `HttpSvc.message.unsend()` → awaits `IncomingMsgHandler.handle(MessageSource.apiResponse)` | `POST /api/v1/message/:guid/unsend` |
| Create poll | UI → `MessagesSvc(chatGuid).createPoll(options, question:)` (`lib/services/ui/message/messages_service.dart:1552`) | Optional `_sendPollQuestion()` → `HttpSvc.message.createPoll()` → `_handleSentPollMessage()` → `IncomingMsgHandler.handle(MessageSource.apiResponse)` | `POST /api/v2/message/poll` |
| Add poll option | UI → `MessagesSvc(chatGuid).addPollOption(state, text)` (`lib/services/ui/message/messages_service.dart:1565`) | `HttpSvc.message.addPollOption()` → `_handleSentPollMessage()` → `IncomingMsgHandler.handle(MessageSource.apiResponse)` | `POST /api/v2/message/poll/:guid/option` |
| Create chat (with initial message) | `lib/app/layouts/chat_creator/chat_creator_controller.dart:561` (and legacy `chat_creator.dart:570`) | `HttpSvc.chat.create(participants, messageText, method)` → `Chat.bulkSyncChats()` → `HttpSvc.chat.getMessages(limit: 1)` → `SyncInterface.bulkSyncData()` | `POST /api/v1/chat/new` |
| Notify Anyway (bypass Focus) | `lib/app/layouts/conversation_view/widgets/messages_view_components.dart:121` | `HttpSvc.message.notify(latestMessage.guid)` | `POST /api/v1/message/:guid/notify` |
| Server-scheduled messages (create/update/delete/list) | `conversation_text_field.dart:334`, `create_scheduled_mixin.dart:99,107`, `scheduled_messages_mixin.dart:33,45` | Direct `HttpSvc.message.{create,update,delete,get}Scheduled()` | `GET/POST/PUT/DELETE /api/v1/message/schedule` |

### 1.3 Other Outgoing Transport Operations

| Operation | Call Chain | Endpoint |
|---|---|---|
| Typing start / stop | UI → `TypingIndicatorSvc.startTyping()` / `stopTyping()` / `stopAllTyping()` (`lib/services/ui/typing_indicator_service.dart`) → `ChatInterface.startTyping()` / `stopTyping()` → `GlobalIsolate` → `ChatActions` → `HttpSvc.chat.startTyping()` / `stopTyping()` | `POST` / `DELETE /api/v1/chat/:guid/typing` |
| Mark chat read / unread (service path) | `ChatsSvc.setChatHasUnread()` (`lib/services/ui/chat/chats_service.dart:1367`) → `Chat.toggleHasUnreadAsync()` → `ChatInterface.markChatReadUnread()` → `GlobalIsolate` → `ChatActions.markChatReadUnread()` → `HttpSvc.chat.markRead()` / `markUnread()` | `POST /api/v1/chat/:guid/read` or `/unread` |
| Mark all chats read | `ChatInterface.markAllChatsRead()` → `ChatActions.markAllChatsRead()` → loop `HttpSvc.chat.markRead()` | `POST /api/v1/chat/:guid/read` |
| Mark read / unread (direct callers) | `lib/database/io/chat.dart:708`, `lib/app/layouts/conversation_view/widgets/header/header_widgets.dart:75,77` → `HttpSvc.chat.markRead()` / `markUnread()` | `POST /api/v1/chat/:guid/read` or `/unread` |
| Add / remove group participant | `add_participant.dart:133`, `contact_tile.dart:58` → `HttpSvc.chat.modifyParticipant("add"\|"remove", guid, address)` | `POST /api/v1/chat/:guid/participant/:method` |
| Leave group chat | `material_chat_options.dart:575`, `chat_options.dart:796` → `HttpSvc.chat.leave(guid)` | `POST /api/v1/chat/:guid/leave` |
| Rename group chat | `change_name.dart:49` → `HttpSvc.chat.setDisplayName(guid, name)` | `PUT /api/v1/chat/:guid` |
| Group icon get / set / remove | `database/io/chat.dart:865`, `chat_photo_actions.dart:82,113` → `HttpSvc.chat.{get,set,remove}Icon()` | `GET/POST/DELETE /api/v1/chat/:guid/icon` |
| Handle iMessage/Focus check | `chat_creator_controller.dart:240`, `chat_creator.dart:149`, `messages_view.dart:351`, `handle_audit_panel.dart:110` → `HttpSvc.handle.*` | `GET /api/v1/handle/...` |
| Name & photo sharing | `lib/services/ui/name_and_photo_sharing_service.dart:46,104` → `HttpSvc.chat.shouldShareContact()` / `shareContact()` | `GET/POST /api/v1/chat/:guid/share/contact` |
| Attachment / embedded media download | `downloads_service.dart`, `media_actions.dart:152`, `live_photo_mixin.dart:149`, `embedded_media.dart:73` → `HttpSvc.attachment.download*()` / `HttpSvc.message.downloadEmbeddedMedia()` | `GET /api/v1/attachment/...`, `GET /api/v1/message/:guid/embedded-media` |

---

## 2. Incoming Event Flow (Messages, Receipts, Typing, Group Changes)

### 2.1 Transport Ingress Sources on Android

1. **Dart Socket.IO (`lib/services/network/socket_service.dart`, lines 349–376):**
   - Always bound on Android: `new-message`, `updated-message`, `message-send-error`, `typing-indicator`, `chat-read-status-changed`, `ft-call-status-changed`, `imessage-aliases-removed`, `new-findmy-location`.
   - Note: `group-name-change`, `participant-removed`, `participant-added`, `participant-left`, `incoming-facetime` are only bound on `kIsWeb || kIsDesktop` — on Android they are expected via push/foreground service.
   - All events except `new-findmy-location` (which goes to `EventDispatcherSvc.emit(...)`) call `MessageHandlerSvc.handleEvent(event, data, 'DartSocket')`.
2. **Android Native Push & Foreground Service (`android/app/src/main/kotlin/...`):**
   - `BlueBubblesFirebaseMessagingService.kt:23` (FCM) → `DartWorkManager.createWorker(ctx, type, message.data)`
   - `UnifiedPushReceiver.kt:63` (UnifiedPush) → `DartWorkManager.createWorker(ctx, type, json)`
   - `SocketIOForegroundService.kt:237` (keep-alive Socket.IO; blacklists `typing-indicator` and `new-findmy-location`) → `DartWorkManager.createWorker(ctx, "socket-event", {event, data})`
   - `InternalIntentReceiver.kt:45,53` (notification actions) → `DartWorkManager.createWorker(ctx, "MarkChatRead" | "ReplyChat", ...)`
   - All `DartWorkManager` jobs invoke `MethodChannelHandlers.handle()` (`lib/services/backend/java_dart_interop/method_channel_handlers.dart`) in either the main engine or a headless `DartWorker` isolate (`background_isolate.dart`).
   - Method channel event routing (`method_channel_constants.dart`):
     - `socket-event` → `MessageHandlerSvc.handleEvent(event, jsonData, 'MethodChannel', useQueue: false)`
     - `new-message` / `updated-message` / `message-send-error` → `_handlePushedMessage()` → `IncomingMsgHandler.handle(IncomingPayload(source: MessageSource.methodChannel, ...))` (skips `ActionHandler`; asks for catch-up sync if update arrives for unknown message).
     - `group-name-change` / `participant-*` → `MessageHandlerSvc.handleNewOrUpdatedChat()`
     - `group-icon-changed` → `Chat.getIcon(chat)`
     - `chat-read-status-changed` → `chat.toggleHasUnreadAsync(...)` (only when headless or not alive; live app relies on socket)
     - `MarkChatRead` → `chat.toggleHasUnreadAsync(false)` + `ChatState.updateHasUnreadInternal(false)`
3. **HTTP API Responses (self-originated mutations):**
   - `editMessage`, `unsendMessage`, `createPoll`, `addPollOption` feed their returned `Message` into `IncomingMsgHandler.handle(IncomingPayload(source: MessageSource.apiResponse, ...))`.

### 2.2 Routing to the Message Store & UI State

```text
Event arrives (SocketService / MethodChannelHandlers / API response)
  │
  ├─► "new-message" / "updated-message" / "message-send-error" (Send Later only)
  │     → ActionHandler.handleEvent() (lib/services/backend/action_handler.dart)
  │         • 500ms hold in outOfOrderTempGuids if isFromMe && tempGuid == null
  │     → IncomingMsgHandler.handle(IncomingPayload) (lib/services/backend/incoming_message_handler.dart)
  │         • FIFO queue, maxConcurrency=5, per-GUID chaining (_inflightByGuid)
  │         • 100-GUID dedupe ring buffer (_processedGuids) + _pushCopies gap-fill tracking
  │         • _processNewMessage():
  │             - redirect to _processUpdatedMessage() if tempGuid or realGuid exists in DB
  │             - _hydrateChat()
  │             - chat.addMessage() → ChatInterface.addMessageToChat() → GlobalIsolate → ChatActions.addMessageToChat() (ObjectBox write)
  │             - OutgoingMsgHandler.completeSendProgressIfExists(tempGuid, Origin.incomingMessageHandler)
  │             - if !isIsolate: ChatsSvc.updateChat()/addChat()/updateChatLatestMessage(),
  │                              MessagesSvc(chatGuid).addNewMessage()/updateMessage(),
  │                              EventDispatcherSvc.emit('new-message', ...)
  │             - NotificationsSvc.tryCreateNewMessageNotification()
  │             - _flushPendingUpdate()
  │         • _processUpdatedMessage():   (also carries delivery/read receipts, edits, unsends, Send Later updates)
  │             - if missing from DB: park in _parkPendingUpdate() (500 cap, 10s expiry → requestCatchUp())
  │             - _replaceMessage() → Message.replaceMessage() → MessageInterface.replaceMessage() → GlobalIsolate → ObjectBox
  │             - _replaceAttachments()
  │             - if !isIsolate: MessagesSvc(chatGuid).updateMessage(msg, oldGuid: tempGuid),
  │                              ChatsSvc.updateChat()/addChat()/updateChatLatestMessage(),
  │                              EventDispatcherSvc.emit('updated-message', ...)
  │             - MessageState.*Internal() / ChatState.*Internal() → Obx() rebuilds
  │
  ├─► "chat-read-status-changed"
  │     → ActionHandler.handleEvent() (or MethodChannelHandlers._handleChatReadStatusChanged)
  │     → ChatsSvc.setChatHasUnread(chat, !read, force: read, privateMark: false, readBefore: readBefore)
  │     → ChatInterface / ObjectBox → ChatState.updateHasUnreadInternal()
  │
  ├─► "typing-indicator"
  │     → ActionHandler.handleEvent()
  │     → cvc(chat).messageListGate.run(() => controller.showTypingIndicator.value = data["display"])
  │       (in-memory RxBool only; NOT persisted to ObjectBox)
  │
  ├─► "group-name-change" / "participant-added" / "participant-removed" / "participant-left"
  │     → ActionHandler.handleNewOrUpdatedChat() → ChatsSvc.fetchChat(guid) → ChatsSvc.updateChat()
  │
  ├─► "new-findmy-location"
  │     → SocketService → EventDispatcherSvc.emit('new-findmy-location', data)
  │
  └─► "ft-call-status-changed" / "incoming-facetime" / "imessage-aliases-removed"
        → ActionHandler → FaceTime overlay / NotificationsSvc
```

### 2.3 Sync Pipeline

- Coordinator: `SyncService` (`SyncSvc`, `lib/services/backend/sync/sync_service.dart`).
- Managers:
  - `FullSyncManager` (`full_sync_manager.dart`) → `HttpSvc.chat.getCount()`, `HttpSvc.chat.query()`, `HttpSvc.chat.getMessages()` → `SyncInterface.bulkSyncData()` / `ChatInterface.bulkSyncChats()` → ObjectBox.
  - `IncrementalSyncManager` (`incremental_sync_manager.dart`) → runs inside `IncrementalSyncIsolate` (or `GlobalIsolate`) via `SyncInterface.performIncrementalSync()` → `HttpSvc.message.getCount()` / `query()` (v2 adds `dateField: updated|edited|retracted` passes) + `HttpSvc.chat.fetchOne()` → ObjectBox; emits `IsolateEvent.incrementalSyncPageComplete` back to UI thread.
  - `ChatSyncManager` (`chat_sync_manager.dart`) → `HttpSvc.chat.getCount()` / `query()`.
  - `HandleSyncManager` (`handle_sync_manager.dart`) → `HttpSvc.handle.handleCount()` / `handles()`.
  - `SendLaterReconciler` (`send_later_reconciler.dart`) → `HttpSvc.message.fetchOne()` for pending Send Later rows.
  - `ServerV2Migrations` (`server_v2_migrations.dart`) → backfills via `HttpSvc.message.fetchOne()` and `IncrementalSyncManager`.

---

## 3. Seam for a Swappable Transport Adapter (`rustpush`)

To swap a second engine (such as `rustpush`) beneath the BlueBubbles UI without touching `lib/app/`, the adapter needs to sit between the **service/handler layer** and the **BlueBubbles HTTP + Socket.IO + FCM layer**.

### Exact Files & Classes Defining the Boundary

**Above the seam (keep engine-agnostic — UI & local DB/state):**
- `lib/app/**` (UI widgets, `ChatState`, `MessageState`, `ConversationViewController`, `SendAnimation`, `MessagePopup`, etc.)
- `lib/services/backend/outgoing_message_handler.dart` (`OutgoingMessageHandler`) — keep local queueing, `tempGuid` lifecycle, optimistic DB persistence, retry/cancel, upload progress `RxList`.
- `lib/services/backend/incoming_message_handler.dart` (`IncomingMessageHandler`) — already accepts transport-neutral `IncomingPayload`; keep queue, dedupe, DB write, notifications, and reactive UI dispatch.
- `lib/services/ui/chat/chats_service.dart` (`ChatsService`), `lib/services/ui/message/messages_service.dart` (`MessagesService`), `lib/services/ui/typing_indicator_service.dart` (`TypingIndicatorService`).
- `lib/services/backend/sync/sync_service.dart` (`SyncService`) — orchestration & progress `Rx` state.
- `lib/database/io/` (ObjectBox entities and DB actions).

**At the seam (replace direct `HttpSvc`/`SocketSvc` calls with the adapter):**
- `lib/services/backend/interfaces/send_message_interface.dart` & `lib/services/backend/actions/send_message_actions.dart`
- `lib/services/backend/outgoing_message_handler.dart` (`_sendSticker`, `_sendPollVote`, `_resolveMethod`, `ServerDetails` checks)
- `lib/services/backend/action_handler.dart` (`ActionHandler` — convert from raw `Map<String, dynamic>` socket event switch to typed events from the adapter stream)
- `lib/services/backend/actions/chat_actions.dart` (`markAllChatsRead`, `markChatReadUnread`, `startTyping`, `stopTyping`)
- `lib/services/ui/message/messages_service.dart` (`editMessage`, `unsendMessage`, `createPoll`, `addPollOption`)
- `lib/services/ui/chat/chats_service.dart` (`fetchChat`, `getCount`)
- `lib/services/backend/sync/*.dart` (`full_sync_manager.dart`, `incremental_sync_manager.dart`, `chat_sync_manager.dart`, `handle_sync_manager.dart`, `send_later_reconciler.dart`, `server_v2_migrations.dart`)
- Direct UI-to-`HttpSvc` call sites that bypass services today (would route through `ChatsService` / `MessagesService` → adapter later):
  - `lib/app/layouts/chat_creator/chat_creator_controller.dart` & `chat_creator.dart` (`chat.create`, `chat.getMessages`, `handle.handleiMessageState`)
  - `lib/app/layouts/conversation_details/dialogs/add_participant.dart` & `widgets/contact_tile.dart` (`chat.modifyParticipant`)
  - `lib/app/layouts/conversation_details/material/material_chat_options.dart` & `widgets/chat_options.dart` (`chat.leave`)
  - `lib/app/layouts/conversation_details/dialogs/change_name.dart` (`chat.setDisplayName`)
  - `lib/app/layouts/conversation_details/material/chat_photo_actions.dart` (`chat.setIcon`, `chat.removeIcon`)
  - `lib/app/layouts/conversation_view/widgets/header/header_widgets.dart` (`chat.markRead`, `chat.markUnread`)
  - `lib/app/layouts/conversation_view/widgets/messages_view_components.dart` (`message.notify`)
  - `lib/app/layouts/conversation_view/pages/messages_view.dart` (`handle.handleFocusState`)
  - `lib/app/layouts/conversation_view/widgets/text_field/conversation_text_field.dart` & `lib/app/layouts/settings/pages/scheduling/*` (`message.*Scheduled`)
  - `lib/app/layouts/conversation_view/widgets/message/popup/actions/media_actions.dart`, `message_popup.dart`, `live_photo_mixin.dart`, `embedded_media.dart` (media downloads)
- `lib/helpers/backend/startup_tasks.dart` — registers services in main engine, `GlobalIsolate`, `IncrementalSyncIsolate`, and `DartWorker` background isolate (each isolate has its own `GetIt` instance and must resolve the active transport adapter).

**Below the seam (BlueBubbles server implementation of the adapter):**
- `lib/services/network/http_service.dart` & `lib/services/network/api/*.dart`
- `lib/services/network/socket_service.dart`
- `lib/services/network/downloads_service.dart`
- `lib/services/network/firebase/`
- `lib/services/backend/java_dart_interop/method_channel_handlers.dart` (for BlueBubbles FCM / UnifiedPush / `SocketIOForegroundService` ingress)

### Notable BlueBubbles-Specific Coupling to Abstract Away

1. **Capabilities flags:** UI/services currently gate features on `SettingsSvc.settings.enablePrivateAPI`, `privateAPISend`, `privateAPIAttachmentSend`, `ServerDetails.isV2Server`, `supportsPolls`, `supportsMultiAttachmentSend`, `supportsTextFormatting`, etc. A `TransportCapabilities` object avoids leaking Mac server concepts into the UI.
2. **Send method field (`'private-api'` vs `'apple-script'`):** Only meaningful for the Mac server adapter; should stay internal to `BlueBubblesTransport`.
3. **`tempGuid` echo race:** `OutgoingMessageHandler` expects the backend to correlate outgoing sends via `tempGuid` on both the return value and the incoming stream. A `rustpush` adapter can either return the confirmed `Message` directly or emit matching events on `events`.
4. **Isolate execution:** `SendMessageInterface`, `ChatInterface`, and `SyncInterface` dispatch to `GlobalIsolate` / `IncrementalSyncIsolate`, where a separate `GetIt` container exists. A `rustpush` FFI engine must decide whether its native handle lives in the main isolate, a dedicated isolate, or is shared safely across isolates.
5. **Android background ingress:** `SocketIOForegroundService.kt`, `BlueBubblesFirebaseMessagingService.kt`, and `UnifiedPushReceiver.kt` are specific to the BlueBubbles server protocol. A `rustpush` engine will need its own Android foreground/push wake-up feeding the same adapter event stream.
6. **Raw `Map<String, dynamic>` payloads:** `ActionHandler`, `SendMessageActions`, and sync managers currently pass untyped server JSON maps. The adapter boundary should pass typed domain models (`Chat`, `Message`, `Attachment`, `Handle`, and typed `TransportEvent`s).

---

## 4. Proposed Dart Transport Adapter Interface (Signatures Only)

```dart
import 'dart:async';
import 'dart:typed_data';

import 'package:bluebubbles/database/models.dart';
import 'package:bluebubbles/models/sticker_placement.dart';

enum TransportConnectionState { disconnected, connecting, connected, reconnecting, error }

class TransportCapabilities {
  const TransportCapabilities({
    required this.supportsReadReceipts,
    required this.supportsTypingIndicators,
    required this.supportsReactions,
    required this.supportsEmojiTapbacks,
    required this.supportsStickerTapbacks,
    required this.supportsPlacedStickers,
    required this.supportsEdits,
    required this.supportsUnsend,
    required this.supportsReplies,
    required this.supportsSubjects,
    required this.supportsEffects,
    required this.supportsTextFormatting,
    required this.supportsMultiAttachmentSend,
    required this.supportsChunkedUpload,
    required this.supportsAppMessages,
    required this.supportsPolls,
    required this.supportsGroupManagement,
    required this.supportsGroupIcons,
    required this.supportsNotifyAnyway,
    required this.supportsScheduledMessages,
    required this.supportsHandleLookup,
  });

  final bool supportsReadReceipts;
  final bool supportsTypingIndicators;
  final bool supportsReactions;
  final bool supportsEmojiTapbacks;
  final bool supportsStickerTapbacks;
  final bool supportsPlacedStickers;
  final bool supportsEdits;
  final bool supportsUnsend;
  final bool supportsReplies;
  final bool supportsSubjects;
  final bool supportsEffects;
  final bool supportsTextFormatting;
  final bool supportsMultiAttachmentSend;
  final bool supportsChunkedUpload;
  final bool supportsAppMessages;
  final bool supportsPolls;
  final bool supportsGroupManagement;
  final bool supportsGroupIcons;
  final bool supportsNotifyAnyway;
  final bool supportsScheduledMessages;
  final bool supportsHandleLookup;
}

class MessagePartPayload {
  const MessagePartPayload({
    required this.partIndex,
    required this.text,
    this.mention,
    this.formatting = const [],
  });

  final int partIndex;
  final String text;
  final String? mention;
  final List<Map<String, dynamic>> formatting;
}

class OutgoingAttachmentPayload {
  const OutgoingAttachmentPayload({
    required this.tempGuid,
    required this.filePath,
    required this.fileName,
    required this.fileSize,
    this.isAudioMessage = false,
  });

  final String tempGuid;
  final String filePath;
  final String fileName;
  final int fileSize;
  final bool isAudioMessage;
}

class AppMessagePayload {
  const AppMessagePayload({
    required this.balloonBundleId,
    required this.url,
    this.sessionId,
    this.appName,
    this.appId,
    this.summary,
    this.caption,
    this.imagePath,
    this.liveLayout = false,
  });

  final String balloonBundleId;
  final String url;
  final String? sessionId;
  final String? appName;
  final int? appId;
  final String? summary;
  final String? caption;
  final String? imagePath;
  final bool liveLayout;
}

class SyncPage<T> {
  const SyncPage({
    required this.items,
    this.nextCursor,
    required this.hasMore,
  });

  final List<T> items;
  final String? nextCursor;
  final bool hasMore;
}

sealed class TransportEvent {
  const TransportEvent();
}

class MessageReceivedEvent extends TransportEvent {
  const MessageReceivedEvent({
    required this.chat,
    required this.message,
    this.attachments = const [],
    this.tempGuid,
    this.isPartialCopy = false,
  });

  final Chat chat;
  final Message message;
  final List<Attachment> attachments;
  final String? tempGuid;
  final bool isPartialCopy;
}

class MessageUpdatedEvent extends TransportEvent {
  const MessageUpdatedEvent({
    required this.chat,
    required this.message,
    this.attachments = const [],
    this.tempGuid,
    this.isPartialCopy = false,
  });

  final Chat chat;
  final Message message;
  final List<Attachment> attachments;
  final String? tempGuid;
  final bool isPartialCopy;
}

class MessageSendErrorEvent extends TransportEvent {
  const MessageSendErrorEvent({
    required this.chat,
    required this.message,
    this.tempGuid,
  });

  final Chat chat;
  final Message message;
  final String? tempGuid;
}

class ChatReadStatusChangedEvent extends TransportEvent {
  const ChatReadStatusChangedEvent({
    required this.chatGuid,
    required this.isRead,
    this.lastReadMessageTimestamp,
  });

  final String chatGuid;
  final bool isRead;
  final int? lastReadMessageTimestamp;
}

class TypingIndicatorEvent extends TransportEvent {
  const TypingIndicatorEvent({
    required this.chatGuid,
    required this.isTyping,
  });

  final String chatGuid;
  final bool isTyping;
}

class GroupUpdatedEvent extends TransportEvent {
  const GroupUpdatedEvent({
    required this.chat,
    this.iconChanged = false,
  });

  final Chat chat;
  final bool iconChanged;
}

class AliasesRemovedEvent extends TransportEvent {
  const AliasesRemovedEvent({required this.aliases});

  final List<String> aliases;
}

class ConnectionStateChangedEvent extends TransportEvent {
  const ConnectionStateChangedEvent({required this.state, this.error});

  final TransportConnectionState state;
  final Object? error;
}

typedef UploadProgressCallback = void Function(String attachmentGuid, double progress);

abstract interface class MessagingTransport {
  String get engineId;
  TransportCapabilities get capabilities;

  // ── Lifecycle & Receive Stream ──────────────────────────────────────────────
  Stream<TransportEvent> get events;
  TransportConnectionState get connectionState;
  Future<void> connect();
  Future<void> disconnect();

  // ── Send ────────────────────────────────────────────────────────────────────
  Future<Message> sendText({
    required String chatGuid,
    required String tempGuid,
    required String text,
    String? subject,
    String? effectId,
    String? replyToGuid,
    int? replyToPartIndex,
    bool detectLinks = false,
  });

  Future<Message> sendMultipart({
    required String chatGuid,
    required String tempGuid,
    required List<MessagePartPayload> parts,
    String? subject,
    String? effectId,
    String? replyToGuid,
    int? replyToPartIndex,
    bool detectLinks = false,
  });

  Future<Message> sendAttachments({
    required String chatGuid,
    required String tempGuid,
    required List<OutgoingAttachmentPayload> attachments,
    String? subject,
    String? effectId,
    String? replyToGuid,
    int? replyToPartIndex,
    UploadProgressCallback? onProgress,
  });

  Future<Message> sendAppMessage({
    required String chatGuid,
    required String tempGuid,
    required AppMessagePayload payload,
  });

  Future<void> notifyAnyway({required String messageGuid});

  // ── Reactions & Stickers ────────────────────────────────────────────────────
  Future<Message> sendReaction({
    required String chatGuid,
    required String targetMessageGuid,
    required String targetMessageText,
    required String reaction,
    int? partIndex,
    String? emoji,
  });

  Future<Message> sendSticker({
    required String chatGuid,
    required String tempGuid,
    required String targetMessageGuid,
    required int partIndex,
    required Uint8List bytes,
    required String fileName,
    bool asTapback = false,
    bool remove = false,
    StickerPlacement? placement,
  });

  // ── Edits & Unsends ─────────────────────────────────────────────────────────
  Future<Message> editMessage({
    required String messageGuid,
    required int partIndex,
    required String newText,
    required String backwardsCompatText,
  });

  Future<Message> unsendMessage({
    required String messageGuid,
    required int partIndex,
  });

  // ── Read Receipts ───────────────────────────────────────────────────────────
  Future<void> markChatRead({required String chatGuid});
  Future<void> markChatUnread({required String chatGuid});

  // ── Typing ──────────────────────────────────────────────────────────────────
  Future<void> startTyping({required String chatGuid});
  Future<void> stopTyping({required String chatGuid});

  // ── Group & Chat Operations ─────────────────────────────────────────────────
  Future<Chat> createChat({
    required List<String> addresses,
    String? initialMessage,
    String service = 'iMessage',
  });

  Future<Chat?> fetchChat({required String chatGuid});
  Future<void> addParticipant({required String chatGuid, required String address});
  Future<void> removeParticipant({required String chatGuid, required String address});
  Future<void> leaveChat({required String chatGuid});
  Future<void> setGroupName({required String chatGuid, required String displayName});
  Future<Uint8List?> getGroupIcon({required String chatGuid});
  Future<void> setGroupIcon({required String chatGuid, required String filePath});
  Future<void> removeGroupIcon({required String chatGuid});

  // ── Sync & Media Fetch ──────────────────────────────────────────────────────
  Future<SyncPage<Chat>> fetchChats({String? cursor, int limit = 100});

  Future<SyncPage<Message>> fetchChatMessages({
    required String chatGuid,
    String? cursor,
    int? beforeMs,
    int? afterMs,
    int limit = 100,
  });

  Future<SyncPage<Message>> fetchDeltaMessages({
    required int? afterMs,
    required int? afterRowId,
    String? cursor,
    int limit = 1000,
  });

  Future<Message?> fetchMessage({required String messageGuid});
  Future<SyncPage<Handle>> fetchHandles({String? cursor, int limit = 100});
  Future<Uint8List> downloadAttachment({required String attachmentGuid, UploadProgressCallback? onProgress});
}
```

---

## 5. Phase 1 Audit Corrections

During the Phase 1 full-repo audit (`rg '\b(HttpSvc|HttpService|SocketSvc|SocketService)\b' lib/`), the following additional call sites and subtleties were found that were omitted from the initial Phase 0 map:

1. **Non-messaging `HttpSvc` / `SocketSvc` call sites (~40 files beyond §1–§3):**
   - Setup / OAuth / Connection management: `lib/app/layouts/setup/**`, `lib/app/layouts/settings/pages/server/**`, `lib/app/layouts/settings/widgets/tiles/connection_server_tile.dart`, `lib/app/layouts/settings/widgets/search/settings_items_actions.dart`, `lib/app/layouts/settings/dialogs/custom_headers_dialog.dart`, `lib/app/layouts/settings/pages/advanced/{firebase,notification_providers,private_api}_panel.dart`, `lib/app/layouts/settings/pages/misc/{misc,handle_audit}_panel.dart`, `lib/app/layouts/settings/pages/profile/profile_panel.dart`, `lib/app/layouts/settings/pages/theming/theming_panel.dart`, `lib/helpers/ui/oauth_helpers.dart`, `lib/helpers/network/{network_helpers,network_tasks}.dart`, `lib/helpers/backend/{settings_helpers,startup_tasks}.dart`.
   - Auxiliary feature services: `lib/services/ui/{sticker_library,genmoji_library,contact_service_v2,name_and_photo_sharing}_service.dart`, `lib/services/backend/actions/contact_v2_actions.dart`, `lib/services/backend/settings/settings_service.dart`, `lib/services/backend/java_dart_interop/intents_service.dart`, `lib/services/isolates/isolate_actions.dart`, `lib/app/layouts/findmy/findmy_controller.dart`, `lib/app/layouts/conversation_details/dialogs/facetime_call.dart`, `lib/app/layouts/conversation_view/widgets/media_picker/{attachment_actions,genmoji_dialog}.dart`, `lib/app/layouts/conversation_view/widgets/text_field/handlers/clipboard_paste_handler.dart`.
   - Core lifecycle/state: `lib/main.dart`, `lib/services/backend/lifecycle/lifecycle_service.dart`, `lib/services/backend/incoming_message_handler.dart` (`_armCatchUp` checked `SocketSvc.state`), `lib/app/layouts/conversation_view/widgets/header/header_widgets.dart` (`ConnectionIndicator`), `lib/app/layouts/conversation_list/widgets/header/header_widgets.dart` (`forgetConnection`), `lib/services/ui/message/messages_service.dart:1959` (multi-line `HttpSvc.message.query`).
   - Phase 1 puts these behind `ServerTransportSupport` (`ServerTransportSvc`, nullable on `MessagingTransport` so `rustpush`/RCS engines return `null`).
2. **Additional Phase 1 findings on `MessagingTransport` contracts:**
   - `Message.toMap()` reads `dbAttachments` (the ObjectBox relation), not attachments parsed from a raw response map; `send*` / `editMessage` / `unsendMessage` / `createPoll` / `addPollOption` / `votePoll` / `sendReaction` / `sendSticker` / `fetchChatMessages` / `fetchDeltaMessages` / `fetchMessage` therefore return `TransportMessageResult` (carrying `message`, `attachments`, optional `chat`, and optional lossless `rawData`).
   - `addParticipant` / `removeParticipant` return `Future<Chat?>` because the BlueBubbles server echoes the updated chat and `add_participant.dart` / `contact_tile.dart` sync it immediately.
   - `group-icon-changed` and `new-findmy-location` are emitted as typed `TransportEvent` variants (`GroupIconChangedEvent`, `FindMyLocationEvent`), plus `IncomingFaceTimeEvent`, `FaceTimeStatusChangedEvent`, and `ConnectionStateChangedEvent`.
   - `TransportCapabilities` includes `supportsExtendedFeatures` (general Private API features such as add/remove participants, group rename, effects, mentions) and `supportsSearch` (macOS Catalina+ message search), and preserves exact BlueBubbles semantics where edit/unsend/emoji/sticker UI gates do not require `enablePrivateAPI` for display.
   - `ServerTransportSupport.headers` is typed `Map<String, String>` (matching `HttpService.headers`).
   - `IncrementalSyncManager.buildRowIdWhereArgs` uses strictly-greater-than (`message.ROWID > :startRowId`) and adds `<= :endRowId` only when `endRowId > startRowId`.
