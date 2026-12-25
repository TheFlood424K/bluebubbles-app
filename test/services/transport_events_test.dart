import 'package:bluebubbles/services/transport/bluebubbles_transport.dart';
import 'package:bluebubbles/services/transport/messaging_transport.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('BlueBubblesTransport.ingestRawEvent', () {
    late BlueBubblesTransport transport;

    setUp(() {
      transport = BlueBubblesTransport();
    });

    tearDown(() {
      transport.dispose();
    });

    test('emits TypingIndicatorEvent for typing-indicator payload', () async {
      final future = transport.events.first;
      await transport.ingestRawEvent('typing-indicator', {'guid': 'iMessage;-;+15551234567', 'display': true});
      final event = await future;
      expect(event, isA<TypingIndicatorEvent>());
      final typed = event as TypingIndicatorEvent;
      expect(typed.chatGuid, 'iMessage;-;+15551234567');
      expect(typed.isTyping, isTrue);
    });

    test('emits ChatReadStatusChangedEvent for read receipt payload', () async {
      final future = transport.events.first;
      await transport.ingestRawEvent('chat-read-status-changed', {
        'chatGuid': 'iMessage;-;+15551234567',
        'read': true,
        'lastReadMessageTimestamp': 1700000000000,
      });
      final event = await future;
      expect(event, isA<ChatReadStatusChangedEvent>());
      final typed = event as ChatReadStatusChangedEvent;
      expect(typed.chatGuid, 'iMessage;-;+15551234567');
      expect(typed.isRead, isTrue);
      expect(typed.lastReadMessageTimestamp, 1700000000000);
    });

    test('emits AliasesRemovedEvent for removed aliases', () async {
      final future = transport.events.first;
      await transport.ingestRawEvent('imessage-aliases-removed', {
        'aliases': ['+15551234567', 'user@example.com'],
      });
      final event = await future;
      expect(event, isA<AliasesRemovedEvent>());
      expect((event as AliasesRemovedEvent).aliases, ['+15551234567', 'user@example.com']);
    });

    test('emits FindMyLocationEvent for new-findmy-location', () async {
      final future = transport.events.first;
      await transport.ingestRawEvent('new-findmy-location', {'handle': 'user@example.com'});
      final event = await future;
      expect(event, isA<FindMyLocationEvent>());
      expect((event as FindMyLocationEvent).data, {'handle': 'user@example.com'});
    });

    test('emits GroupIconChangedEvent for group-icon-changed', () async {
      final future = transport.events.first;
      await transport.ingestRawEvent('group-icon-changed', {
        'type': 'group-icon-changed',
        'data': {
          'chats': [
            {'guid': 'iMessage;+;chat123'}
          ],
        },
      });
      final event = await future;
      expect(event, isA<GroupIconChangedEvent>());
      expect((event as GroupIconChangedEvent).chatGuid, 'iMessage;+;chat123');
    });

    test('ignores chat-read-status-changed with non-bool read flag', () async {
      final emitted = <TransportEvent>[];
      final sub = transport.events.listen(emitted.add);
      await transport.ingestRawEvent('chat-read-status-changed', {'chatGuid': 'g', 'read': 'maybe'});
      await Future<void>.delayed(Duration.zero);
      await sub.cancel();
      expect(emitted, isEmpty);
    });
  });

  group('TransportCapabilities', () {
    test('none() disables every capability and obeys value equality', () {
      const a = TransportCapabilities.none();
      const b = TransportCapabilities();
      expect(a, equals(b));
      expect(a.hashCode, equals(b.hashCode));
      expect(a.supportsReadReceipts, isFalse);
      expect(a.supportsEdits, isFalse);
      expect(a.supportsUnsend, isFalse);
      expect(a.supportsEditOrUnsend, isFalse);
      expect(a.supportsMacOSServerFeatures, isFalse);
    });

    test('supportsEditOrUnsend is true when either edits or unsend is supported', () {
      const editsOnly = TransportCapabilities(supportsEdits: true);
      const unsendOnly = TransportCapabilities(supportsUnsend: true);
      expect(editsOnly.supportsEditOrUnsend, isTrue);
      expect(unsendOnly.supportsEditOrUnsend, isTrue);
      expect(editsOnly, isNot(equals(unsendOnly)));
    });
  });
}
