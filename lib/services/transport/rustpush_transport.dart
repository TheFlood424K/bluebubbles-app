import 'dart:async';
import 'dart:typed_data';

import 'package:bluebubbles/database/models.dart';
import 'package:bluebubbles/models/sticker_placement.dart';
import 'package:bluebubbles/services/backend/filesystem/filesystem_service.dart';
import 'package:bluebubbles/services/transport/account_engine_config.dart';
import 'package:bluebubbles/services/transport/bluebubbles_transport.dart';
import 'package:bluebubbles/services/transport/messaging_transport.dart';
import 'package:bluebubbles/services/transport/rustpush_bridge_client.dart';
import 'package:bluebubbles/services/transport/server_transport_support.dart';
import 'package:bluebubbles/services/transport/tapback_span.dart';
import 'package:bluebubbles/utils/logger/logger.dart';
import 'package:get/get.dart' hide Response;
import 'package:get_it/get_it.dart';
import 'package:mime_type/mime_type.dart';
import 'package:uuid/uuid.dart';

/// Direct iMessage implementation of [MessagingTransport] backed by
/// `OpenBubbles/rustpush` through [RustpushBridgeClient] (flutter_rust_bridge).
///
/// Registration uses the existing TaeHagen / OpenBubbles relay signer HTTP
/// protocol (`/api/v1/bridge/get-version-info`, `/api/v1/bridge/get-validation-data`).
/// [serverSupport] is always `null` on this engine.
class RustpushTransport implements MessagingTransport {
  RustpushTransport({
    required this.bridge,
    AccountEngineConfig? account,
    String? stateDir,
  })  : _account = account ?? AccountEngineStore.activeAccount(),
        _stateDir = stateDir;

  static const String _tag = 'RustpushTransport';
  static const Uuid _uuid = Uuid();

  final RustpushBridgeClient bridge;
  AccountEngineConfig _account;
  final String? _stateDir;

  final StreamController<TransportEvent> _events = StreamController<TransportEvent>.broadcast();
  final Map<String, List<String>> _chatParticipants = {};
  final Map<String, String> _chatGroupNames = {};
  final Map<String, int> _chatGroupVersions = {};
  final Map<String, String> _attachmentMmcsTokens = {};

  StreamSubscription<RustpushEvent>? _bridgeSub;
  bool _initialized = false;

  @override
  final Rx<TransportCapabilities> capabilitiesRx = const TransportCapabilities.none().obs;

  @override
  final Rx<TransportConnectionState> connectionStateRx = TransportConnectionState.disconnected.obs;

  @override
  final RxBool authFailedRx = false.obs;

  @override
  String get engineId => TransportEngineKind.rustpush.id;

  AccountEngineConfig get account => _account;

  @override
  TransportCapabilities get capabilities => capabilitiesRx.value;

  @override
  Stream<TransportEvent> get events => _events.stream;

  @override
  TransportConnectionState get connectionState => connectionStateRx.value;

  @override
  bool get authFailed => authFailedRx.value;

  @override
  ServerTransportSupport? get serverSupport => null;

  /// Builds the canonical BlueBubbles chat GUID for an iMessage conversation.
  static String buildChatGuid(List<String> participants, {String? groupId}) {
    final cleaned = participants.map((p) => p.trim()).where((p) => p.isNotEmpty).toList();
    if (cleaned.length <= 1 && groupId == null) {
      return 'iMessage;-;${cleaned.isEmpty ? "unknown" : cleaned.first}';
    }
    return 'iMessage;+;${groupId ?? cleaned.join(",")}';
  }

  /// Extracts participant handles from a chat GUID when not yet cached.
  static List<String> participantsFromChatGuid(String chatGuid) {
    final parts = chatGuid.split(';');
    if (parts.length < 3) return [chatGuid];
    final identifier = parts.sublist(2).join(';');
    if (identifier.contains(',')) {
      return identifier.split(',').map((s) => s.trim()).where((s) => s.isNotEmpty).toList();
    }
    return identifier.isEmpty ? const [] : [identifier];
  }

  List<String> _resolveParticipants(String chatGuid) {
    return _chatParticipants[chatGuid] ?? participantsFromChatGuid(chatGuid);
  }

