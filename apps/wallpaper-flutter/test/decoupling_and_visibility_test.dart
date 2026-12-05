import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:still_desktop/features/library_workspace/controller.dart';
import 'package:still_desktop/features/settings_workspace/preferences.dart';
import 'package:still_desktop/features/wallpaper_session/displays.dart';
import 'package:still_desktop/features/wallpaper_sync/controller.dart';
import 'package:still_desktop/platform/portable_paths.dart';
import 'package:still_desktop/services/content_policy_controller.dart';
import 'package:still_desktop/services/library_metadata_service.dart';
import 'package:still_desktop/services/local_library_repository.dart';
import 'package:still_desktop/services/window_control.dart';

import 'support/ui_test_app.dart';

void main() {
  testWidgets(
    'StillApp disables TickerMode when WindowControl.windowVisible is false',
    (tester) async {
      WindowControl.windowVisible.value = true;
      addTearDown(() => WindowControl.windowVisible.value = true);

      await tester.binding.setSurfaceSize(const Size(1280, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      await tester.pumpWidget(testApp());
      await tester.pumpAndSettle();

      final ticker = tester.widget<TickerMode>(
        find.ancestor(
          of: find.byType(MaterialApp),
          matching: find.byType(TickerMode),
        ),
      );
      expect(ticker.enabled, isTrue);

      WindowControl.windowVisible.value = false;
      await tester.pump();
      final disabledTicker = tester.widget<TickerMode>(
        find.ancestor(
          of: find.byType(MaterialApp),
          matching: find.byType(TickerMode),
        ),
      );
      expect(disabledTicker.enabled, isFalse);
    },
  );

  test('WallpaperDisplays.rememberWallpaper separates state persistence from settings persistence', () async {
    var stateSaves = 0;
    var settingsSaves = 0;
    final displays = WallpaperDisplays(
      platform: const FakeWallpaperPlatform(),
      checkpointSettings: (_) async {},
      migrateIdentities: (_) async {},
      invalidateUndo: () {},
      onStateChanged: (_) => stateSaves++,
      onDataChanged: (_) => settingsSaves++,
    );
    addTearDown(displays.dispose);
    await displays.probe();

    final baselineState = stateSaves;
    final baselineSettings = settingsSaves;
    displays.rememberWallpaper('test-1', 'wallpaper-abc');
    expect(stateSaves, baselineState + 1);
    expect(settingsSaves, baselineSettings);
  });

  test('LibraryWorkspaceController reacts automatically to SettingsPreferences listenable', () {
    final core = MemoryCoreBridge();
    final prefs = ValueNotifier(
      const SettingsPreferences(galleryTileSize: 'compact'),
    );
    addTearDown(prefs.dispose);
    final dir = Directory.systemTemp.createTempSync('still-lib-prefs-');
    addTearDown(() => dir.deleteSync(recursive: true));

    final library = LibraryWorkspaceController(
      core: core,
      localStore: LocalLibraryRepository(
        paths: PortablePaths.discover(root: dir.path),
        core: core,
      ),
      libraryItemsPath: '${dir.path}/library.json',
      metadata: LibraryMetadataService(core),
      contentPolicy: ContentPolicyController(core),
      preferencesListenable: prefs,
    );
    addTearDown(library.dispose);

    expect(library.tileSize, 'compact');
    var notifications = 0;
    library.addListener(() => notifications++);
    prefs.value = const SettingsPreferences(galleryTileSize: 'large');
    expect(library.tileSize, 'large');
    expect(notifications, 1);
  });

  test('WallpaperSyncController migrates legacy plugin config only once before state file exists', () async {
    final dir = Directory.systemTemp.createTempSync('still-sync-sot-');
    addTearDown(() => dir.deleteSync(recursive: true));
    final paths = PortablePaths.discover(root: dir.path);
    await Directory(paths.sync).create(recursive: true);

    final controller = WallpaperSyncController(
      paths: paths,
      deviceId: 'dev-a',
      deviceName: 'Device A',
      assets: () => const [],
      currentDesktopAsset: () => null,
      importFile: ({
        required filePath,
        required sha256,
        required metadata,
        required favorite,
      }) => throw UnimplementedError(),
      applySyncedDesktop: (
        asset, {
        required eventId,
        required sentAtUtc,
        required checkAdmission,
      }) async {},
      setFavorite: (_, __) async {},
    );
    addTearDown(controller.dispose);
    await controller.initialize();
    await controller.setAutoSendDesktop(true);
    expect(File(controller.store.stateFilePath).existsSync(), isTrue);

    await controller.migrateLegacyPluginConfigIfUnset(const {
      'auto_send_desktop': false,
      'lan_enabled': false,
    });
    expect(controller.autoSendDesktop, isTrue);

    // Ensure state file roundtrips canonical autoSendDesktop.
    final persisted = await controller.store.loadState();
    expect(persisted.autoSendDesktop, isTrue);
  });
}
