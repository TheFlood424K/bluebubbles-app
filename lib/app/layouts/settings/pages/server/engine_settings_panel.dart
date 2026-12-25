import 'package:bluebubbles/app/layouts/settings/pages/misc/diagnostics_panel.dart';
import 'package:bluebubbles/app/layouts/settings/widgets/settings_widgets.dart';
import 'package:bluebubbles/helpers/helpers.dart';
import 'package:bluebubbles/services/services.dart';
import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:uuid/uuid.dart';

/// Per-account messaging engine picker (BlueBubbles Server vs rustpush) and
/// existing TaeHagen / OpenBubbles relay signer configuration.
///
/// Any live Apple/rustpush registration attempt is strictly gated behind an
/// explicit spare-Apple-ID risk acknowledgment dialog.
class EngineSettingsPanel extends StatefulWidget {
  const EngineSettingsPanel({super.key, this.rustpushBridge});

  final RustpushBridgeClient? rustpushBridge;

  @override
  State<EngineSettingsPanel> createState() => _EngineSettingsPanelState();
}

class _EngineSettingsPanelState extends State<EngineSettingsPanel> with ThemeHelpers {
  static const Uuid _uuid = Uuid();
  final EngineDiagnosticsRunner _diagnostics = EngineDiagnosticsRunner();

  final TextEditingController _relayHostController = TextEditingController();
  final TextEditingController _relayCodeController = TextEditingController();
  final TextEditingController _beeperTokenController = TextEditingController();
  final TextEditingController _appleIdController = TextEditingController();

  String? _probeMessage;
  bool _probeOk = false;
  bool _probing = false;
  bool _switching = false;

  @override
  void initState() {
    super.initState();
    AccountEngineStore.load();
    _syncControllers(AccountEngineStore.activeAccount());
  }

  @override
  void dispose() {
    _relayHostController.dispose();
    _relayCodeController.dispose();
    _beeperTokenController.dispose();
    _appleIdController.dispose();
    super.dispose();
  }

  void _syncControllers(AccountEngineConfig account) {
    _relayHostController.text = account.relayHost ?? '';
    _relayCodeController.text = account.relayCode ?? '';
    _beeperTokenController.text = account.beeperToken ?? '';
    _appleIdController.text = account.appleId ?? '';
  }

  Future<void> _selectAccount(AccountEngineConfig account) async {
    await AccountEngineStore.setActiveAccount(account.accountId);
    _syncControllers(account);
    setState(() => _probeMessage = null);
  }

