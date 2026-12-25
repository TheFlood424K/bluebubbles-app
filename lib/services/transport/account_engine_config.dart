import 'dart:convert';

import 'package:bluebubbles/services/backend/settings/shared_preferences_service.dart';
import 'package:get/get.dart';
import 'package:get_it/get_it.dart';

/// Supported messaging transport engines selectable per account.
enum TransportEngineKind {
  bluebubbles('bluebubbles', 'BlueBubbles Server'),
  rustpush('rustpush', 'rustpush (iPhone Relay)');
  // TODO(unitedbubbles/later): Add Mac-Hardware-Info (rustpush::MacOSConfig)
  // registration mode once an open-source replacement for closed-source
  // open-absinthe exists. See PHASE_2_REPORT.md.

  const TransportEngineKind(this.id, this.label);

  final String id;
  final String label;

  static TransportEngineKind fromId(String? id) {
    for (final kind in TransportEngineKind.values) {
      if (kind.id == id) return kind;
    }
    return TransportEngineKind.bluebubbles;
  }
}

/// Per-account transport engine selection and non-secret connection metadata.
///
/// Key material / IDS identity secrets stay inside the Rust keystore directory
/// (`<appData>/rustpush/<accountId>/`); only non-secret configuration and
/// key-age metadata live here so settings stay isolate-safe and inspectable.
class AccountEngineConfig {
  const AccountEngineConfig({
    required this.accountId,
    required this.displayName,
    this.engine = TransportEngineKind.bluebubbles,
    this.serverAddress,
    this.relayHost,
    this.relayCode,
    this.beeperToken,
    this.appleId,
    this.isRegistered = false,
    this.handles = const [],
    this.keyCreatedAtMs,
    this.lastRegistrationAtMs,
  });

  static const String defaultAccountId = 'default';

  /// Approximate Apple IDS certificate / device key re-sign window in days.
  static const int keyResignWindowDays = 90;

  /// Warning threshold before the re-sign window expires.
  static const int keyWarningThresholdDays = 60;

  final String accountId;
  final String displayName;
  final TransportEngineKind engine;
  final String? serverAddress;
  final String? relayHost;
  final String? relayCode;
  final String? beeperToken;
  final String? appleId;
  final bool isRegistered;
  final List<String> handles;
  final int? keyCreatedAtMs;
  final int? lastRegistrationAtMs;

  /// Age of the current device signing key in whole days, or `null` if unset.
  int? keyAgeDays({DateTime? now}) {
    final createdMs = keyCreatedAtMs ?? lastRegistrationAtMs;
    if (createdMs == null || createdMs <= 0) return null;
    final ref = now ?? DateTime.now().toUtc();
    final created = DateTime.fromMillisecondsSinceEpoch(createdMs, isUtc: true);
    final diff = ref.difference(created).inDays;
    return diff < 0 ? 0 : diff;
  }

  /// Estimated days remaining before the ~90-day re-sign window.
  int? daysUntilResign({DateTime? now}) {
    final age = keyAgeDays(now: now);
    if (age == null) return null;
    return keyResignWindowDays - age;
  }

  AccountEngineConfig copyWith({
    String? accountId,
    String? displayName,
    TransportEngineKind? engine,
    String? serverAddress,
    bool clearServerAddress = false,
    String? relayHost,
    bool clearRelayHost = false,
    String? relayCode,
    bool clearRelayCode = false,
    String? beeperToken,
    bool clearBeeperToken = false,
    String? appleId,
    bool clearAppleId = false,
    bool? isRegistered,
    List<String>? handles,
    int? keyCreatedAtMs,
    bool clearKeyCreatedAtMs = false,
    int? lastRegistrationAtMs,
    bool clearLastRegistrationAtMs = false,
  }) {
    return AccountEngineConfig(
      accountId: accountId ?? this.accountId,
      displayName: displayName ?? this.displayName,
      engine: engine ?? this.engine,
      serverAddress: clearServerAddress ? null : (serverAddress ?? this.serverAddress),
      relayHost: clearRelayHost ? null : (relayHost ?? this.relayHost),
      relayCode: clearRelayCode ? null : (relayCode ?? this.relayCode),
      beeperToken: clearBeeperToken ? null : (beeperToken ?? this.beeperToken),
      appleId: clearAppleId ? null : (appleId ?? this.appleId),
      isRegistered: isRegistered ?? this.isRegistered,
      handles: handles ?? this.handles,
      keyCreatedAtMs: clearKeyCreatedAtMs ? null : (keyCreatedAtMs ?? this.keyCreatedAtMs),
      lastRegistrationAtMs:
          clearLastRegistrationAtMs ? null : (lastRegistrationAtMs ?? this.lastRegistrationAtMs),
    );
  }

