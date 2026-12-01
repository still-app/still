import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:still_desktop/features/library_workspace/views/wallpaper_detail_card.dart';
import 'package:still_desktop/l10n/app_localizations.dart';

import 'fixtures/wallpapers.dart';
import 'support/library_presentation_fixture.dart';
import 'support/ui_test_core.dart';

void main() {
  testWidgets(
    'collapsed dock stays uniform above contrasting background colours',
    (tester) async {
      tester.view.physicalSize = const Size(400, 240);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final fixture = (await tester.runAsync(
        () => LibraryPresentationFixture.create(
          core: MemoryCoreBridge(),
          assets: demoWallpapers,
        ),
      ))!;
      fixture.controller.select(null);
      final boundary = GlobalKey();
      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('en'),
          supportedLocales: AppLocalizations.supportedLocales,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          home: RepaintBoundary(
            key: boundary,
            child: Stack(
              fit: StackFit.expand,
              children: [
                const DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topLeft,
                      end: Alignment.bottomRight,
                      colors: [Colors.red, Colors.blue],
                    ),
                  ),
                ),
                Center(
                  child: SizedBox(
                    width: 280,
                    height: 120,
                    child: WallpaperDetailCard(
                      controller: fixture.controller,
                      actions: fixture.actions,
                      preview: fixture.preview,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final keyRects = [
        for (final name in [
          'dock-prev-wallpaper',
          'dock-play-toggle',
          'dock-next-wallpaper',
        ])
          tester.getRect(find.byKey(ValueKey(name))),
      ];
      for (final rect in keyRects) {
        expect(rect.width, 40);
        expect(rect.height, 40);
        expect(rect.left, keyRects.first.left);
      }
      expect(keyRects[0].bottom, keyRects[1].top);
      expect(keyRects[1].bottom, keyRects[2].top);
      final image =
          (boundary.currentContext!.findRenderObject()!
                  as RenderRepaintBoundary)
              .toImageSync();
      final pixels = (await tester.runAsync(
        () => image.toByteData(format: ui.ImageByteFormat.rawRgba),
      ))!;
      for (final point in [
        const Offset(68, 68),
        const Offset(332, 68),
        const Offset(68, 172),
        const Offset(332, 172),
      ]) {
        final offset = (point.dy.toInt() * image.width + point.dx.toInt()) * 4;
        expect(
          pixels.buffer.asUint8List(offset, 4),
          [32, 37, 42, 255],
          reason:
              'Idle dock must not inherit a background colour band at $point',
        );
      }
      image.dispose();
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      await tester.pumpAndSettle();
    },
  );
}
