import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:still_desktop/app.dart';
import 'package:still_desktop/models/persisted_app_data.dart';
import 'package:still_desktop/models/wallpaper_asset.dart';
import 'package:still_desktop/platform/portable_paths.dart';
import 'package:still_desktop/platform/wallpaper_platform.dart';
import 'package:still_desktop/services/app_state_repository.dart';
import 'package:still_desktop/services/wallpaper_application_service.dart';

import 'ui_test_core.dart';
import 'ui_test_persistence.dart';

typedef HumanJourneyScenario = (String, Size, double, Brightness);

class _InMemoryAppStateRepo implements AppStateRepository {
  _InMemoryAppStateRepo(this.settings);
  PersistedAppState state = const PersistedAppState();
  PersistedAppSettings settings;
  @override
  Future<PersistedAppSettings> loadSettings() async => settings;
  @override
  Future<PersistedAppState> loadState() async => state;
  @override
  Future<void> saveSettings(PersistedAppSettings next) async => settings = next;
  @override
  Future<void> saveState(PersistedAppState next) async => state = next;
}

class _FakePlatform implements WallpaperPlatform {
  @override
  Future<WallpaperPlatformCapabilities> capabilities() async =>
      const WallpaperPlatformCapabilities(
        adapter: 'torture-test',
        desktop: true,
        lockScreen: true,
        perDisplay: true,
        placements: {
          WallpaperPlacement.fill,
          WallpaperPlacement.fit,
          WallpaperPlacement.stretch,
          WallpaperPlacement.center,
        },
      );

  @override
  Future<List<DisplayDescriptor>> listDisplays() async => const [
    DisplayDescriptor(
      id: 'DP-1',
      name: 'Primary 4K Display',
      width: 3840,
      height: 2160,
      scale: 2.0,
      isPrimary: true,
    ),
    DisplayDescriptor(
      id: 'HDMI-1',
      name: 'Side Display',
      width: 1920,
      height: 1080,
      scale: 1.0,
      isPrimary: false,
    ),
  ];

  @override
  Future<Map<String, String>> currentDesktopWallpapers() async => const {};

  @override
  Future<String?> currentLockScreenWallpaper() async => null;

  @override
  Future<void> setDesktop({
    required String imagePath,
    required WallpaperPlacement placement,
    String? displayId,
  }) async {}

  @override
  Future<void> setLockScreen({required String imagePath}) async {}
}

