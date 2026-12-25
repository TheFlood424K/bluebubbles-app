import 'dart:async';
import 'dart:typed_data';

import 'package:bluebubbles/database/models.dart';
import 'package:bluebubbles/models/sticker_placement.dart';
import 'package:bluebubbles/services/transport/server_transport_support.dart';
import 'package:get/get.dart' hide Response;

/// Connection state shared by all messaging transport engines.
enum TransportConnectionState {
  disconnected,
  connecting,
  connected,
  reconnecting,
  error,
}

/// Origin of an incoming [TransportEvent].
enum TransportEventSource {
  realtime,
  push,
  apiResponse,
}

/// Engine-agnostic feature capability matrix used by UI and services instead of
/// inspecting BlueBubbles `ServerDetails` or Private API flags directly.
class TransportCapabilities {
  const TransportCapabilities({
    this.supportsReadReceipts = false,
    this.supportsManualMarkRead = false,
    this.supportsTypingIndicators = false,
    this.supportsPrivateApiSend = false,
    this.supportsPrivateApiAttachmentSend = false,
    this.supportsReactions = false,
    this.supportsEmojiTapbacks = false,
    this.supportsStickers = false,
    this.supportsStickerTapbacks = false,
    this.supportsPlacedStickers = false,
    this.supportsEdits = false,
    this.supportsUnsend = false,
    this.supportsReplies = false,
    this.supportsSubjects = false,
    this.supportsEffects = false,
    this.supportsTextFormatting = false,
    this.supportsMultiAttachmentSend = false,
    this.supportsChunkedUpload = false,
    this.supportsAppMessages = false,
    this.supportsPolls = false,
    this.supportsGroupManagement = false,
    this.supportsGroupIcons = false,
    this.supportsCreateGroupChat = false,
    this.supportsNotifyAnyway = false,
    this.supportsScheduledMessages = false,
    this.supportsHandleLookup = false,
    this.supportsNameSharing = false,
    this.supportsGenmoji = false,
    this.supportsFaceTimeCalls = false,
    this.supportsContactsApi = false,
    this.supportsMessageStats = false,
    this.supportsOriginalDownload = false,
    this.supportsLinkScan = false,
    this.supportsImprovedSync = false,
    this.supportsRowIdSync = false,
    this.supportsRestartPrivateApi = false,
    this.supportsPrivateApiStatus = false,
    this.supportsMacOSServerFeatures = false,
    this.supportsFocusStatus = false,
    this.supportsHandwrittenOrDigitalTouch = false,
    this.supportsExtendedFeatures = false,
    this.supportsSearch = false,
    this.isV2Server = false,
  });

  const TransportCapabilities.none() : this();

  final bool supportsReadReceipts;
  final bool supportsManualMarkRead;
  final bool supportsTypingIndicators;
  final bool supportsPrivateApiSend;
  final bool supportsPrivateApiAttachmentSend;
  final bool supportsReactions;
  final bool supportsEmojiTapbacks;
  final bool supportsStickers;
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
  final bool supportsCreateGroupChat;
  final bool supportsNotifyAnyway;
  final bool supportsScheduledMessages;
  final bool supportsHandleLookup;
  final bool supportsNameSharing;
  final bool supportsGenmoji;
  final bool supportsFaceTimeCalls;
  final bool supportsContactsApi;
  final bool supportsMessageStats;
  final bool supportsOriginalDownload;
  final bool supportsLinkScan;
  final bool supportsImprovedSync;
  final bool supportsRowIdSync;
  final bool supportsRestartPrivateApi;
  final bool supportsPrivateApiStatus;
  final bool supportsMacOSServerFeatures;
  final bool supportsFocusStatus;
  final bool supportsHandwrittenOrDigitalTouch;
  final bool supportsExtendedFeatures;
  final bool supportsSearch;
  final bool isV2Server;

