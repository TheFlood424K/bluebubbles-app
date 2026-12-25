import 'dart:async';
import 'dart:typed_data';

import 'package:bluebubbles/services/transport/account_engine_config.dart';
import 'package:bluebubbles/services/transport/rustpush_bridge_client.dart';
import 'package:bluebubbles/src/rust/api/engine.dart' as frb_engine;
import 'package:bluebubbles/src/rust/api/relay.dart' as frb_relay;
import 'package:bluebubbles/src/rust/api/types.dart' as frb_types;
import 'package:bluebubbles/src/rust/frb_generated.dart' as frb_gen;
import 'package:bluebubbles/utils/logger/logger.dart';
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';

/// Production [RustpushBridgeClient] backed by the generated
/// `flutter_rust_bridge` bindings for `unitedbubbles_rustpush` (`rust/`).
///
/// If the native shared library (`libunitedbubbles_rustpush.so`) is absent —
/// for example during host unit tests or a build made without `cargo-ndk` —
/// [isNativeAvailable] stays `false` and callers degrade gracefully.
class NativeRustpushBridgeClient implements RustpushBridgeClient {
  NativeRustpushBridgeClient();

  static const String _tag = 'NativeRustpushBridge';

  final StreamController<RustpushEvent> _events = StreamController<RustpushEvent>.broadcast();
  StreamSubscription<frb_types.RpEvent>? _frbSub;
  bool _initialized = false;
  bool _available = false;

  @override
  bool get isNativeAvailable => _available;

  @override
  Stream<RustpushEvent> get events => _events.stream;

  Future<bool> _ensureLoaded() async {
    if (_initialized) return _available;
    _initialized = true;
    try {
      await frb_gen.RustLib.init(
        externalLibrary: ExternalLibrary.open('libunitedbubbles_rustpush.so'),
      );
      _available = true;
    } catch (e) {
      _available = false;
      Logger.warn('libunitedbubbles_rustpush.so not loaded: $e', tag: _tag);
    }
    return _available;
  }

  @override
  Future<void> init({
    required String stateDir,
    required AccountEngineConfig config,
  }) async {
    if (!await _ensureLoaded()) return;
    await frb_engine.rpInit(
      config: frb_types.RpSessionConfig(
        accountId: config.accountId,
        stateDir: stateDir,
        relayHost: config.relayHost,
        relayCode: config.relayCode,
        beeperToken: config.beeperToken,
        appleId: config.appleId,
      ),
    );
    _frbSub ??= frb_engine.rpEventStream().listen(
      (ev) {
        final mapped = _mapEvent(ev);
        if (mapped != null) _events.add(mapped);
      },
      onError: (Object e, StackTrace s) {
        Logger.error('FRB event stream error', error: e, trace: s, tag: _tag);
      },
    );
  }

  @override
  Future<void> shutdown() async {
    await _frbSub?.cancel();
    _frbSub = null;
    if (!_available) return;
    await frb_engine.rpShutdown();
  }

  @override
  Future<void> connect() async {
    if (!await _ensureLoaded()) {
      throw StateError('libunitedbubbles_rustpush.so is not loaded');
    }
    await frb_engine.rpConnect();
  }

  @override
  Future<void> disconnect() async {
    if (!_available) return;
    await frb_engine.rpDisconnect();
  }

  @override
  Future<RelayVersionInfo> probeRelay({
    required String host,
    required String code,
    String? beeperToken,
  }) async {
    if (!await _ensureLoaded()) {
      throw StateError('libunitedbubbles_rustpush.so is not loaded');
    }
    final info = await frb_relay.rpProbeRelay(
      host: host,
      code: code,
      beeperToken: beeperToken,
    );
    return RelayVersionInfo(
      softwareBuildId: info.softwareBuildId,
      softwareName: info.softwareName,
      softwareVersion: info.softwareVersion,
      serialNumber: info.serialNumber,
      hardwareVersion: info.hardwareVersion,
      uniqueDeviceId: info.uniqueDeviceId,
    );
  }

  @override
  Future<RustpushRegistrationStatus> registerWithRelay({
    required String appleId,
    required String password,
    required String relayHost,
    required String relayCode,
    String? beeperToken,
    String? twoFactorCode,
  }) async {
    if (!await _ensureLoaded()) {
      throw StateError('libunitedbubbles_rustpush.so is not loaded');
    }
    final status = await frb_engine.rpRegisterWithRelay(
      appleId: appleId,
      password: password,
      relayHost: relayHost,
      relayCode: relayCode,
      beeperToken: beeperToken,
      twoFactorCode: twoFactorCode,
    );
    return _mapStatus(status);
  }

