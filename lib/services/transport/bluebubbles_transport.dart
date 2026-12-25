import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:bluebubbles/database/models.dart';
import 'package:bluebubbles/helpers/helpers.dart';
import 'package:bluebubbles/models/sticker_placement.dart';
import 'package:bluebubbles/services/network/api/attachment_api.dart';
import 'package:bluebubbles/services/network/api/backup_api.dart';
import 'package:bluebubbles/services/network/api/chat_api.dart';
import 'package:bluebubbles/services/network/api/contact_api.dart';
import 'package:bluebubbles/services/network/api/facetime_api.dart';
import 'package:bluebubbles/services/network/api/fcm_api.dart';
import 'package:bluebubbles/services/network/api/firebase_api.dart';
import 'package:bluebubbles/services/network/api/genmoji_api.dart';
import 'package:bluebubbles/services/network/api/handle_api.dart';
import 'package:bluebubbles/services/network/api/icloud_api.dart';
import 'package:bluebubbles/services/network/api/message_api.dart';
import 'package:bluebubbles/services/network/api/server_api.dart';
import 'package:bluebubbles/services/network/api/sticker_api.dart';
import 'package:bluebubbles/services/network/http_service.dart';
import 'package:bluebubbles/services/network/socket_service.dart';
import 'package:bluebubbles/services/services.dart';
import 'package:bluebubbles/utils/logger/logger.dart';
import 'package:dio/dio.dart';
import 'package:get/get.dart' hide Response;
import 'package:get_it/get_it.dart';
import 'package:universal_io/io.dart';

/// BlueBubbles Mac-server implementation of [MessagingTransport].
///
/// Wraps [HttpService] (REST/Dio), [SocketService] (Socket.IO), and native
/// Android push ingress (`MethodChannelHandlers` → [ingestRawEvent]).
class BlueBubblesTransport implements MessagingTransport, ServerTransportSupport {
  BlueBubblesTransport();

  static const String _tag = 'BlueBubblesTransport';

  final StreamController<TransportEvent> _events = StreamController<TransportEvent>.broadcast();

  @override
  final Rx<TransportCapabilities> capabilitiesRx = const TransportCapabilities.none().obs;

  @override
  final Rx<TransportConnectionState> connectionStateRx = TransportConnectionState.disconnected.obs;

  @override
  final RxBool authFailedRx = false.obs;

  final List<Worker> _workers = [];
  bool _initialized = false;
  bool _socketBound = false;

  @override
  String get engineId => 'bluebubbles';

  @override
  TransportCapabilities get capabilities => capabilitiesRx.value;

  @override
  Stream<TransportEvent> get events => _events.stream;

  @override
  TransportConnectionState get connectionState => connectionStateRx.value;

  @override
  bool get authFailed => authFailedRx.value;

  @override
  ServerTransportSupport? get serverSupport => this;

  @override
  Future<void> init() async {
    refreshCapabilities();
    if (!_initialized && GetIt.I.isRegistered<SettingsService>()) {
      _initialized = true;
      final s = SettingsSvc.settings;
      _workers.addAll([
        ever(s.enablePrivateAPI, (_) => refreshCapabilities()),
        ever(s.privateAPISend, (_) => refreshCapabilities()),
        ever(s.privateAPIAttachmentSend, (_) => refreshCapabilities()),
        ever(s.privateMarkChatAsRead, (_) => refreshCapabilities()),
        ever(s.privateManualMarkAsRead, (_) => refreshCapabilities()),
        ever(s.privateSendTypingIndicators, (_) => refreshCapabilities()),
        ever(s.privateSubjectLine, (_) => refreshCapabilities()),
      ]);
    }
    _bindSocketIfReady();
  }

  void _bindSocketIfReady() {
    if (_socketBound || !GetIt.I.isRegistered<SocketService>()) return;
    _socketBound = true;
    final sock = SocketSvc;
    sock.onEvent = (event, data) {
      if (event == 'new-findmy-location') {
        _events.add(FindMyLocationEvent(data: data));
        return;
      }
      final map = data is String
          ? (jsonDecode(data) as Map).cast<String, dynamic>()
          : (data is Map ? data.cast<String, dynamic>() : <String, dynamic>{});
      unawaited(ingestRawEvent(event, map));
    };
    _syncConnectionState(sock.state.value);
    authFailedRx.value = sock.authFailed.value;
    _workers.addAll([
      ever<SocketState>(sock.state, _syncConnectionState),
      ever<bool>(sock.authFailed, (val) => authFailedRx.value = val),
    ]);
  }

