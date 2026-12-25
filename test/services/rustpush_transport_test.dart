import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:bluebubbles/services/transport/account_engine_config.dart';
import 'package:bluebubbles/services/transport/engine_diagnostics.dart';
import 'package:bluebubbles/services/transport/messaging_transport.dart';
import 'package:bluebubbles/services/transport/rustpush_bridge_client.dart';
import 'package:bluebubbles/services/transport/rustpush_transport.dart';
import 'package:bluebubbles/services/transport/tapback_span.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';

class _FakeRustpushBridge implements RustpushBridgeClient {
  _FakeRustpushBridge();

  final bool available = true;
  final StreamController<RustpushEvent> controller = StreamController<RustpushEvent>.broadcast();
  final List<String> calls = [];
  int? lastTapbackUtf16Length;
  int? lastAssociatedTypeCode;
  String? lastEmoji;
  String? lastEditedText;
  String? lastUnsentGuid;
  bool? lastTyping;
  bool? lastMarkUnread;
  String? lastRenamedGroup;
  List<String> lastParticipants = const [];
  RustpushRegistrationStatus registrationStatus = const RustpushRegistrationStatus(
    isRegistered: true,
    handles: ['mailto:spare@example.com'],
    relayHost: 'https://relay.example.com',
  );

  @override
  bool get isNativeAvailable => available;

  @override
  Stream<RustpushEvent> get events => controller.stream;

  @override
  Future<void> init({required String stateDir, required AccountEngineConfig config}) async {
    calls.add('init');
  }

  @override
  Future<void> shutdown() async {
    calls.add('shutdown');
  }

  @override
  Future<void> connect() async {
    calls.add('connect');
    controller.add(const RpConnectionEvent(connected: true));
  }

  @override
  Future<void> disconnect() async {
    calls.add('disconnect');
    controller.add(const RpConnectionEvent(connected: false));
  }

  @override
  Future<RelayVersionInfo> probeRelay({
    required String host,
    required String code,
    String? beeperToken,
  }) async {
    calls.add('probeRelay');
    return const RelayVersionInfo(
      softwareBuildId: '21G93',
      softwareName: 'iPhone OS',
      softwareVersion: '17.6.1',
      serialNumber: 'TESTSERIAL',
      hardwareVersion: 'iPhone14,2',
      uniqueDeviceId: 'TEST-UDID',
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
    calls.add('registerWithRelay');
    return registrationStatus;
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
    calls.add('beginAppleIdRegistration:$appleId');
    return RustpushAuthOutcome(
      status: twoFactorCode == null || twoFactorCode.isEmpty ? 'needs_2fa' : 'registered',
      message: twoFactorCode == null || twoFactorCode.isEmpty ? 'Enter 2FA code' : 'Registered',
      registrationStatus: twoFactorCode == null || twoFactorCode.isEmpty ? null : registrationStatus,
    );
  }

  @override
  Future<RustpushAuthOutcome> submitTwoFactorCode({required String code}) async {
    calls.add('submitTwoFactorCode:$code');
    return RustpushAuthOutcome(
      status: 'registered',
      message: 'Registered',
      registrationStatus: registrationStatus,
    );
  }

  @override
  Future<SmsGatewayInfo> getSmsGateway({required String mccmnc}) async {
    calls.add('getSmsGateway:$mccmnc');
    return SmsGatewayInfo(mccmnc: mccmnc, gateway: '28818773');
  }

  @override
  Future<String> getPushTokenHex({
    required String relayHost,
    required String relayCode,
    String? beeperToken,
  }) async {
    calls.add('getPushTokenHex');
    return '00112233445566778899AABBCCDDEEFF';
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
    calls.add('registerPhoneSms:$phoneNumber');
    return RustpushRegistrationStatus(
      isRegistered: true,
      handles: ['tel:$phoneNumber'],
      relayHost: relayHost,
    );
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
    calls.add('registerPhoneSmsless:$phoneNumber');
    return RustpushRegistrationStatus(
      isRegistered: true,
      handles: ['tel:$phoneNumber'],
      relayHost: relayHost,
    );
  }

  @override
  Future<RustpushRegistrationStatus> getRegistrationStatus() async => registrationStatus;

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
    calls.add('sendText:$text');
    return RpSendResult(
      guid: tempGuid,
      chatGuid: chatGuid,
      timestampMs: 1700000000000,
      text: text,
      subject: subject,
      effectId: effectId,
      replyToGuid: replyToGuid,
      replyToPartIndex: replyToPartIndex,
    );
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
    calls.add('sendAttachments:${attachments.length}');
    return RpSendResult(guid: tempGuid, chatGuid: chatGuid, timestampMs: 1700000000001);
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
    calls.add('sendReaction:$associatedMessageTypeCode');
    lastTapbackUtf16Length = tapbackUtf16Length;
    lastAssociatedTypeCode = associatedMessageTypeCode;
    lastEmoji = emoji;
    return RpSendResult(
      guid: 'REACT-GUID',
      chatGuid: chatGuid,
      timestampMs: 1700000000002,
      associatedMessageGuid: targetMessageGuid,
      associatedMessageType: associatedMessageTypeCode.toString(),
      associatedMessageEmoji: emoji,
    );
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
    calls.add('editMessage:$messageGuid');
    lastEditedText = newText;
    return RpSendResult(guid: messageGuid, chatGuid: chatGuid, timestampMs: 1700000000003, text: newText);
  }

