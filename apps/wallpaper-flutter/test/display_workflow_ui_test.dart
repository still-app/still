import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:still_desktop/app.dart';
import 'package:still_desktop/models/image_processor.dart';
import 'package:still_desktop/platform/portable_paths.dart';
import 'package:still_desktop/services/wallpaper_application_service.dart';
import 'package:still_desktop/widgets/material_shell.dart';

import 'fixtures/wallpapers.dart';

import 'support/ui_test_app.dart';

void main() {
  testWidgets(
    'display defaults use physical IDs even when the adapter cannot target screens',
    (tester) async {
      final core = MemoryCoreBridge();
      await tester.pumpWidget(
        testApp(
          coreBridge: core,
          platform: const FakeWallpaperPlatform(perDisplay: false),
        ),
      );
      await tester.pumpAndSettle();
      final state = tester
          .widget<MaterialStillShell>(find.byType(MaterialStillShell))
          .state;
      const choice = ImageProcessingChoice(
        pluginId: 'org.example.processor',
        id: 'one',
        labels: {'en': 'One'},
        descriptions: {},
      );
      await state.wallpaperSession.processing.load([
        const ImageProcessorPlugin(
          id: 'org.example.processor',
          name: 'Example',
          version: '1.0.0',
          options: [choice],
        ),
      ]);
      await state.setDefaultImageProcessing(choice, displayTarget: 1);
      final saved = jsonDecode(
        core.settings['image_processing.preferences']! as String,
      ) as Map;
      expect(saved['selection'], {'test-1': choice.key});
    },
  );

  testWidgets(
    'image previews and application leave physical display defaults unchanged',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(1440, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final core = MemoryCoreBridge();
      final applied = <ImageProcessingChoice?>[];
      await tester.pumpWidget(
        testApp(coreBridge: core, appliedProcessingChoices: applied),
      );
      await tester.pumpAndSettle();
      final state = tester
          .widget<MaterialStillShell>(find.byType(MaterialStillShell))
          .state;
      const first = ImageProcessingChoice(
        pluginId: 'org.example.processor',
        id: 'one',
        labels: {'en': 'One'},
        descriptions: {},
      );
      const second = ImageProcessingChoice(
        pluginId: 'org.example.processor',
        id: 'two',
        labels: {'en': 'Two'},
        descriptions: {},
      );
      const plugin = ImageProcessorPlugin(
        id: 'org.example.processor',
        name: 'Example',
        version: '1.0.0',
        options: [first, second],
      );
      await state.wallpaperSession.processing.load([plugin]);
      await state.setDefaultImageProcessing(first, displayTarget: 1);
      await state.setDefaultImageProcessing(second, displayTarget: 2);
      final saved = core.settings['image_processing.preferences'];
      await tester.tap(find.byKey(const ValueKey('wallpaper-alpine')));
      await tester.pumpAndSettle();
      state.wallpaperSession.displays.selectTargetIndex(1);
      state.wallpaperSession.preview.selectChoice(second);
      expect(state.wallpaperSession.preview.view.choice?.key, second.key);
      await state.previewImageProcessing(state.library.view.selected!);
      expect(core.imageRenders.last['option'], 'two');
      state.setSelectedAsDesktopWallpaper();
      await tester.pump();
      expect(applied.single?.key, second.key);
      expect(core.settings['image_processing.preferences'], saved);
      expect(
        state.wallpaperSession.processing
            .choiceFor(state.wallpaperSession.displays.view.displays[0].id)
            ?.key,
        first.key,
      );
      expect(
        state.wallpaperSession.processing
            .choiceFor(state.wallpaperSession.displays.view.displays[1].id)
            ?.key,
        second.key,
      );
      state.wallpaperSession.displays.selectTargetIndex(2);
      expect(state.wallpaperSession.preview.view.hasOverride, isFalse);
      expect(state.wallpaperSession.preview.view.choice?.key, second.key);
      state.wallpaperSession.displays.selectTargetIndex(1);
      expect(state.wallpaperSession.preview.view.choice?.key, first.key);
      state.wallpaperSession.preview.selectChoice(second);
      state.library.select('iceland');
      expect(state.wallpaperSession.preview.view.hasOverride, isFalse);
      expect(core.settings['image_processing.preferences'], saved);
    },
  );

  testWidgets('reviews and remembers a platform driver inside the app', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(1440, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final root = Directory.systemTemp.createTempSync('still-driver-ui-');
    addTearDown(() {
      if (root.existsSync()) root.deleteSync(recursive: true);
    });
    final paths = PortablePaths.discover(root: root.path);
    final manager = FakeUiPlatformDriverManager(paths);

    await tester.pumpWidget(
      StillApp(
        initialWallpapers: demoGalleryWallpapers,
        wallpaperService: WallpaperApplicationService(
          paths: paths,
          platform: manager,
        ),
        stateRepository: MemoryAppStateRepository(),
        localLibraryRepository: const EmptyLocalLibraryStore(),
        logSink: const MemoryLogSink(),
        startupService: MemoryStartupService(),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('打开菜单'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('显示器'));
    await tester.pumpAndSettle();

    expect(find.text('UI test driver  1.0.0'), findsOneWidget);
    expect(find.text('审查并授权'), findsOneWidget);
    final driverButton = find.byKey(
      const ValueKey('platform-driver-org.still.test.ui'),
    );
    await tester.ensureVisible(driverButton);
    await tester.pumpAndSettle();
    await tester.tap(driverButton);
    await tester.pumpAndSettle();
    expect(find.byType(Dialog), findsOneWidget);
    expect(find.textContaining('org.still.test.ui'), findsWidgets);
    expect(
      find.textContaining('${paths.drivers}/org.still.test.ui'),
      findsOneWidget,
    );

    await tester.tap(find.byKey(const ValueKey('authorize-platform-driver')));
    await tester.pumpAndSettle();

    expect(find.byType(Dialog), findsNothing);
    expect(find.text('使用中'), findsOneWidget);
    expect(manager.authorizationCalls, 1);
    expect(manager.activeDriverId, 'org.still.test.ui');
  });

  testWidgets('unsupported native capabilities disable impossible actions', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(1440, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await tester.pumpWidget(
      testApp(platform: const UnsupportedWallpaperPlatform()),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('wallpaper-alpine')));
    await tester.pumpAndSettle();

    expect(
      tester
          .widget<FilledButton>(
            find.byKey(const ValueKey('set-desktop-button')),
          )
          .onPressed,
      isNull,
    );
    expect(find.byKey(const ValueKey('set-lock-screen-button')), findsNothing);

    await tester.tap(find.byTooltip('打开菜单'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('显示器'));
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<TextButton>(find.widgetWithText(TextButton, '选择壁纸'))
          .onPressed,
      isNull,
    );
  });

  testWidgets(
    'desktop undo requires a previous image for every affected screen',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(1440, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(
        testApp(
          platform: const FakeWallpaperPlatform(
            desktopSnapshot: {'test-2': '/previous/two.png'},
          ),
        ),
      );
      await tester.pumpAndSettle();
      final state = tester
          .widget<MaterialStillShell>(find.byType(MaterialStillShell))
          .state;
      await tester.tap(find.byKey(const ValueKey('wallpaper-iceland')));
      await tester.pumpAndSettle();
      for (final (target, reversible) in [(1, false), (2, true), (0, false)]) {
        state.wallpaperSession.displays.selectTargetIndex(target);
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('set-desktop-button')));
        await tester.pump();
        expect(state.canUndoDesktop, reversible, reason: 'target $target');
        expect(
          tester
              .widget<FilledButton>(
                find.byKey(const ValueKey('undo-desktop-button')),
              )
              .onPressed,
          reversible ? isNotNull : isNull,
        );
      }
    },
  );
}
