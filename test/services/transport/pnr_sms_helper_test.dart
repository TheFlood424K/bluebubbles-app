import 'dart:convert';
import 'dart:math';

import 'package:bluebubbles/services/transport/pnr_sms_helper.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('buildRegReqPayload', () {
    test('uppercases token and formats REG-REQ?v=3 payload', () {
      final payload = buildRegReqPayload(
        'deadbeef0102',
        requestId: '123456789',
      );
      expect(payload, 'REG-REQ?v=3;t=DEADBEEF0102;r=123456789');
    });

    test('strips whitespace inside push token', () {
      final payload = buildRegReqPayload(
        'aa bb cc dd',
        requestId: '987654321',
      );
      expect(payload, 'REG-REQ?v=3;t=AABBCCDD;r=987654321');
    });

    test('generates positive decimal request id when omitted', () {
      final payload = buildRegReqPayload('01020304');
      expect(payload, matches(RegExp(r'^REG-REQ\?v=3;t=01020304;r=\d{9,10}$')));
    });

    test('generatePnrRequestId produces deterministic decimal id for seeded Random', () {
      final id = generatePnrRequestId(random: Random(42));
      expect(int.parse(id), greaterThanOrEqualTo(100000000));
    });

    test('rejects invalid or odd-length hex token', () {
      expect(() => buildRegReqPayload(''), throwsFormatException);
      expect(() => buildRegReqPayload('abc'), throwsFormatException);
      expect(() => buildRegReqPayload('zzzz'), throwsFormatException);
    });
  });

  group('parseRegResp', () {
    test('parses clean REG-RESP hex signature into base64', () {
      const hexSig = '025D8D443FFFFFFFFF4F0D2E7644053B';
      const raw = 'REG-RESP?v=3;r=294723230;n=+15551234567;s=$hexSig';

      final parsed = parseRegResp(raw, source: 'data_sms');
      expect(parsed, isNotNull);
      expect(parsed!.version, '3');
      expect(parsed.requestId, '294723230');
      expect(parsed.phoneNumber, '+15551234567');
      expect(parsed.source, 'data_sms');
      expect(
        base64Decode(parsed.signatureB64),
        [
          0x02, 0x5D, 0x8D, 0x44, 0x3F, 0xFF, 0xFF, 0xFF,
          0xFF, 0x4F, 0x0D, 0x2E, 0x76, 0x44, 0x05, 0x3B,
        ],
      );
    });

    test('extracts REG-RESP preceded by binary DATA_SMS header bytes', () {
      const raw = '\x00\x06\x05\x04REG-RESP?v=3;r=72325403;n=+11234567890;s=CA21C50C\x00trailing';
      final parsed = parseRegResp(raw, source: 'data_sms');
      expect(parsed, isNotNull);
      expect(parsed!.requestId, '72325403');
      expect(parsed.phoneNumber, '+11234567890');
      expect(base64Decode(parsed.signatureB64), [0xCA, 0x21, 0xC5, 0x0C]);
    });

    test('handles whitespace-delimited fields and wrapped hex signatures', () {
      const raw = 'REG-RESP?v=3;r=123456789;n=+491234567890 s=1234 5678\r\nABCD EF01';
      final parsed = parseRegResp(raw, source: 'sms');
      expect(parsed, isNotNull);
      expect(parsed!.phoneNumber, '+491234567890');
      expect(
        base64Decode(parsed.signatureB64),
        [0x12, 0x34, 0x56, 0x78, 0xAB, 0xCD, 0xEF, 0x01],
      );
    });

    test('falls back to base64 when signature is already base64', () {
      final original = [1, 2, 3, 4, 5, 6];
      final b64 = base64Encode(original);
      final parsed = parseRegResp('REG-RESP?v=3;r=1;n=+15550001111;s=$b64');
      expect(parsed, isNotNull);
      expect(parsed!.signatureB64, b64);
    });

    test('returns null for non-REG-RESP text or missing/invalid signature', () {
      expect(parseRegResp('hello world'), isNull);
      expect(parseRegResp('REG-RESP?v=3;r=1;n=+15551234567'), isNull);
      expect(parseRegResp('REG-RESP?v=3;r=1;s=!!!notvalid!!!'), isNull);
      expect(parseRegResp('REG-RESP?'), isNull);
    });
  });

  group('Platform map models', () {
    test('PnrDeviceSimState parses dual-SIM entries', () {
      final state = PnrDeviceSimState.fromMap(<Object?, Object?>{
        'hasPhoneState': true,
        'hasPhoneNumbers': true,
        'mccMnc': '310260',
        'carrierName': 'T-Mobile',
        'phoneNumber': '+15551234567',
        'subscriptionId': 1,
        'sims': [
          <Object?, Object?>{
            'subscriptionId': 1,
            'simSlotIndex': 0,
            'carrierName': 'T-Mobile',
            'mccMnc': '310260',
            'phoneNumber': '+15551234567',
          },
          <Object?, Object?>{
            'subscriptionId': 2,
            'simSlotIndex': 1,
            'carrierName': 'AT&T',
            'mccMnc': '310410',
            'phoneNumber': '',
          },
        ],
      });
      expect(state.sims, hasLength(2));
      expect(state.sims[0].displayLabel, 'SIM 1 T-Mobile (310260)');
      expect(state.sims[1].displayLabel, 'SIM 2 AT&T (310410)');
    });

    test('PnrRegResponse.fromMap rejects missing signature', () {
      expect(
        () => PnrRegResponse.fromMap(<Object?, Object?>{
          'raw': 'REG-RESP?v=3',
          'signatureB64': '',
        }),
        throwsFormatException,
      );
    });
  });
}