  void _syncConnectionState(SocketState socketState) {
    final mapped = switch (socketState) {
      SocketState.connected => TransportConnectionState.connected,
      SocketState.disconnected => TransportConnectionState.disconnected,
      SocketState.connecting => TransportConnectionState.connecting,
      SocketState.reconnecting => TransportConnectionState.reconnecting,
      SocketState.error => TransportConnectionState.error,
    };
    if (connectionStateRx.value != mapped) {
      connectionStateRx.value = mapped;
      _events.add(ConnectionStateChangedEvent(state: mapped));
    } else if (!_events.isClosed) {
      connectionStateRx.value = mapped;
    }
  }

  @override
  void refreshCapabilities() {
    if (!GetIt.I.isRegistered<SettingsService>()) return;
    final s = SettingsSvc.settings;
    final details = SettingsSvc.serverDetails;
    final privateApi = s.enablePrivateAPI.value;
    capabilitiesRx.value = TransportCapabilities(
      supportsReadReceipts: privateApi && s.privateMarkChatAsRead.value,
      supportsManualMarkRead: privateApi && s.privateManualMarkAsRead.value,
      supportsTypingIndicators: privateApi && s.privateSendTypingIndicators.value,
      supportsPrivateApiSend: privateApi && s.privateAPISend.value && details.supportsPrivateApiSend,
      supportsPrivateApiAttachmentSend:
          privateApi && s.privateAPIAttachmentSend.value && details.supportsPrivateApiAttachmentSend,
      supportsReactions: privateApi && details.isMinSierra,
      supportsEmojiTapbacks: details.supportsEmojiTapbacks,
      supportsStickers: details.supportsStickers,
      supportsStickerTapbacks: details.supportsStickerTapbacks,
      supportsPlacedStickers: privateApi && details.supportsStickers,
      supportsEdits: details.isMinVentura && details.supportsEditAndUnsend,
      supportsUnsend: details.isMinVentura && details.supportsEditAndUnsend,
      supportsReplies: privateApi && details.isMinBigSur,
      supportsSubjects: privateApi && s.privateSubjectLine.value && details.supportsSubjectLines,
      supportsEffects: privateApi,
      supportsTextFormatting: privateApi && details.supportsTextFormatting,
      supportsMultiAttachmentSend:
          privateApi && s.privateAPIAttachmentSend.value && details.supportsMultiAttachmentSend,
      supportsChunkedUpload: details.isV2Server,
      supportsAppMessages: details.isV2Server,
      supportsPolls: privateApi && details.supportsPolls,
      supportsGroupManagement: privateApi && details.isMinBigSur && details.supportsGroupChatManagement,
      supportsGroupIcons: privateApi && details.isMinBigSur && details.supportsGroupChatManagement,
      supportsCreateGroupChat: privateApi && details.supportsCreateGroupChat,
      supportsNotifyAnyway: privateApi,
      supportsScheduledMessages: details.supportsScheduledMessages,
      supportsHandleLookup: details.supportsHandleSync,
      supportsNameSharing: privateApi && details.supportsNameSharing,
      supportsGenmoji: details.supportsGenmoji,
      supportsFaceTimeCalls: details.supportsFaceTimeCalls,
      supportsContactsApi: details.supportsContactsApi,
      supportsMessageStats: details.supportsMessageStats,
      supportsOriginalDownload: details.supportsOriginalDownload,
      supportsLinkScan: details.supportsLinkScan,
      supportsImprovedSync: details.supportsImprovedSync,
      supportsRowIdSync: details.supportsRowIdSync,
      supportsRestartPrivateApi: details.supportsRestartPrivateApi,
      supportsPrivateApiStatus: details.supportsPrivateApiStatus,
      supportsMacOSServerFeatures: true,
      supportsFocusStatus: details.isMinMonterey,
      supportsHandwrittenOrDigitalTouch: privateApi && details.isMinBigSur && details.supportsGroupChatManagement,
      supportsExtendedFeatures: privateApi,
      supportsSearch: details.isMinCatalina,
      isV2Server: details.isV2Server,
    );
  }