  bool get supportsEditOrUnsend => supportsEdits || supportsUnsend;

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is TransportCapabilities &&
        other.supportsReadReceipts == supportsReadReceipts &&
        other.supportsManualMarkRead == supportsManualMarkRead &&
        other.supportsTypingIndicators == supportsTypingIndicators &&
        other.supportsPrivateApiSend == supportsPrivateApiSend &&
        other.supportsPrivateApiAttachmentSend == supportsPrivateApiAttachmentSend &&
        other.supportsReactions == supportsReactions &&
        other.supportsEmojiTapbacks == supportsEmojiTapbacks &&
        other.supportsStickers == supportsStickers &&
        other.supportsStickerTapbacks == supportsStickerTapbacks &&
        other.supportsPlacedStickers == supportsPlacedStickers &&
        other.supportsEdits == supportsEdits &&
        other.supportsUnsend == supportsUnsend &&
        other.supportsReplies == supportsReplies &&
        other.supportsSubjects == supportsSubjects &&
        other.supportsEffects == supportsEffects &&
        other.supportsTextFormatting == supportsTextFormatting &&
        other.supportsMultiAttachmentSend == supportsMultiAttachmentSend &&
        other.supportsChunkedUpload == supportsChunkedUpload &&
        other.supportsAppMessages == supportsAppMessages &&
        other.supportsPolls == supportsPolls &&
        other.supportsGroupManagement == supportsGroupManagement &&
        other.supportsGroupIcons == supportsGroupIcons &&
        other.supportsCreateGroupChat == supportsCreateGroupChat &&
        other.supportsNotifyAnyway == supportsNotifyAnyway &&
        other.supportsScheduledMessages == supportsScheduledMessages &&
        other.supportsHandleLookup == supportsHandleLookup &&
        other.supportsNameSharing == supportsNameSharing &&
        other.supportsGenmoji == supportsGenmoji &&
        other.supportsFaceTimeCalls == supportsFaceTimeCalls &&
        other.supportsContactsApi == supportsContactsApi &&
        other.supportsMessageStats == supportsMessageStats &&
        other.supportsOriginalDownload == supportsOriginalDownload &&
        other.supportsLinkScan == supportsLinkScan &&
        other.supportsImprovedSync == supportsImprovedSync &&
        other.supportsRowIdSync == supportsRowIdSync &&
        other.supportsRestartPrivateApi == supportsRestartPrivateApi &&
        other.supportsPrivateApiStatus == supportsPrivateApiStatus &&
        other.supportsMacOSServerFeatures == supportsMacOSServerFeatures &&
        other.supportsFocusStatus == supportsFocusStatus &&
        other.supportsHandwrittenOrDigitalTouch == supportsHandwrittenOrDigitalTouch &&
        other.supportsExtendedFeatures == supportsExtendedFeatures &&
        other.supportsSearch == supportsSearch &&
        other.isV2Server == isV2Server;
  }

  @override
  int get hashCode => Object.hashAll([
        supportsReadReceipts,
        supportsManualMarkRead,
        supportsTypingIndicators,
        supportsPrivateApiSend,
        supportsPrivateApiAttachmentSend,
        supportsReactions,
        supportsEmojiTapbacks,
        supportsStickers,
        supportsStickerTapbacks,
        supportsPlacedStickers,
        supportsEdits,
        supportsUnsend,
        supportsReplies,
        supportsSubjects,
        supportsEffects,
        supportsTextFormatting,
        supportsMultiAttachmentSend,
        supportsChunkedUpload,
        supportsAppMessages,
        supportsPolls,
        supportsGroupManagement,
        supportsGroupIcons,
        supportsCreateGroupChat,
        supportsNotifyAnyway,
        supportsScheduledMessages,
        supportsHandleLookup,
        supportsNameSharing,
        supportsGenmoji,
        supportsFaceTimeCalls,
        supportsContactsApi,
        supportsMessageStats,
        supportsOriginalDownload,
        supportsLinkScan,
        supportsImprovedSync,
        supportsRowIdSync,
        supportsRestartPrivateApi,
        supportsPrivateApiStatus,
        supportsMacOSServerFeatures,
        supportsFocusStatus,
        supportsHandwrittenOrDigitalTouch,
        supportsExtendedFeatures,
        supportsSearch,
        isV2Server,
      ]);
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

  Map<String, dynamic> toMap() => {
        'partIndex': partIndex,
        'text': text,
        'mention': mention,
        if (formatting.isNotEmpty) 'textFormatting': formatting,
      };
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
    this.total,
  });

  final List<T> items;
  final String? nextCursor;
  final bool hasMore;
  final int? total;
}

