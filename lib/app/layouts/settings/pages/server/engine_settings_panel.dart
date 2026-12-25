import 'package:bluebubbles/app/layouts/settings/pages/misc/diagnostics_panel.dart';
import 'package:bluebubbles/app/layouts/settings/widgets/settings_widgets.dart';
import 'package:bluebubbles/helpers/helpers.dart';
import 'package:bluebubbles/services/services.dart';
import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:uuid/uuid.dart';

/// Per-account messaging engine picker (BlueBubbles Server vs rustpush) and
/// existing TaeHagen / OpenBubbles / ValidationRelay-plus relay signer config.
///
/// Any live Apple ID or Phone Number Registration (PNR) attempt is strictly
/// gated behind an explicit spare-account risk acknowledgment dialog.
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

  RustpushBridgeClient _resolveBridge() {
    return widget.rustpushBridge ??
        (TransportSvc is RustpushTransport
            ? (TransportSvc as RustpushTransport).bridge
            : createDefaultRustpushBridge());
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
      final transport = await switchTransportEngine(updated, rustpushBridge: _resolveBridge());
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

  Future<void> _persistRegisteredStatus(
    AccountEngineConfig account,
    RustpushRegistrationStatus status, {
    String? appleId,
  }) async {
    final nowMs = DateTime.now().toUtc().millisecondsSinceEpoch;
    await AccountEngineStore.saveAccount(
      account.copyWith(
        appleId: appleId ?? account.appleId,
        isRegistered: status.isRegistered,
        handles: status.handles,
        keyCreatedAtMs: status.certNotBeforeMs ?? status.keyCreatedAtMs ?? nowMs,
        lastRegistrationAtMs: status.lastRegistrationAtMs ?? nowMs,
      ),
    );
  }

  Future<void> _probeRelay(AccountEngineConfig account) async {
    if (_probing) return;
    final host = _relayHostController.text.trim();
    final code = _relayCodeController.text.trim();
    if (host.isEmpty || code.isEmpty) {
      setState(() {
        _probeOk = false;
        _probeMessage = 'Enter both Relay Server URL and pairing code first.';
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

  Future<void> _showTwoFactorDialog(AccountEngineConfig account, String promptMessage) async {
    final codeController = TextEditingController();
    final code = await showDialog<String>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => AlertDialog(
        title: const Text('Apple 2FA Verification'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(promptMessage),
            const SizedBox(height: 12),
            TextField(
              controller: codeController,
              keyboardType: TextInputType.number,
              decoration: const InputDecoration(labelText: '6-digit verification code'),
              autofocus: true,
            ),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.of(ctx).pop(), child: const Text('Cancel')),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(codeController.text.trim()),
            child: const Text('Verify'),
          ),
        ],
      ),
    );
    codeController.dispose();
    if (code == null || code.isEmpty || !mounted) return;

    try {
      final outcome = await _resolveBridge().submitTwoFactorCode(code: code);
      if (outcome.isRegistered) {
        await _persistRegisteredStatus(
          account,
          outcome.registrationStatus!,
          appleId: _appleIdController.text.trim(),
        );
      }
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(outcome.message)));
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('2FA failed: $e')));
    }
  }

  Future<void> _showAppleIdRegistrationDialog(AccountEngineConfig account) async {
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
                  'with a spare Apple ID — never your primary account. For ValidationRelay-plus, '
                  'keep "Report as Mac" enabled.',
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
                  onChanged: (_) => setDialogState(() {}),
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

    final bridge = _resolveBridge();
    if (!bridge.isNativeAvailable) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('rustpush native bridge is not loaded in this build.')),
      );
      return;
    }

    try {
      final outcome = await bridge.beginAppleIdRegistration(
        appleId: _appleIdController.text.trim(),
        password: password,
        relayHost: _relayHostController.text.trim(),
        relayCode: _relayCodeController.text.trim(),
        beeperToken: _beeperTokenController.text.trim().isEmpty ? null : _beeperTokenController.text.trim(),
        twoFactorCode: twoFactor.isEmpty ? null : twoFactor,
      );
      if (outcome.isRegistered) {
        await _persistRegisteredStatus(
          account,
          outcome.registrationStatus!,
          appleId: _appleIdController.text.trim(),
        );
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Registered ${outcome.registrationStatus!.handles.length} handle(s)')),
        );
      } else if (outcome.needsTwoFactor && mounted) {
        await _showTwoFactorDialog(account, outcome.message);
      } else if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(outcome.message)));
      }
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Registration failed: $e')),
      );
    }
  }

  Future<void> _showPhoneSmsPnrDialog(AccountEngineConfig account) async {
    await _saveRelayFields(account);
    if (!mounted) return;
    bool acknowledged = false;
    final phoneController = TextEditingController();
    final mccmncController = TextEditingController();
    final pushTokenController = TextEditingController();
    final sigController = TextEditingController();
    String? gatewayHint;

    final confirmed = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          title: const Row(
            children: [
              Icon(Icons.warning_amber_rounded, color: Colors.orange),
              SizedBox(width: 8),
              Expanded(child: Text('Phone Number (SMS PNR)')),
            ],
          ),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'Phone Number Registration (PNR) contacts Apple IDS using your carrier '
                  'silent-SMS verification response and your configured relay signer. '
                  'Apple can flag accounts/numbers used with unofficial clients; use a spare test setup.',
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: phoneController,
                  keyboardType: TextInputType.phone,
                  decoration: const InputDecoration(labelText: 'Phone Number (E.164, e.g. +15551234567)'),
                  onChanged: (_) => setDialogState(() {}),
                ),
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        controller: mccmncController,
                        decoration: const InputDecoration(labelText: 'MCC/MNC (e.g. 310260)'),
                      ),
                    ),
                    const SizedBox(width: 8),
                    TextButton(
                      onPressed: () async {
                        try {
                          final info = await _resolveBridge().getSmsGateway(mccmnc: mccmncController.text.trim());
                          setDialogState(() => gatewayHint = 'SMS gateway: ${info.gateway}');
                        } catch (e) {
                          setDialogState(() => gatewayHint = 'Lookup failed: $e');
                        }
                      },
                      child: const Text('Lookup'),
                    ),
                  ],
                ),
                if (gatewayHint != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: Text(gatewayHint!, style: Theme.of(ctx).textTheme.bodySmall),
                  ),
                const SizedBox(height: 8),
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        controller: pushTokenController,
                        decoration: const InputDecoration(labelText: 'APNs Push Token (hex)'),
                        onChanged: (_) => setDialogState(() {}),
                      ),
                    ),
                    const SizedBox(width: 8),
                    TextButton(
                      onPressed: () async {
                        try {
                          final hex = await _resolveBridge().getPushTokenHex(
                            relayHost: _relayHostController.text.trim(),
                            relayCode: _relayCodeController.text.trim(),
                            beeperToken: _beeperTokenController.text.trim().isEmpty
                                ? null
                                : _beeperTokenController.text.trim(),
                          );
                          pushTokenController.text = hex;
                          setDialogState(() {});
                        } catch (e) {
                          setDialogState(() => gatewayHint = 'Token failed: $e');
                        }
                      },
                      child: const Text('Fetch'),
                    ),
                  ],
                ),
                TextField(
                  controller: sigController,
                  maxLines: 2,
                  decoration: const InputDecoration(
                    labelText: 'Carrier REG-RESP Signature(s) (base64, comma-separated)',
                  ),
                  onChanged: (_) => setDialogState(() {}),
                ),
                const SizedBox(height: 8),
                CheckboxListTile(
                  contentPadding: EdgeInsets.zero,
                  value: acknowledged,
                  onChanged: (v) => setDialogState(() => acknowledged = v ?? false),
                  title: const Text(
                    'I understand the risks and am testing intentionally.',
                    style: TextStyle(fontSize: 13),
                  ),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.of(ctx).pop(false), child: const Text('Cancel')),
            FilledButton(
              onPressed: acknowledged &&
                      phoneController.text.trim().isNotEmpty &&
                      pushTokenController.text.trim().isNotEmpty &&
                      sigController.text.trim().isNotEmpty
                  ? () => Navigator.of(ctx).pop(true)
                  : null,
              child: const Text('Register Phone'),
            ),
          ],
        ),
      ),
    );

    final phone = phoneController.text.trim();
    final pushTokenHex = pushTokenController.text.trim();
    final sigs = sigController.text.split(',').map((s) => s.trim()).where((s) => s.isNotEmpty).toList();
    phoneController.dispose();
    mccmncController.dispose();
    pushTokenController.dispose();
    sigController.dispose();

    if (confirmed != true || !mounted) return;

    try {
      final status = await _resolveBridge().registerPhoneSms(
        phoneNumber: phone,
        relayHost: _relayHostController.text.trim(),
        relayCode: _relayCodeController.text.trim(),
        beeperToken: _beeperTokenController.text.trim().isEmpty ? null : _beeperTokenController.text.trim(),
        pushTokenHex: pushTokenHex,
        signaturesB64: sigs,
      );
      await _persistRegisteredStatus(account, status);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Phone registered (${status.handles.join(", ")})')),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('SMS PNR failed: $e')));
    }
  }

  Future<void> _showPhoneSmslessPnrDialog(AccountEngineConfig account) async {
    await _saveRelayFields(account);
    if (!mounted) return;
    bool acknowledged = false;
    final phoneController = TextEditingController();
    final hostController = TextEditingController();
    final sigController = TextEditingController();

    final confirmed = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          title: const Row(
            children: [
              Icon(Icons.warning_amber_rounded, color: Colors.orange),
              SizedBox(width: 8),
              Expanded(child: Text('Phone Number (SMS-less PNR)')),
            ],
          ),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'Submits a carrier-entitlement signature directly to Apple IDS '
                  '(`authenticate_smsless`) through your configured relay signer.',
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: phoneController,
                  keyboardType: TextInputType.phone,
                  decoration: const InputDecoration(labelText: 'Phone Number (E.164)'),
                  onChanged: (_) => setDialogState(() {}),
                ),
                TextField(
                  controller: hostController,
                  decoration: const InputDecoration(labelText: 'Entitlements Server URL'),
                  onChanged: (_) => setDialogState(() {}),
                ),
                TextField(
                  controller: sigController,
                  maxLines: 2,
                  decoration: const InputDecoration(labelText: 'Carrier Signature (base64)'),
                  onChanged: (_) => setDialogState(() {}),
                ),
                const SizedBox(height: 8),
                CheckboxListTile(
                  contentPadding: EdgeInsets.zero,
                  value: acknowledged,
                  onChanged: (v) => setDialogState(() => acknowledged = v ?? false),
                  title: const Text(
                    'I understand the risks and am testing intentionally.',
                    style: TextStyle(fontSize: 13),
                  ),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.of(ctx).pop(false), child: const Text('Cancel')),
            FilledButton(
              onPressed: acknowledged &&
                      phoneController.text.trim().isNotEmpty &&
                      hostController.text.trim().isNotEmpty &&
                      sigController.text.trim().isNotEmpty
                  ? () => Navigator.of(ctx).pop(true)
                  : null,
              child: const Text('Register Phone'),
            ),
          ],
        ),
      ),
    );

    final phone = phoneController.text.trim();
    final host = hostController.text.trim();
    final sig = sigController.text.trim();
    phoneController.dispose();
    hostController.dispose();
    sigController.dispose();

    if (confirmed != true || !mounted) return;

    try {
      final status = await _resolveBridge().registerPhoneSmsless(
        phoneNumber: phone,
        signatureB64: sig,
        entitlementsHost: host,
        relayHost: _relayHostController.text.trim(),
        relayCode: _relayCodeController.text.trim(),
        beeperToken: _beeperTokenController.text.trim().isEmpty ? null : _beeperTokenController.text.trim(),
      );
      await _persistRegisteredStatus(account, status);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Phone registered (${status.handles.join(", ")})')),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('SMS-less PNR failed: $e')));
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
                          Text(
                            'For ValidationRelay-plus: keep "Report as Mac" ON, and enter the '
                            'HTTPS base URL (not the /api/v1/provider WebSocket path).',
                            style: Theme.of(context).textTheme.bodySmall,
                          ),
                          const SizedBox(height: 12),
                          TextField(
                            controller: _relayHostController,
                            decoration: const InputDecoration(
                              labelText: 'Relay Server URL (HTTPS base)',
                              hintText: 'https://registration-relay.beeper.com',
                            ),
                          ),
                          const SizedBox(height: 12),
                          TextField(
                            controller: _relayCodeController,
                            decoration: const InputDecoration(
                              labelText: 'Relay Pairing Code (XXXX-XXXX-XXXX-XXXX)',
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
                                onPressed: () => _showAppleIdRegistrationDialog(active),
                                child: const Text('Register Apple ID'),
                              ),
                              OutlinedButton(
                                onPressed: () => _showPhoneSmsPnrDialog(active),
                                child: const Text('Register Phone (SMS)'),
                              ),
                              OutlinedButton(
                                onPressed: () => _showPhoneSmslessPnrDialog(active),
                                child: const Text('Register Phone (SMS-less)'),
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
                                : 'Status: Not registered. Live registration uses your configured relay signer and requires risk confirmation.',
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