  void dispose() {
    for (final w in _workers) {
      w.dispose();
    }
    _workers.clear();
    _events.close();
  }

  // ── Lifecycle ───────────────────────────────────────────────────────────────

  @override
  void initSocket() {
    _bindSocketIfReady();
    if (GetIt.I.isRegistered<SocketService>()) {
      SocketSvc.init();
    }
  }

  @override
  bool get isRawSocketConnected => GetIt.I.isRegistered<SocketService>() && (SocketSvc.socket?.connected ?? false);

  @override
  Future<void> connect() async {
    _bindSocketIfReady();
    if (GetIt.I.isRegistered<SocketService>()) {
      SocketSvc.resumeConnection();
      SocketSvc.init();
    }
  }

  @override
  Future<void> disconnect() async {
    if (GetIt.I.isRegistered<SocketService>()) {
      SocketSvc.disconnect();
    }
  }

  @override
  void resumeConnection() {
    _bindSocketIfReady();
    if (GetIt.I.isRegistered<SocketService>()) {
      SocketSvc.resumeConnection();
    }
  }

  @override
  void reconnect() {
    _bindSocketIfReady();
    if (GetIt.I.isRegistered<SocketService>()) {
      SocketSvc.restartSocket();
    }
  }

  @override
  void checkConnection() {
    if (GetIt.I.isRegistered<SocketService>()) {
      SocketSvc.checkConnection();
    }
  }

  @override
  void followOrigin() {
    if (GetIt.I.isRegistered<SocketService>()) {
      SocketSvc.followOrigin();
    }
  }

  @override
  void forgetConnection() {
    if (GetIt.I.isRegistered<SocketService>()) {
      SocketSvc.forgetConnection();
    }
  }

  // ── Event Ingestion (Socket.IO + Android native push) ──────────────────────

  @override
  Future<void> ingestRawEvent(
    String event,
    Map<String, dynamic> data, {
    bool isPush = false,
    bool useQueue = true,
  }) async {
    final source = isPush ? TransportEventSource.push : TransportEventSource.realtime;
    switch (event) {
      case 'new-message':
        if (isNullOrEmpty(data)) return;
        final payload = ServerPayload.fromJson(data);
        final message = Message.fromMap(payload.data);
        if (message.error > 0) message.errorMessage = serverErrorMessage(message.error);
        final chats = payload.data['chats'] as List?;
        if (chats == null || chats.isEmpty) return;
        _events.add(MessageReceivedEvent(
          chat: Chat.fromMap((chats.first as Map).cast<String, dynamic>()),
          message: message,
          attachments: _parseAttachments(payload.data['attachments']),
          tempGuid: payload.data['tempGuid'] as String?,
          source: source,
          isPartialCopy: isPush,
          useQueue: useQueue,
        ));
        return;
      case 'message-send-error':
        if (isNullOrEmpty(data)) return;
        final payload = ServerPayload.fromJson(data);
        final message = Message.fromMap(payload.data);
        if (!message.isSendLater) return;
        if (message.error > 0) message.errorMessage = serverErrorMessage(message.error);
        final chats = payload.data['chats'] as List?;
        if (chats == null || chats.isEmpty) return;
        _events.add(MessageSendErrorEvent(
          chat: Chat.fromMap((chats.first as Map).cast<String, dynamic>()),
          message: message,
          tempGuid: payload.data['tempGuid'] as String?,
          source: source,
          useQueue: useQueue,
        ));
        return;
      case 'updated-message':
        if (isNullOrEmpty(data)) return;
        final payload = ServerPayload.fromJson(data);
        final updatedMessage = Message.fromMap(payload.data);
        if (updatedMessage.error > 0) updatedMessage.errorMessage = serverErrorMessage(updatedMessage.error);
        final chats = payload.data['chats'] as List?;
        if (chats == null || chats.isEmpty) return;
        _events.add(MessageUpdatedEvent(
          chat: Chat.fromMap((chats.first as Map).cast<String, dynamic>()),
          message: updatedMessage,
          attachments: _parseAttachments(payload.data['attachments']),
          tempGuid: payload.data['tempGuid'] as String?,
          source: source,
          isPartialCopy: isPush,
          useQueue: useQueue,
        ));
        return;
      case 'group-name-change':
      case 'participant-removed':
      case 'participant-added':
      case 'participant-left':
        try {
          final chats = data['chats'] as List?;
          if (chats == null || chats.isEmpty) return;
          _events.add(GroupUpdatedEvent(
            chat: Chat.fromMap((chats.first as Map).cast<String, dynamic>()),
          ));
        } catch (e, s) {
          Logger.warn('Failed to parse chat participant change event', error: e, trace: s, tag: _tag);
        }
        return;
      case 'group-icon-changed':
        final payload = ServerPayload.fromJson(data);
        final guid = (payload.data['chats'] as List?)?.firstOrNull?['guid'] as String?;
        if (guid != null) {
          _events.add(GroupIconChangedEvent(chatGuid: guid));
        }
        return;
      case 'chat-read-status-changed':
        final chatGuid = data['chatGuid'] as String?;
        final read = data['read'];
        if (chatGuid == null || (read != true && read != false)) return;
        _events.add(ChatReadStatusChangedEvent(
          chatGuid: chatGuid,
          isRead: read as bool,
          lastReadMessageTimestamp: (data['lastReadMessageTimestamp'] as num?)?.toInt(),
          source: source,
        ));
        return;
      case 'typing-indicator':
        final chatGuid = data['guid'] as String?;
        if (chatGuid == null) return;
        _events.add(TypingIndicatorEvent(
          chatGuid: chatGuid,
          isTyping: data['display'] == true,
        ));
        return;
      case 'incoming-facetime':
        _events.add(IncomingFaceTimeEvent(data: data, legacy: true));
        return;
      case 'ft-call-status-changed':
        _events.add(FaceTimeStatusChangedEvent(data: data));
        return;
      case 'imessage-aliases-removed':
        final aliases = (data['aliases'] as List?)?.cast<String>() ?? const [];
        _events.add(AliasesRemovedEvent(aliases: aliases));
        return;
      case 'new-findmy-location':
        _events.add(FindMyLocationEvent(data: data));
        return;
      default:
        return;
    }
  }

