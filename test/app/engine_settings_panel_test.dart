import 'package:bluebubbles/app/layouts/settings/pages/server/engine_settings_panel.dart';
import 'package:bluebubbles/database/models.dart';
import 'package:bluebubbles/helpers/helpers.dart';
import 'package:bluebubbles/services/services.dart';
import 'package:bluebubbles/utils/logger/logger.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:get_it/get_it.dart';

class _FakeSettingsService extends Fake implements SettingsService {
  @override
  Settings settings = Settings();
}

class _FakeThemesService extends Fake implements ThemesService {
  @override
  bool inDarkMode(BuildContext context) => false;
}

class _FakeLifecycleService extends Fake implements LifecycleService {
  @override
  bool isBubble = false;
}

void main() {
  setUpAll(() {
    if (!GetIt.I.isRegistered<BaseLogger>()) {
      GetIt.I.registerSingleton<BaseLogger>(BaseLogger());
    }
    if (!GetIt.I.isRegistered<SettingsService>()) {
      GetIt.I.registerSingleton<SettingsService>(_FakeSettingsService());
    }
    if (!GetIt.I.isRegistered<ThemesService>()) {
      GetIt.I.registerSingleton<ThemesService>(_FakeThemesService());
    }
    if (!GetIt.I.isRegistered<LifecycleService>()) {
      GetIt.I.registerSingleton<LifecycleService>(_FakeLifecycleService());
    }
  });

  for (final skin in Skins.values) {
    testWidgets('EngineSettingsPanel pushes and renders cleanly on $skin', (tester) async {
      SettingsSvc.settings.skin.value = skin;
      AccountEngineStore.accountsRx.clear();
      AccountEngineStore.activeAccountIdRx.value = AccountEngineConfig.defaultAccountId;
      AccountEngineStore.ensureLoaded();

      await tester.pumpWidget(
        GetMaterialApp(
          theme: ThemeData.light(useMaterial3: true),
          home: Builder(
            builder: (context) => Scaffold(
              body: Obx(() {
                final active = AccountEngineStore.activeAccount();
                return ElevatedButton(
                  onPressed: () {
                    Navigator.of(context).push(
                      MaterialPageRoute(builder: (_) => const EngineSettingsPanel()),
                    );
                  },
                  child: Text('Open ${active.engine.id}'),
                );
              }),
            ),
          ),
        ),
      );

      await tester.tap(find.byType(ElevatedButton));
      await tester.pumpAndSettle();

      expect(find.text('Engine & Accounts'), findsWidgets);
      expect(find.text('BlueBubbles Server'), findsOneWidget);
      expect(find.text('rustpush (iPhone Relay)'), findsOneWidget);
      expect(find.text('rustpush (Mac-Hardware-Info)'), findsOneWidget);
    });
  }

  testWidgets('EngineSettingsPanel renders rustpush relay configuration cleanly', (tester) async {
    SettingsSvc.settings.skin.value = Skins.Material;
    AccountEngineStore.accountsRx.assignAll([
      const AccountEngineConfig(
        accountId: AccountEngineConfig.defaultAccountId,
        displayName: 'Primary Account',
        engine: TransportEngineKind.rustpush,
      ),
    ]);
    AccountEngineStore.activeAccountIdRx.value = AccountEngineConfig.defaultAccountId;

    await tester.binding.setSurfaceSize(const Size(800, 1800));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await tester.pumpWidget(
      GetMaterialApp(
        theme: ThemeData.light(useMaterial3: true),
        home: const EngineSettingsPanel(),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.textContaining(RegExp(r'relay signer configuration', caseSensitive: false)), findsOneWidget);
    expect(find.text('iPhone Relay+ Install Guide (TrollStore / Jailbreak)'), findsOneWidget);
    expect(find.text('Register Phone (SMS)'), findsOneWidget);
    expect(find.text('Open Engine Diagnostics'), findsOneWidget);
  });
}
