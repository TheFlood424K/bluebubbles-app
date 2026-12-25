import 'dart:async';

import 'package:bluebubbles/services/transport/account_engine_config.dart';
import 'package:bluebubbles/services/transport/messaging_transport.dart';
import 'package:bluebubbles/services/transport/rustpush_bridge_client.dart';
import 'package:dio/dio.dart';

/// Outcome level for a single diagnostic check.
enum DiagnosticStatus {
  pass('PASS'),
  warn('WARN'),
  fail('FAIL'),
  skip('SKIP');

  const DiagnosticStatus(this.label);

  final String label;
}

/// Result of a single diagnostic check displayed on the Diagnostics page.
class DiagnosticCheckResult {
  const DiagnosticCheckResult({
    required this.id,
    required this.title,
    required this.status,
    required this.summary,
    this.detail,
    this.remediation,
  });

  final String id;
  final String title;
  final DiagnosticStatus status;
  final String summary;
  final String? detail;
  final String? remediation;
}

/// Original diagnostics runner covering engine registration status, relay signer
/// reachability (existing HTTP protocol), device key age (~90-day re-sign
/// window), connection/APS health, and optional loopback self-test.
class EngineDiagnosticsRunner {
  EngineDiagnosticsRunner({
    Dio? dio,
    DateTime Function()? clock,
  })  : _dio = dio ??
            Dio(
              BaseOptions(
                connectTimeout: const Duration(seconds: 8),
                receiveTimeout: const Duration(seconds: 8),
              ),
            ),
        _clock = clock ?? (() => DateTime.now().toUtc());

  final Dio _dio;
  final DateTime Function() _clock;

  /// Probes the existing relay signer endpoint
  /// `POST {host}/api/v1/bridge/get-version-info` without authenticating to Apple.
  Future<RelayVersionInfo> probeRelayHttp({
    required String host,
    required String code,
    String? beeperToken,
  }) async {
    final normalizedHost = host.trim().replaceAll(RegExp(r'/+$'), '');
    final headers = <String, String>{
      'Authorization': 'Bearer ${code.trim()}',
      'Content-Length': '0',
      if (beeperToken != null && beeperToken.trim().isNotEmpty) 'X-Beeper-Access-Token': beeperToken.trim(),
    };
    final response = await _dio.post<dynamic>(
      '$normalizedHost/api/v1/bridge/get-version-info',
      options: Options(headers: headers),
    );
    if (response.statusCode != 200 || response.data is! Map) {
      throw Exception('Relay returned HTTP ${response.statusCode}');
    }
    return RelayVersionInfo.fromJson((response.data as Map).cast<String, dynamic>());
  }

