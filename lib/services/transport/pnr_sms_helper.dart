import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:bluebubbles/services/backend/java_dart_interop/method_channel_service.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:get_it/get_it.dart';

/// SIM / carrier metadata returned by Android telephony for PNR setup.
@immutable
class PnrSimInfo {
  const PnrSimInfo({
    required this.subscriptionId,
    required this.simSlotIndex,
    required this.carrierName,
    required this.mccMnc,
    required this.phoneNumber,
  });

  final int? subscriptionId;
  final int? simSlotIndex;
  final String carrierName;
  final String mccMnc;
  final String phoneNumber;

  String get displayLabel {
    final slot = simSlotIndex != null ? 'SIM ${simSlotIndex! + 1}' : 'SIM';
    final parts = <String>[slot];
    if (carrierName.isNotEmpty) parts.add(carrierName);
    if (mccMnc.isNotEmpty) parts.add('($mccMnc)');
    return parts.join(' ');
  }

  factory PnrSimInfo.fromMap(Map<Object?, Object?> map) => PnrSimInfo(
        subscriptionId: (map['subscriptionId'] as num?)?.toInt(),
        simSlotIndex: (map['simSlotIndex'] as num?)?.toInt(),
        carrierName: (map['carrierName'] as String? ?? '').trim(),
        mccMnc: (map['mccMnc'] as String? ?? '').trim(),
        phoneNumber: (map['phoneNumber'] as String? ?? '').trim(),
      );
}

/// Aggregated result of `pnr-get-sim-info`.
@immutable
class PnrDeviceSimState {
  const PnrDeviceSimState({
    required this.hasPhoneState,
    required this.hasPhoneNumbers,
    required this.mccMnc,
    required this.carrierName,
    required this.phoneNumber,
    required this.subscriptionId,
    required this.sims,
  });

  final bool hasPhoneState;
  final bool hasPhoneNumbers;
  final String mccMnc;
  final String carrierName;
  final String phoneNumber;
  final int? subscriptionId;
  final List<PnrSimInfo> sims;

  factory PnrDeviceSimState.fromMap(Map<Object?, Object?> map) {
    final rawSims = map['sims'] as List<Object?>? ?? const [];
    final sims = rawSims
        .whereType<Map<Object?, Object?>>()
        .map(PnrSimInfo.fromMap)
        .toList();
    return PnrDeviceSimState(
      hasPhoneState: map['hasPhoneState'] as bool? ?? false,
      hasPhoneNumbers: map['hasPhoneNumbers'] as bool? ?? false,
      mccMnc: (map['mccMnc'] as String? ?? '').trim(),
      carrierName: (map['carrierName'] as String? ?? '').trim(),
      phoneNumber: (map['phoneNumber'] as String? ?? '').trim(),
      subscriptionId: (map['subscriptionId'] as num?)?.toInt(),
      sims: sims,
    );
  }
}

/// Parsed carrier `REG-RESP?...` payload ready to feed into `rp_register_phone_sms`.
@immutable
class PnrRegResponse {
  const PnrRegResponse({
    required this.raw,
    required this.version,
    required this.requestId,
    required this.phoneNumber,
    required this.signatureB64,
    this.source = 'manual',
  });

  final String raw;
  final String version;
  final String requestId;
  final String phoneNumber;
  final String signatureB64;
  final String source;

  factory PnrRegResponse.fromMap(Map<Object?, Object?> map) {
    final raw = map['raw'] as String? ?? '';
    final signatureB64 = (map['signatureB64'] as String? ?? '').trim();
    if (signatureB64.isEmpty) {
      throw const FormatException('REG-RESP payload is missing a signature.');
    }
    return PnrRegResponse(
      raw: raw,
      version: (map['version'] as String? ?? '').trim(),
      requestId: (map['requestId'] as String? ?? '').trim(),
      phoneNumber: (map['phoneNumber'] as String? ?? '').trim(),
      signatureB64: signatureB64,
      source: (map['source'] as String? ?? 'unknown').trim(),
    );
  }
}

final RegExp _hexPattern = RegExp(r'^[0-9A-Fa-f]+$');
final RegExp _whitespace = RegExp(r'\s+');
final Random _secureRandom = Random.secure();

/// Generates a positive decimal request ID matching the public `REG-REQ` format.
String generatePnrRequestId({Random? random}) {
  final rng = random ?? _secureRandom;
  return (100000000 + rng.nextInt(0x7FFFFFFF - 100000000)).toString();
}

/// Formats an Apple silent-SMS registration request: `REG-REQ?v=3;t=<HEX>;r=<ID>`.
String buildRegReqPayload(String pushTokenHex, {String? requestId}) {
  final cleanToken = pushTokenHex.replaceAll(_whitespace, '').toUpperCase();
  if (cleanToken.isEmpty || cleanToken.length.isOdd || !_hexPattern.hasMatch(cleanToken)) {
    throw const FormatException('APNs push token must be a non-empty even-length hex string.');
  }
  final id = (requestId ?? generatePnrRequestId()).trim();
  if (id.isEmpty) {
    throw const FormatException('PNR request ID must not be empty.');
  }
  return 'REG-REQ?v=3;t=$cleanToken;r=$id';
}

