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
  final runtime = state.automationWorkspace.runtime;
  if (runtime.config == null) {
    await tester.pump();
  }
  final deadline = Stopwatch()..start();
  var attempt = 0;
  while (runtime.config == null &&
      deadline.elapsed < const Duration(seconds: 20)) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 2)),
    );
    await tester.idle();
    attempt++;
    if (runtime.config == null && attempt % 10 == 0) {
      await tester.pump(const Duration(milliseconds: 50));
    }
  }
  await tester.pump();
  expect(runtime.config, isNotNull, reason: state.rotationRulesError);
}

Future<void> waitForPortableData(WidgetTester tester) async {
  final state = tester
      .widget<MaterialStillShell>(find.byType(MaterialStillShell))
      .state;
  // Native directory cancellation and the initial on-disk cache inspection
  // run outside the fake widget clock; maintenance now drains both before I/O.
  final settings = state.settingsWorkspace;
  final deadline = Stopwatch()..start();
  var attempt = 0;
  while (settings.portableDataBusy &&
      deadline.elapsed < const Duration(seconds: 15)) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 2)),
    );
    await tester.idle();
    attempt++;
    if (settings.portableDataBusy && attempt % 10 == 0) {
      await tester.pump(const Duration(milliseconds: 50));
    }
  }
  await tester.pump();
  expect(settings.portableDataBusy, isFalse);
}

Future<void> pumpUntil(WidgetTester tester, bool Function() ready) async {
  if (ready()) return;
  final deadline = Stopwatch()..start();
  var attempt = 0;
  while (!ready() && deadline.elapsed < const Duration(seconds: 30)) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 2)),
    );
    await tester.idle();
    if (ready()) {
      await tester.pump();
      return;
    }
    attempt++;
    if (attempt % 5 == 0) {
      await tester.pump(const Duration(milliseconds: 50));
    }
  }
  if (ready()) {
    await tester.pump();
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
    final deadline = Stopwatch()..start();
    var attempt = 0;
    while (state.pluginsWorkspace.updates.busy &&
        deadline.elapsed < const Duration(seconds: 15)) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 2)),
      );
      await tester.idle();
      attempt++;
      if (state.pluginsWorkspace.updates.busy && attempt % 10 == 0) {
        await tester.pump(const Duration(milliseconds: 50));
      }
    }
    await tester.pump();
    expect(state.pluginsWorkspace.updates.busy, isFalse);
  }
  if (!state.sources.busy) await tester.pumpAndSettle();
}
