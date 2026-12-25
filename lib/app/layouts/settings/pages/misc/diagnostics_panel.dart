import 'package:bluebubbles/app/layouts/settings/widgets/settings_widgets.dart';
import 'package:bluebubbles/helpers/helpers.dart';
import 'package:bluebubbles/services/services.dart';
import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:get/get.dart';

/// Original engine diagnostics panel reporting per-check PASS / WARN / FAIL / SKIP
/// results for registration status, relay signer reachability, device key age
/// (~90-day re-sign window), connection/APS state, and optional loopback self-test.
class DiagnosticsPanel extends StatefulWidget {
  const DiagnosticsPanel({super.key, this.rustpushBridge});

  final RustpushBridgeClient? rustpushBridge;

  @override
  State<DiagnosticsPanel> createState() => _DiagnosticsPanelState();
}

class _DiagnosticsPanelState extends State<DiagnosticsPanel> with ThemeHelpers {
  final EngineDiagnosticsRunner _runner = EngineDiagnosticsRunner();
  List<DiagnosticCheckResult> _results = const [];
  DiagnosticCheckResult? _loopbackResult;
  bool _running = false;
  bool _runningLoopback = false;

  @override
  void initState() {
    super.initState();
    _runChecks();
  }

  Future<void> _runChecks() async {
    if (_running) return;
    setState(() => _running = true);
    try {
      final account = AccountEngineStore.activeAccount();
      final transport = TransportSvc;
      RustpushRegistrationStatus? regStatus;
      bool nativeLoaded = false;

      final bridge = widget.rustpushBridge ??
          (transport is RustpushTransport ? transport.bridge : null);
      if (bridge != null) {
        nativeLoaded = bridge.isNativeAvailable;
        if (nativeLoaded) {
          try {
            regStatus = await bridge.getRegistrationStatus();
          } catch (_) {
            regStatus = null;
          }
        }
      }

      final results = await _runner.runChecks(
        account: account,
        connectionState: transport.connectionState,
        registrationStatus: regStatus,
        nativeBridgeLoaded: nativeLoaded,
      );
      if (!mounted) return;
      setState(() => _results = results);
    } finally {
      if (mounted) setState(() => _running = false);
    }
  }

  Future<void> _confirmAndRunLoopback() async {
    final account = AccountEngineStore.activeAccount();
    final transport = TransportSvc;
    final bridge = widget.rustpushBridge ?? (transport is RustpushTransport ? transport.bridge : null);

    if (account.engine != TransportEngineKind.rustpush || bridge == null || !bridge.isNativeAvailable) {
      setState(() {
        _loopbackResult = const DiagnosticCheckResult(
          id: 'loopback',
          title: 'Loopback Self-Test Send',
          status: DiagnosticStatus.skip,
          summary: 'Requires an active, registered rustpush native session',
        );
      });
      return;
    }

    final handle = account.handles.isNotEmpty ? account.handles.first : '';
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Run Loopback Self-Test?'),
        content: Text(
          handle.isEmpty
              ? 'No registered handle is recorded yet. Register with a spare Apple ID first.'
              : 'This will send a tagged test iMessage to your own handle ($handle) '
                  'using Apple push servers. Use a spare Apple ID for testing.',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.of(ctx).pop(false), child: const Text('Cancel')),
          FilledButton(
            onPressed: handle.isEmpty ? null : () => Navigator.of(ctx).pop(true),
            child: const Text('Send Self-Test'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    setState(() => _runningLoopback = true);
    try {
      final res = await bridge.loopbackSelfTest(targetHandle: handle);
      if (!mounted) return;
      setState(() {
        _loopbackResult = DiagnosticCheckResult(
          id: 'loopback',
          title: 'Loopback Self-Test Send',
          status: res.ok ? DiagnosticStatus.pass : DiagnosticStatus.fail,
          summary: res.ok ? 'Passed in ${res.roundTripMs} ms' : 'Failed',
          detail: '${res.detail} (guid: ${res.messageGuid})',
        );
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loopbackResult = DiagnosticCheckResult(
          id: 'loopback',
          title: 'Loopback Self-Test Send',
          status: DiagnosticStatus.fail,
          summary: 'Self-test error',
          detail: e.toString(),
        );
      });
    } finally {
      if (mounted) setState(() => _runningLoopback = false);
    }
  }

  Future<void> _copyReport() async {
    final all = [
      ..._results,
      if (_loopbackResult != null) _loopbackResult!,
    ];
    final text = EngineDiagnosticsRunner.formatReport(all);
    await Clipboard.setData(ClipboardData(text: text));
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('Diagnostics report copied')),
    );
  }