  @override
  Future<RpSendResult> unsendMessage({
    required String chatGuid,
    required List<String> participants,
    required String messageGuid,
    required int partIndex,
    String? groupName,
  }) async {
    calls.add('unsendMessage:$messageGuid');
    lastUnsentGuid = messageGuid;
    return RpSendResult(guid: messageGuid, chatGuid: chatGuid, timestampMs: 1700000000004);
  }

  @override
  Future<void> sendTyping({
    required String chatGuid,
    required List<String> participants,
    required bool isTyping,
    String? groupName,
  }) async {
    calls.add('sendTyping:$isTyping');
    lastTyping = isTyping;
  }

  @override
  Future<void> sendReadReceipt({
    required String chatGuid,
    required List<String> participants,
    String? messageGuid,
    bool markUnread = false,
  }) async {
    calls.add('sendReadReceipt:$markUnread');
    lastMarkUnread = markUnread;
  }

  @override
  Future<void> renameGroup({
    required String chatGuid,
    required List<String> participants,
    required String displayName,
  }) async {
    calls.add('renameGroup:$displayName');
    lastRenamedGroup = displayName;
  }

  @override
  Future<List<String>> changeParticipants({
    required String chatGuid,
    required List<String> newParticipants,
    required int groupVersion,
  }) async {
    calls.add('changeParticipants:$groupVersion');
    lastParticipants = List<String>.from(newParticipants);
    return newParticipants;
  }

  @override
  Future<RpHistoryPage> syncHistory({String? continuationToken, int limit = 100}) async {
    calls.add('syncHistory');
    return const RpHistoryPage(
      chats: [
        RpGroupEvent(
          chatGuid: 'iMessage;+;grp-1',
          participants: ['+15550001', '+15550002'],
          groupName: 'Test Group',
          iconChanged: false,
        ),
      ],
      messages: [
        RpMessageEvent(
          guid: 'HIST-1',
          chatGuid: 'iMessage;+;grp-1',
          participants: ['+15550001', '+15550002'],
          sender: '+15550001',
          isFromMe: false,
          timestampMs: 1700000001000,
          text: 'hello from cloudkit',
        ),
      ],
      nextContinuationToken: null,
      hasMore: false,
    );
  }

  @override
  Future<Uint8List> downloadAttachment({required String attachmentGuid, String? mmcsTokenJson}) async {
    return Uint8List.fromList([1, 2, 3]);
  }

  @override
  Future<RustpushLoopbackResult> loopbackSelfTest({required String targetHandle}) async {
    return RustpushLoopbackResult(
      ok: true,
      messageGuid: 'LOOPBACK-1',
      roundTripMs: 42,
      detail: 'Submitted to $targetHandle',
    );
  }

  Future<void> dispose() => controller.close();
}

class _StubHttpAdapter implements HttpClientAdapter {
  _StubHttpAdapter(this.statusCode, this.body);

