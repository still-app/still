import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/ui_test_app.dart';

void main() {
  testWidgets(
    'top-left open-menu-button opens and closes drawer reliably while window-drag-area sits in empty chrome track',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(1280, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      await tester.pumpWidget(testApp());
      await tester.pumpAndSettle();

      final menuButton = find.byKey(const ValueKey('open-menu-button'));
      final dragArea = find.byKey(const ValueKey('window-drag-area'));
      expect(menuButton, findsOneWidget);
      expect(dragArea, findsOneWidget);

      // Drag track must never horizontally overlap the menu button.
      final menuRect = tester.getRect(menuButton);
      final dragRect = tester.getRect(dragArea);
      expect(menuRect.right, lessThanOrEqualTo(dragRect.left + 0.5));

      await tester.tap(menuButton);
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('glass-navigation')), findsOneWidget);

      // Clicking menu button again toggles the drawer closed without scrim occlusion.
      await tester.tap(menuButton);
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('glass-navigation')), findsNothing);
    },
  );
}
