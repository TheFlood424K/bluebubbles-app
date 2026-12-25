import 'dart:async';
import 'dart:typed_data';

import 'package:bluebubbles/services/transport/account_engine_config.dart';

/// Device version payload returned by the existing relay signer protocol
/// (`POST {host}/api/v1/bridge/get-version-info`).
class RelayVersionInfo {
  const RelayVersionInfo({
    required this.softwareBuildId,
    required this.softwareName,
    required this.softwareVersion,
    required this.serialNumber,
    required this.hardwareVersion,
    required this.uniqueDeviceId,
  });

  final String softwareBuildId;
  final String softwareName;
  final String softwareVersion;
  final String serialNumber;
  final String hardwareVersion;
  final String uniqueDeviceId;

  factory RelayVersionInfo.fromJson(Map<String, dynamic> json) {
    final versions = json['versions'] is Map ? (json['versions'] as Map).cast<String, dynamic>() : json;
    return RelayVersionInfo(
      softwareBuildId: versions['software_build_id'] as String? ?? '',
      softwareName: versions['software_name'] as String? ?? '',
      softwareVersion: versions['software_version'] as String? ?? '',
      serialNumber: versions['serial_number'] as String? ?? '',
      hardwareVersion: versions['hardware_version'] as String? ?? '',
      uniqueDeviceId: versions['unique_device_id'] as String? ?? '',
    );
  }

  String get summary => '$softwareName $softwareVersion ($softwareBuildId) • $hardwareVersion';
}

/// Snapshot of the rustpush registration and device certificate state.
class RustpushRegistrationStatus {
  const RustpushRegistrationStatus({
    required this.isRegistered,
    required this.handles,
    this.appleId,
    this.relayHost,
    this.certNotBeforeMs,
    this.certNotAfterMs,
    this.keyCreatedAtMs,
    this.lastRegistrationAtMs,
    this.apsConnected = false,
  });

  final bool isRegistered;
  final List<String> handles;
  final String? appleId;
  final String? relayHost;
  final int? certNotBeforeMs;
  final int? certNotAfterMs;
  final int? keyCreatedAtMs;
  final int? lastRegistrationAtMs;
  final bool apsConnected;

  int? keyAgeDays({DateTime? now}) {
    final ts = certNotBeforeMs ?? keyCreatedAtMs ?? lastRegistrationAtMs;
    if (ts == null || ts <= 0) return null;
    final diff = (now ?? DateTime.now().toUtc()).difference(DateTime.fromMillisecondsSinceEpoch(ts, isUtc: true)).inDays;
    return diff < 0 ? 0 : diff;
  }

  int? daysUntilResign({DateTime? now}) {
    final age = keyAgeDays(now: now);
    if (age == null) return null;
    return AccountEngineConfig.keyResignWindowDays - age;
  }
}

/// Result of a loopback self-test send through the active rustpush session.
class RustpushLoopbackResult {
  const RustpushLoopbackResult({
    required this.ok,
    required this.messageGuid,
    required this.roundTripMs,
    required this.detail,
  });

  final bool ok;
  final String messageGuid;
  final int roundTripMs;
  final String detail;
}

/// Carrier silent-SMS PNR gateway returned by `getSmsGateway`.
class SmsGatewayInfo {
  const SmsGatewayInfo({
    required this.mccmnc,
    required this.gateway,
  });

  final String mccmnc;
  final String gateway;
}

/// Outcome of an interactive Apple ID registration attempt.
class RustpushAuthOutcome {
  const RustpushAuthOutcome({
    required this.status,
    required this.message,
    this.extraStepUrl,
    this.registrationStatus,
  });

  /// One of: `registered`, `needs_2fa`, `needs_device_2fa`, `needs_sms_2fa`, `needs_extra_step`.
  final String status;
  final String message;
  final String? extraStepUrl;
  final RustpushRegistrationStatus? registrationStatus;

  bool get isRegistered => status == 'registered' && registrationStatus != null;
  bool get needsTwoFactor => status == 'needs_2fa' || status == 'needs_device_2fa';
}

/// Attachment payload crossing the Dart <-> Rust bridge.
class RpAttachmentPayload {
  const RpAttachmentPayload({
    required this.guid,
    required this.filePath,
    required this.fileName,
    required this.mimeType,
    this.uti,
    this.isAudioMessage = false,
  });