  String _resolveStateDir() {
    if (_stateDir != null && _stateDir.isNotEmpty) return _stateDir;
    if (GetIt.I.isRegistered<FilesystemService>()) {
      return '${FilesystemSvc.appDocDir.path}/rustpush/${_account.accountId}';
    }
    return 'rustpush/${_account.accountId}';
  }

  @override
  void refreshCapabilities() {
    capabilitiesRx.value = const TransportCapabilities(
      supportsReadReceipts: true,
      supportsManualMarkRead: true,
      supportsTypingIndicators: true,
      supportsPrivateApiSend: true,
      supportsPrivateApiAttachmentSend: true,
      supportsReactions: true,
      supportsEmojiTapbacks: true,
      supportsStickers: false,
      supportsStickerTapbacks: false,
      supportsPlacedStickers: false,
      supportsEdits: true,
      supportsUnsend: true,
      supportsReplies: true,
      supportsSubjects: true,
      supportsEffects: true,
      supportsTextFormatting: true,
      supportsMultiAttachmentSend: true,
      supportsChunkedUpload: false,
      supportsAppMessages: false,
      supportsPolls: false,
      supportsGroupManagement: true,
      supportsGroupIcons: true,
      supportsCreateGroupChat: true,
      supportsNotifyAnyway: false,
      supportsScheduledMessages: false,
      supportsHandleLookup: true,
      supportsNameSharing: false,
      supportsGenmoji: false,
      supportsFaceTimeCalls: false,
      supportsContactsApi: false,
      supportsMessageStats: false,
      supportsOriginalDownload: false,
      supportsLinkScan: false,
      supportsImprovedSync: true,
      supportsRowIdSync: false,
      supportsRestartPrivateApi: false,
      supportsPrivateApiStatus: false,
      supportsMacOSServerFeatures: false,
      supportsFocusStatus: false,
      supportsHandwrittenOrDigitalTouch: false,
      supportsExtendedFeatures: true,
      supportsSearch: true,
      isV2Server: false,
    );
  }

  @override
  Future<void> init() async {
    refreshCapabilities();
    if (_initialized) return;
    _initialized = true;
    _bridgeSub = bridge.events.listen(
      _handleBridgeEvent,
      onError: (Object e, StackTrace s) {
        Logger.error('rustpush bridge stream error', error: e, trace: s, tag: _tag);
        _setConnectionState(TransportConnectionState.error, error: e);
      },
    );
    try {
      await bridge.init(stateDir: _resolveStateDir(), config: _account);
    } catch (e, s) {
      Logger.warn('rustpush bridge init failed: $e', error: e, trace: s, tag: _tag);
    }
    if (bridge.isNativeAvailable) {
      try {
        final status = await bridge.getRegistrationStatus();
        if (status.isRegistered != _account.isRegistered ||
            status.handles.join(',') != _account.handles.join(',')) {
          _account = _account.copyWith(
            isRegistered: status.isRegistered,
            handles: status.handles,
            keyCreatedAtMs: status.certNotBeforeMs ?? status.keyCreatedAtMs ?? _account.keyCreatedAtMs,
            lastRegistrationAtMs: status.lastRegistrationAtMs ?? _account.lastRegistrationAtMs,
          );
          await AccountEngineStore.saveAccount(_account);
        }
      } catch (e) {
        Logger.warn('Could not fetch initial rustpush registration status: $e', tag: _tag);
      }
    }
  }

  void _setConnectionState(TransportConnectionState next, {Object? error}) {
    if (connectionStateRx.value == next && error == null) return;
    connectionStateRx.value = next;
    _events.add(ConnectionStateChangedEvent(state: next, error: error));
  }

