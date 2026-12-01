import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:still_desktop/app.dart';
import 'package:still_desktop/models/image_processor.dart';
import 'package:still_desktop/models/wallpaper_asset.dart';
import 'package:still_desktop/platform/portable_paths.dart';
import 'package:still_desktop/platform/wallpaper_platform.dart';
import 'package:still_desktop/services/core_bridge.dart';
import 'package:still_desktop/services/core_cache_service.dart';
import 'package:still_desktop/services/local_library_repository.dart';
import 'package:still_desktop/services/portable_data_service.dart';
import 'package:still_desktop/services/portable_log_service.dart';
import 'package:still_desktop/services/startup_service.dart';
import 'package:still_desktop/services/sync_service.dart';
import 'package:still_desktop/services/wallpaper_application_service.dart';
import 'package:still_desktop/widgets/material_shell.dart';

import '../fixtures/wallpapers.dart';
import 'state_fixture_actions.dart';
import 'ui_test_core.dart';
import 'ui_test_persistence.dart';
import 'ui_test_platform.dart';

export 'state_fixture_actions.dart';
export 'ui_test_core.dart';
export 'ui_test_persistence.dart';
export 'ui_test_platform.dart';
export 'ui_test_sync.dart';

StillApp testApp({
  MemoryAppStateRepository? repository,
  List<WallpaperAsset>? initialWallpapers,
  SyncService? syncService,
  LocalLibraryStore? localLibraryRepository,
  CoreCacheStore? coreCacheStore,
  CoreBridge? coreBridge,
  PortableDataStore? portableDataStore,
  StillLogSink? logSink,
  StartupService? startupService,
  WallpaperPlatform? platform,
  bool useRealApplicationService = false,
  List<ImageProcessingChoice?>? appliedProcessingChoices,
  List<String> initialLaunchArguments = const [],
  bool coreAssetIds = false,
}) {
  final directory = Directory.systemTemp.createTempSync('still-widget-');
  addTearDown(() => directory.deleteSync(recursive: true));
  final testWallpapers = (initialWallpapers ?? demoGalleryWallpapers)
      .map(
        (asset) => wallpaperWithTestFilePath(
          asset,
          id: coreAssetIds ? coreFixtureIds[asset.id] : null,
        ),
      )
      .toList(growable: false);
  return StillApp(
    initialWallpapers: testWallpapers,
    wallpaperService: useRealApplicationService
        ? WallpaperApplicationService(
            paths: PortablePaths.discover(root: directory.path),
            platform: platform ?? const FakeWallpaperPlatform(),
          )
        : FakeWallpaperApplicationService(
            paths: PortablePaths.discover(root: directory.path),
            platform: platform ?? const FakeWallpaperPlatform(),
            appliedProcessingChoices: appliedProcessingChoices,
          ),
    stateRepository: repository ?? MemoryAppStateRepository(),
    localLibraryRepository:
        localLibraryRepository ?? const EmptyLocalLibraryStore(),
    coreCacheStore: coreCacheStore,
    coreBridge: coreBridge ?? MemoryCoreBridge(),
    portableDataStore: portableDataStore,
    logSink: logSink ?? const MemoryLogSink(),
    startupService: startupService ?? MemoryStartupService(),
    syncService: syncService,
    initialLaunchArguments: initialLaunchArguments,
  );
}

const coreFixtureIds = {
  'iceland': '3a46ba55-0289-4886-97bc-519d26b51d05',
  'alpine': 'adc3d635-d637-4769-95bd-6c5331bed120',
};

WallpaperAsset wallpaperWithTestFilePath(WallpaperAsset asset, {String? id}) {
  final file = File(asset.assetPath);
  if (file.isAbsolute && id == null) return asset;
  return WallpaperAsset(
    id: id ?? asset.id,
    title: asset.title,
    assetPath: file.absolute.path,
    sourceUri: asset.sourceUri,
    source: asset.source,
    sourcePluginId: asset.sourcePluginId,
    sourceDetail: asset.sourceDetail,
    width: asset.width,
    height: asset.height,
    fileSize: asset.fileSize,
    author: asset.author,
    license: asset.license,
    description: asset.description,
    attributionText: asset.attributionText,
    palette: asset.palette,
    thumbnailPath: asset.thumbnailPath,
    tileAspectRatio: asset.tileAspectRatio,
    favorite: asset.favorite,
  );
}

Future<void> waitForAutomation(WidgetTester tester) async {
  final state = tester
      .widget<MaterialStillShell>(find.byType(MaterialStillShell))
      .state;
  for (
    var attempt = 0;
    attempt < 400 && state.automationWorkspace.runtime.config == null;
    attempt++
  ) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
    await tester.pump(const Duration(milliseconds: 16));
  }
  expect(
    state.automationWorkspace.runtime.config,
    isNotNull,
    reason: state.rotationRulesError,
  );
}

Future<void> waitForPortableData(WidgetTester tester) async {
  final state = tester
      .widget<MaterialStillShell>(find.byType(MaterialStillShell))
      .state;
  // Native directory cancellation and the initial on-disk cache inspection
  // run outside the fake widget clock; maintenance now drains both before I/O.
  final elapsed = Stopwatch()..start();
  while (state.settingsWorkspace.portableDataBusy &&
      elapsed.elapsed < const Duration(seconds: 5)) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
    await tester.pump(const Duration(milliseconds: 100));
  }
  expect(state.settingsWorkspace.portableDataBusy, isFalse);
}

Future<void> pumpUntil(WidgetTester tester, bool Function() ready) async {
  for (var attempt = 0; attempt < 80 && !ready(); attempt++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 5)),
    );
    await tester.pump(const Duration(milliseconds: 10));
  }
  expect(ready(), isTrue);
}

/// Exercise navigation while explicitly settling catalog file I/O. Pending
/// source work has an intentional indeterminate indicator, so it cannot settle.
Future<void> navigateUiSection(WidgetTester tester, String label) async {
  final state = tester
      .widget<MaterialStillShell>(find.byType(MaterialStillShell))
      .state;
  await tester.tap(find.byTooltip('打开菜单'));
  await tester.pump();
  if (state.sources.busy) {
    await tester.pump(const Duration(milliseconds: 350));
  } else {
    await tester.pumpAndSettle();
  }
  await tester.tap(
    find.descendant(
      of: find.byType(NavigationDrawer),
      matching: find.text(label),
    ),
  );
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 350));
  if (label == '插件') {
    for (
      var attempt = 0;
      attempt < 100 && state.pluginsWorkspace.updates.busy;
      attempt++
    ) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 5)),
      );
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(state.pluginsWorkspace.updates.busy, isFalse);
  }
  if (!state.sources.busy) await tester.pumpAndSettle();
}