  Map<String, dynamic> toJson() => {
        'accountId': accountId,
        'displayName': displayName,
        'engine': engine.id,
        if (serverAddress != null) 'serverAddress': serverAddress,
        if (relayHost != null) 'relayHost': relayHost,
        if (relayCode != null) 'relayCode': relayCode,
        if (beeperToken != null) 'beeperToken': beeperToken,
        if (appleId != null) 'appleId': appleId,
        'isRegistered': isRegistered,
        'handles': handles,
        if (keyCreatedAtMs != null) 'keyCreatedAtMs': keyCreatedAtMs,
        if (lastRegistrationAtMs != null) 'lastRegistrationAtMs': lastRegistrationAtMs,
      };

  factory AccountEngineConfig.fromJson(Map<String, dynamic> json) {
    final rawHandles = json['handles'];
    return AccountEngineConfig(
      accountId: (json['accountId'] as String?)?.trim().isNotEmpty == true
          ? (json['accountId'] as String).trim()
          : defaultAccountId,
      displayName: (json['displayName'] as String?)?.trim().isNotEmpty == true
          ? (json['displayName'] as String).trim()
          : 'Primary Account',
      engine: TransportEngineKind.fromId(json['engine'] as String?),
      serverAddress: json['serverAddress'] as String?,
      relayHost: json['relayHost'] as String?,
      relayCode: json['relayCode'] as String?,
      beeperToken: json['beeperToken'] as String?,
      appleId: json['appleId'] as String?,
      isRegistered: json['isRegistered'] == true,
      handles: rawHandles is List ? rawHandles.whereType<String>().toList(growable: false) : const [],
      keyCreatedAtMs: (json['keyCreatedAtMs'] as num?)?.toInt(),
      lastRegistrationAtMs: (json['lastRegistrationAtMs'] as num?)?.toInt(),
    );
  }

  factory AccountEngineConfig.defaultAccount() => const AccountEngineConfig(
        accountId: defaultAccountId,
        displayName: 'Primary Account',
        engine: TransportEngineKind.bluebubbles,
      );
}

/// Persists per-account engine selections in [SharedPreferencesService].
///
/// Always falls back to a single `default` account using
/// [TransportEngineKind.bluebubbles] so existing installs see zero behavior change.
class AccountEngineStore {
  AccountEngineStore._();

  static const String _accountsKey = 'ub_account_engines_v1';
  static const String _activeAccountKey = 'ub_active_account_id_v1';

  static final RxList<AccountEngineConfig> accountsRx = <AccountEngineConfig>[].obs;
  static final RxString activeAccountIdRx = AccountEngineConfig.defaultAccountId.obs;

  static SharedPreferencesService? get _prefsOrNull =>
      GetIt.I.isRegistered<SharedPreferencesService>() ? PrefsSvc : null;