  void _handleBridgeEvent(RustpushEvent event) {
    switch (event) {
      case RpConnectionEvent():
        final next = event.connected
            ? TransportConnectionState.connected
            : event.reconnecting
                ? TransportConnectionState.reconnecting
                : event.error != null
                    ? TransportConnectionState.error
                    : TransportConnectionState.disconnected;
        _setConnectionState(next, error: event.error);
      case RpTypingEvent():
        _events.add(TypingIndicatorEvent(chatGuid: event.chatGuid, isTyping: event.isTyping));
      case RpReceiptEvent():
        _events.add(
          ChatReadStatusChangedEvent(
            chatGuid: event.chatGuid,
            isRead: event.isRead,
            lastReadMessageTimestamp: event.timestampMs,
          ),
        );
      case RpGroupEvent():
        _cacheChatMeta(event.chatGuid, event.participants, event.groupName);
        final chat = _buildChat(event.chatGuid, event.participants, groupName: event.groupName);
        _events.add(GroupUpdatedEvent(chat: chat, iconChanged: event.iconChanged));
      case RpMessageEvent():
        _cacheChatMeta(event.chatGuid, event.participants, event.groupName);
        final chat = _buildChat(event.chatGuid, event.participants, groupName: event.groupName);
        final attachments = event.attachments.map((a) {
          if (a.mmcsTokenJson != null && a.mmcsTokenJson!.isNotEmpty) {
            _attachmentMmcsTokens[a.guid] = a.mmcsTokenJson!;
          }
          return Attachment(
            guid: a.guid,
            transferName: a.fileName,
            mimeType: a.mimeType,
            uti: a.uti,
            totalBytes: a.totalBytes,
            isOutgoing: event.isFromMe,
            isDownloaded: false,
          );
        }).toList(growable: false);
        final message = Message(
          guid: event.guid,
          text: event.isUnsend ? null : event.text,
          subject: event.subject,
          isFromMe: event.isFromMe,
          dateCreated: DateTime.fromMillisecondsSinceEpoch(event.timestampMs, isUtc: true),
          expressiveSendStyleId: event.effectId,
          threadOriginatorGuid: event.replyToGuid,
          threadOriginatorPart: event.replyToPartIndex?.toString(),
          associatedMessageGuid: event.associatedMessageGuid,
          associatedMessageType: event.associatedMessageType,
          associatedMessageEmoji: event.associatedMessageEmoji,
          hasAttachments: attachments.isNotEmpty,
          handle: event.isFromMe ? null : Handle(address: event.sender, service: 'iMessage'),
        );
        if (event.isEdit || event.isUnsend) {
          _events.add(MessageUpdatedEvent(chat: chat, message: message, attachments: attachments));
        } else {
          _events.add(MessageReceivedEvent(chat: chat, message: message, attachments: attachments));
        }
    }
  }

  void _cacheChatMeta(String chatGuid, List<String> participants, String? groupName) {
    if (participants.isNotEmpty) {
      _chatParticipants[chatGuid] = List<String>.from(participants);
    }
    if (groupName != null && groupName.isNotEmpty) {
      _chatGroupNames[chatGuid] = groupName;
    }
  }

  Chat _buildChat(String chatGuid, List<String> participants, {String? groupName}) {
    final style = participants.length > 1 ? 43 : 45;
    final identifier = chatGuid.split(';').length >= 3 ? chatGuid.split(';').sublist(2).join(';') : chatGuid;
    return Chat(
      guid: chatGuid,
      chatIdentifier: identifier,
      displayName: groupName ?? _chatGroupNames[chatGuid],
      style: style,
      participants: participants.map((addr) => Handle(address: addr, service: 'iMessage')).toList(growable: false),
    );
  }

  TransportMessageResult _toMessageResult(RpSendResult res, {List<Attachment> attachments = const []}) {
    final msg = Message(
      guid: res.guid,
      text: res.text,
      subject: res.subject,
      isFromMe: true,
      error: res.errorCode,
      dateCreated: DateTime.fromMillisecondsSinceEpoch(res.timestampMs, isUtc: true),
      expressiveSendStyleId: res.effectId,
      threadOriginatorGuid: res.replyToGuid,
      threadOriginatorPart: res.replyToPartIndex?.toString(),
      associatedMessageGuid: res.associatedMessageGuid,
      associatedMessageType: res.associatedMessageType,
      associatedMessageEmoji: res.associatedMessageEmoji,
      hasAttachments: attachments.isNotEmpty,
    );
    return TransportMessageResult(message: msg, attachments: attachments);
  }

  void dispose() {
    _bridgeSub?.cancel();
    _bridgeSub = null;
    _events.close();
  }

  // ── Lifecycle ───────────────────────────────────────────────────────────────

  @override
  Future<void> connect() async {
    _setConnectionState(TransportConnectionState.connecting);
    try {
      await bridge.connect();
      _setConnectionState(TransportConnectionState.connected);
    } catch (e, s) {
      Logger.error('rustpush connect failed', error: e, trace: s, tag: _tag);
      _setConnectionState(TransportConnectionState.error, error: e);
    }
  }