  final String guid;
  final String filePath;
  final String fileName;
  final String mimeType;
  final String? uti;
  final bool isAudioMessage;
}

/// Result of a rustpush send/edit/unsend/reaction operation.
class RpSendResult {
  const RpSendResult({
    required this.guid,
    required this.chatGuid,
    required this.timestampMs,
    this.text,
    this.subject,
    this.replyToGuid,
    this.replyToPartIndex,
    this.effectId,
    this.associatedMessageGuid,
    this.associatedMessageType,
    this.associatedMessageEmoji,
    this.errorCode = 0,
  });

  final String guid;
  final String chatGuid;
  final int timestampMs;
  final String? text;
  final String? subject;
  final String? replyToGuid;
  final int? replyToPartIndex;
  final String? effectId;
  final String? associatedMessageGuid;
  final String? associatedMessageType;
  final String? associatedMessageEmoji;
  final int errorCode;
}

/// Incoming event emitted by the Rust `rustpush` runtime stream.
sealed class RustpushEvent {
  const RustpushEvent();
}

class RpMessageEvent extends RustpushEvent {
  const RpMessageEvent({
    required this.guid,
    required this.chatGuid,
    required this.participants,
    required this.sender,
    required this.isFromMe,
    required this.timestampMs,
    this.groupName,
    this.text,
    this.subject,
    this.replyToGuid,
    this.replyToPartIndex,
    this.effectId,
    this.associatedMessageGuid,
    this.associatedMessageType,
    this.associatedMessageEmoji,
    this.isEdit = false,
    this.isUnsend = false,
    this.editPart = 0,
    this.attachments = const [],
  });

  final String guid;
  final String chatGuid;
  final List<String> participants;
  final String? groupName;
  final String sender;
  final bool isFromMe;
  final int timestampMs;
  final String? text;
  final String? subject;
  final String? replyToGuid;
  final int? replyToPartIndex;
  final String? effectId;
  final String? associatedMessageGuid;
  final String? associatedMessageType;
  final String? associatedMessageEmoji;
  final bool isEdit;
  final bool isUnsend;
  final int editPart;
  final List<RpIncomingAttachment> attachments;
}

class RpIncomingAttachment {
  const RpIncomingAttachment({
    required this.guid,
    required this.fileName,
    required this.mimeType,
    required this.totalBytes,
    this.uti,
    this.mmcsTokenJson,
  });

  final String guid;
  final String fileName;
  final String mimeType;
  final int totalBytes;
  final String? uti;
  final String? mmcsTokenJson;
}

class RpReceiptEvent extends RustpushEvent {
  const RpReceiptEvent({
    required this.chatGuid,
    required this.messageGuid,
    required this.isRead,
    required this.isDelivered,
    required this.timestampMs,
  });

  final String chatGuid;
  final String messageGuid;
  final bool isRead;
  final bool isDelivered;
  final int timestampMs;
}

class RpTypingEvent extends RustpushEvent {
  const RpTypingEvent({
    required this.chatGuid,
    required this.isTyping,
  });

  final String chatGuid;
  final bool isTyping;
}

class RpGroupEvent extends RustpushEvent {
  const RpGroupEvent({
    required this.chatGuid,
    required this.participants,
    this.groupName,
    this.iconChanged = false,
  });

  final String chatGuid;
  final List<String> participants;
  final String? groupName;
  final bool iconChanged;
}

class RpConnectionEvent extends RustpushEvent {
  const RpConnectionEvent({
    required this.connected,
    this.reconnecting = false,
    this.error,
  });

  final bool connected;
  final bool reconnecting;
  final String? error;
}

/// History sync page returned by CloudKit Messages sync inside rustpush.
class RpHistoryPage {
  const RpHistoryPage({
    required this.chats,
    required this.messages,
    this.nextContinuationToken,
    required this.hasMore,
  });

  final List<RpGroupEvent> chats;
  final List<RpMessageEvent> messages;
  final String? nextContinuationToken;
  final bool hasMore;
}

/// Abstract bridge contract between [RustpushTransport] and the Rust
/// `flutter_rust_bridge` crate (`rust/`).
///
/// Keeping this behind an interface lets unit tests verify event mapping,
/// capabilities, UTF-16 tapback spans, and diagnostics on the host without
/// requiring Android native libraries.
abstract interface class RustpushBridgeClient {
  bool get isNativeAvailable;
  Stream<RustpushEvent> get events;