  static bool _listsEqual(List<AccountEngineConfig> a, List<AccountEngineConfig> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (jsonEncode(a[i].toJson()) != jsonEncode(b[i].toJson())) return false;
    }
    return true;
  }

  /// Ensures accounts are loaded into reactive state without triggering
  /// redundant `Obx` rebuilds when already populated.
  static List<AccountEngineConfig> ensureLoaded({SharedPreferencesService? prefs}) {
    if (accountsRx.isNotEmpty) return accountsRx;
    return load(prefs: prefs);
  }

  /// Loads persisted accounts into reactive state (synchronous from cached prefs).
  static List<AccountEngineConfig> load({SharedPreferencesService? prefs}) {
    final store = prefs ?? _prefsOrNull;
    if (store == null) {
      final fallback = [AccountEngineConfig.defaultAccount()];
      if (!_listsEqual(accountsRx, fallback)) {
        accountsRx.assignAll(fallback);
      }
      if (activeAccountIdRx.value != AccountEngineConfig.defaultAccountId) {
        activeAccountIdRx.value = AccountEngineConfig.defaultAccountId;
      }
      return fallback;
    }

    // ignore: deprecated_member_use
    final rawList = store.i.getString(_accountsKey);
    // ignore: deprecated_member_use
    final savedActive = store.i.getString(_activeAccountKey);

    List<AccountEngineConfig> parsed = [];
    if (rawList != null && rawList.isNotEmpty) {
      try {
        final decoded = jsonDecode(rawList);
        if (decoded is List) {
          parsed = decoded
              .whereType<Map>()
              .map((m) => AccountEngineConfig.fromJson(m.cast<String, dynamic>()))
              .toList();
        }
      } catch (_) {
        parsed = [];
      }
    }

    if (parsed.isEmpty) {
      parsed = [AccountEngineConfig.defaultAccount()];
    }

    final activeId = (savedActive != null && parsed.any((a) => a.accountId == savedActive))
        ? savedActive
        : parsed.first.accountId;

    if (!_listsEqual(accountsRx, parsed)) {
      accountsRx.assignAll(parsed);
    }
    if (activeAccountIdRx.value != activeId) {
      activeAccountIdRx.value = activeId;
    }
    return parsed;
  }

  static AccountEngineConfig activeAccount({SharedPreferencesService? prefs}) {
    if (accountsRx.isEmpty) load(prefs: prefs);
    final activeId = activeAccountIdRx.value;
    return accountsRx.firstWhere(
      (a) => a.accountId == activeId,
      orElse: () => accountsRx.isNotEmpty ? accountsRx.first : AccountEngineConfig.defaultAccount(),
    );
  }

  static AccountEngineConfig? byId(String accountId, {SharedPreferencesService? prefs}) {
    if (accountsRx.isEmpty) load(prefs: prefs);
    for (final account in accountsRx) {
      if (account.accountId == accountId) return account;
    }
    return null;
  }

  static Future<void> saveAccount(
    AccountEngineConfig config, {
    bool setActive = false,
    SharedPreferencesService? prefs,
  }) async {
    if (accountsRx.isEmpty) load(prefs: prefs);
    final list = List<AccountEngineConfig>.from(accountsRx);
    final index = list.indexWhere((a) => a.accountId == config.accountId);
    if (index >= 0) {
      list[index] = config;
    } else {
      list.add(config);
    }
    accountsRx.assignAll(list);
    if (setActive) {
      activeAccountIdRx.value = config.accountId;
    }
    await _persist(list, activeAccountIdRx.value, prefs: prefs);
  }

  static Future<void> setActiveAccount(String accountId, {SharedPreferencesService? prefs}) async {
    if (accountsRx.isEmpty) load(prefs: prefs);
    if (!accountsRx.any((a) => a.accountId == accountId)) return;
    activeAccountIdRx.value = accountId;
    await _persist(List<AccountEngineConfig>.from(accountsRx), accountId, prefs: prefs);
  }

  static Future<void> removeAccount(String accountId, {SharedPreferencesService? prefs}) async {
    if (accountsRx.isEmpty) load(prefs: prefs);
    if (accountId == AccountEngineConfig.defaultAccountId && accountsRx.length <= 1) return;
    final list = accountsRx.where((a) => a.accountId != accountId).toList();
    if (list.isEmpty) list.add(AccountEngineConfig.defaultAccount());
    final nextActive = list.any((a) => a.accountId == activeAccountIdRx.value)
        ? activeAccountIdRx.value
        : list.first.accountId;
    accountsRx.assignAll(list);
    activeAccountIdRx.value = nextActive;
    await _persist(list, nextActive, prefs: prefs);
  }

  static Future<void> _persist(
    List<AccountEngineConfig> accounts,
    String activeId, {
    SharedPreferencesService? prefs,
  }) async {
    final store = prefs ?? _prefsOrNull;
    if (store == null) return;
    final encoded = jsonEncode(accounts.map((a) => a.toJson()).toList());
    // ignore: deprecated_member_use
    await store.i.setString(_accountsKey, encoded);
    // ignore: deprecated_member_use
    await store.i.setString(_activeAccountKey, activeId);
  }

  /// Helper for pure unit tests using in-memory state.
  static void resetInMemoryForTest({
    List<AccountEngineConfig>? accounts,
    String? activeAccountId,
  }) {
    final next = accounts ?? [AccountEngineConfig.defaultAccount()];
    accountsRx.assignAll(next);
    activeAccountIdRx.value = activeAccountId ?? next.first.accountId;
  }
}