  @override
  Future<void> disconnect() async {
    await bridge.disconnect();
    _setConnectionState(TransportConnectionState.disconnected);
  }

  @override
  void resumeConnection() => unawaited(connect());

  @override
  void reconnect() => unawaited(() async {
        await disconnect();
        await connect();
      }());

  @override
  void checkConnection() {
    if (connectionStateRx.value != TransportConnectionState.connected && bridge.isNativeAvailable) {
      unawaited(connect());
    }
  }

  @override
  void followOrigin() {}

  @override
  void forgetConnection() => unawaited(disconnect());

  // ── Send ────────────────────────────────────────────────────────────────────

  @override
  Future<TransportMessageResult> sendText({
    required String chatGuid,
    required String tempGuid,
    required String text,
    String? method,
    String? subject,
    String? effectId,
    String? replyToGuid,
    int? replyToPartIndex,
    bool detectLinks = false,
  }) async {
    final res = await bridge.sendText(
      chatGuid: chatGuid,
      tempGuid: tempGuid,
      participants: _resolveParticipants(chatGuid),
      groupName: _chatGroupNames[chatGuid],
      text: text,
      subject: subject,
      effectId: effectId,
      replyToGuid: replyToGuid,
      replyToPartIndex: replyToPartIndex,
    );
    return _toMessageResult(res);
  }

  @override
  Future<TransportMessageResult> sendMultipart({
    required String chatGuid,
    required String tempGuid,
    required List<MessagePartPayload> parts,
    String? subject,
    String? effectId,
    String? replyToGuid,
    int? replyToPartIndex,
    bool detectLinks = false,
  }) async {
    final combined = parts.map((p) => p.text).join('\n');
    return sendText(
      chatGuid: chatGuid,
      tempGuid: tempGuid,
      text: combined,
      subject: subject,
      effectId: effectId,
      replyToGuid: replyToGuid,
      replyToPartIndex: replyToPartIndex,
    );
  }

  @override
  Future<TransportMessageResult> sendAttachments({
    required String chatGuid,
    required String tempGuid,
    required List<OutgoingAttachmentPayload> attachments,
    String? method,
    String? subject,
    String? effectId,
    String? replyToGuid,
    int? replyToPartIndex,
    bool chunked = false,
    UploadProgressCallback? onProgress,
  }) async {
    final payloads = attachments
        .map(
          (a) => RpAttachmentPayload(
            guid: a.tempGuid,
            filePath: a.filePath,
            fileName: a.fileName,
            mimeType: mime(a.fileName) ?? 'application/octet-stream',
            isAudioMessage: a.isAudioMessage,
          ),
        )
        .toList(growable: false);
    final res = await bridge.sendAttachments(
      chatGuid: chatGuid,
      tempGuid: tempGuid,
      participants: _resolveParticipants(chatGuid),
      groupName: _chatGroupNames[chatGuid],
      attachments: payloads,
      subject: subject,
      effectId: effectId,
      replyToGuid: replyToGuid,
      replyToPartIndex: replyToPartIndex,
    );
    final outAttachments = payloads
        .map(
          (p) => Attachment(
            guid: p.guid,
            transferName: p.fileName,
            mimeType: p.mimeType,
            isOutgoing: true,
            isDownloaded: true,
          ),
        )
        .toList(growable: false);
    return _toMessageResult(res, attachments: outAttachments);
  }

  @override
  Future<TransportMessageResult> sendAppMessage({
    required String chatGuid,
    required String tempGuid,
    required AppMessagePayload payload,
  }) {
    throw UnsupportedError('App messages are not yet supported on rustpush');
  }

  @override
  Future<void> notifyAnyway({required String messageGuid}) async {}

  // ── Reactions & Stickers ────────────────────────────────────────────────────

  @override
  Future<TransportMessageResult> sendReaction({
    required String chatGuid,
    required String targetMessageGuid,
    required String targetMessageText,
    required String reaction,
    int? partIndex,
    String? emoji,
  }) async {
    final cmd = reactionToTapbackCommand(reaction, emoji: emoji);
    if (cmd == null) {
      throw ArgumentError.value(reaction, 'reaction', 'Unsupported tapback reaction');
    }
    final span = calculateTapbackSpan(targetMessageText, partIndex: partIndex);
    final res = await bridge.sendReaction(
      chatGuid: chatGuid,
      participants: _resolveParticipants(chatGuid),
      groupName: _chatGroupNames[chatGuid],
      targetMessageGuid: targetMessageGuid,
      targetMessageText: targetMessageText,
      associatedMessageTypeCode: cmd.code,
      tapbackUtf16Length: span.length,
      partIndex: partIndex,
      emoji: cmd.emoji,
    );
    return _toMessageResult(res);
  }