  // ── Helpers ─────────────────────────────────────────────────────────────────

  static List<Attachment> _parseAttachments(dynamic raw) =>
      ((raw as List?) ?? const []).whereType<Map>().map((e) => Attachment.fromMap(e.cast<String, dynamic>())).toList();

  static TransportMessageResult _messageResultFromResponse(Response response) {
    final body = response.data as Map;
    final data = (body['data'] as Map).cast<String, dynamic>();
    return TransportMessageResult(
      message: Message.fromMap(data),
      attachments: _parseAttachments(data['attachments']),
      rawData: data,
    );
  }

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
    final response = await HttpSvc.message.sendText(
      chatGuid,
      tempGuid,
      text,
      method: method,
      effectId: effectId,
      subject: subject,
      selectedMessageGuid: replyToGuid,
      partIndex: replyToPartIndex,
      ddScan: detectLinks,
    );
    return _messageResultFromResponse(response);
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
    final response = await HttpSvc.message.sendMultipart(
      chatGuid,
      tempGuid,
      parts.map((p) => p.toMap()).toList(),
      effectId: effectId,
      subject: subject,
      selectedMessageGuid: replyToGuid,
      partIndex: replyToPartIndex,
      ddScan: detectLinks,
    );
    return _messageResultFromResponse(response);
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
    if (attachments.length == 1) {
      final att = attachments.first;
      final file = PlatformFile(name: att.fileName, path: att.filePath, size: att.fileSize);
      final response = await (chunked ? HttpSvc.message.sendAttachmentChunked : HttpSvc.message.sendAttachment)(
        chatGuid,
        att.tempGuid,
        file,
        method: method,
        effectId: effectId,
        subject: subject,
        selectedMessageGuid: replyToGuid,
        partIndex: replyToPartIndex,
        isAudioMessage: att.isAudioMessage,
        onSendProgress: onProgress == null
            ? null
            : (count, total) {
                if (total > 0) onProgress(att.tempGuid, count / total);
              },
      );
      return _messageResultFromResponse(response);
    }

