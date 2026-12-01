import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:still_desktop/features/wallpaper_session/displays.dart';
import 'package:still_desktop/features/wallpaper_session/drivers.dart';
import 'package:still_desktop/features/wallpaper_session/views/displays_page.dart';
import 'package:still_desktop/l10n/app_localizations.dart';
import 'package:still_desktop/models/image_processor.dart';
import 'package:still_desktop/platform/portable_paths.dart';
import 'package:still_desktop/services/core_bridge.dart';
import 'package:still_desktop/services/image_processing_service.dart';
import 'package:still_desktop/services/wallpaper_application_service.dart';
import 'package:still_desktop/services/wallpaper_execution_queue.dart';
import 'package:still_desktop/services/wallpaper_operations_service.dart';

import 'support/ui_test_core.dart';
import 'support/ui_test_platform.dart';

const blur = ImageProcessingChoice(
  pluginId: 'test.processor',
  id: 'blur',
  labels: {'en': 'Blur'},
  descriptions: {},
);
const crop = ImageProcessingChoice(
  pluginId: 'test.processor',
  id: 'crop',
  labels: {'en': 'Crop'},
  descriptions: {},
);

class PageFixture {
  PageFixture() {
    paths = PortablePaths.discover(root: directory.path);
    manager = FakeUiPlatformDriverManager(paths);
    application = WallpaperApplicationService(paths: paths, platform: manager);
    displays = WallpaperDisplays(
      platform: manager,
      checkpointSettings: (_) async {},
      migrateIdentities: (_) async {},
      invalidateUndo: () {},
    );
    drivers = WallpaperDrivers(
      application: application,
      displays: displays,
      manual: manual,
      operations: WallpaperOperationsService(
        application: application,
        core: const UnavailableCoreBridge(),
        onChanged: () {},
      ),
      recoverTransactions: () async => 0,
      invalidateUndo: () {},
    );
    processing = ImageProcessingService(core, paths)
      ..plugins = [
        const ImageProcessorPlugin(
          id: 'test.processor',
          name: 'Adaptation',
          version: '1',
          options: [blur, crop],
        ),
      ];
  }
  final directory = Directory.systemTemp.createTempSync('still-display-page-');
  final core = MemoryCoreBridge();
  final changed = ValueNotifier(0);
  final queue = WallpaperExecutionQueue(onChanged: () {});
  late final PortablePaths paths;
  late final FakeUiPlatformDriverManager manager;
  late final WallpaperApplicationService application;
  late final WallpaperDisplays displays;
  late final WallpaperDrivers drivers;
  late final ImageProcessingService processing;
  bool failDefault = false;
  String? chosen;
  final saved = <String>[];
  Future<T?> manual<T>(
    WallpaperExecutionKind kind,
    Future<T> Function(WallpaperExecutionLease) action, {
    bool pauseAutomation = true,
  }) => queue.run(kind, action);
  Widget app() => MaterialApp(
    locale: const Locale('en'),
    localizationsDelegates: AppLocalizations.localizationsDelegates,
    supportedLocales: AppLocalizations.supportedLocales,
    home: Scaffold(
      body: WallpaperDisplaysPage(
        displays: displays,
        drivers: drivers,
        processing: processing,
        processingChanges: changed,
        wallpaperForDisplay: (_) => null,
        onChooseWallpaper: (id) => chosen = id,
        fallbackAsset: () => null,
        extensions: [(_) => const Text('Injected display contribution')],
        onSetDefaultProcessing: (choice, id) async {
          if (failDefault) throw StateError('disk full');
          await processing.select(choice, id);
          saved.add(id);
          changed.value++;
        },
      ),
    ),
  );
  Future<void> dispose() async {
    await drivers.pending;
    drivers.dispose();
    displays.dispose();
    queue.dispose();
    changed.dispose();
    processing.enhancements.dispose();
    directory.deleteSync(recursive: true);
  }
}

void main() {
  Future<PageFixture> fixture(
    WidgetTester tester, {
    Size size = const Size(1200, 1100),
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final result = PageFixture();
    addTearDown(result.dispose);
    await result.drivers.initialize();
    await tester.pumpWidget(result.app());
    await tester.pumpAndSettle();
    return result;
  }

  testWidgets(
    'display page owns stable target navigation and extension surfaces without application State',
    (tester) async {
      final f = await fixture(tester);
      expect(find.byKey(const ValueKey('display-card-test-1')), findsOneWidget);
      expect(find.byKey(const ValueKey('display-card-test-2')), findsOneWidget);
      expect(find.textContaining('2560 × 1440'), findsWidgets);
      final choose = find.byKey(const ValueKey('choose-wallpaper-test-2'));
      await tester.ensureVisible(choose);
      await tester.tap(choose);
      await tester.pump();
      expect(f.chosen, 'test-2');
      expect(f.displays.view.targetId, 'test-2');
      final extension = find.text('Injected display contribution');
      await tester.ensureVisible(extension);
      expect(extension, findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'per-screen default errors stay inline and revert the field to saved choice',
    (tester) async {
      final f = await fixture(tester);
      f.failDefault = true;
      final dropdown = find.byType(DropdownButton<String>).first;
      final decoration = find
          .ancestor(of: dropdown, matching: find.byType(InputDecorator))
          .first;
      for (var attempt = 0; attempt < 2; attempt++) {
        await tester.tap(dropdown);
        await tester.pumpAndSettle();
        await tester.tap(find.text('Crop').last);
        await tester.pumpAndSettle();
        expect(
          tester.widget<InputDecorator>(decoration).decoration.errorText,
          isNotNull,
        );
        expect(f.processing.choiceFor('test-1')?.key, blur.key);
        expect(tester.widget<DropdownButton<String>>(dropdown).value, blur.key);
      }
      f.failDefault = false;
      await tester.tap(dropdown);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Crop').last);
      await tester.pumpAndSettle();
      expect(f.saved, ['test-1']);
      expect(f.processing.choiceFor('test-1')?.key, crop.key);
      expect(f.processing.choiceFor('test-2')?.key, blur.key);
      expect(
        tester.widget<InputDecorator>(decoration).decoration.errorText,
        isNull,
      );
    },
  );

  testWidgets(
    'driver review passes the shown fingerprint through the independent driver owner',
    (tester) async {
      final f = await fixture(tester);
      final driver = find.byKey(
        const ValueKey('platform-driver-org.still.test.ui'),
      );
      await tester.ensureVisible(driver);
      await tester.pumpAndSettle();
      await tester.tap(driver);
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('authorize-platform-driver')),
        findsOneWidget,
      );
      expect(find.textContaining(List.filled(64, 'a').join()), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('authorize-platform-driver')));
      await tester.pumpAndSettle();
      expect(f.manager.authorizationCalls, 1);
      expect(f.drivers.view.activeDriverId, 'org.still.test.ui');
      expect(find.byType(Dialog), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    '520px and larger text preserve responsive screen and driver controls',
    (tester) async {
      tester.platformDispatcher.textScaleFactorTestValue = 1.4;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      await fixture(tester, size: const Size(520, 1000));
      await tester.ensureVisible(
        find.byKey(const ValueKey('refresh-platform-drivers')),
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('install-platform-driver')),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    },
  );
}