  @override
  Future<TransportMessageResult> sendSticker({
    required String chatGuid,
    required String tempGuid,
    required String targetMessageGuid,
    required int partIndex,
    required Uint8List bytes,
    required String fileName,
    bool asTapback = false,
    bool remove = false,
    StickerPlacement? placement,
  }) {
    throw UnsupportedError('Stickers are not yet supported on rustpush');
  }

  // ── Polls ───────────────────────────────────────────────────────────────────

  @override
  Future<TransportMessageResult> createPoll({
    required String chatGuid,
    required List<String> options,
    String? tempGuid,
  }) {
    throw UnsupportedError('Polls are not supported on rustpush');
  }

  @override
  Future<TransportMessageResult> addPollOption({
    required String pollGuid,
    required String chatGuid,
    required String text,
    String? tempGuid,
  }) {
    throw UnsupportedError('Polls are not supported on rustpush');
  }

  @override
  Future<TransportMessageResult> votePoll({
    required String pollGuid,
    required String chatGuid,
    required Iterable<String> optionIds,
    String? tempGuid,
  }) {
    throw UnsupportedError('Polls are not supported on rustpush');
  }

  // ── Edits & Unsends ─────────────────────────────────────────────────────────

  @override
  Future<TransportMessageResult> editMessage({
    required String messageGuid,
    required int partIndex,
    required String newText,
    required String backwardsCompatText,
  }) async {
    final res = await bridge.editMessage(
      chatGuid: '',
      participants: const [],
      messageGuid: messageGuid,
      partIndex: partIndex,
      newText: newText,
    );
    return _toMessageResult(res);
  }

  @override
  Future<TransportMessageResult> unsendMessage({
    required String messageGuid,
    required int partIndex,
  }) async {
    final res = await bridge.unsendMessage(
      chatGuid: '',
      participants: const [],
      messageGuid: messageGuid,
      partIndex: partIndex,
    );
    return _toMessageResult(res);
  }

  // ── Read Receipts ───────────────────────────────────────────────────────────

  @override
  Future<void> markChatRead({required String chatGuid}) async {
    await bridge.sendReadReceipt(
      chatGuid: chatGuid,
      participants: _resolveParticipants(chatGuid),
      markUnread: false,
    );
  }

  @override
  Future<void> markChatUnread({required String chatGuid}) async {
    await bridge.sendReadReceipt(
      chatGuid: chatGuid,
      participants: _resolveParticipants(chatGuid),
      markUnread: true,
    );
  }

  // ── Typing ──────────────────────────────────────────────────────────────────

  @override
  Future<void> startTyping({required String chatGuid}) async {
    await bridge.sendTyping(
      chatGuid: chatGuid,
      participants: _resolveParticipants(chatGuid),
      groupName: _chatGroupNames[chatGuid],
      isTyping: true,
    );
  }

  @override
  Future<void> stopTyping({required String chatGuid}) async {
    await bridge.sendTyping(
      chatGuid: chatGuid,
      participants: _resolveParticipants(chatGuid),
      groupName: _chatGroupNames[chatGuid],
      isTyping: false,
    );
  }

  // ── Group & Chat Operations ─────────────────────────────────────────────────

  @override
  Future<Chat> createChat({
    required List<String> addresses,
    String? initialMessage,
    String service = 'iMessage',
  }) async {
    final groupId = addresses.length > 1 ? _uuid.v4().toUpperCase() : null;
    final guid = buildChatGuid(addresses, groupId: groupId);
    _cacheChatMeta(guid, addresses, null);
    if (initialMessage != null && initialMessage.isNotEmpty) {
      await sendText(chatGuid: guid, tempGuid: _uuid.v4(), text: initialMessage);
    }
    return _buildChat(guid, addresses);
  }

  @override
  Future<Chat?> fetchChat({required String chatGuid, String withQuery = ''}) async {
    final participants = _resolveParticipants(chatGuid);
    if (participants.isEmpty) return null;
    return _buildChat(chatGuid, participants);
  }

