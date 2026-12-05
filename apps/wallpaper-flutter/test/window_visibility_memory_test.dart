import 'package:flutter/painting.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:still_desktop/services/window_control.dart';
import 'package:still_desktop/widgets/material_shell.dart';

import 'support/ui_test_app.dart';

void main() {
  testWidgets(
    'hiding window unmounts MaterialStillShell and trims image cache, showing restores both',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(1280, 900));
      addTearDown(() async {
        WindowControl.windowVisible.value = true;
        await tester.binding.setSurfaceSize(null);
      });

      await tester.pumpWidget(testApp());
      await tester.pumpAndSettle();

      expect(find.byType(MaterialStillShell), findsOneWidget);
      final initialMaxSize = PaintingBinding.instance.imageCache.maximumSize;
      expect(initialMaxSize, greaterThan(0));

      WindowControl.windowVisible.value = false;
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      expect(find.byType(MaterialStillShell), findsNothing);
      expect(PaintingBinding.instance.imageCache.maximumSize, 0);

      WindowControl.windowVisible.value = true;
      await tester.pump();
      await tester.pumpAndSettle();

      expect(find.byType(MaterialStillShell), findsOneWidget);
      expect(PaintingBinding.instance.imageCache.maximumSize, greaterThan(0));
    },
  );
}