Future<void> runHumanJourneyScenarios(
  WidgetTester tester,
  List<HumanJourneyScenario> scenarios,
) async {
  final pngFile = File('../../plugins/bing/logo.png');
  final sampleAssets = <WallpaperAsset>[
    WallpaperAsset(
      id: 'asset-1',
      title: 'Alpine Dawn over Dolomites',
      description: 'First light breaks across the limestone spires of Seceda as alpine mist lifts.',
      author: 'Elena Rossi',
      source: const WallpaperSource(
        'org.wallpaper.source.unsplash',
        'Unsplash',
      ),
      sourceDetail: 'Unsplash',
      sourceUri: 'https://unsplash.com/photos/sample',
      assetPath: pngFile.absolute.path,
      width: 3840,
      height: 2160,
      fileSize: '100 KB',
      license: 'Unsplash',
      palette: const [Color(0xFF1F2B38), Color(0xFF8AA4BE)],
    ),
    WallpaperAsset(
      id: 'asset-2',
      title: 'Kyoto Cedar Reflections',
      description: 'Morning rain settles across moss-lined temple pathways.',
      author: 'Kenji Sato',
      source: WallpaperSource.local,
      sourceDetail: 'Local',
      sourceUri: pngFile.absolute.path,
      assetPath: pngFile.absolute.path,
      width: 2560,
      height: 1440,
      fileSize: '84 KB',
      license: 'CC0',
      palette: const [Color(0xFF22302A), Color(0xFFA2B8A8)],
    ),
  ];

  final errors = <String>[];
  final oldOnError = FlutterError.onError;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);

  final tempRoot = Directory.systemTemp.createTempSync('still-stress-');
  addTearDown(() => tempRoot.deleteSync(recursive: true));

  Future<void> settleFrame() async {
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
  }

  final allFailures = <String>[];
  for (final (localeCode, logicalSize, dpr, brightness) in scenarios) {
    errors.clear();
    FlutterError.onError = (details) {
      errors.add(details.exceptionAsString());
    };
    try {
      tester.view.devicePixelRatio = dpr;
      tester.view.physicalSize = logicalSize * dpr;
      tester.platformDispatcher.platformBrightnessTestValue = brightness;

      var initialized = false;
      final core = MemoryCoreBridge();
      final repo = _InMemoryAppStateRepo(
        PersistedAppSettings(locale: localeCode),
      );
      await tester.pumpWidget(
        StillApp(
          coreBridge: core,
          stateRepository: repo,
          localLibraryRepository: const EmptyLocalLibraryStore(),
          logSink: const MemoryLogSink(),
          startupService: MemoryStartupService(),
          wallpaperService: WallpaperApplicationService(
            paths: PortablePaths.discover(root: tempRoot.path),
            platform: _FakePlatform(),
          ),
          initialWallpapers: sampleAssets,
          onInitialized: () async {
            initialized = true;
          },
        ),
      );
      await tester.pump();
      final initDeadline = Stopwatch()..start();
      var initAttempt = 0;
      while (!initialized &&
          initDeadline.elapsed < const Duration(seconds: 15)) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 2)),
        );
        await tester.idle();
        initAttempt++;
        if (!initialized && initAttempt % 10 == 0) {
          await tester.pump(const Duration(milliseconds: 50));
        }
      }
      await settleFrame();
      final initCtx = tester.element(find.byType(Scaffold).first);
      final resolvedLoc = Localizations.localeOf(initCtx);
      if (localeCode == 'ar' && resolvedLoc.languageCode != 'ar') {
        allFailures.add(
          'Expected Arabic locale after init, got $resolvedLoc (initialized=$initialized)',
        );
      }

      // Open drawer once to count every registered destination
      final menuBtn = find.byIcon(Icons.view_sidebar_outlined);
      if (menuBtn.evaluate().length != 1) {
        allFailures.add('Missing menu button on locale=$localeCode');
        continue;
      }
      await tester.tap(menuBtn);
      await settleFrame();
      final totalDestinations = find
          .byType(NavigationDrawerDestination)
          .evaluate()
          .length;
      if (totalDestinations < 9) {
        allFailures.add(
          'Expected >= 9 navigation destinations on locale=$localeCode, got $totalDestinations',
        );
      }
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await settleFrame();

      // Walk ALL navigation destinations on key locales (zh, en, ar RTL, de, ru)
      // and a wide slice (0, 6, 7, 8, last) on the remaining locales.
      final indicesToWalk =
          const {'zh', 'en', 'ar', 'de', 'ru'}.contains(localeCode)
          ? List<int>.generate(totalDestinations, (i) => i)
          : <int>{
              0,
              if (totalDestinations > 6) 6,
              if (totalDestinations > 7) 7,
              if (totalDestinations > 8) 8,
              totalDestinations - 1,
            }.toList();

      for (final index in indicesToWalk) {
        await tester.tap(find.byIcon(Icons.view_sidebar_outlined));
        await settleFrame();
        final target = find.byType(NavigationDrawerDestination).at(index);
        await tester.ensureVisible(target);
        await tester.tap(target);
        await settleFrame();

        // On Plugins page, verify sticky card -> Large Card -> Esc + Store tab
        final storeTab = find.byKey(const ValueKey('plugins-tab-store'));
        if (storeTab.evaluate().isNotEmpty) {
          await tester.tap(storeTab);
          await settleFrame();
          final localTab = find.byKey(const ValueKey('plugins-tab-local'));
          await tester.tap(localTab);
          await settleFrame();
          final firstCard = find.byKey(
            const ValueKey('open-plugin-org.wallpaper.source.wallhaven'),
          );
          if (firstCard.evaluate().isNotEmpty) {
            await tester.ensureVisible(firstCard);
            await settleFrame();
            await tester.tap(firstCard);
            await settleFrame();
            if (find
                    .byKey(
                      const ValueKey(
                        'plugin-large-card-org.wallpaper.source.wallhaven',
                      ),
                    )
                    .evaluate()
                    .length !=
                1) {
              allFailures.add('Large card did not open on locale=$localeCode');
            }
            await tester.sendKeyEvent(LogicalKeyboardKey.escape);
            await settleFrame();
          }
        }

        if (errors.isNotEmpty) {
          allFailures.add(
            'locale=$localeCode size=$logicalSize dpr=$dpr brightness=$brightness destIndex=$index: ${errors.join(" | ")}',
          );
          errors.clear();
        }
      }

      if (localeCode == 'ar') {
        final ctx = tester.element(find.byType(Scaffold).first);
        if (Directionality.of(ctx) != TextDirection.rtl) {
          allFailures.add('Arabic locale did not apply RTL directionality');
        }
      }

      if (errors.isNotEmpty) {
        allFailures.add(
          'locale=$localeCode size=$logicalSize dpr=$dpr brightness=$brightness: ${errors.join(" | ")}',
        );
      }
      await tester.pumpWidget(const SizedBox.shrink());
      await settleFrame();
    } finally {
      FlutterError.onError = oldOnError;
    }
  }
  expect(allFailures, isEmpty, reason: allFailures.join('\n'));
}