  final int statusCode;
  final Map<String, dynamic> body;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    return ResponseBody.fromString(
      jsonEncode(body),
      statusCode,
      headers: {
        Headers.contentTypeHeader: [Headers.jsonContentType],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

void main() {
  group('UTF-16 tapback span calculation', () {
    test('whole-message tapback reports isWholeMessage and null length', () {
      final span = calculateTapbackSpan('hello 👍');
      expect(span.isWholeMessage, isTrue);
      expect(span.length, isNull);
      expect(span.location, 0);
      expect(span.formatAssociatedKey('MSG-1'), 'MSG-1');
    });

    test('part-targeted tapback counts UTF-16 code units with min 1', () {
      expect(calculateTapbackSpan('', partIndex: 0).length, 1);
      expect(calculateTapbackSpan('hello', partIndex: 0).length, 5);
      // Surrogate pair emoji: 👍 = 2 UTF-16 code units
      expect(calculateTapbackSpan('👍', partIndex: 0).length, 2);
      // Mixed ASCII + emoji: "hi 👍!" = 2 + 1 + 2 + 1 = 6
      expect(calculateTapbackSpan('hi 👍!', partIndex: 1).length, 6);
      expect(calculateTapbackSpan('hi', partIndex: 2).formatAssociatedKey('MSG-1', partIndex: 2), 'p:2/MSG-1');
    });

    test('reaction command encoding and decoding round-trip', () {
      expect(reactionToTapbackCommand('love')?.code, 2000);
      expect(reactionToTapbackCommand('-like')?.code, 3001);
      expect(reactionToTapbackCommand('emoji', emoji: '🔥')?.code, 2006);
      expect(reactionToTapbackCommand('emoji'), isNull);
      expect(tapbackCommandToReaction(2000), 'love');
      expect(tapbackCommandToReaction(3001), '-like');
      expect(tapbackCommandToReaction(2006), 'emoji');
      expect(tapbackCommandToReaction(9999), isNull);
    });
  });

  group('AccountEngineConfig', () {
    test('serializes and tracks 90-day key age window', () {
      final now = DateTime.utc(2026, 12, 24);
      final created = now.subtract(const Duration(days: 72)).millisecondsSinceEpoch;
      final config = AccountEngineConfig(
        accountId: 'spare-1',
        displayName: 'Spare iMessage',
        engine: TransportEngineKind.rustpush,
        relayHost: 'https://relay.example.com',
        relayCode: 'abc123',
        appleId: 'spare@example.com',
        isRegistered: true,
        handles: const ['mailto:spare@example.com'],
        keyCreatedAtMs: created,
      );
      final decoded = AccountEngineConfig.fromJson(config.toJson());
      expect(decoded.accountId, 'spare-1');
      expect(decoded.engine, TransportEngineKind.rustpush);
      expect(decoded.relayHost, 'https://relay.example.com');
      expect(decoded.keyAgeDays(now: now), 72);
      expect(decoded.daysUntilResign(now: now), 18);
    });
  });

  group('RustpushTransport', () {
    late _FakeRustpushBridge bridge;
    late RustpushTransport transport;

    setUp(() async {
      bridge = _FakeRustpushBridge();
      transport = RustpushTransport(
        bridge: bridge,
        account: const AccountEngineConfig(
          accountId: 'test',
          displayName: 'Test',
          engine: TransportEngineKind.rustpush,
          isRegistered: true,
          handles: ['mailto:spare@example.com'],
        ),
        stateDir: '/tmp/ub_rp_test',
      );
      await transport.init();
    });

    tearDown(() async {
      transport.dispose();
      await bridge.dispose();
    });

    test('sets direct-engine capabilities and null serverSupport', () {
      expect(transport.engineId, 'rustpush');
      expect(transport.serverSupport, isNull);
      expect(transport.capabilities.supportsReactions, isTrue);
      expect(transport.capabilities.supportsEmojiTapbacks, isTrue);
      expect(transport.capabilities.supportsEdits, isTrue);
      expect(transport.capabilities.supportsUnsend, isTrue);
      expect(transport.capabilities.supportsReplies, isTrue);
      expect(transport.capabilities.supportsGroupManagement, isTrue);
      expect(transport.capabilities.supportsMacOSServerFeatures, isFalse);
      expect(transport.capabilities.supportsRowIdSync, isFalse);
    });

    test('forwards parity operations with exact UTF-16 tapback span', () async {
      await transport.connect();
      expect(transport.connectionState, TransportConnectionState.connected);

      await transport.sendText(
        chatGuid: 'iMessage;-;+15551234',
        tempGuid: 'TMP-1',
        text: 'hello',
        replyToGuid: 'ORIG-1',
        replyToPartIndex: 0,
      );
      await transport.sendReaction(
        chatGuid: 'iMessage;-;+15551234',
        targetMessageGuid: 'ORIG-1',
        targetMessageText: 'hi 👍!',
        reaction: 'emoji',
        partIndex: 0,
        emoji: '🔥',
      );
      expect(bridge.lastAssociatedTypeCode, 2006);
      expect(bridge.lastTapbackUtf16Length, 6);
      expect(bridge.lastEmoji, '🔥');

      await transport.editMessage(
        messageGuid: 'ORIG-1',
        partIndex: 0,
        newText: 'edited',
        backwardsCompatText: 'Edited to “edited”',
      );
      expect(bridge.lastEditedText, 'edited');

      await transport.unsendMessage(messageGuid: 'ORIG-1', partIndex: 0);
      expect(bridge.lastUnsentGuid, 'ORIG-1');

      await transport.startTyping(chatGuid: 'iMessage;-;+15551234');
      expect(bridge.lastTyping, isTrue);

      await transport.markChatUnread(chatGuid: 'iMessage;-;+15551234');
      expect(bridge.lastMarkUnread, isTrue);

      await transport.setGroupName(chatGuid: 'iMessage;+;grp-1', displayName: 'New Name');
      expect(bridge.lastRenamedGroup, 'New Name');

      final chat = await transport.addParticipant(chatGuid: 'iMessage;+;grp-1', address: '+15559999');
      expect(chat?.participants.map((p) => p.address), contains('+15559999'));

      final historyChats = await transport.fetchChats();
      expect(historyChats.items.single.displayName, 'Test Group');
      final historyMsgs = await transport.fetchChatMessages(chatGuid: 'iMessage;+;grp-1');
      expect(historyMsgs.items.single.message.text, 'hello from cloudkit');
    });

    test('maps incoming bridge events to typed TransportEvents', () async {
      final received = <TransportEvent>[];
      final sub = transport.events.listen(received.add);

      bridge.controller.add(
        const RpMessageEvent(
          guid: 'MSG-IN-1',
          chatGuid: 'iMessage;-;+15551234',
          participants: ['+15551234'],
          sender: '+15551234',
          isFromMe: false,
          timestampMs: 1700000000000,
          text: 'incoming text',
        ),
      );
      bridge.controller.add(
        const RpMessageEvent(
          guid: 'MSG-IN-1',
          chatGuid: 'iMessage;-;+15551234',
          participants: ['+15551234'],
          sender: '+15551234',
          isFromMe: false,
          timestampMs: 1700000000010,
          text: 'edited text',
          isEdit: true,
        ),
      );
      bridge.controller.add(const RpTypingEvent(chatGuid: 'iMessage;-;+15551234', isTyping: true));
      bridge.controller.add(
        const RpReceiptEvent(
          chatGuid: 'iMessage;-;+15551234',
          messageGuid: 'MSG-1',
          isRead: true,
          isDelivered: true,
          timestampMs: 1700000000020,
        ),
      );
      bridge.controller.add(
        const RpGroupEvent(
          chatGuid: 'iMessage;+;grp-1',
          participants: ['+15551111', '+15552222'],
          groupName: 'Renamed',
        ),
      );
      await Future<void>.delayed(Duration.zero);
      await sub.cancel();

      expect(received[0], isA<MessageReceivedEvent>());
      expect((received[0] as MessageReceivedEvent).message.text, 'incoming text');
      expect(received[1], isA<MessageUpdatedEvent>());
      expect((received[1] as MessageUpdatedEvent).message.text, 'edited text');
      expect(received[2], isA<TypingIndicatorEvent>());
      expect(received[3], isA<ChatReadStatusChangedEvent>());
      expect(received[4], isA<GroupUpdatedEvent>());
    });

    test('supports interactive 2FA and SMS/SMS-less PNR bridge flows', () async {
      final initial = await bridge.beginAppleIdRegistration(
        appleId: 'spare@example.com',
        password: 'pw',
        relayHost: 'https://registration-relay.beeper.com',
        relayCode: 'AAAA-BBBB-CCCC-DDDD',
      );
      expect(initial.needsTwoFactor, isTrue);

      final verified = await bridge.submitTwoFactorCode(code: '123456');
      expect(verified.isRegistered, isTrue);

      final gw = await bridge.getSmsGateway(mccmnc: '310260');
      expect(gw.gateway, '28818773');

      final tokenHex = await bridge.getPushTokenHex(
        relayHost: 'https://registration-relay.beeper.com',
        relayCode: 'AAAA-BBBB-CCCC-DDDD',
      );
      expect(tokenHex, isNotEmpty);

      final smsStatus = await bridge.registerPhoneSms(
        phoneNumber: '+15551234567',
        relayHost: 'https://registration-relay.beeper.com',
        relayCode: 'AAAA-BBBB-CCCC-DDDD',
        pushTokenHex: tokenHex,
        signaturesB64: const ['AAAA'],
      );
      expect(smsStatus.handles, contains('tel:+15551234567'));

      final smslessStatus = await bridge.registerPhoneSmsless(
        phoneNumber: '+15557654321',
        signatureB64: 'BBBB',
        entitlementsHost: 'https://entitlements.example.com',
        relayHost: 'https://registration-relay.beeper.com',
        relayCode: 'AAAA-BBBB-CCCC-DDDD',
      );
      expect(smslessStatus.handles, contains('tel:+15557654321'));
    });
  });

  group('EngineDiagnosticsRunner', () {
    test('reports pass/warn/fail accurately for key age and relay probe', () async {
      final now = DateTime.utc(2026, 12, 24);
      final dio = Dio()
        ..httpClientAdapter = _StubHttpAdapter(200, {
          'versions': {
            'software_build_id': '21G93',
            'software_name': 'iPhone OS',
            'software_version': '17.6.1',
            'serial_number': 'SN',
            'hardware_version': 'iPhone14,2',
            'unique_device_id': 'UDID',
          },
        });
      final runner = EngineDiagnosticsRunner(dio: dio, clock: () => now);

      final warnAccount = AccountEngineConfig(
        accountId: 'rp-1',
        displayName: 'Spare',
        engine: TransportEngineKind.rustpush,
        relayHost: 'https://relay.example.com',
        relayCode: 'code123',
        isRegistered: true,
        handles: const ['mailto:spare@example.com'],
        keyCreatedAtMs: now.subtract(const Duration(days: 75)).millisecondsSinceEpoch,
      );

      final results = await runner.runChecks(
        account: warnAccount,
        connectionState: TransportConnectionState.connected,
        nativeBridgeLoaded: true,
      );

      DiagnosticCheckResult find(String id) => results.firstWhere((r) => r.id == id);
      expect(find('native_bridge').status, DiagnosticStatus.pass);
      expect(find('registration').status, DiagnosticStatus.pass);
      expect(find('relay_signer').status, DiagnosticStatus.pass);
      expect(find('key_age').status, DiagnosticStatus.warn);
      expect(find('connection').status, DiagnosticStatus.pass);

      final expiredAccount = warnAccount.copyWith(
        keyCreatedAtMs: now.subtract(const Duration(days: 95)).millisecondsSinceEpoch,
      );
      final expiredResults = await runner.runChecks(
        account: expiredAccount,
        connectionState: TransportConnectionState.disconnected,
        nativeBridgeLoaded: false,
      );
      expect(expiredResults.firstWhere((r) => r.id == 'key_age').status, DiagnosticStatus.fail);
      expect(expiredResults.firstWhere((r) => r.id == 'connection').status, DiagnosticStatus.fail);

      final formatted = EngineDiagnosticsRunner.formatReport(results, timestamp: now);
      expect(formatted, contains('[PASS] Relay Signer Status'));
      expect(formatted, contains('[WARN] Key Age (~90-day window)'));
    });

    test('skips rustpush-only checks on bluebubbles engine', () async {
      final runner = EngineDiagnosticsRunner();
      final results = await runner.runChecks(
        account: AccountEngineConfig.defaultAccount(),
        connectionState: TransportConnectionState.connected,
      );
      expect(results.firstWhere((r) => r.id == 'registration').status, DiagnosticStatus.skip);
      expect(results.firstWhere((r) => r.id == 'relay_signer').status, DiagnosticStatus.skip);
      expect(results.firstWhere((r) => r.id == 'key_age').status, DiagnosticStatus.skip);
    });
  });
}