    final parts = <Map<String, dynamic>>[];
    for (final (index, att) in attachments.indexed) {
      final upload = await HttpSvc.attachment.upload(
        att.filePath,
        att.fileName,
        onSendProgress: onProgress == null
            ? null
            : (count, total) {
                if (total > 0) onProgress(att.tempGuid, count / total);
              },
      );
      parts.add({'partIndex': index, 'attachment': upload.data['data']['path'], 'name': att.fileName});
    }
    final response = await HttpSvc.message.sendMultipart(
      chatGuid,
      tempGuid,
      parts,
      effectId: effectId,
      subject: subject,
      selectedMessageGuid: replyToGuid,
      partIndex: replyToPartIndex,
    );
    return _messageResultFromResponse(response);
  }

  @override
  Future<TransportMessageResult> sendAppMessage({
    required String chatGuid,
    required String tempGuid,
    required AppMessagePayload payload,
  }) async {
    final imagePath = payload.imagePath;
    final response = await HttpSvc.message.sendAppMessage(
      chatGuid,
      balloonBundleId: payload.balloonBundleId,
      url: payload.url,
      sessionId: payload.sessionId,
      appName: payload.appName,
      appId: payload.appId,
      summary: payload.summary,
      caption: payload.caption,
      image: imagePath == null ? null : base64Encode(await File(imagePath).readAsBytes()),
      tempGuid: tempGuid,
      liveLayout: payload.liveLayout,
    );
    return _messageResultFromResponse(response);
  }

  @override
  Future<void> notifyAnyway({required String messageGuid}) async {
    await HttpSvc.message.notify(messageGuid);
  }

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
    final response = await HttpSvc.message.sendTapback(
      chatGuid,
      targetMessageText,
      targetMessageGuid,
      reaction,
      partIndex: partIndex,
      emoji: emoji,
    );
    return _messageResultFromResponse(response);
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
  }) async {
    final response = await HttpSvc.sticker.send(
      chatGuid: chatGuid,
      tempGuid: tempGuid,
      messageGuid: targetMessageGuid,
      partIndex: partIndex,
      bytes: bytes,
      fileName: fileName,
      tapback: asTapback,
      remove: remove,
      placement: placement,
    );
    return _messageResultFromResponse(response);
  }

  // ── Polls ───────────────────────────────────────────────────────────────────

  @override
  Future<TransportMessageResult> createPoll({
    required String chatGuid,
    required List<String> options,
    String? tempGuid,
  }) async {
    final response = await HttpSvc.message.createPoll(
      chatGuid: chatGuid,
      options: options,
      tempGuid: tempGuid,
    );
    return _messageResultFromResponse(response);
  }

  @override
  Future<TransportMessageResult> addPollOption({
    required String pollGuid,
    required String chatGuid,
    required String text,
    String? tempGuid,
  }) async {
    final response = await HttpSvc.message.addPollOption(
      pollGuid,
      chatGuid: chatGuid,
      text: text,
      tempGuid: tempGuid,
    );
    return _messageResultFromResponse(response);
  }

  @override
  Future<TransportMessageResult> votePoll({
    required String pollGuid,
    required String chatGuid,
    required Iterable<String> optionIds,
    String? tempGuid,
  }) async {
    final response = await HttpSvc.message.votePoll(
      pollGuid,
      chatGuid: chatGuid,
      optionIds: optionIds,
      tempGuid: tempGuid,
    );
    return _messageResultFromResponse(response);
  }

  // ── Edits & Unsends ─────────────────────────────────────────────────────────

  @override
  Future<TransportMessageResult> editMessage({
    required String messageGuid,
    required int partIndex,
    required String newText,
    required String backwardsCompatText,
  }) async {
    final response = await HttpSvc.message.edit(
      messageGuid,
      newText,
      backwardsCompatText,
      partIndex: partIndex,
    );
    return _messageResultFromResponse(response);
  }

  @override
  Future<TransportMessageResult> unsendMessage({
    required String messageGuid,
    required int partIndex,
  }) async {
    final response = await HttpSvc.message.unsend(messageGuid, partIndex: partIndex);
    return _messageResultFromResponse(response);
  }

  // ── Read Receipts ───────────────────────────────────────────────────────────

  @override
  Future<void> markChatRead({required String chatGuid}) async {
    await HttpSvc.chat.markRead(chatGuid);
  }

  @override
  Future<void> markChatUnread({required String chatGuid}) async {
    await HttpSvc.chat.markUnread(chatGuid);
  }

  // ── Typing ──────────────────────────────────────────────────────────────────

  @override
  Future<void> startTyping({required String chatGuid}) async {
    await HttpSvc.chat.startTyping(chatGuid);
  }

  @override
  Future<void> stopTyping({required String chatGuid}) async {
    await HttpSvc.chat.stopTyping(chatGuid);
  }

  // ── Group & Chat Operations ─────────────────────────────────────────────────

  @override
  Future<Chat> createChat({
    required List<String> addresses,
    String? initialMessage,
    String service = 'iMessage',
  }) async {
    final response = await HttpSvc.chat.create(addresses, initialMessage, service);
    return Chat.fromMap((response.data['data'] as Map).cast<String, dynamic>());
  }

  @override
  Future<Chat?> fetchChat({required String chatGuid, String withQuery = ''}) async {
    final response = await HttpSvc.chat.fetchOne(chatGuid, withQuery: withQuery);
    final data = response.data is Map ? response.data['data'] : null;
    if (data is! Map) return null;
    return Chat.fromMap(data.cast<String, dynamic>());
  }

  @override
  Future<Chat?> addParticipant({required String chatGuid, required String address}) async {
    final response = await HttpSvc.chat.modifyParticipant('add', chatGuid, address);
    final data = response.data is Map ? response.data['data'] : null;
    return data is Map ? Chat.fromMap(data.cast<String, dynamic>()) : null;
  }

  @override
  Future<Chat?> removeParticipant({required String chatGuid, required String address}) async {
    final response = await HttpSvc.chat.modifyParticipant('remove', chatGuid, address);
    final data = response.data is Map ? response.data['data'] : null;
    return data is Map ? Chat.fromMap(data.cast<String, dynamic>()) : null;
  }

  @override
  Future<void> leaveChat({required String chatGuid}) async {
    await HttpSvc.chat.leave(chatGuid);
  }

  @override
  Future<void> setGroupName({required String chatGuid, required String displayName}) async {
    await HttpSvc.chat.setDisplayName(chatGuid, displayName);
  }

  @override
  Future<Uint8List?> getGroupIcon({required String chatGuid}) async {
    final response = await HttpSvc.chat.getIcon(chatGuid);
    if (response.statusCode == 404 || response.data == null) return null;
    return Uint8List.fromList(response.data as List<int>);
  }

  @override
  Future<void> setGroupIcon({required String chatGuid, required String filePath}) async {
    await HttpSvc.chat.setIcon(chatGuid, filePath);
  }

  @override
  Future<void> removeGroupIcon({required String chatGuid}) async {
    await HttpSvc.chat.removeIcon(chatGuid);
  }

  @override
  Future<bool> shouldShareContact({required String chatGuid}) async {
    final response = await HttpSvc.chat.shouldShareContact(chatGuid);
    return response.data['data'] == true;
  }

  @override
  Future<void> shareContact({required String chatGuid}) async {
    await HttpSvc.chat.shareContact(chatGuid);
  }

  // ── Sync & Media Fetch ──────────────────────────────────────────────────────

  @override
  Future<int?> getChatCount() async {
    final response = await HttpSvc.chat.getCount();
    if (response.statusCode == 200) {
      return (response.data['data']?['total'] as num?)?.toInt();
    }
    return null;
  }

  @override
  Future<SyncPage<Chat>> fetchChats({
    String? cursor,
    int offset = 0,
    int limit = 100,
    List<String> withQuery = const [],
    String? sort,
  }) async {
    final effectiveOffset = cursor != null ? (int.tryParse(cursor) ?? offset) : offset;
    final response = await HttpSvc.chat.query(
      withQuery: withQuery,
      offset: effectiveOffset,
      limit: limit,
      sort: sort,
    );
    final rawList = (response.data['data'] as List?) ?? const [];
    final chats = rawList.map((e) => Chat.fromMap((e as Map).cast<String, dynamic>())).toList();
    final total = (response.data['metadata']?['total'] as num?)?.toInt();
    final nextOffset = effectiveOffset + chats.length;
    final hasMore = total != null ? nextOffset < total : chats.length >= limit;
    return SyncPage<Chat>(
      items: chats,
      nextCursor: hasMore ? nextOffset.toString() : null,
      hasMore: hasMore,
      total: total,
    );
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
    final effectiveOffset = cursor != null ? (int.tryParse(cursor) ?? offset) : offset;
    final response = await HttpSvc.chat.getMessages(
      chatGuid,
      withQuery: withQuery,
      sort: sort,
      before: beforeMs,
      after: afterMs,
      offset: effectiveOffset,
      limit: limit,
    );
    final rawList = (response.data['data'] as List?) ?? const [];
    final items = rawList.whereType<Map>().map((e) {
      final map = e.cast<String, dynamic>();
      return TransportMessageResult(
        message: Message.fromMap(map),
        attachments: _parseAttachments(map['attachments']),
        rawData: map,
      );
    }).toList();
    final total = (response.data['metadata']?['total'] as num?)?.toInt();
    final nextOffset = effectiveOffset + items.length;
    final hasMore = total != null ? nextOffset < total : items.length >= limit;
    return SyncPage<TransportMessageResult>(
      items: items,
      nextCursor: hasMore ? nextOffset.toString() : null,
      hasMore: hasMore,
      total: total,
    );
  }

  @override
  Future<int?> getMessageCount({DateTime? after, DateTime? before}) async {
    final response = await HttpSvc.message.getCount(after: after, before: before);
    return (response.data['data']?['total'] as num?)?.toInt();
  }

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
    final effectiveOffset = cursor != null ? (int.tryParse(cursor) ?? offset) : offset;
    final where = <Map<String, dynamic>>[];
    if (afterRowId != null) {
      where.add({'statement': 'message.ROWID > :startRowId', 'args': {'startRowId': afterRowId}});
      if (endRowId != null && endRowId > afterRowId) {
        where.add({'statement': 'message.ROWID <= :endRowId', 'args': {'endRowId': endRowId}});
      }
    } else if (guids != null) {
      where.add({'statement': 'message.guid IN (:guids)', 'args': {'guids': guids}});
    }
    final response = await HttpSvc.message.query(
      after: afterMs,
      before: beforeMs,
      dateField: dateField,
      where: where,
      sort: sort,
      offset: effectiveOffset,
      limit: limit,
      withQuery: withQuery,
    );
    final rawList = (response.data['data'] as List?) ?? const [];
    final items = rawList.whereType<Map>().map((e) {
      final map = e.cast<String, dynamic>();
      return TransportMessageResult(
        message: Message.fromMap(map),
        attachments: _parseAttachments(map['attachments']),
        rawData: map,
      );
    }).toList();
    final total = (response.data['metadata']?['total'] as num?)?.toInt();
    final nextOffset = effectiveOffset + items.length;
    final hasMore = total != null ? nextOffset < total : items.length >= limit;
    return SyncPage<TransportMessageResult>(
      items: items,
      nextCursor: hasMore ? nextOffset.toString() : null,
      hasMore: hasMore,
      total: total,
    );
  }

  @override
  Future<TransportMessageResult?> fetchMessage({required String messageGuid, String withQuery = ''}) async {
    final response = await HttpSvc.message.fetchOne(messageGuid, withQuery: withQuery);
    final data = response.data is Map ? response.data['data'] : null;
    if (data is! Map) return null;
    final map = data.cast<String, dynamic>();
    return TransportMessageResult(
      message: Message.fromMap(map),
      attachments: _parseAttachments(map['attachments']),
      rawData: map,
    );
  }

  @override
  Future<int?> getHandleCount() async {
    final response = await HttpSvc.handle.handleCount();
    if (response.statusCode == 200) {
      return (response.data['data']?['total'] as num?)?.toInt();
    }
    return null;
  }

  @override
  Future<SyncPage<Handle>> fetchHandles({String? cursor, int offset = 0, int limit = 100}) async {
    final effectiveOffset = cursor != null ? (int.tryParse(cursor) ?? offset) : offset;
    final response = await HttpSvc.handle.handles(offset: effectiveOffset, limit: limit);
    final rawList = (response.data['data'] as List?) ?? const [];
    final handles = rawList.map((e) => Handle.fromMap((e as Map).cast<String, dynamic>())).toList();
    final total = (response.data['metadata']?['total'] as num?)?.toInt();
    final nextOffset = effectiveOffset + handles.length;
    final hasMore = total != null ? nextOffset < total : handles.length >= limit;
    return SyncPage<Handle>(
      items: handles,
      nextCursor: hasMore ? nextOffset.toString() : null,
      hasMore: hasMore,
      total: total,
    );
  }

  @override
  Future<Uint8List> downloadAttachment({
    required String attachmentGuid,
    bool original = false,
    UploadProgressCallback? onProgress,
  }) async {
    final response = await HttpSvc.attachment.download(
      attachmentGuid,
      original: original,
      onReceiveProgress: onProgress == null
          ? null
          : (count, total) {
              if (total > 0) onProgress(attachmentGuid, count / total);
            },
    );
    return Uint8List.fromList(response.data as List<int>);
  }

  // ── ServerTransportSupport ──────────────────────────────────────────────────

  @override
  String get origin => HttpSvc.origin;

  @override
  String? get originOverride => HttpSvc.originOverride;

  @override
  set originOverride(String? value) => HttpSvc.originOverride = value;

  @override
  Map<String, String> get headers => HttpSvc.headers;

  @override
  void updateHeaders() => HttpSvc.updateHeaders();

  @override
  void resetClient({
    required Duration connectTimeout,
    required Duration receiveTimeout,
    required Duration sendTimeout,
  }) {
    HttpSvc.dio = Dio(BaseOptions(
      connectTimeout: connectTimeout,
      receiveTimeout: receiveTimeout,
      sendTimeout: sendTimeout,
    ));
    HttpSvc.dio.interceptors.add(ApiInterceptor());
  }

  @override
  Future<Response<dynamic>> getUrl(String url, {Options? options, CancelToken? cancelToken}) =>
      HttpSvc.dio.get(url, options: options, cancelToken: cancelToken);

  @override
  Future<Response<dynamic>> downloadFromUrl(
    String url, {
    void Function(int, int)? onReceiveProgress,
    CancelToken? cancelToken,
  }) =>
      HttpSvc.downloadFromUrl(url, progress: onReceiveProgress, cancelToken: cancelToken);

  @override
  Future<void> downloadAppleEmojiFont() => HttpSvc.downloadAppleEmojiFont();

  @override
  RxBool get downloadingFont => HttpSvc.downloadingFont;

  @override
  RxnDouble get fontDownloadProgress => HttpSvc.fontDownloadProgress;

  @override
  RxnInt get fontDownloadTotalSize => HttpSvc.fontDownloadTotalSize;

  @override
  ServerApi get server => HttpSvc.server;

  @override
  FcmApi get fcm => HttpSvc.fcm;

  @override
  FirebaseApi get firebase => HttpSvc.firebase;

  @override
  BackupApi get backup => HttpSvc.backup;

  @override
  FaceTimeApi get faceTime => HttpSvc.faceTime;

  @override
  iCloudApi get icloud => HttpSvc.icloud;

  @override
  ContactApi get contact => HttpSvc.contact;

  @override
  GenmojiApi get genmoji => HttpSvc.genmoji;

  @override
  StickerApi get sticker => HttpSvc.sticker;

  @override
  HandleApi get handle => HttpSvc.handle;

  @override
  AttachmentApi get attachment => HttpSvc.attachment;

  @override
  ChatApi get chat => HttpSvc.chat;

  @override
  MessageApi get message => HttpSvc.message;
}

/// Registers the BlueBubbles [HttpService], optional [SocketService], and
/// [MessagingTransport] singleton in the current isolate's [GetIt] container.
Future<MessagingTransport> registerBlueBubblesTransport({bool withSocket = false}) async {
  if (!GetIt.I.isRegistered<HttpService>()) {
    final http = HttpService();
    GetIt.I.registerSingleton<HttpService>(http);
    await http.init();
  }
  if (withSocket && !GetIt.I.isRegistered<SocketService>()) {
    GetIt.I.registerSingleton<SocketService>(SocketService());
  }
  if (!GetIt.I.isRegistered<MessagingTransport>()) {
    final transport = BlueBubblesTransport();
    GetIt.I.registerSingleton<MessagingTransport>(
      transport,
      dispose: (t) => (t as BlueBubblesTransport).dispose(),
    );
    await transport.init();
  } else {
    final transport = GetIt.I<MessagingTransport>();
    if (transport is BlueBubblesTransport) await transport.init();
  }
  return GetIt.I<MessagingTransport>();
}