/// Engine-agnostic wrapper for a message returned by a send/edit/unsend/poll
/// operation, preserving attachments across isolate boundaries without relying
/// on ObjectBox relations.
class TransportMessageResult {
  const TransportMessageResult({
    required this.message,
    this.attachments = const [],
    this.chat,
    this.rawData,
  });

  final Message message;
  final List<Attachment> attachments;
  final Chat? chat;
  final Map<String, dynamic>? rawData;

  /// Converts back to the `{'data': ...}` envelope expected by isolate callers.
  Map<String, dynamic> toEnvelope() => {
        'data': rawData ??
            {
              ...message.toMap(),
              if (attachments.isNotEmpty) 'attachments': attachments.map((a) => a.toMap()).toList(),
              if (chat != null) 'chats': [chat!.toMap()],
            },
      };
}

/// Typed events emitted by any [MessagingTransport] implementation and consumed
/// by [ActionHandler].
sealed class TransportEvent {
  const TransportEvent();
}

class MessageReceivedEvent extends TransportEvent {
  const MessageReceivedEvent({
    required this.chat,
    required this.message,
    this.attachments = const [],
    this.tempGuid,
    this.source = TransportEventSource.realtime,
    this.isPartialCopy = false,
    this.useQueue = true,
  });

  final Chat chat;
  final Message message;
  final List<Attachment> attachments;
  final String? tempGuid;
  final TransportEventSource source;
  final bool isPartialCopy;
  final bool useQueue;
}

class MessageUpdatedEvent extends TransportEvent {
  const MessageUpdatedEvent({
    required this.chat,
    required this.message,
    this.attachments = const [],
    this.tempGuid,
    this.source = TransportEventSource.realtime,
    this.isPartialCopy = false,
    this.useQueue = true,
  });

  final Chat chat;
  final Message message;
  final List<Attachment> attachments;
  final String? tempGuid;
  final TransportEventSource source;
  final bool isPartialCopy;
  final bool useQueue;
}

class MessageSendErrorEvent extends TransportEvent {
  const MessageSendErrorEvent({
    required this.chat,
    required this.message,
    this.tempGuid,
    this.source = TransportEventSource.realtime,
    this.useQueue = true,
  });

  final Chat chat;
  final Message message;
  final String? tempGuid;
  final TransportEventSource source;
  final bool useQueue;
}

class ChatReadStatusChangedEvent extends TransportEvent {
  const ChatReadStatusChangedEvent({
    required this.chatGuid,
    required this.isRead,
    this.lastReadMessageTimestamp,
    this.source = TransportEventSource.realtime,
  });

  final String chatGuid;
  final bool isRead;
  final int? lastReadMessageTimestamp;
  final TransportEventSource source;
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

class GroupIconChangedEvent extends TransportEvent {
  const GroupIconChangedEvent({required this.chatGuid});

  final String chatGuid;
}

class AliasesRemovedEvent extends TransportEvent {
  const AliasesRemovedEvent({required this.aliases});

  final List<String> aliases;
}

class IncomingFaceTimeEvent extends TransportEvent {
  const IncomingFaceTimeEvent({required this.data, this.legacy = false});

  final Map<String, dynamic> data;
  final bool legacy;
}

class FaceTimeStatusChangedEvent extends TransportEvent {
  const FaceTimeStatusChangedEvent({required this.data});

  final Map<String, dynamic> data;
}

class FindMyLocationEvent extends TransportEvent {
  const FindMyLocationEvent({required this.data});

  final dynamic data;
}

class ConnectionStateChangedEvent extends TransportEvent {
  const ConnectionStateChangedEvent({required this.state, this.error});

  final TransportConnectionState state;
  final Object? error;
}

typedef UploadProgressCallback = void Function(String attachmentGuid, double progress);

/// Core engine-agnostic contract for messaging transports (BlueBubbles server,
/// rustpush, RCS bridge, etc.).
abstract interface class MessagingTransport {
  String get engineId;
  TransportCapabilities get capabilities;
  Rx<TransportCapabilities> get capabilitiesRx;
  void refreshCapabilities();

