import 'package:bluebubbles/app/layouts/settings/pages/misc/diagnostics_panel.dart';
import 'package:bluebubbles/app/layouts/settings/widgets/settings_widgets.dart';
import 'package:bluebubbles/helpers/helpers.dart';
import 'package:bluebubbles/services/services.dart';
import 'package:bluebubbles/utils/logger/logger.dart';
import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:get/get.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:uuid/uuid.dart';

/// Shows step-by-step instructions for installing `ValidationRelay-plus`
/// (`Relay+`) on a TrollStore-enabled or jailbroken iPhone.
Future<void> showRelayPlusInstallGuideDialog(BuildContext context) async {
  const tipaUrl =
      'https://github.com/mkitchingh/ValidationRelay-plus/releases/latest/download/ValidationRelay.tipa';
  await showDialog<void>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: const Text('Install Relay+ on iPhone'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'Requires an iPhone with TrollStore installed (or a jailbroken '
              'iPhone with TrollStore / AppSync; TrollStore is recommended via '
              'ios.cfw.guide/installing-trollstore).',
            ),
            const SizedBox(height: 12),
            const Text(
              '1. Download ValidationRelay.tipa on your iPhone (or AirDrop it from another device):',
              style: TextStyle(fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 4),
            SelectableText(
              tipaUrl,
              style: Theme.of(ctx).textTheme.bodySmall,
            ),
            const SizedBox(height: 10),
            const Text(
              '2. Install with TrollStore:',
              style: TextStyle(fontWeight: FontWeight.w600),
            ),
            const Text(
              'Open ValidationRelay.tipa in TrollStore and tap Install. It '
              'installs as "Relay+" on your Home Screen (and upgrades over '
              'stock ValidationRelay while keeping your code).',
            ),
            const SizedBox(height: 10),
            const Text(
              '3. Configure & back up:',
              style: TextStyle(fontWeight: FontWeight.w600),
            ),
            const Text(
              '• Open Relay+ and keep "Report as Mac" ON (default on new installs).\n'
              '• Tap Copy Identity and save the serial/UUID somewhere safe — '
              'Apple activates each serial only once.\n'
              '• Enter the HTTPS base URL (not /api/v1/provider) and your '
              'XXXX-XXXX-XXXX-XXXX pairing code in UnitedBubbles.',
            ),
          ],
        ),
      ),
      actions: [
        TextButton.icon(
          onPressed: () async {
            await Clipboard.setData(const ClipboardData(text: tipaUrl));
            if (ctx.mounted) {
              ScaffoldMessenger.of(ctx).showSnackBar(
                const SnackBar(content: Text('Copied ValidationRelay.tipa URL')),
              );
            }
          },
          icon: const Icon(Icons.copy, size: 16),
          label: const Text('Copy .tipa URL'),
        ),
        FilledButton(
          onPressed: () => Navigator.of(ctx).pop(),
          child: const Text('Done'),
        ),
      ],
    ),
  );
}

/// Per-account messaging engine picker (BlueBubbles Server vs rustpush) and
/// existing TaeHagen / OpenBubbles / ValidationRelay-plus relay signer config.
///
/// Any live Apple ID or Phone Number Registration (PNR) attempt is strictly
/// gated behind an explicit spare-account risk acknowledgment dialog.
class EngineSettingsPanel extends StatefulWidget {
  const EngineSettingsPanel({
    super.key,
    this.rustpushBridge,
    this.pnrSmsClient,
  });

  final RustpushBridgeClient? rustpushBridge;
  final PnrSmsClient? pnrSmsClient;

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
    AccountEngineStore.ensureLoaded();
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

