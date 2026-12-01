import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:still_desktop/models/rotation_rule.dart';
import 'package:still_desktop/widgets/still_glass_switch.dart';

import 'support/ui_test_app.dart';

void main() {
  testWidgets('creates, persists, disables and deletes a core rotation rule', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(1440, 1100));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final core = MemoryCoreBridge();

    await tester.pumpWidget(testApp(coreBridge: core));
    await waitForAutomation(tester);
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('打开菜单'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('自动壁纸'));
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('automation-policy-list')),
      findsOneWidget,
    );
    expect(find.byKey(const ValueKey('new-rotation-rule')), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('new-rotation-rule')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const ValueKey('rule-name')), '清晨轮换');
    final addTrigger = find.byKey(const ValueKey('add-rule-trigger'));
    await tester.ensureVisible(addTrigger);
    await tester.tap(addTrigger);
    await tester.pumpAndSettle();
    final favorites = find.byKey(const ValueKey('rule-source-favorites-all'));
    await tester.ensureVisible(favorites);
    await tester.tap(favorites);
    final targetDisplay = find.byKey(const ValueKey('rule-target-test-1'));
    await tester.ensureVisible(targetDisplay);
    await tester.tap(targetDisplay);
    final save = find.byKey(const ValueKey('save-rotation-rule'));
    await tester.ensureVisible(save);
    await tester.pumpAndSettle();
    await tester.tap(save);
    await tester.pumpAndSettle();

    expect(core.rules, hasLength(1));
    expect(find.text('清晨轮换'), findsOneWidget);
    expect(find.textContaining('Test display 1'), findsOneWidget);
    expect(find.textContaining('test-1'), findsNothing);
    final id = core.rules.keys.single;
    expect(core.rules[id]!['target_display_ids'], ['test-1']);
    final savedTriggers = core.rules[id]!['triggers'];
    final savedSources = core.rules[id]!['sources'];
    expect(savedTriggers as List, hasLength(2));
    expect(savedSources as List, hasLength(2));
    final enabled = find.byKey(ValueKey('rule-enabled-$id'));
    await tester.tap(enabled);
    await tester.pumpAndSettle();
    expect(core.rules[id]!['enabled'], isFalse);
    expect(core.rules[id]!['triggers'], savedTriggers);
    expect(core.rules[id]!['sources'], savedSources);

    await tester.tap(find.byKey(ValueKey('edit-rule-$id')));
    await tester.pumpAndSettle();
    expect(
      find.byType(DropdownButtonFormField<RotationTriggerKind>),
      findsNWidgets(2),
    );
    await tester.enterText(find.byKey(const ValueKey('rule-name')), '已重命名轮换');
    await tester.pumpAndSettle();
    await tester.ensureVisible(save);
    await tester.pumpAndSettle();
    await tester.tap(save);
    await tester.pumpAndSettle();
    expect(core.rules[id]!['triggers'], savedTriggers);
    expect(core.rules[id]!['sources'], savedSources);

    await tester.tap(find.byKey(ValueKey('delete-rule-$id')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('confirm-delete-rule')));
    await tester.pumpAndSettle();
    expect(core.rules, isEmpty);
    expect(
      find.byKey(const ValueKey('automation-policy-list')),
      findsOneWidget,
    );
    expect(find.byKey(const ValueKey('new-rotation-rule')), findsOneWidget);
  });

  testWidgets('custom rotation interval controls the shared playback path', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(1440, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await tester.pumpWidget(testApp());
    await waitForAutomation(tester);
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('打开菜单'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('自动壁纸'));
    await tester.pumpAndSettle();

    expect(find.text('10 秒'), findsOneWidget);
    expect(find.text('30 秒'), findsOneWidget);
    expect(find.text('1 分钟'), findsOneWidget);
    expect(find.text('5 分钟'), findsOneWidget);
    expect(find.byKey(const ValueKey('rotation-toggle')), findsOneWidget);
    expect(
      find.byKey(const ValueKey('automation-policy-list')),
      findsOneWidget,
    );
    await tester.enterText(
      find.byKey(const ValueKey('custom-rotation-interval')),
      '7',
    );
    await tester.tap(find.byKey(const ValueKey('apply-custom-rotation')));
    await tester.pumpAndSettle();
    expect(find.text('当前间隔：7 秒'), findsOneWidget);
    final rotationSwitch = find.descendant(
      of: find.byKey(const ValueKey('rotation-toggle')),
      matching: find.byType(StillGlassSwitch),
    );
    await tester.tap(rotationSwitch);
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(tester.widget<StillGlassSwitch>(rotationSwitch).value, isTrue);
    expect(
      (tester
                  .widget<StillGlassSwitchListTile>(
                    find.byKey(const ValueKey('rotation-toggle')),
                  )
                  .subtitle
              as Text)
          .data,
      '已启用 1 条自动策略',
    );
    expect(find.text('工作日'), findsNothing);
    expect(find.text('夜间'), findsNothing);
    expect(find.text('外接显示器'), findsNothing);
  });
}
