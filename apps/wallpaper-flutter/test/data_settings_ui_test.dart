import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:still_desktop/widgets/still_glass_switch.dart';

import 'support/ui_test_app.dart';

void main() {
  testWidgets('settings reports and clears the real portable core cache', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(1440, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final cache = RecordingCoreCacheStore();

    await tester.pumpWidget(testApp(coreCacheStore: cache));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('打开菜单'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('设置'));
    await tester.pumpAndSettle();

    final clearButton = find.byKey(const ValueKey('clear-core-cache'));
    await tester.ensureVisible(clearButton);
    expect(find.byKey(const ValueKey('local-library-monitor')), findsOneWidget);
    expect(find.text('已使用 2.0 MB · 3 个缩略图'), findsOneWidget);
    await tester.tap(clearButton);
    await tester.pumpAndSettle();

    expect(cache.clearCalls, 1);
    expect(find.text('已使用 0 B · 0 个缩略图'), findsOneWidget);
  });

  testWidgets('startup registration is real and rolls back on native failure', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(1440, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final startup = MemoryStartupService();

    await tester.pumpWidget(testApp(startupService: startup));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('打开菜单'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('设置'));
    await tester.pumpAndSettle();

    final toggle = find.byKey(const ValueKey('launch-at-startup'));
    expect(toggle, findsOneWidget);
    expect(tester.widget<StillGlassSwitchListTile>(toggle).value, isFalse);
    await tester.tap(toggle);
    await tester.pumpAndSettle();
    expect(startup.enabled, isTrue);
    expect(startup.updateCalls, 1);
    expect(tester.widget<StillGlassSwitchListTile>(toggle).value, isTrue);

    startup.failure = StateError('registration denied');
    await tester.tap(toggle);
    await tester.pumpAndSettle();
    expect(startup.enabled, isTrue);
    expect(tester.widget<StillGlassSwitchListTile>(toggle).value, isTrue);
    expect(find.text('Still 无法更新系统开机启动项。'), findsOneWidget);
  });

  testWidgets('portable backup, diagnostics and verified restore stay in app', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(1440, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final portableData = RecordingPortableDataStore();

    await tester.pumpWidget(testApp(portableDataStore: portableData));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('打开菜单'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('设置'));
    await tester.pumpAndSettle();

    final createBackup = find.byKey(const ValueKey('create-portable-backup'));
    await tester.ensureVisible(createBackup);
    await tester.tap(createBackup);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('confirm-create-backup')));
    await tester.pump(const Duration(milliseconds: 300));
    await waitForPortableData(tester);
    await tester.pumpAndSettle();

    expect(find.text('still-test.stillbackup'), findsOneWidget);
    expect(find.textContaining('7 个文件'), findsOneWidget);
    expect(
      find.textContaining('/portable/data/backups/still-test.stillbackup'),
      findsOneWidget,
    );

    final diagnostics = find.byKey(const ValueKey('create-diagnostics'));
    await tester.ensureVisible(diagnostics);
    await tester.tap(diagnostics);
    await tester.pumpAndSettle();
    expect(portableData.diagnosticsCalls, 1);
    expect(
      find.textContaining('/portable/data/diagnostics/still-test.json'),
      findsOneWidget,
    );

    final restore = find.byKey(
      const ValueKey('restore-still-test.stillbackup'),
    );
    await tester.ensureVisible(restore);
    await tester.tap(restore);
    await tester.pumpAndSettle();
    expect(find.text('恢复此便携备份？'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('confirm-restore-backup')));
    await tester.pump(const Duration(milliseconds: 300));
    await waitForPortableData(tester);
    await tester.pumpAndSettle();

    expect(
      portableData.restoredPath,
      '/portable/data/backups/still-test.stillbackup',
    );
    expect(find.text('备份恢复完成'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('close-restored-session')),
      findsOneWidget,
    );
  });
}