  Future<void> init({
    required String stateDir,
    required AccountEngineConfig config,
  });

  Future<void> shutdown();
  Future<void> connect();
  Future<void> disconnect();

  /// Read-only probe against the existing relay protocol
  /// (`POST {host}/api/v1/bridge/get-version-info`). Does NOT touch Apple servers.
  Future<RelayVersionInfo> probeRelay({
    required String host,
    required String code,
    String? beeperToken,
  });

  /// Registers a device via the existing relay signer protocol.
  /// Callers MUST display a spare-Apple-ID warning before invoking this.
  Future<RustpushRegistrationStatus> registerWithRelay({
    required String appleId,
    required String password,
    required String relayHost,
    required String relayCode,
    String? beeperToken,
    String? twoFactorCode,
  });

  /// Interactive Apple ID login that returns explicit 2FA transitions.
  Future<RustpushAuthOutcome> beginAppleIdRegistration({
    required String appleId,
    required String password,
    required String relayHost,
    required String relayCode,
    String? beeperToken,
    String? twoFactorCode,
  });

  /// Submits a 6-digit 2FA code for an in-progress Apple ID login.
  Future<RustpushAuthOutcome> submitTwoFactorCode({required String code});

  /// Looks up Apple's silent-SMS PNR gateway number for a carrier MCC/MNC.
  Future<SmsGatewayInfo> getSmsGateway({required String mccmnc});

  /// Activates/reuses APNs via the relay signer and returns its hex push token.
  Future<String> getPushTokenHex({
    required String relayHost,
    required String relayCode,
    String? beeperToken,
  });

  /// Completes SMS-based Phone Number Registration (PNR).
  Future<RustpushRegistrationStatus> registerPhoneSms({
    required String phoneNumber,
    required String relayHost,
    required String relayCode,
    String? beeperToken,
    required String pushTokenHex,
    required List<String> signaturesB64,
  });

  /// Completes SMS-less carrier-entitlement Phone Number Registration (PNR).
  Future<RustpushRegistrationStatus> registerPhoneSmsless({
    required String phoneNumber,
    required String signatureB64,
    required String entitlementsHost,
    required String relayHost,
    required String relayCode,
    String? beeperToken,
  });

  Future<RustpushRegistrationStatus> getRegistrationStatus();

  Future<RpSendResult> sendText({
    required String chatGuid,
    required String tempGuid,
    required List<String> participants,
    required String text,
    String? groupName,
    String? subject,
    String? effectId,
    String? replyToGuid,
    int? replyToPartIndex,
  });

  Future<RpSendResult> sendAttachments({
    required String chatGuid,
    required String tempGuid,
    required List<String> participants,
    required List<RpAttachmentPayload> attachments,
    String? groupName,
    String? subject,
    String? effectId,
    String? replyToGuid,
    int? replyToPartIndex,
  });

  Future<RpSendResult> sendReaction({
    required String chatGuid,
    required List<String> participants,
    required String targetMessageGuid,
    required String targetMessageText,
    required int associatedMessageTypeCode,
    required int? tapbackUtf16Length,
    int? partIndex,
    String? emoji,
    String? groupName,
  });

  Future<RpSendResult> editMessage({
    required String chatGuid,
    required List<String> participants,
    required String messageGuid,
    required int partIndex,
    required String newText,
    String? groupName,
  });

  Future<RpSendResult> unsendMessage({
    required String chatGuid,
    required List<String> participants,
    required String messageGuid,
    required int partIndex,
    String? groupName,
  });

  Future<void> sendTyping({
    required String chatGuid,
    required List<String> participants,
    required bool isTyping,
    String? groupName,
  });

  Future<void> sendReadReceipt({
    required String chatGuid,
    required List<String> participants,
    String? messageGuid,
    bool markUnread = false,
  });

  Future<void> renameGroup({
    required String chatGuid,
    required List<String> participants,
    required String displayName,
  });

  Future<List<String>> changeParticipants({
    required String chatGuid,
    required List<String> newParticipants,
    required int groupVersion,
  });

  Future<RpHistoryPage> syncHistory({
    String? continuationToken,
    int limit = 100,
  });

  Future<Uint8List> downloadAttachment({
    required String attachmentGuid,
    String? mmcsTokenJson,
  });

  Future<RustpushLoopbackResult> loopbackSelfTest({
    required String targetHandle,
  });
}