  Future<void> _addAccount() async {
    final nameController = TextEditingController(text: 'Spare Account');
    final name = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Add Account Profile'),
        content: TextField(
          controller: nameController,
          decoration: const InputDecoration(labelText: 'Account Label'),
          autofocus: true,
        ),
        actions: [
          TextButton(onPressed: () => Navigator.of(ctx).pop(), child: const Text('Cancel')),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(nameController.text.trim()),
            child: const Text('Add'),
          ),
        ],
      ),
    );
    nameController.dispose();
    if (name == null || name.isEmpty) return;
    final config = AccountEngineConfig(
      accountId: _uuid.v4().substring(0, 8),
      displayName: name,
      engine: TransportEngineKind.rustpush,
    );
    await AccountEngineStore.saveAccount(config, setActive: true);
    _syncControllers(config);
    setState(() => _probeMessage = null);
  }

  Future<void> _setEngine(AccountEngineConfig account, TransportEngineKind kind) async {
    if (_switching || account.engine == kind) return;
    setState(() => _switching = true);
    try {
      final updated = account.copyWith(engine: kind);
      final bridge = widget.rustpushBridge ??
          (TransportSvc is RustpushTransport
              ? (TransportSvc as RustpushTransport).bridge
              : createDefaultRustpushBridge());
      final transport = await switchTransportEngine(updated, rustpushBridge: bridge);
      MessageHandlerSvc.attachToTransport(transport);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Switched ${account.displayName} to ${kind.label}')),
      );
    } finally {
      if (mounted) setState(() => _switching = false);
    }
  }

  Future<void> _saveRelayFields(AccountEngineConfig account) async {
    final updated = account.copyWith(
      relayHost: _relayHostController.text.trim(),
      relayCode: _relayCodeController.text.trim(),
      beeperToken: _beeperTokenController.text.trim().isEmpty ? null : _beeperTokenController.text.trim(),
      clearBeeperToken: _beeperTokenController.text.trim().isEmpty,
      appleId: _appleIdController.text.trim().isEmpty ? null : _appleIdController.text.trim(),
      clearAppleId: _appleIdController.text.trim().isEmpty,
    );
    await AccountEngineStore.saveAccount(updated);
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Relay settings saved')));
  }

  Future<void> _probeRelay(AccountEngineConfig account) async {
    if (_probing) return;
    final host = _relayHostController.text.trim();
    final code = _relayCodeController.text.trim();
    if (host.isEmpty || code.isEmpty) {
      setState(() {
        _probeOk = false;
        _probeMessage = 'Enter both Relay Host URL and pairing code first.';
      });
      return;
    }
    setState(() {
      _probing = true;
      _probeMessage = null;
    });
    try {
      final info = await _diagnostics.probeRelayHttp(
        host: host,
        code: code,
        beeperToken: _beeperTokenController.text.trim(),
      );
      if (!mounted) return;
      setState(() {
        _probeOk = true;
        _probeMessage = 'Relay online: ${info.summary}';
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _probeOk = false;
        _probeMessage = 'Relay probe failed: $e';
      });
    } finally {
      if (mounted) setState(() => _probing = false);
    }
  }

  Future<void> _showRegistrationWarningDialog(AccountEngineConfig account) async {
    await _saveRelayFields(account);
    if (!mounted) return;
    bool acknowledged = false;
    final passwordController = TextEditingController();
    final twoFactorController = TextEditingController();

    final confirmed = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          title: const Row(
            children: [
              Icon(Icons.warning_amber_rounded, color: Colors.orange),
              SizedBox(width: 8),
              Expanded(child: Text('Apple ID Risk Warning')),
            ],
          ),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'Live rustpush registration contacts Apple directly. Apple can flag, '
                  'rate-limit, or lock accounts used with unofficial clients. Always test '
                  'with a spare Apple ID — never your primary account.',
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: _appleIdController,
                  decoration: const InputDecoration(labelText: 'Spare Apple ID'),
                ),
                TextField(
                  controller: passwordController,
                  obscureText: true,
                  decoration: const InputDecoration(labelText: 'Password'),
                ),
                TextField(
                  controller: twoFactorController,
                  decoration: const InputDecoration(labelText: '2FA Code (optional)'),
                ),
                const SizedBox(height: 8),
                CheckboxListTile(
                  contentPadding: EdgeInsets.zero,
                  value: acknowledged,
                  onChanged: (v) => setDialogState(() => acknowledged = v ?? false),
                  title: const Text(
                    'I understand Apple may flag this account and I am using a spare Apple ID.',
                    style: TextStyle(fontSize: 13),
                  ),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.of(ctx).pop(false), child: const Text('Cancel')),
            FilledButton(
              onPressed: acknowledged && passwordController.text.isNotEmpty
                  ? () => Navigator.of(ctx).pop(true)
                  : null,
              child: const Text('Register'),
            ),
          ],
        ),
      ),
    );

    final password = passwordController.text;
    final twoFactor = twoFactorController.text.trim();
    passwordController.dispose();
    twoFactorController.dispose();

    if (confirmed != true || !mounted) return;

    final bridge = widget.rustpushBridge ??
        (TransportSvc is RustpushTransport
            ? (TransportSvc as RustpushTransport).bridge
            : createDefaultRustpushBridge());
    if (!bridge.isNativeAvailable) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('rustpush native bridge is not loaded in this build.')),
      );
      return;
    }

    try {
      final status = await bridge.registerWithRelay(
        appleId: _appleIdController.text.trim(),
        password: password,
        relayHost: _relayHostController.text.trim(),
        relayCode: _relayCodeController.text.trim(),
        beeperToken: _beeperTokenController.text.trim().isEmpty ? null : _beeperTokenController.text.trim(),
        twoFactorCode: twoFactor.isEmpty ? null : twoFactor,
      );
      final nowMs = DateTime.now().toUtc().millisecondsSinceEpoch;
      await AccountEngineStore.saveAccount(
        account.copyWith(
          appleId: _appleIdController.text.trim(),
          isRegistered: status.isRegistered,
          handles: status.handles,
          keyCreatedAtMs: status.certNotBeforeMs ?? status.keyCreatedAtMs ?? nowMs,
          lastRegistrationAtMs: status.lastRegistrationAtMs ?? nowMs,
        ),
      );
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Registered ${status.handles.length} handle(s)')),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Registration failed: $e')),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    return Obx(() {
      final accounts = AccountEngineStore.accountsRx;
      final active = AccountEngineStore.activeAccount();
      final ageDays = active.keyAgeDays();
      final remaining = active.daysUntilResign();

      return SettingsScaffold(
        title: 'Engine & Accounts',
        initialHeader: 'Account Profiles',
        iosSubtitle: iosSubtitle,
        materialSubtitle: materialSubtitle,
        tileColor: tileColor,
        headerColor: headerColor,
        actions: [
          IconButton(
            tooltip: 'Add Account',
            onPressed: _addAccount,
            icon: Icon(iOS ? CupertinoIcons.add : Icons.add),
          ),
        ],
        bodySlivers: [
          SliverList(
            delegate: SliverChildListDelegate([
              SettingsSection(
                backgroundColor: tileColor,
                children: [
                  for (int i = 0; i < accounts.length; i++) ...[
                    if (i > 0) SettingsDivider(color: context.theme.colorScheme.surfaceVariant),
                    RadioListTile<String>(
                      value: accounts[i].accountId,
                      groupValue: active.accountId,
                      onChanged: (_) => _selectAccount(accounts[i]),
                      title: Text(accounts[i].displayName),
                      subtitle: Text('${accounts[i].engine.label} • ID: ${accounts[i].accountId}'),
                    ),
                  ],
                ],
              ),
              SettingsHeader(
                iosSubtitle: iosSubtitle,
                materialSubtitle: materialSubtitle,
                text: 'Messaging Engine (${active.displayName})',
              ),
              SettingsSection(
                backgroundColor: tileColor,
                children: [
                  for (int i = 0; i < TransportEngineKind.values.length; i++) ...[
                    if (i > 0) SettingsDivider(color: context.theme.colorScheme.surfaceVariant),
                    RadioListTile<TransportEngineKind>(
                      value: TransportEngineKind.values[i],
                      groupValue: active.engine,
                      onChanged: _switching
                          ? null
                          : (kind) {
                              if (kind != null) _setEngine(active, kind);
                            },
                      title: Text(TransportEngineKind.values[i].label),
                      subtitle: Text(
                        TransportEngineKind.values[i] == TransportEngineKind.bluebubbles
                            ? 'Connects to your BlueBubbles Mac server (HTTP + Socket.IO + FCM).'
                            : 'Direct iMessage via OpenBubbles/rustpush (SSPL v1) + existing relay signer.',
                      ),
                    ),
                  ],
                ],
              ),
              if (active.engine == TransportEngineKind.rustpush) ...[
                SettingsHeader(
                  iosSubtitle: iosSubtitle,
                  materialSubtitle: materialSubtitle,
                  text: 'Relay Signer Configuration',
                ),
                SettingsSection(
                  backgroundColor: tileColor,
                  children: [
                    Padding(
                      padding: const EdgeInsets.all(16),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          TextField(
                            controller: _relayHostController,
                            decoration: const InputDecoration(
                              labelText: 'Relay Server URL',
                              hintText: 'https://relay.example.com',
                            ),
                          ),
                          const SizedBox(height: 12),
                          TextField(
                            controller: _relayCodeController,
                            decoration: const InputDecoration(
                              labelText: 'Relay Pairing Code',
                            ),
                          ),
                          const SizedBox(height: 12),
                          TextField(
                            controller: _beeperTokenController,
                            decoration: const InputDecoration(
                              labelText: 'X-Beeper-Access-Token (optional)',
                            ),
                          ),
                          const SizedBox(height: 12),
                          TextField(
                            controller: _appleIdController,
                            decoration: const InputDecoration(
                              labelText: 'Spare Apple ID',
                            ),
                          ),
                          const SizedBox(height: 12),
                          Wrap(
                            spacing: 8,
                            runSpacing: 8,
                            children: [
                              OutlinedButton(
                                onPressed: () => _saveRelayFields(active),
                                child: const Text('Save'),
                              ),
                              OutlinedButton(
                                onPressed: _probing ? null : () => _probeRelay(active),
                                child: Text(_probing ? 'Probing...' : 'Test Relay'),
                              ),
                              FilledButton(
                                onPressed: () => _showRegistrationWarningDialog(active),
                                child: const Text('Register via Relay'),
                              ),
                            ],
                          ),
                          if (_probeMessage != null) ...[
                            const SizedBox(height: 8),
                            Text(
                              _probeMessage!,
                              style: TextStyle(color: _probeOk ? Colors.green : Colors.red, fontSize: 12),
                            ),
                          ],
                          const SizedBox(height: 12),
                          Text(
                            active.isRegistered
                                ? 'Status: Registered (${active.handles.length} handle(s))'
                                    '${ageDays != null ? ' • Key age: $ageDays d (~${remaining ?? 0} d to re-sign)' : ''}'
                                : 'Status: Not registered. Live registration requires a spare Apple ID warning check.',
                            style: Theme.of(context).textTheme.bodySmall,
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ],
              SettingsHeader(iosSubtitle: iosSubtitle, materialSubtitle: materialSubtitle, text: 'Diagnostics'),
              SettingsSection(
                backgroundColor: tileColor,
                children: [
                  SettingsTile(
                    backgroundColor: tileColor,
                    title: 'Open Engine Diagnostics',
                    subtitle: 'Registration, relay signer status, key age (~90-day window), loopback self-test.',
                    leading: const SettingsLeadingIcon(
                      iosIcon: CupertinoIcons.checkmark_shield,
                      materialIcon: Icons.health_and_safety_outlined,
                      containerColor: Colors.teal,
                    ),
                    onTap: () => NavigationSvc.pushSettings(
                      context,
                      DiagnosticsPanel(rustpushBridge: widget.rustpushBridge),
                    ),
                  ),
                ],
              ),
            ]),
          ),
        ],
      );
    });
  }
}