  // ── Lifecycle & Receive Stream ──────────────────────────────────────────────
  Stream<TransportEvent> get events;
  TransportConnectionState get connectionState;
  Rx<TransportConnectionState> get connectionStateRx;
  bool get authFailed;
  RxBool get authFailedRx;

  Future<void> init();
  Future<void> connect();
  Future<void> disconnect();
  void resumeConnection();
  void reconnect();
  void checkConnection();
  void followOrigin();
  void forgetConnection();

  /// BlueBubbles-server-specific operations. Returns `null` on direct engines
  /// such as rustpush or RCS.
  ServerTransportSupport? get serverSupport;

  // ── Send ────────────────────────────────────────────────────────────────────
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
  });

  Future<TransportMessageResult> sendMultipart({
    required String chatGuid,
    required String tempGuid,
    required List<MessagePartPayload> parts,
    String? subject,
    String? effectId,
    String? replyToGuid,
    int? replyToPartIndex,
    bool detectLinks = false,
  });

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
  });

  Future<TransportMessageResult> sendAppMessage({
    required String chatGuid,
    required String tempGuid,
    required AppMessagePayload payload,
  });

  Future<void> notifyAnyway({required String messageGuid});

  // ── Reactions & Stickers ────────────────────────────────────────────────────
  Future<TransportMessageResult> sendReaction({
    required String chatGuid,
    required String targetMessageGuid,
    required String targetMessageText,
    required String reaction,
    int? partIndex,
    String? emoji,
  });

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
  });

  // ── Polls ───────────────────────────────────────────────────────────────────
  Future<TransportMessageResult> createPoll({
    required String chatGuid,
    required List<String> options,
    String? tempGuid,
  });

  Future<TransportMessageResult> addPollOption({
    required String pollGuid,
    required String chatGuid,
    required String text,
    String? tempGuid,
  });

  Future<TransportMessageResult> votePoll({
    required String pollGuid,
    required String chatGuid,
    required Iterable<String> optionIds,
    String? tempGuid,
  });

  // ── Edits & Unsends ─────────────────────────────────────────────────────────
  Future<TransportMessageResult> editMessage({
    required String messageGuid,
    required int partIndex,
    required String newText,
    required String backwardsCompatText,
  });

  Future<TransportMessageResult> unsendMessage({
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

  Future<Chat?> fetchChat({required String chatGuid, String withQuery = ''});
  Future<Chat?> addParticipant({required String chatGuid, required String address});
  Future<Chat?> removeParticipant({required String chatGuid, required String address});
  Future<void> leaveChat({required String chatGuid});
  Future<void> setGroupName({required String chatGuid, required String displayName});
  Future<Uint8List?> getGroupIcon({required String chatGuid});
  Future<void> setGroupIcon({required String chatGuid, required String filePath});
  Future<void> removeGroupIcon({required String chatGuid});
  Future<bool> shouldShareContact({required String chatGuid});
  Future<void> shareContact({required String chatGuid});

  // ── Sync & Media Fetch ──────────────────────────────────────────────────────
  Future<int?> getChatCount();
  Future<SyncPage<Chat>> fetchChats({
    String? cursor,
    int offset = 0,
    int limit = 100,
    List<String> withQuery = const [],
    String? sort,
  });

  Future<SyncPage<TransportMessageResult>> fetchChatMessages({
    required String chatGuid,
    String? cursor,
    int offset = 0,
    int? beforeMs,
    int? afterMs,
    int limit = 100,
    String withQuery = '',
    String sort = 'DESC',
  });

  Future<int?> getMessageCount({DateTime? after, DateTime? before});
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
  });

  Future<TransportMessageResult?> fetchMessage({required String messageGuid, String withQuery = ''});
  Future<int?> getHandleCount();
  Future<SyncPage<Handle>> fetchHandles({String? cursor, int offset = 0, int limit = 100});
  Future<Uint8List> downloadAttachment({
    required String attachmentGuid,
    bool original = false,
    UploadProgressCallback? onProgress,
  });
}
