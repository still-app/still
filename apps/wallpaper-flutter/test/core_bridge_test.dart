import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:still_desktop/models/persisted_app_data.dart';
import 'package:still_desktop/models/rotation_rule.dart';
import 'package:still_desktop/platform/portable_paths.dart';
import 'package:still_desktop/platform/wallpaper_platform.dart';
import 'package:still_desktop/services/app_state_repository.dart';
import 'package:still_desktop/services/core_bridge.dart';
import 'package:still_desktop/services/core_favorites.dart';
import 'package:still_desktop/services/local_library_repository.dart';
import 'package:still_desktop/services/portable_data_service.dart';
import 'package:still_desktop/services/wallpaper_application_service.dart';
import 'package:still_desktop/state/still_app_state.dart';

import 'support/state_fixture_actions.dart';
import 'support/ui_test_platform.dart';

/// This test restores one known saved display; host monitor discovery belongs
/// to the platform tests and must not reassign this fixture's stable binding.
class _PersistedDisplayPlatform extends FakeWallpaperPlatform {
  _PersistedDisplayPlatform(String imagePath)
    : super(desktopSnapshot: {'native-display': imagePath});

  @override
  Future<List<DisplayDescriptor>> listDisplays() async => const [
    DisplayDescriptor(
      id: 'native-display',
      name: 'Saved fixture display',
      width: 1920,
      height: 1080,
      scale: 1,
      isPrimary: true,
    ),
  ];
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('native bridge shares one portable SQLite core with Flutter', () async {
    final workspace = Directory.current.parent.parent.absolute;
    final libraryName = Platform.isWindows
        ? 'wallpaper_flutter_bridge.dll'
        : Platform.isMacOS
        ? 'libwallpaper_flutter_bridge.dylib'
        : 'libwallpaper_flutter_bridge.so';
    final explicitLibrary = Platform.environment['STILL_TEST_CORE_LIBRARY'];
    final library = File(
      explicitLibrary ??
          '${workspace.path}${Platform.pathSeparator}target${Platform.pathSeparator}debug${Platform.pathSeparator}$libraryName',
    ).absolute;
    if (explicitLibrary == null && !library.existsSync()) {
      markTestSkipped('Build wallpaper-flutter-bridge before this test');
      return;
    }
    expect(
      library.existsSync(),
      isTrue,
      reason:
          'STILL_TEST_CORE_LIBRARY must identify an existing native library',
    );
    final root = Directory.systemTemp.createTempSync('still-core-bridge-');
    addTearDown(() {
      if (root.existsSync()) root.deleteSync(recursive: true);
    });
    final paths = PortablePaths.discover(root: root.path);
    final bridge = NativeCoreBridge.discover(
      paths: paths,
      libraryPath: library.path,
    );
    addTearDown(bridge.closeUnusedProfileLease);

    final ping = await bridge.request('ping') as Map;
    expect(ping['apiVersion'], 1);

    final source = File('test/fixtures/images/iceland-coast.png').absolute;
    final scanned =
        await bridge.request('scan_path', {'path': source.path}) as Map;
    expect(scanned['discovered'], 1);
    final assetId = (scanned['assetIds'] as List).single as String;
    final imported = await LocalLibraryRepository(paths: paths)
        .importFiles([source.path]);
    expect(imported.single.id, assetId);

    await bridge.request('set_favorite', {
      'asset_id': assetId,
      'favorite': true,
    });
    final snapshot =
        await bridge.request('snapshot', {'history_limit': 100}) as Map;

    expect((snapshot['assets'] as List), hasLength(1));
    expect((snapshot['favorites'] as List), hasLength(1));
    expect(
      ((snapshot['favorites'] as List).single as Map)['asset_id'],
      assetId,
    );
    expect(File('${root.path}/wallpaper.db').existsSync(), isTrue);

    final favorites = CoreFavorites(bridge);
    expect(await favorites.restore({assetId}), contains(assetId));
    // A separate client removes a favorite. A stale desktop snapshot must not
    // resurrect it when the next client starts.
    final secondClient = NativeCoreBridge.discover(
      paths: paths,
      libraryPath: library.path,
    );
    await secondClient.request('set_favorite', {
      'asset_id': assetId,
      'favorite': false,
    });
    expect(
      await CoreFavorites(secondClient).restore({assetId}),
      isNot(contains(assetId)),
    );
    const pending = '8839f01f-4208-5307-bf59-54e83bd61bad';
    await favorites.set(pending, true);
    expect(await CoreFavorites(secondClient).restore({}), contains(pending));

    final rule = RotationRuleRecord(
      id: '1668f5d2-d399-4f49-9372-4fd7e65ab157',
      name: 'Wake rotation',
      enabled: true,
      priority: 3,
      targetDisplayIds: const ['test-1'],
      triggerKind: RotationTriggerKind.wake,
      triggerValue: null,
      candidateKind: RotationCandidateKind.favorites,
      selectionMode: RotationSelectionMode.sequential,
      avoidRecentCount: 8,
      placement: 'fit',
      updatedAt: DateTime.utc(2026, 8, 5, 12),
      triggers: const [
        RotationRuleTrigger(RotationTriggerKind.wake),
        RotationRuleTrigger(RotationTriggerKind.displayConnected),
        RotationRuleTrigger(RotationTriggerKind.interval, 172800),
      ],
      sources: const [
        RotationRuleSource(
          RotationCandidateKind.sourceInstance,
          'retained-source-instance',
        ),
        RotationRuleSource(RotationCandidateKind.favorites),
      ],
    );
    await bridge.request('upsert_rule', {'rule': rule.toJson()});
    final rules = await bridge.request('list_rules') as List;
    final restored = RotationRuleRecord.fromJson(
      (rules.single as Map).cast<String, Object?>(),
    );
    expect(restored.name, 'Wake rotation');
    expect(restored.triggerKind, RotationTriggerKind.wake);
    expect(restored.candidateKind, RotationCandidateKind.sourceInstance);
    expect(restored.selectionMode, RotationSelectionMode.sequential);
    expect(restored.toJson(), rule.toJson());
    // This is the same deserialize/copy/serialize path used by sync and the
    // enabled switch. Neither may broaden scoped sources or discard triggers.
    await bridge.request('upsert_rule', {
      'rule': restored.copyWith(enabled: false).toJson(),
    });
    final disabled =
        ((await bridge.request('list_rules') as List).single as Map);
    expect(disabled['triggers'], rule.toJson()['triggers']);
    expect(disabled['sources'], rule.toJson()['sources']);
    expect(disabled['enabled'], false);
    expect(await bridge.request('remove_rule', {'rule_id': rule.id}), isTrue);
    expect(await bridge.request('list_rules'), isEmpty);

    // A fresh model must load SQLite-only assets before pruning persisted IDs.
    final stateRepository = PortableAppStateRepository(paths: paths);
    await stateRepository.saveState(
      PersistedAppState(
        selectedWallpaperId: assetId,
        desktopWallpaperIds: {1: assetId},
        desktopWallpaperIdsByDisplay: {'native-display': assetId},
      ),
    );
    await bridge.request('set_setting', {
      'key': 'plugins.updates',
      'value': '{"channels":[],"automatic":false}',
    });
    await bridge.request('set_setting', {
      'key': 'sources.default_bootstrap_v1',
      'value': 'test-disabled',
    });
    await stateRepository.saveSettings(
      const PersistedAppSettings(autoCheckUpdates: false),
    );
    final model = StillAppState(
      coreBridge: bridge,
      wallpaperService: WallpaperApplicationService(
        paths: paths,
        platform: _PersistedDisplayPlatform(source.path),
      ),
      stateRepository: stateRepository,
      localLibraryRepository: LocalLibraryRepository(paths: paths),
    );
    try {
      await model.initialize();
      expect(model.library.view.selected?.id, assetId);
      final displayData = model.wallpaperSession.displays.data;
      expect(
        model.desktopWallpaperFor(1)?.id,
        assetId,
        reason:
            'physical IDs=${model.wallpaperSession.displays.view.displays.map((display) => display.id).toList()}; '
            'stable bindings=${displayData.stableBindings}; '
            'ordinal bindings=${displayData.indexBindings}; '
            'aliases=${displayData.aliases}; '
            'platform error=${model.wallpaperSession.error}',
      );
    } finally {
      try {
        await model.prepareToQuit();
      } finally {
        model.dispose();
      }
    }
    await bridge.closeUnusedProfileLease();
    final persisted = await stateRepository.loadState();
    expect(persisted.desktopWallpaperIdsByDisplay['native-display'], assetId);

    // The application has sealed its bridge. A later standalone backup uses a
    // new client, rather than reviving the exited application's data session.
    final backupBridge = NativeCoreBridge.discover(
      paths: paths,
      libraryPath: library.path,
    );
    final backups = PortableDataService(paths: paths, coreBridge: backupBridge);
    await File(paths.stateFile).writeAsString('saved-state');
    await File(paths.syncSessionFile).writeAsString('PRIVATE-SESSION-MARKER');
    await backupBridge.request('set_setting', {
      'key': 'network.proxy_password',
      'value': 'PRIVATE-PROXY-MARKER',
    });
    final safe = await backups.createBackup();
    final safeBytes = await File(safe.path).readAsBytes();
    expect(
      String.fromCharCodes(safeBytes),
      isNot(contains('PRIVATE-SESSION-MARKER')),
    );
    expect(
      String.fromCharCodes(safeBytes),
      isNot(contains('PRIVATE-PROXY-MARKER')),
    );
    const password = 'long backup test passphrase';
    final encrypted = await backups.createBackup(
      includeCredentials: true,
      password: password,
    );
    expect(encrypted.encrypted, isTrue);
    expect(
      (await backups.listBackups()).where((backup) => backup.encrypted),
      hasLength(1),
    );
    await File(paths.stateFile).writeAsString('current-state');
    await expectLater(
      backups.restoreBackup(encrypted.path, password: 'wrong password'),
      throwsException,
    );
    expect(await File(paths.stateFile).readAsString(), 'current-state');
    final corrupted = File('${paths.backups}/corrupted.stillbackup');
    final bytes = await File(encrypted.path).readAsBytes();
    bytes[bytes.length - 1] ^= 1;
    await corrupted.writeAsBytes(bytes);
    await expectLater(
      backups.restoreBackup(corrupted.path, password: password),
      throwsException,
    );
    expect(await File(paths.stateFile).readAsString(), 'current-state');
    await backups.restoreBackup(encrypted.path, password: password);
    expect(await File(paths.stateFile).readAsString(), 'saved-state');
    expect(
      await File(paths.syncSessionFile).readAsString(),
      'PRIVATE-SESSION-MARKER',
    );
  }, timeout: const Timeout(Duration(minutes: 2)));