  @override
  Future<Chat?> addParticipant({required String chatGuid, required String address}) async {
    final next = List<String>.from(_resolveParticipants(chatGuid));
    if (!next.contains(address)) next.add(address);
    final version = (_chatGroupVersions[chatGuid] ?? 0) + 1;
    final confirmed = await bridge.changeParticipants(
      chatGuid: chatGuid,
      newParticipants: next,
      groupVersion: version,
    );
    _chatGroupVersions[chatGuid] = version;
    _cacheChatMeta(chatGuid, confirmed, _chatGroupNames[chatGuid]);
    return _buildChat(chatGuid, confirmed);
  }

  @override
  Future<Chat?> removeParticipant({required String chatGuid, required String address}) async {
    final next = _resolveParticipants(chatGuid).where((p) => p != address).toList();
    final version = (_chatGroupVersions[chatGuid] ?? 0) + 1;
    final confirmed = await bridge.changeParticipants(
      chatGuid: chatGuid,
      newParticipants: next,
      groupVersion: version,
    );
    _chatGroupVersions[chatGuid] = version;
    _cacheChatMeta(chatGuid, confirmed, _chatGroupNames[chatGuid]);
    return _buildChat(chatGuid, confirmed);
  }

  @override
  Future<void> leaveChat({required String chatGuid}) async {
    final ownHandles = _account.handles.toSet();
    final remaining = _resolveParticipants(chatGuid).where((p) => !ownHandles.contains(p)).toList();
    final version = (_chatGroupVersions[chatGuid] ?? 0) + 1;
    await bridge.changeParticipants(
      chatGuid: chatGuid,
      newParticipants: remaining,
      groupVersion: version,
    );
    _chatGroupVersions[chatGuid] = version;
  }

  @override
  Future<void> setGroupName({required String chatGuid, required String displayName}) async {
    await bridge.renameGroup(
      chatGuid: chatGuid,
      participants: _resolveParticipants(chatGuid),
      displayName: displayName,
    );
    _chatGroupNames[chatGuid] = displayName;
  }

  @override
  Future<Uint8List?> getGroupIcon({required String chatGuid}) async => null;

  @override
  Future<void> setGroupIcon({required String chatGuid, required String filePath}) async {}

  @override
  Future<void> removeGroupIcon({required String chatGuid}) async {}

  @override
  Future<bool> shouldShareContact({required String chatGuid}) async => false;

  @override
  Future<void> shareContact({required String chatGuid}) async {}

  // ── Sync & Media Fetch ──────────────────────────────────────────────────────

  @override
  Future<int?> getChatCount() async => null;

  @override
  Future<SyncPage<Chat>> fetchChats({
    String? cursor,
    int offset = 0,
    int limit = 100,
    List<String> withQuery = const [],
    String? sort,
  }) async {
    final page = await bridge.syncHistory(continuationToken: cursor, limit: limit);
    final chats = page.chats.map((c) {
      _cacheChatMeta(c.chatGuid, c.participants, c.groupName);
      return _buildChat(c.chatGuid, c.participants, groupName: c.groupName);
    }).toList(growable: false);
    return SyncPage<Chat>(items: chats, nextCursor: page.nextContinuationToken, hasMore: page.hasMore);
  }

  @override
  Future<SyncPage<TransportMessageResult>> fetchChatMessages({
    required String chatGuid,
    String? cursor,
    int offset = 0,
    int? beforeMs,
    int? afterMs,
    int limit = 100,
    String withQuery = '',
    String sort = 'DESC',
  }) async {
    final page = await bridge.syncHistory(continuationToken: cursor, limit: limit);
    final filtered = page.messages.where((m) => m.chatGuid == chatGuid).map(_mapHistoryMessage).toList(growable: false);
    return SyncPage<TransportMessageResult>(
      items: filtered,
      nextCursor: page.nextContinuationToken,
      hasMore: page.hasMore,
    );
  }

  @override
  Future<int?> getMessageCount({DateTime? after, DateTime? before}) async => null;

