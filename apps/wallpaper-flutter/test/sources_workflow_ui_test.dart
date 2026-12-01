import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:still_desktop/widgets/material_shell.dart';

import 'support/ui_test_app.dart';

void main() {
  testWidgets('gallery filters mixed sources and opens source management', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(1440, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await tester.pumpWidget(testApp());
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('source-filter-button')), findsOneWidget);
    expect(find.byKey(const ValueKey('add-source-button')), findsOneWidget);
    expect(find.byKey(const ValueKey('wallpaper-alpine')), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('source-filter-button')));
    await tester.pumpAndSettle();
    expect(find.byType(CheckboxMenuButton), findsNWidgets(8));
    expect(find.widgetWithText(CheckboxMenuButton, '仅横屏壁纸'), findsOneWidget);
    expect(
      find.widgetWithText(CheckboxMenuButton, '高清适配屏幕（≥80%）'),
      findsOneWidget,
    );
    expect(find.byKey(const ValueKey('filter-tone-dark')), findsOneWidget);
    await tester.tap(find.widgetWithText(CheckboxMenuButton, '本地'));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('wallpaper-iceland')), findsNothing);
    expect(find.byKey(const ValueKey('wallpaper-alpine')), findsOneWidget);
    expect(find.byKey(const ValueKey('wallpaper-concrete')), findsOneWidget);
    expect(find.byKey(const ValueKey('wallpaper-salt')), findsOneWidget);
    expect(find.text('3 个来源'), findsOneWidget);

    await tester.tap(find.widgetWithText(CheckboxMenuButton, 'ArtStation'));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('wallpaper-concrete')), findsNothing);
    expect(find.byKey(const ValueKey('wallpaper-alpine')), findsOneWidget);
    expect(find.byKey(const ValueKey('wallpaper-salt')), findsOneWidget);
    expect(find.text('2 个来源'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('source-filter-button')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('add-source-button')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('page-sources')), findsOneWidget);
  });

  testWidgets('sources preview while home alone updates the library', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(1440, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final core = MemoryCoreBridge();
    await tester.pumpWidget(testApp(coreBridge: core));
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<TextButton>(
            find.descendant(
              of: find.byKey(const ValueKey('update-library-sources')),
              matching: find.byType(TextButton),
            ),
          )
          .onPressed,
      isNull,
    );
    await navigateUiSection(tester, '来源');
    await createSource(tester, 'Wallhaven');
    await tester.tap(find.text('检查预览'));
    await tester.pumpAndSettle();
    expect(
      core.sourceCommands.where((command) => command == 'import'),
      isEmpty,
    );
    expect(find.text('导入本页图片'), findsNothing);
    await navigateUiSection(tester, '首页');
    expect(
      core.sourceCommands.where((command) => command == 'import'),
      hasLength(1),
    );
    await tester.tap(find.byKey(const ValueKey('update-library-sources')));
    await tester.pumpAndSettle();
    expect(
      core.sourceCommands.where((command) => command == 'import'),
      hasLength(2),
    );
  });

  testWidgets(
    'invalid package warnings preserve healthy installed plugin cards',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(1440, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final core = MemoryCoreBridge(
        pluginIssues: const [
          {'package': 'broken-plugin', 'error': 'Invalid package'},
        ],
      );
      await tester.pumpWidget(testApp(coreBridge: core));
      await tester.pumpAndSettle();
      await navigateUiSection(tester, '插件');
      expect(
        find.textContaining('broken-plugin: Invalid package'),
        findsOneWidget,
      );
      expect(
        find.byKey(
          const ValueKey('plugin-center-org.wallpaper.source.unsplash'),
        ),
        findsOneWidget,
      );
    },
  );

  testWidgets(
    'sources create instances and save their explicit configuration',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(1440, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final core = MemoryCoreBridge();
      await tester.pumpWidget(testApp(coreBridge: core));
      await tester.pumpAndSettle();
      await navigateUiSection(tester, '来源');
      await createSource(tester, 'Wallhaven');
      expect(core.instances.length, 1);
      expect(find.byKey(const ValueKey('page-sources')), findsOneWidget);
      await tester.tap(find.byTooltip('来源配置'));
      await tester.pumpAndSettle();
      expect(find.text('搜索内容'), findsOneWidget);
      await tester.enterText(
        find.widgetWithText(TextFormField, 'Wallhaven'),
        '自然风景',
      );
      await tester.tap(find.text('保存'));
      await tester.pumpAndSettle();
      expect((core.instances['source-0']!['instance'] as Map)['name'], '自然风景');
      await tester.tap(find.byKey(const ValueKey('source-enabled-source-0')));
      await tester.pumpAndSettle();
      expect(
        (core.instances['source-0']!['instance'] as Map)['enabled'],
        false,
      );
      expect(find.byKey(const ValueKey('page-sources')), findsOneWidget);
    },
  );

  testWidgets('late source errors stay inside their owning instance', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(1440, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final core = MemoryCoreBridge();
    for (final source in [
      ('artstation', 'ArtStation'),
      ('google-earth-view', 'Earth View'),
    ]) {
      await core.request('sources', {
        'command': 'create_instance',
        'plugin_id': 'org.wallpaper.source.${source.$1}',
        'name': source.$2,
      });
    }
    await tester.pumpWidget(testApp(coreBridge: core));
    await tester.pumpAndSettle();
    final state = tester
        .widget<MaterialStillShell>(find.byType(MaterialStillShell))
        .state;
    final completion = Completer<void>();
    final pending = state.sources.run(
      () => completion.future,
      context: 'source-0',
    );
    await navigateUiSection(tester, '来源');
    completion.completeError(StateError('artist is required'));
    await pending;
    await tester.pumpAndSettle();
    final artist = find.byKey(const ValueKey('source-instance-source-0'));
    final earth = find.byKey(const ValueKey('source-instance-source-1'));
    expect(
      find.descendant(of: earth, matching: find.textContaining('此来源操作失败')),
      findsNothing,
    );
    expect(
      find.descendant(
        of: earth,
        matching: find.textContaining('artist is required'),
      ),
      findsNothing,
    );
    expect(
      find.descendant(of: artist, matching: find.text('此来源操作失败，请检查配置和连接后重试。')),
      findsOneWidget,
    );
    await tester.tap(
      find.descendant(of: artist, matching: find.text('查看错误详情')),
    );
    await tester.pumpAndSettle();
    expect(
      find.descendant(
        of: artist,
        matching: find.textContaining('artist is required'),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: earth,
        matching: find.textContaining('artist is required'),
      ),
      findsNothing,
    );
  });

  testWidgets('a provider cooldown resumes preview without another click', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(1440, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final core = MemoryCoreBridge()..deferredPreviewImage = true;
    await tester.pumpWidget(testApp(coreBridge: core));
    await tester.pumpAndSettle();
    await navigateUiSection(tester, '来源');
    await createSource(tester, 'Bing');
    await tester.tap(find.text('检查预览'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(core.previewImageAttempts, 1);
    expect(find.text('重新加载'), findsNothing);
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pump();
    expect(core.previewImageAttempts, 2);
    expect(find.text('Preview image'), findsOneWidget);
    expect(find.text('重新加载'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('disabling a source preserves its imported pictures', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(1440, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(testApp());
    await tester.pumpAndSettle();
    await navigateUiSection(tester, '来源');
    await createSource(tester, 'Unsplash');
    await tester.tap(find.byKey(const ValueKey('source-enabled-source-0')));
    await tester.pumpAndSettle();
    await navigateUiSection(tester, '首页');
    expect(find.byKey(const ValueKey('wallpaper-alpine')), findsOneWidget);
    expect(find.byKey(const ValueKey('wallpaper-iceland')), findsOneWidget);
  });
}

Future<void> createSource(WidgetTester tester, String pluginName) async {
  await tester.tap(find.text('新建来源'));
  await tester.pumpAndSettle();
  final dialog = find.byType(Dialog);
  await tester.tap(
    find.descendant(
      of: dialog,
      matching: find.byType(DropdownButtonFormField<String>),
    ),
  );
  await tester.pumpAndSettle();
  await tester.tap(find.text(pluginName).last);
  await tester.pumpAndSettle();
  await tester.tap(
    find.descendant(
      of: dialog,
      matching: find.widgetWithText(FilledButton, '新建来源'),
    ),
  );
  await tester.pumpAndSettle();
}