  Color _statusColor(DiagnosticStatus status) => switch (status) {
        DiagnosticStatus.pass => Colors.green,
        DiagnosticStatus.warn => Colors.orange,
        DiagnosticStatus.fail => Colors.red,
        DiagnosticStatus.skip => Colors.grey,
      };

  IconData _statusIcon(DiagnosticStatus status) => switch (status) {
        DiagnosticStatus.pass => Icons.check_circle_outline,
        DiagnosticStatus.warn => Icons.warning_amber_outlined,
        DiagnosticStatus.fail => Icons.error_outline,
        DiagnosticStatus.skip => Icons.remove_circle_outline,
      };

  @override
  Widget build(BuildContext context) {
    final allResults = [
      ..._results,
      if (_loopbackResult != null) _loopbackResult!,
    ];
    return SettingsScaffold(
      title: 'Engine Diagnostics',
      initialHeader: 'Health Checks',
      iosSubtitle: iosSubtitle,
      materialSubtitle: materialSubtitle,
      tileColor: tileColor,
      headerColor: headerColor,
      actions: [
        IconButton(
          tooltip: 'Copy Report',
          onPressed: allResults.isEmpty ? null : _copyReport,
          icon: Icon(iOS ? CupertinoIcons.doc_on_doc : Icons.copy_outlined),
        ),
      ],
      bodySlivers: [
        SliverList(
          delegate: SliverChildListDelegate([
            SettingsSection(
              backgroundColor: tileColor,
              children: [
                if (_running && allResults.isEmpty)
                  const Padding(
                    padding: EdgeInsets.all(24),
                    child: Center(child: CircularProgressIndicator()),
                  ),
                for (int i = 0; i < allResults.length; i++) ...[
                  if (i > 0) SettingsDivider(color: context.theme.colorScheme.surfaceVariant),
                  Material(
                    type: MaterialType.transparency,
                    child: ListTile(
                      leading: Icon(
                        _statusIcon(allResults[i].status),
                        color: _statusColor(allResults[i].status),
                      ),
                      title: Row(
                        children: [
                          Expanded(child: Text(allResults[i].title)),
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                            decoration: BoxDecoration(
                              color: _statusColor(allResults[i].status).withValues(alpha: 0.15),
                              borderRadius: BorderRadius.circular(12),
                            ),
                            child: Text(
                              allResults[i].status.label,
                              style: TextStyle(
                                fontSize: 11,
                                fontWeight: FontWeight.w600,
                                color: _statusColor(allResults[i].status),
                              ),
                            ),
                          ),
                        ],
                      ),
                      subtitle: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(allResults[i].summary),
                          if (allResults[i].detail != null && allResults[i].detail!.isNotEmpty)
                            Padding(
                              padding: const EdgeInsets.only(top: 2),
                              child: Text(
                                allResults[i].detail!,
                                style: Theme.of(context).textTheme.bodySmall,
                              ),
                            ),
                          if (allResults[i].remediation != null && allResults[i].remediation!.isNotEmpty)
                            Padding(
                              padding: const EdgeInsets.only(top: 4),
                              child: Text(
                                'Fix: ${allResults[i].remediation!}',
                                style: Theme.of(context).textTheme.bodySmall?.copyWith(color: Colors.orange),
                              ),
                            ),
                        ],
                      ),
                    ),
                  ),
                ],
              ],
            ),
            SettingsHeader(iosSubtitle: iosSubtitle, materialSubtitle: materialSubtitle, text: 'Actions'),
            SettingsSection(
              backgroundColor: tileColor,
              children: [
                SettingsTile(
                  backgroundColor: tileColor,
                  title: _running ? 'Running Checks...' : 'Run Health Checks',
                  subtitle: 'Passive check: registration, relay reachability, key age (~90-day window), connection.',
                  leading: const SettingsLeadingIcon(
                    iosIcon: CupertinoIcons.refresh,
                    materialIcon: Icons.refresh,
                    containerColor: Colors.blue,
                  ),
                  onTap: _running ? null : _runChecks,
                ),
                SettingsDivider(color: context.theme.colorScheme.surfaceVariant),
                SettingsTile(
                  backgroundColor: tileColor,
                  title: _runningLoopback ? 'Sending Self-Test...' : 'Run Loopback Self-Test Send',
                  subtitle: 'Sends a tagged test message to your own handle (requires spare Apple ID confirmation).',
                  leading: const SettingsLeadingIcon(
                    iosIcon: CupertinoIcons.paperplane,
                    materialIcon: Icons.send_outlined,
                    containerColor: Colors.teal,
                  ),
                  onTap: _runningLoopback ? null : _confirmAndRunLoopback,
                ),
              ],
            ),
          ]),
        ),
      ],
    );
  }
}