  @override
  Future<RustpushAuthOutcome> beginAppleIdRegistration({
    required String appleId,
    required String password,
    required String relayHost,
    required String relayCode,
    String? beeperToken,
    String? twoFactorCode,
  }) async {
    if (!await _ensureLoaded()) {
      throw StateError('libunitedbubbles_rustpush.so is not loaded');
    }
    final outcome = await frb_engine.rpBeginAppleIdRegistration(
      appleId: appleId,
      password: password,
      relayHost: relayHost,
      relayCode: relayCode,
      beeperToken: beeperToken,
      twoFactorCode: twoFactorCode,
    );
    return _mapAuthOutcome(outcome);
  }

  @override
  Future<RustpushAuthOutcome> submitTwoFactorCode({required String code}) async {
    if (!await _ensureLoaded()) {
      throw StateError('libunitedbubbles_rustpush.so is not loaded');
    }
    final outcome = await frb_engine.rpSubmit2FaCode(code: code);
    return _mapAuthOutcome(outcome);
  }

  @override
  Future<SmsGatewayInfo> getSmsGateway({required String mccmnc}) async {
    if (!await _ensureLoaded()) {
      throw StateError('libunitedbubbles_rustpush.so is not loaded');
    }
    final info = await frb_engine.rpGetSmsGateway(mccmnc: mccmnc);
    return SmsGatewayInfo(mccmnc: info.mccmnc, gateway: info.gateway);
  }

  @override
  Future<String> getPushTokenHex({
    required String relayHost,
    required String relayCode,
    String? beeperToken,
  }) async {
    if (!await _ensureLoaded()) {
      throw StateError('libunitedbubbles_rustpush.so is not loaded');
    }
    return frb_engine.rpGetPushTokenHex(
      relayHost: relayHost,
      relayCode: relayCode,
      beeperToken: beeperToken,
    );
  }

  @override
  Future<RustpushRegistrationStatus> registerPhoneSms({
    required String phoneNumber,
    required String relayHost,
    required String relayCode,
    String? beeperToken,
    required String pushTokenHex,
    required List<String> signaturesB64,
  }) async {
    if (!await _ensureLoaded()) {
      throw StateError('libunitedbubbles_rustpush.so is not loaded');
    }
    final status = await frb_engine.rpRegisterPhoneSms(
      req: frb_types.RpPnrSmsRequest(
        phoneNumber: phoneNumber,
        relayHost: relayHost,
        relayCode: relayCode,
        beeperToken: beeperToken,
        pushTokenHex: pushTokenHex,
        signaturesB64: signaturesB64,
      ),
    );
    return _mapStatus(status);
  }

  @override
  Future<RustpushRegistrationStatus> registerPhoneSmsless({
    required String phoneNumber,
    required String signatureB64,
    required String entitlementsHost,
    required String relayHost,
    required String relayCode,
    String? beeperToken,
  }) async {
    if (!await _ensureLoaded()) {
      throw StateError('libunitedbubbles_rustpush.so is not loaded');
    }
    final status = await frb_engine.rpRegisterPhoneSmsless(
      req: frb_types.RpPnrSmslessRequest(
        phoneNumber: phoneNumber,
        signatureB64: signatureB64,
        entitlementsHost: entitlementsHost,
        relayHost: relayHost,
        relayCode: relayCode,
        beeperToken: beeperToken,
      ),
    );
    return _mapStatus(status);
  }

  RustpushAuthOutcome _mapAuthOutcome(frb_types.RpAuthOutcome o) => RustpushAuthOutcome(
        status: o.status,
        message: o.message,
        extraStepUrl: o.extraStepUrl,
        registrationStatus: o.registrationStatus == null ? null : _mapStatus(o.registrationStatus!),
      );

  @override
  Future<RustpushRegistrationStatus> getRegistrationStatus() async {
    if (!await _ensureLoaded()) {
      return const RustpushRegistrationStatus(isRegistered: false, handles: []);
    }
    final status = await frb_engine.rpGetRegistrationStatus();
    return _mapStatus(status);
  }