  test('library discovery stays relative to the executable bundle', () {
    final root = Directory.systemTemp.createTempSync('still-core-discovery-');
    addTearDown(() {
      if (root.existsSync()) root.deleteSync(recursive: true);
    });
    final executable = File(
      '${root.path}${Platform.pathSeparator}still_desktop',
    )..writeAsStringSync('');
    final libraryName = Platform.isWindows
        ? 'wallpaper_flutter_bridge.dll'
        : Platform.isMacOS
        ? 'libwallpaper_flutter_bridge.dylib'
        : 'lib/libwallpaper_flutter_bridge.so';
    final library = File('${root.path}${Platform.pathSeparator}$libraryName')
      ..createSync(recursive: true)
      ..writeAsStringSync('bridge');

    expect(
      NativeCoreBridge.discoverLibraryPath(executablePath: executable.path),
      library.absolute.path,
    );
  });

  test(
    'worker lane routing isolates interactive, render, and background calls',
    () {
      for (final action in const [
        'native_desktop',
        'plan_rules',
        'wallpaper_transactions',
        'get_setting',
        'set_setting',
        'set_favorite',
        'set_favorite_by_path',
        'set_asset_hidden',
        'acquire_root_lease',
        'release_root_lease',
        'checkpoint',
        'get_automation',
        'save_automation',
        'restore_automation',
        'preview_automation',
        'validate_automation',
        'record_rule_result',
        'record_wallpaper_result',
        'snapshot',
        'ping',
        'trim_memory',
        'plugin_ui',
        'widgets',
        'library_metadata',
        'content_policy',
        'local_tls_identity',
        'list_rules',
        'list_source_plugins',
        'upsert_rule',
        'remove_rule',
        'clear_history',
        'import_favorites',
        'import_hidden_assets',
      ]) {
        expect(
          coreBridgeLaneForAction(action),
          'interactive',
          reason: 'Expected interactive lane for $action',
        );
      }

      for (final action in const ['render_image', 'image_enhancement']) {
        expect(
          coreBridgeLaneForAction(action),
          'render',
          reason: 'Expected render lane for $action',
        );
      }

      for (final action in const [
        'sources',
        'story_translation',
        'backfill_palettes',
        'backfill_thumbnails',
        'scan_path',
        'hash_files',
        'app_update',
        'backup',
      ]) {
        expect(
          coreBridgeLaneForAction(action),
          'background',
          reason: 'Expected background lane for $action',
        );
      }
    },
  );
}