  @override
  Future<SyncPage<TransportMessageResult>> fetchDeltaMessages({
    required int? afterMs,
    required int? afterRowId,
    int? endRowId,
    int? beforeMs,
    String? dateField,
    List<String>? guids,
    String sort = 'DESC',
    String? cursor,
    int offset = 0,
    int limit = 1000,
    List<String> withQuery = const [],
  }) async {
    final page = await bridge.syncHistory(continuationToken: cursor, limit: limit);
    final items = page.messages.where((m) {
      if (afterMs != null && m.timestampMs <= afterMs) return false;
      if (beforeMs != null && m.timestampMs > beforeMs) return false;
      if (guids != null && guids.isNotEmpty && !guids.contains(m.guid)) return false;
      return true;
    }).map(_mapHistoryMessage).toList(growable: false);
    return SyncPage<TransportMessageResult>(
      items: items,
      nextCursor: page.nextContinuationToken,
      hasMore: page.hasMore,
    );
  }

  TransportMessageResult _mapHistoryMessage(RpMessageEvent m) {
    _cacheChatMeta(m.chatGuid, m.participants, m.groupName);
    final chat = _buildChat(m.chatGuid, m.participants, groupName: m.groupName);
    final attachments = m.attachments.map((a) {
      if (a.mmcsTokenJson != null && a.mmcsTokenJson!.isNotEmpty) {
        _attachmentMmcsTokens[a.guid] = a.mmcsTokenJson!;
      }
      return Attachment(
        guid: a.guid,
        transferName: a.fileName,
        mimeType: a.mimeType,
        uti: a.uti,
        totalBytes: a.totalBytes,
        isOutgoing: m.isFromMe,
        isDownloaded: false,
      );
    }).toList(growable: false);
    final message = Message(
      guid: m.guid,
      text: m.isUnsend ? null : m.text,
      subject: m.subject,
      isFromMe: m.isFromMe,
      dateCreated: DateTime.fromMillisecondsSinceEpoch(m.timestampMs, isUtc: true),
      expressiveSendStyleId: m.effectId,
      threadOriginatorGuid: m.replyToGuid,
      threadOriginatorPart: m.replyToPartIndex?.toString(),
      associatedMessageGuid: m.associatedMessageGuid,
      associatedMessageType: m.associatedMessageType,
      associatedMessageEmoji: m.associatedMessageEmoji,
      hasAttachments: attachments.isNotEmpty,
      handle: m.isFromMe ? null : Handle(address: m.sender, service: 'iMessage'),
    );
    return TransportMessageResult(message: message, attachments: attachments, chat: chat);
  }

  @override
  Future<TransportMessageResult?> fetchMessage({required String messageGuid, String withQuery = ''}) async => null;

  @override
  Future<int?> getHandleCount() async => null;

  @override
  Future<SyncPage<Handle>> fetchHandles({String? cursor, int offset = 0, int limit = 100}) async {
    return const SyncPage<Handle>(items: [], hasMore: false);
  }

  @override
  Future<Uint8List> downloadAttachment({
    required String attachmentGuid,
    bool original = false,
    UploadProgressCallback? onProgress,
  }) async {
    return bridge.downloadAttachment(
      attachmentGuid: attachmentGuid,
      mmcsTokenJson: _attachmentMmcsTokens[attachmentGuid],
    );
  }
}

/// Registers [RustpushTransport] as the active [MessagingTransport] singleton.
Future<MessagingTransport> registerRustpushTransport({
  required RustpushBridgeClient bridge,
  AccountEngineConfig? account,
}) async {
  if (GetIt.I.isRegistered<MessagingTransport>()) {
    await GetIt.I.unregister<MessagingTransport>();
  }
  final transport = RustpushTransport(bridge: bridge, account: account);
  GetIt.I.registerSingleton<MessagingTransport>(
    transport,
    dispose: (t) => (t as RustpushTransport).dispose(),
  );
  await transport.init();
  return transport;
}

/// Convenience helper to switch between BlueBubbles and rustpush engines for
/// the active account and re-attach `ActionHandler`.
Future<MessagingTransport> switchTransportEngine(
  AccountEngineConfig account, {
  required RustpushBridgeClient rustpushBridge,
  bool withSocket = true,
}) async {
  await AccountEngineStore.saveAccount(account, setActive: true);
  if (GetIt.I.isRegistered<MessagingTransport>()) {
    final current = GetIt.I<MessagingTransport>();
    await current.disconnect();
    await GetIt.I.unregister<MessagingTransport>();
  }
  if (account.engine == TransportEngineKind.rustpush) {
    return registerRustpushTransport(bridge: rustpushBridge, account: account);
  }
  return registerBlueBubblesTransport(withSocket: withSocket);
}