  @override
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
  }) async {
    final res = await frb_engine.rpSendText(
      chatGuid: chatGuid,
      tempGuid: tempGuid,
      participants: participants,
      text: text,
      groupName: groupName,
      subject: subject,
      effectId: effectId,
      replyToGuid: replyToGuid,
      replyToPartIndex: replyToPartIndex,
    );
    return _mapSendResult(res);
  }

  @override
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
  }) async {
    final res = await frb_engine.rpSendAttachments(
      chatGuid: chatGuid,
      tempGuid: tempGuid,
      participants: participants,
      attachments: attachments
          .map(
            (a) => frb_types.RpAttachmentInput(
              guid: a.guid,
              filePath: a.filePath,
              fileName: a.fileName,
              mimeType: a.mimeType,
              uti: a.uti,
              isAudioMessage: a.isAudioMessage,
            ),
          )
          .toList(growable: false),
      groupName: groupName,
      subject: subject,
      effectId: effectId,
      replyToGuid: replyToGuid,
      replyToPartIndex: replyToPartIndex,
    );
    return _mapSendResult(res);
  }

  @override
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
  }) async {
    final res = await frb_engine.rpSendReaction(
      chatGuid: chatGuid,
      participants: participants,
      targetMessageGuid: targetMessageGuid,
      targetMessageText: targetMessageText,
      associatedMessageTypeCode: associatedMessageTypeCode,
      partIndex: partIndex,
      emoji: emoji,
      groupName: groupName,
    );
    return _mapSendResult(res);
  }

  @override
  Future<RpSendResult> editMessage({
    required String chatGuid,
    required List<String> participants,
    required String messageGuid,
    required int partIndex,
    required String newText,
    String? groupName,
  }) async {
    final res = await frb_engine.rpEditMessage(
      chatGuid: chatGuid,
      participants: participants,
      messageGuid: messageGuid,
      partIndex: partIndex,
      newText: newText,
      groupName: groupName,
    );
    return _mapSendResult(res);
  }

  @override
  Future<RpSendResult> unsendMessage({
    required String chatGuid,
    required List<String> participants,
    required String messageGuid,
    required int partIndex,
    String? groupName,
  }) async {
    final res = await frb_engine.rpUnsendMessage(
      chatGuid: chatGuid,
      participants: participants,
      messageGuid: messageGuid,
      partIndex: partIndex,
      groupName: groupName,
    );
    return _mapSendResult(res);
  }

  @override
  Future<void> sendTyping({
    required String chatGuid,
    required List<String> participants,
    required bool isTyping,
    String? groupName,
  }) =>
      frb_engine.rpSendTyping(
        participants: participants,
        isTyping: isTyping,
        groupName: groupName,
      );

  @override
  Future<void> sendReadReceipt({
    required String chatGuid,
    required List<String> participants,
    String? messageGuid,
    bool markUnread = false,
  }) =>
      frb_engine.rpSendReadReceipt(
        participants: participants,
        messageGuid: messageGuid,
        markUnread: markUnread,
      );

  @override
  Future<void> renameGroup({
    required String chatGuid,
    required List<String> participants,
    required String displayName,
  }) =>
      frb_engine.rpRenameGroup(
        participants: participants,
        displayName: displayName,
      );

  @override
  Future<List<String>> changeParticipants({
    required String chatGuid,
    required List<String> newParticipants,
    required int groupVersion,
  }) =>
      frb_engine.rpChangeParticipants(
        newParticipants: newParticipants,
        groupVersion: BigInt.from(groupVersion),
      );

  @override
  Future<RpHistoryPage> syncHistory({
    String? continuationToken,
    int limit = 100,
  }) async {
    final page = await frb_engine.rpSyncHistory(
      continuationToken: continuationToken,
      limit: limit,
    );
    return RpHistoryPage(
      chats: page.chats
          .map(
            (g) => RpGroupEvent(
              chatGuid: g.chatGuid,
              participants: g.participants,
              groupName: g.groupName,
              iconChanged: g.iconChanged,
            ),
          )
          .toList(growable: false),
      messages: page.messages.map(_mapMessage).toList(growable: false),
      nextContinuationToken: page.nextContinuationToken,
      hasMore: page.hasMore,
    );
  }

  @override
  Future<Uint8List> downloadAttachment({
    required String attachmentGuid,
    String? mmcsTokenJson,
  }) =>
      frb_engine.rpDownloadAttachment(
        attachmentGuid: attachmentGuid,
        mmcsTokenJson: mmcsTokenJson,
      );

  @override
  Future<RustpushLoopbackResult> loopbackSelfTest({
    required String targetHandle,
  }) async {
    final res = await frb_engine.rpLoopbackSelfTest(targetHandle: targetHandle);
    return RustpushLoopbackResult(
      ok: res.ok,
      messageGuid: res.messageGuid,
      roundTripMs: res.roundTripMs.toInt(),
      detail: res.detail,
    );
  }

  RustpushRegistrationStatus _mapStatus(frb_types.RpRegistrationStatus s) => RustpushRegistrationStatus(
        isRegistered: s.isRegistered,
        handles: s.handles,
        appleId: s.appleId,
        relayHost: s.relayHost,
        certNotBeforeMs: s.certNotBeforeMs?.toInt(),
        certNotAfterMs: s.certNotAfterMs?.toInt(),
        keyCreatedAtMs: s.keyCreatedAtMs?.toInt(),
        lastRegistrationAtMs: s.lastRegistrationAtMs?.toInt(),
        apsConnected: s.apsConnected,
      );

  RpSendResult _mapSendResult(frb_types.RpSendResult r) => RpSendResult(
        guid: r.guid,
        chatGuid: r.chatGuid,
        timestampMs: r.timestampMs.toInt(),
        text: r.text,
        subject: r.subject,
        replyToGuid: r.replyToGuid,
        replyToPartIndex: r.replyToPartIndex,
        effectId: r.effectId,
        associatedMessageGuid: r.associatedMessageGuid,
        associatedMessageType: r.associatedMessageType,
        associatedMessageEmoji: r.associatedMessageEmoji,
        errorCode: r.errorCode,
      );

  RpMessageEvent _mapMessage(frb_types.RpMessagePayload m) => RpMessageEvent(
        guid: m.guid,
        chatGuid: m.chatGuid,
        participants: m.participants,
        groupName: m.groupName,
        sender: m.sender,
        isFromMe: m.isFromMe,
        timestampMs: m.timestampMs.toInt(),
        text: m.text,
        subject: m.subject,
        replyToGuid: m.replyToGuid,
        replyToPartIndex: m.replyToPartIndex,
        effectId: m.effectId,
        associatedMessageGuid: m.associatedMessageGuid,
        associatedMessageType: m.associatedMessageType,
        associatedMessageEmoji: m.associatedMessageEmoji,
        isEdit: m.isEdit,
        isUnsend: m.isUnsend,
        editPart: m.editPart.toInt(),
        attachments: m.attachments
            .map(
              (a) => RpIncomingAttachment(
                guid: a.guid,
                fileName: a.fileName,
                mimeType: a.mimeType,
                totalBytes: a.totalBytes.toInt(),
                uti: a.uti,
                mmcsTokenJson: a.mmcsTokenJson,
              ),
            )
            .toList(growable: false),
      );

  RustpushEvent? _mapEvent(frb_types.RpEvent ev) => switch (ev.kind) {
        frb_types.RpEventKind.message => ev.message == null ? null : _mapMessage(ev.message!),
        frb_types.RpEventKind.receipt => ev.receipt == null
            ? null
            : RpReceiptEvent(
                chatGuid: ev.receipt!.chatGuid,
                messageGuid: ev.receipt!.messageGuid,
                isRead: ev.receipt!.isRead,
                isDelivered: ev.receipt!.isDelivered,
                timestampMs: ev.receipt!.timestampMs.toInt(),
              ),
        frb_types.RpEventKind.typing => ev.typing == null
            ? null
            : RpTypingEvent(
                chatGuid: ev.typing!.chatGuid,
                isTyping: ev.typing!.isTyping,
              ),
        frb_types.RpEventKind.group => ev.group == null
            ? null
            : RpGroupEvent(
                chatGuid: ev.group!.chatGuid,
                participants: ev.group!.participants,
                groupName: ev.group!.groupName,
                iconChanged: ev.group!.iconChanged,
              ),
        frb_types.RpEventKind.connection => ev.connection == null
            ? null
            : RpConnectionEvent(
                connected: ev.connection!.connected,
                reconnecting: ev.connection!.reconnecting,
                error: ev.connection!.error,
              ),
      };
}

/// Default production bridge factory used by `StartupTasks` and `EngineSettingsPanel`.
RustpushBridgeClient createDefaultRustpushBridge() => NativeRustpushBridgeClient();