  PnrSmsClient _resolvePnrSmsClient() => widget.pnrSmsClient ?? MethodChannelPnrSmsClient();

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
    } catch (e, s) {
      Logger.error('Failed to switch engine', error: e, trace: s, tag: 'EngineSettingsPanel');
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Failed to switch engine: $e')),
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
    final pnrClient = _resolvePnrSmsClient();
    bool acknowledged = false;
    bool collecting = false;
    bool dialogOpen = true;
    String? gatewayHint;
    String? collectStatus;
    bool collectIsError = false;
    List<PnrSimInfo> sims = const [];
    int? selectedSubId;

    final phoneController = TextEditingController();
    final mccmncController = TextEditingController();
    final gatewayController = TextEditingController();
    final pushTokenController = TextEditingController();
    final sigController = TextEditingController();

    Future<void> detectSim(void Function(VoidCallback) setDialogState, {required bool requestPermission}) async {
      try {
        if (requestPermission) {
          await [Permission.phone, Permission.sms].request();
        } else if (!await Permission.phone.isGranted) {
          return;
        }
        final state = await pnrClient.getSimInfo();
        if (!dialogOpen) return;
        setDialogState(() {
          sims = state.sims;
          selectedSubId = state.subscriptionId ?? (sims.isNotEmpty ? sims.first.subscriptionId : null);
          if (mccmncController.text.trim().isEmpty && state.mccMnc.isNotEmpty) {
            mccmncController.text = state.mccMnc;
          }
          if (phoneController.text.trim().isEmpty && state.phoneNumber.isNotEmpty) {
            phoneController.text = state.phoneNumber;
          }
          if (state.mccMnc.isNotEmpty || state.carrierName.isNotEmpty) {
            final label = [
              if (state.carrierName.isNotEmpty) state.carrierName,
              if (state.mccMnc.isNotEmpty) '(${state.mccMnc})',
            ].join(' ');
            gatewayHint = 'Detected SIM: $label';
          } else if (requestPermission) {
            gatewayHint = 'No active SIM MCC/MNC detected. Enter it manually.';
          }
        });
      } catch (e) {
        if (!dialogOpen) return;
        setDialogState(() => gatewayHint = 'SIM detection failed: $e');
      }
    }

    void applyCapturedResponse(PnrRegResponse resp, void Function(VoidCallback) setDialogState) {
      if (resp.phoneNumber.isNotEmpty && phoneController.text.trim().isEmpty) {
        phoneController.text = resp.phoneNumber;
      }
      sigController.text = resp.signatureB64;
      setDialogState(() {
        collectIsError = false;
        collectStatus = 'Captured REG-RESP via ${resp.source}'
            '${resp.phoneNumber.isNotEmpty ? ' for ${resp.phoneNumber}' : ''}. '
            'Tap "Register Phone" to complete registration.';
      });
    }

    Future<void> runAutoCollect(
      void Function(VoidCallback) setDialogState, {
      required bool sendSms,
    }) async {
      if (collecting) return;
      setDialogState(() {
        collecting = true;
        collectIsError = false;
        collectStatus = 'Requesting SMS permissions…';
      });
      try {
        final requiredPerms = <Permission>[
          Permission.sms,
          if (sendSms) Permission.phone,
        ];
        final statuses = await requiredPerms.request();
        final smsStatus = statuses[Permission.sms];
        if (smsStatus != null && !smsStatus.isGranted) {
          throw StateError(
            'SMS permission is required to ${sendSms ? 'send REG-REQ and ' : ''}receive REG-RESP.',
          );
        }

        if (sendSms) {
          if (mccmncController.text.trim().isEmpty) {
            final simState = await pnrClient.getSimInfo();
            if (dialogOpen) {
              setDialogState(() {
                sims = simState.sims;
                selectedSubId ??= simState.subscriptionId;
                if (simState.mccMnc.isNotEmpty) mccmncController.text = simState.mccMnc;
                if (phoneController.text.trim().isEmpty && simState.phoneNumber.isNotEmpty) {
                  phoneController.text = simState.phoneNumber;
                }
              });
            }
          }

          if (gatewayController.text.trim().isEmpty) {
            final mccmnc = mccmncController.text.trim();
            if (mccmnc.isEmpty) {
              throw StateError('Enter MCC/MNC or a carrier SMS gateway number first.');
            }
            if (!dialogOpen) return;
            setDialogState(() => collectStatus = 'Looking up carrier SMS gateway for $mccmnc…');
            final info = await _resolveBridge().getSmsGateway(mccmnc: mccmnc);
            gatewayController.text = info.gateway;
            if (dialogOpen) {
              setDialogState(() => gatewayHint = 'SMS gateway: ${info.gateway}');
            }
          }

          if (pushTokenController.text.trim().isEmpty) {
            if (!dialogOpen) return;
            setDialogState(() => collectStatus = 'Fetching APNs push token via relay…');
            final hex = await _resolveBridge().getPushTokenHex(
              relayHost: _relayHostController.text.trim(),
              relayCode: _relayCodeController.text.trim(),
              beeperToken: _beeperTokenController.text.trim().isEmpty
                  ? null
                  : _beeperTokenController.text.trim(),
            );
            pushTokenController.text = hex;
          }
        }

        if (!dialogOpen) return;
        final gateway = gatewayController.text.trim();
        final pushTokenHex = pushTokenController.text.trim();
        final requestId = sendSms ? generatePnrRequestId() : null;
        setDialogState(() {
          collectStatus = sendSms
              ? 'Sending REG-REQ (r=$requestId) to $gateway and waiting for REG-RESP…'
              : 'Listening for incoming REG-RESP SMS (data SMS, text SMS, inbox)…';
        });

        final captured = await pnrClient.sendAndWaitForRegResp(
          gateway: gateway,
          pushTokenHex: pushTokenHex,
          requestId: requestId,
          subscriptionId: selectedSubId,
          sendSms: sendSms,
        );
        if (!dialogOpen) return;
        applyCapturedResponse(captured, setDialogState);
      } on PlatformException catch (e) {
        if (!dialogOpen) return;
        setDialogState(() {
          collectIsError = true;
          collectStatus = e.message ?? e.code;
        });
      } catch (e) {
        if (!dialogOpen) return;
        setDialogState(() {
          collectIsError = true;
          collectStatus = '$e';
        });
      } finally {
        if (dialogOpen) {
          setDialogState(() => collecting = false);
        }
      }
    }

    Future<void> scanInbox(void Function(VoidCallback) setDialogState) async {
      try {
        final status = await Permission.sms.request();
        if (!status.isGranted) {
          throw StateError('SMS permission is required to scan your inbox for REG-RESP.');
        }
        final resp = await pnrClient.scanInboxRecent();
        if (!dialogOpen) return;
        if (resp == null) {
          setDialogState(() {
            collectIsError = false;
            collectStatus = 'No recent REG-RESP message found in SMS inbox (last 10 min).';
          });
          return;
        }
        applyCapturedResponse(resp, setDialogState);
      } catch (e) {
        if (!dialogOpen) return;
        setDialogState(() {
          collectIsError = true;
          collectStatus = 'Inbox scan failed: $e';
        });
      }
    }

    bool triggeredInitialSimCheck = false;
    bool? confirmed;
    try {
      confirmed = await showDialog<bool>(
        context: context,
        barrierDismissible: false,
        builder: (ctx) => StatefulBuilder(
          builder: (ctx, setDialogState) {
            if (!triggeredInitialSimCheck) {
              triggeredInitialSimCheck = true;
              Future.microtask(() => detectSim(setDialogState, requestPermission: false));
            }
            return AlertDialog(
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
                      'Sending REG-REQ may incur 1 international/short-code SMS charge. '
                      'Apple can flag accounts/numbers used with unofficial clients; use a spare test setup.',
                    ),
                    const SizedBox(height: 12),
                    if (sims.length > 1) ...[
                      DropdownButtonFormField<int>(
                        value: selectedSubId,
                        decoration: const InputDecoration(labelText: 'SIM Slot'),
                        items: sims
                            .where((s) => s.subscriptionId != null)
                            .map((s) => DropdownMenuItem<int>(
                                  value: s.subscriptionId,
                                  child: Text(s.displayLabel, overflow: TextOverflow.ellipsis),
                                ))
                            .toList(),
                        onChanged: collecting
                            ? null
                            : (val) {
                                final picked = sims.firstWhereOrNull((s) => s.subscriptionId == val);
                                setDialogState(() {
                                  selectedSubId = val;
                                  if (picked != null) {
                                    if (picked.mccMnc.isNotEmpty) mccmncController.text = picked.mccMnc;
                                    if (picked.phoneNumber.isNotEmpty) {
                                      phoneController.text = picked.phoneNumber;
                                    }
                                  }
                                });
                              },
                      ),
                      const SizedBox(height: 8),
                    ],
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
                        TextButton(
                          onPressed: collecting
                              ? null
                              : () => detectSim(setDialogState, requestPermission: true),
                          child: const Text('Detect SIM'),
                        ),
                        TextButton(
                          onPressed: collecting
                              ? null
                              : () async {
                                  try {
                                    final info = await _resolveBridge()
                                        .getSmsGateway(mccmnc: mccmncController.text.trim());
                                    if (!dialogOpen) return;
                                    gatewayController.text = info.gateway;
                                    setDialogState(() => gatewayHint = 'SMS gateway: ${info.gateway}');
                                  } catch (e) {
                                    if (!dialogOpen) return;
                                    setDialogState(() => gatewayHint = 'Lookup failed: $e');
                                  }
                                },
                          child: const Text('Lookup'),
                        ),
                      ],
                    ),
                    TextField(
                      controller: gatewayController,
                      decoration: const InputDecoration(
                        labelText: 'Carrier SMS Gateway (auto-looked up if blank)',
                      ),
                      onChanged: (_) => setDialogState(() {}),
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
                          onPressed: collecting
                              ? null
                              : () async {
                                  try {
                                    final hex = await _resolveBridge().getPushTokenHex(
                                      relayHost: _relayHostController.text.trim(),
                                      relayCode: _relayCodeController.text.trim(),
                                      beeperToken: _beeperTokenController.text.trim().isEmpty
                                          ? null
                                          : _beeperTokenController.text.trim(),
                                    );
                                    if (!dialogOpen) return;
                                    pushTokenController.text = hex;
                                    setDialogState(() {});
                                  } catch (e) {
                                    if (!dialogOpen) return;
                                    setDialogState(() => gatewayHint = 'Token failed: $e');
                                  }
                                },
                          child: const Text('Fetch'),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 8,
                      runSpacing: 4,
                      children: [
                        FilledButton.tonalIcon(
                          icon: collecting
                              ? const SizedBox(
                                  width: 14,
                                  height: 14,
                                  child: CircularProgressIndicator(strokeWidth: 2),
                                )
                              : const Icon(Icons.sms_outlined, size: 18),
                          label: const Text('Send & Auto-Capture'),
                          onPressed: acknowledged && !collecting
                              ? () => runAutoCollect(setDialogState, sendSms: true)
                              : null,
                        ),
                        OutlinedButton(
                          onPressed: collecting
                              ? null
                              : () => runAutoCollect(setDialogState, sendSms: false),
                          child: const Text('Listen Only'),
                        ),
                        OutlinedButton(
                          onPressed: collecting ? null : () => scanInbox(setDialogState),
                          child: const Text('Scan Inbox'),
                        ),
                        if (collecting)
                          TextButton(
                            onPressed: () => pnrClient.cancel(),
                            child: const Text('Cancel Capture'),
                          ),
                      ],
                    ),
                    if (collectStatus != null)
                      Padding(
                        padding: const EdgeInsets.only(top: 6),
                        child: Text(
                          collectStatus!,
                          style: Theme.of(ctx).textTheme.bodySmall?.copyWith(
                                color: collectIsError ? Theme.of(ctx).colorScheme.error : null,
                              ),
                        ),
                      ),
                    const SizedBox(height: 8),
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
                TextButton(
                  onPressed: () async {
                    if (collecting) await pnrClient.cancel();
                    if (ctx.mounted) Navigator.of(ctx).pop(false);
                  },
                  child: const Text('Cancel'),
                ),
                FilledButton(
                  onPressed: !collecting &&
                          acknowledged &&
                          phoneController.text.trim().isNotEmpty &&
                          pushTokenController.text.trim().isNotEmpty &&
                          sigController.text.trim().isNotEmpty
                      ? () => Navigator.of(ctx).pop(true)
                      : null,
                  child: const Text('Register Phone'),
                ),
              ],
            );
          },
        ),
      );
    } finally {
      dialogOpen = false;
      if (collecting) {
        await pnrClient.cancel();
      }
    }

    final phone = phoneController.text.trim();
    final pushTokenHex = pushTokenController.text.trim();
    final sigs = sigController.text.split(',').map((s) => s.trim()).where((s) => s.isNotEmpty).toList();
    phoneController.dispose();
    mccmncController.dispose();
    gatewayController.dispose();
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
                  '(`authenticate_smsless`) through your configured relay signer. '
                  'Note: Android restricts automatic EAP-AKA SIM challenges to carrier-privileged '
                  'apps; use SMS PNR for automatic on-device code collection.',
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
                    Material(
                      type: MaterialType.transparency,
                      child: RadioListTile<String>(
                        value: accounts[i].accountId,
                        groupValue: active.accountId,
                        onChanged: (_) => _selectAccount(accounts[i]),
                        title: Text(accounts[i].displayName),
                        subtitle: Text('${accounts[i].engine.label} • ID: ${accounts[i].accountId}'),
                      ),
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
                    Material(
                      type: MaterialType.transparency,
                      child: RadioListTile<TransportEngineKind>(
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
                              ? 'Connects to an always-on BlueBubbles Mac server (HTTP + Socket.IO + FCM).'
                              : 'Direct iMessage via OpenBubbles/rustpush (SSPL v1) using a jailbroken iPhone running ValidationRelay-plus.',
                        ),
                      ),
                    ),
                  ],
                  // TODO(unitedbubbles/later): Mac-Hardware-Info registration mode (OABS QR/code).
                  // Deferred because rustpush::MacOSConfig requires closed-source open-absinthe.
                  SettingsDivider(color: context.theme.colorScheme.surfaceVariant),
                  Material(
                    type: MaterialType.transparency,
                    child: ListTile(
                      enabled: true,
                      leading: const Radio<bool>(
                        value: true,
                        groupValue: false,
                        onChanged: null,
                      ),
                      title: Row(
                        children: [
                          const Expanded(child: Text('rustpush (Mac-Hardware-Info)')),
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                            decoration: BoxDecoration(
                              borderRadius: BorderRadius.circular(12),
                              color: context.theme.colorScheme.surfaceContainerHighest,
                            ),
                            child: Text(
                              'Later',
                              style: Theme.of(context).textTheme.labelSmall,
                            ),
                          ),
                        ],
                      ),
                      subtitle: const Text(
                        'One-time Mac hardware IDs (OABS QR/code) without an iPhone relay. '
                        'Placeholder only — requires an open-source replacement for closed-source open-absinthe.',
                      ),
                      onTap: () {
                        showDialog<void>(
                          context: context,
                          builder: (ctx) => AlertDialog(
                            title: const Text('Mac-Hardware-Info (Planned Later)'),
                            content: const Text(
                              'This registration mode is a placeholder for a later project.\n\n'
                              'OpenBubbles/Mac-Hardware-Info exports Mac hardware identifiers '
                              'for rustpush::MacOSConfig, but generating validation data on Android '
                              'depends on the closed-source open-absinthe crate (public rustpush '
                              'ships only a mock stub).\n\n'
                              'Use BlueBubbles Server or rustpush (iPhone Relay) for now.',
                            ),
                            actions: [
                              TextButton(
                                onPressed: () => Navigator.of(ctx).pop(),
                                child: const Text('OK'),
                              ),
                            ],
                          ),
                        );
                      },
                    ),
                  ),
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
                          Align(
                            alignment: Alignment.centerLeft,
                            child: TextButton.icon(
                              onPressed: () => showRelayPlusInstallGuideDialog(context),
                              icon: const Icon(Icons.help_outline, size: 18),
                              label: const Text('iPhone Relay+ Install Guide (TrollStore / Jailbreak)'),
                            ),
                          ),
                          const SizedBox(height: 8),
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
