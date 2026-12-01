import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:still_desktop/widgets/still_glass_switch.dart';

void main() {
  testWidgets('occupied end has no dark crescent on a pale backdrop', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(160, 90);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    const backdrop = Color(0xFFEEF0F2);
    for (final value in [false, true]) {
      final boundary = GlobalKey();
      await tester.pumpWidget(
        MaterialApp(
          home: RepaintBoundary(
            key: boundary,
            child: ColoredBox(
              color: backdrop,
              child: Center(
                child: StillGlassSwitch(value: value, onChanged: (_) {}),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final lens = tester.getRect(
        find.byKey(const ValueKey('glass-switch-lens')),
      );
      final x = (value ? lens.right - 1.5 : lens.left + 1.5).floor();
      final y = lens.center.dy.floor();
      final image =
          (boundary.currentContext!.findRenderObject()!
                  as RenderRepaintBoundary)
              .toImageSync();
      final bytes = (await tester.runAsync(
        () => image.toByteData(format: ui.ImageByteFormat.rawRgba),
      ))!;
      final rgb = bytes.buffer.asUint8List((y * image.width + x) * 4, 3);
      for (var i = 0; i < 3; i++) {
        expect(
          rgb[i],
          greaterThanOrEqualTo([238, 240, 242][i] - 2),
          reason:
              'The occupied end must not carry a second dark rim ($value, channel $i)',
        );
      }
      image.dispose();
    }
  });
  for (final direction in TextDirection.values) {
    for (final value in [false, true]) {
      testWidgets(
        'glass lens shares the track end cap without a second arc: $direction/$value',
        (tester) async {
          await tester.pumpWidget(
            MaterialApp(
              home: Directionality(
                textDirection: direction,
                child: Center(
                  child: StillGlassSwitch(value: value, onChanged: (_) {}),
                ),
              ),
            ),
          );
          final track = tester.getRect(
            find.byKey(const ValueKey('glass-switch-track')),
          );
          final lens = tester.getRect(
            find.byKey(const ValueKey('glass-switch-lens')),
          );
          expect(lens.top - track.top, 0);
          expect(track.bottom - lens.bottom, 0);
          final right = value != (direction == TextDirection.rtl);
          expect(right ? track.right - lens.right : lens.left - track.left, 0);
        },
      );
    }
  }
  testWidgets(
    'glass thumb transmits the backdrop instead of painting a solid white disc',
    (tester) async {
      tester.view.physicalSize = const Size(160, 90);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final centreColours = <List<int>>[];
      for (final background in [
        const Color(0xFF28404A),
        const Color(0xFFD9C7A7),
      ]) {
        final boundary = GlobalKey();
        await tester.pumpWidget(
          MaterialApp(
            home: RepaintBoundary(
              key: boundary,
              child: ColoredBox(
                color: background,
                child: Center(
                  child: StillGlassSwitch(value: true, onChanged: (_) {}),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        final image =
            (boundary.currentContext!.findRenderObject()!
                    as RenderRepaintBoundary)
                .toImageSync();
        final bytes = (await tester.runAsync(
          () => image.toByteData(format: ui.ImageByteFormat.rawRgba),
        ))!;
        centreColours.add(
          bytes.buffer.asUint8List((45 * image.width + 90) * 4, 3).toList(),
        );
        image.dispose();
      }
      final change = List.generate(
        3,
        (i) => (centreColours[1][i] - centreColours[0][i]).abs(),
      ).reduce((a, b) => a + b);
      expect(
        change,
        greaterThan(200),
        reason: 'The centre of the lens must retain the underlying background colour.',
      );
      expect(tester.takeException(), isNull);
    },
  );
}