/// Parses a carrier `REG-RESP?v=3;r=<id>;n=<e164>;s=<hex_sig>` payload from raw
/// text or binary-prefixed SMS data. Converts hex `s=` values to base64 (or keeps
/// valid base64 `s=` values as-is). Returns `null` if no valid `REG-RESP?` exists.
PnrRegResponse? parseRegResp(String raw, {String source = 'manual'}) {
  final idx = raw.indexOf('REG-RESP?');
  if (idx < 0) return null;

  final afterMarker = raw.substring(idx + 'REG-RESP?'.length).trim();
  final endIdx = afterMarker.indexOf(RegExp(r'[^\x20-\x7E\r\n]'));
  final clean = (endIdx >= 0 ? afterMarker.substring(0, endIdx) : afterMarker).trim();
  if (clean.isEmpty) return null;

  final fields = <String, String>{};
  final normalized = clean.replaceAll(_whitespace, ';');
  String? lastKey;
  for (final part in normalized.split(';')) {
    final trimmed = part.trim();
    if (trimmed.isEmpty) continue;
    final eq = trimmed.indexOf('=');
    if (eq > 0) {
      final key = trimmed.substring(0, eq).trim().toLowerCase();
      final value = trimmed.substring(eq + 1).trim();
      if (key.isNotEmpty && value.isNotEmpty) {
        fields[key] = value;
        lastKey = key;
      }
    } else if (lastKey == 's' && _hexPattern.hasMatch(trimmed)) {
      // Preserve carrier-wrapped continuation chunks of a hex signature.
      fields['s'] = (fields['s'] ?? '') + trimmed;
    }
  }

  final sigRaw = fields['s'];
  if (sigRaw == null || sigRaw.isEmpty) return null;
  final sigBytes = _decodeHexOrBase64(sigRaw);
  if (sigBytes == null || sigBytes.isEmpty) return null;

  return PnrRegResponse(
    raw: 'REG-RESP?$clean',
    version: fields['v'] ?? '',
    requestId: fields['r'] ?? '',
    phoneNumber: fields['n'] ?? '',
    signatureB64: base64Encode(sigBytes),
    source: source,
  );
}

Uint8List? _decodeHexOrBase64(String input) {
  final compact = input.replaceAll(_whitespace, '');
  if (compact.isEmpty) return null;
  if (compact.length.isEven && _hexPattern.hasMatch(compact)) {
    final out = Uint8List(compact.length ~/ 2);
    for (var i = 0; i < out.length; i++) {
      out[i] = int.parse(compact.substring(i * 2, i * 2 + 2), radix: 16);
    }
    return out;
  }
  try {
    final decoded = base64Decode(compact);
    return decoded.isEmpty ? null : decoded;
  } on FormatException {
    return null;
  }
}

/// Abstract bridge for platform SMS/SIM PNR collection (mockable in tests).
abstract class PnrSmsClient {
  Future<PnrDeviceSimState> getSimInfo();

  Future<PnrRegResponse> sendAndWaitForRegResp({
    required String gateway,
    required String pushTokenHex,
    String? requestId,
    int? subscriptionId,
    Duration timeout = const Duration(seconds: 90),
    bool sendSms = true,
  });

  Future<PnrRegResponse?> scanInboxRecent({
    Duration lookback = const Duration(minutes: 10),
  });

  Future<void> cancel();
}

/// Default Android implementation backed by `MethodChannel('com.bluebubbles.messaging')`.
class MethodChannelPnrSmsClient implements PnrSmsClient {
  MethodChannelPnrSmsClient({MethodChannel? channel}) : _overrideChannel = channel;

  final MethodChannel? _overrideChannel;

  MethodChannel get _channel {
    final override = _overrideChannel;
    if (override != null) return override;
    if (GetIt.I.isRegistered<MethodChannelService>()) {
      return MethodChannelSvc.channel;
    }
    return const MethodChannel('com.bluebubbles.messaging');
  }

  @override
  Future<PnrDeviceSimState> getSimInfo() async {
    final res = await _channel.invokeMethod<Map<Object?, Object?>>('pnr-get-sim-info');
    if (res == null) {
      return const PnrDeviceSimState(
        hasPhoneState: false,
        hasPhoneNumbers: false,
        mccMnc: '',
        carrierName: '',
        phoneNumber: '',
        subscriptionId: null,
        sims: [],
      );
    }
    return PnrDeviceSimState.fromMap(res);
  }

  @override
  Future<PnrRegResponse> sendAndWaitForRegResp({
    required String gateway,
    required String pushTokenHex,
    String? requestId,
    int? subscriptionId,
    Duration timeout = const Duration(seconds: 90),
    bool sendSms = true,
  }) async {
    final res = await _channel.invokeMethod<Map<Object?, Object?>>(
      'pnr-sms-send-and-wait',
      <String, Object?>{
        'gateway': gateway,
        'pushTokenHex': pushTokenHex,
        if (requestId != null) 'requestId': requestId,
        if (subscriptionId != null) 'subscriptionId': subscriptionId,
        'timeoutMs': timeout.inMilliseconds,
        'sendSms': sendSms,
      },
    );
    if (res == null) {
      throw StateError('No REG-RESP payload returned by platform collector.');
    }
    return PnrRegResponse.fromMap(res);
  }

  @override
  Future<PnrRegResponse?> scanInboxRecent({
    Duration lookback = const Duration(minutes: 10),
  }) async {
    final res = await _channel.invokeMethod<Map<Object?, Object?>>(
      'pnr-sms-scan-inbox',
      <String, Object?>{'lookbackMs': lookback.inMilliseconds},
    );
    if (res == null) return null;
    return PnrRegResponse.fromMap(res);
  }

  @override
  Future<void> cancel() async {
    await _channel.invokeMethod<void>('pnr-sms-cancel');
  }
}