  /// Runs all passive diagnostics checks (never sends a message or registers with Apple).
  Future<List<DiagnosticCheckResult>> runChecks({
    required AccountEngineConfig account,
    required TransportConnectionState connectionState,
    RustpushRegistrationStatus? registrationStatus,
    bool nativeBridgeLoaded = false,
  }) async {
    final results = <DiagnosticCheckResult>[];
    final now = _clock();

    // 1. Active engine check
    results.add(
      DiagnosticCheckResult(
        id: 'engine',
        title: 'Active Engine',
        status: DiagnosticStatus.pass,
        summary: '${account.engine.label} (${account.accountId})',
        detail: 'Account: ${account.displayName}',
      ),
    );

    // 2. Native rustpush runtime check (when rustpush is selected)
    if (account.engine == TransportEngineKind.rustpush) {
      results.add(
        nativeBridgeLoaded
            ? const DiagnosticCheckResult(
                id: 'native_bridge',
                title: 'rustpush Native Bridge',
                status: DiagnosticStatus.pass,
                summary: 'libunitedbubbles_rustpush loaded',
              )
            : const DiagnosticCheckResult(
                id: 'native_bridge',
                title: 'rustpush Native Bridge',
                status: DiagnosticStatus.warn,
                summary: 'Native bridge library not loaded in this runtime',
                remediation: 'Build the Android APK with cargo-ndk enabled to bundle libunitedbubbles_rustpush.so.',
              ),
      );
    }

    // 3. Registration status
    if (account.engine == TransportEngineKind.bluebubbles) {
      final hasServer = (account.serverAddress ?? '').trim().isNotEmpty;
      results.add(
        DiagnosticCheckResult(
          id: 'registration',
          title: 'Registration Status',
          status: DiagnosticStatus.skip,
          summary: hasServer ? 'BlueBubbles server configured' : 'Using global BlueBubbles server settings',
          detail: 'Device registration checks apply to rustpush accounts.',
        ),
      );
    } else {
      final isReg = registrationStatus?.isRegistered ?? account.isRegistered;
      final handles = registrationStatus?.handles ?? account.handles;
      if (isReg && handles.isNotEmpty) {
        results.add(
          DiagnosticCheckResult(
            id: 'registration',
            title: 'Registration Status',
            status: DiagnosticStatus.pass,
            summary: 'Registered (${handles.length} handle${handles.length == 1 ? '' : 's'})',
            detail: handles.join(', '),
          ),
        );
      } else if (isReg) {
        results.add(
          const DiagnosticCheckResult(
            id: 'registration',
            title: 'Registration Status',
            status: DiagnosticStatus.warn,
            summary: 'Registered, but no active handles reported',
            remediation: 'Verify Apple ID aliases or re-register with a spare Apple ID.',
          ),
        );
      } else {
        results.add(
          const DiagnosticCheckResult(
            id: 'registration',
            title: 'Registration Status',
            status: DiagnosticStatus.fail,
            summary: 'Not registered with Apple IDS',
            remediation: 'Configure your relay signer below and register using a spare Apple ID.',
          ),
        );
      }
    }

    // 4. Relay signer status (existing /api/v1/bridge/get-version-info protocol)
    if (account.engine == TransportEngineKind.bluebubbles) {
      results.add(
        const DiagnosticCheckResult(
          id: 'relay_signer',
          title: 'Relay Signer Status',
          status: DiagnosticStatus.skip,
          summary: 'Not used by BlueBubbles server engine',
        ),
      );
    } else {
      final host = (account.relayHost ?? '').trim();
      final code = (account.relayCode ?? '').trim();
      if (host.isEmpty || code.isEmpty) {
        results.add(
          const DiagnosticCheckResult(
            id: 'relay_signer',
            title: 'Relay Signer Status',
            status: DiagnosticStatus.fail,
            summary: 'Relay host or pairing code not configured',
            remediation: 'Set your TaeHagen/OpenBubbles relay server URL and code in Engine Settings.',
          ),
        );
      } else {
        try {
          final info = await probeRelayHttp(host: host, code: code, beeperToken: account.beeperToken);
          results.add(
            DiagnosticCheckResult(
              id: 'relay_signer',
              title: 'Relay Signer Status',
              status: DiagnosticStatus.pass,
              summary: 'Online — ${info.summary}',
              detail: 'Endpoint: $host/api/v1/bridge/get-version-info',
            ),
          );
        } catch (e) {
          results.add(
            DiagnosticCheckResult(
              id: 'relay_signer',
              title: 'Relay Signer Status',
              status: DiagnosticStatus.fail,
              summary: 'Relay unreachable or rejected request',
              detail: e.toString(),
              remediation: 'Check that the jailbroken iPhone relay daemon is running and the code is valid.',
            ),
          );
        }
      }
    }

    // 5. Device key age (~90-day re-sign window)
    if (account.engine == TransportEngineKind.bluebubbles) {
      results.add(
        const DiagnosticCheckResult(
          id: 'key_age',
          title: 'Key Age (~90-day window)',
          status: DiagnosticStatus.skip,
          summary: 'Managed by Mac server',
        ),
      );
    } else {
      final ageDays = registrationStatus?.keyAgeDays(now: now) ?? account.keyAgeDays(now: now);
      if (ageDays == null) {
        results.add(
          const DiagnosticCheckResult(
            id: 'key_age',
            title: 'Key Age (~90-day window)',
            status: DiagnosticStatus.warn,
            summary: 'No key creation timestamp recorded',
            remediation: 'Register the device to start tracking the 90-day re-sign window.',
          ),
        );
      } else {
        final remaining = AccountEngineConfig.keyResignWindowDays - ageDays;
        if (ageDays >= AccountEngineConfig.keyResignWindowDays) {
          results.add(
            DiagnosticCheckResult(
              id: 'key_age',
              title: 'Key Age (~90-day window)',
              status: DiagnosticStatus.fail,
              summary: 'Expired/overdue ($ageDays days old)',
              detail: 'Past the ~${AccountEngineConfig.keyResignWindowDays}-day re-sign window.',
              remediation: 'Re-register via your relay signer (using a spare Apple ID for testing).',
            ),
          );
        } else if (ageDays >= AccountEngineConfig.keyWarningThresholdDays) {
          results.add(
            DiagnosticCheckResult(
              id: 'key_age',
              title: 'Key Age (~90-day window)',
              status: DiagnosticStatus.warn,
              summary: '$ageDays days old (~$remaining days left)',
              detail: 'Approaching the ~${AccountEngineConfig.keyResignWindowDays}-day re-sign window.',
              remediation: 'Plan to re-sign/re-register before day ${AccountEngineConfig.keyResignWindowDays}.',
            ),
          );
        } else {
          results.add(
            DiagnosticCheckResult(
              id: 'key_age',
              title: 'Key Age (~90-day window)',
              status: DiagnosticStatus.pass,
              summary: '$ageDays days old (~$remaining days left)',
            ),
          );
        }
      }
    }

    // 6. Realtime connection / APS status
    final connStatus = switch (connectionState) {
      TransportConnectionState.connected => DiagnosticStatus.pass,
      TransportConnectionState.connecting || TransportConnectionState.reconnecting => DiagnosticStatus.warn,
      TransportConnectionState.disconnected || TransportConnectionState.error => DiagnosticStatus.fail,
    };
    results.add(
      DiagnosticCheckResult(
        id: 'connection',
        title: account.engine == TransportEngineKind.rustpush ? 'APS Push Connection' : 'Server Connection',
        status: connStatus,
        summary: connectionState.name,
        remediation: connStatus == DiagnosticStatus.pass
            ? null
            : 'Verify network connectivity and reconnect the active transport.',
      ),
    );

    return results;
  }

  /// Formats diagnostic results as a copyable plain-text report.
  static String formatReport(List<DiagnosticCheckResult> results, {DateTime? timestamp}) {
    final ts = (timestamp ?? DateTime.now().toUtc()).toIso8601String();
    final buf = StringBuffer('UnitedBubbles Diagnostics ($ts)\n');
    for (final r in results) {
      buf.writeln('[${r.status.label}] ${r.title}: ${r.summary}');
      if (r.detail != null && r.detail!.isNotEmpty) buf.writeln('       ${r.detail}');
      if (r.remediation != null && r.remediation!.isNotEmpty) buf.writeln('       Fix: ${r.remediation}');
    }
    return buf.toString().trimRight();
  }
}
