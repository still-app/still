import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:still_desktop/application/application_presentation.dart';
import 'package:still_desktop/features/library_workspace/plugin.dart';
import 'package:still_desktop/l10n/app_localizations.dart';
import 'package:still_desktop/models/wallpaper_asset.dart';
import 'package:still_desktop/platform/portable_paths.dart';
import 'package:still_desktop/services/core_bridge.dart';
import 'package:still_desktop/services/wallpaper_application_service.dart';
import 'package:still_desktop/state/still_app_state.dart';
import 'package:still_desktop/widgets/material_shell.dart';
import 'package:still_desktop/widgets/plugin_ui_page.dart';

Future<void> finish(WidgetTester tester, bool Function() done) async {
  for (var i = 0; i < 400 && !done(); i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
    await tester.pump();
  }
  expect(done(), true);
  await tester.pump();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final name = Platform.isWindows
      ? 'wallpaper_flutter_bridge.dll'
      : Platform.isMacOS
      ? 'libwallpaper_flutter_bridge.dylib'
      : 'libwallpaper_flutter_bridge.so';
  final library = File(
    Platform.environment['STILL_TEST_CORE_LIBRARY'] ??
        '../../target/debug/$name',
  ).absolute;
  final package = Directory(
    '../../dist/plugins/org.wallpaper.utility.wallpaper-notes',
  ).absolute;
  testWidgets(
    'installed plugin card configures a real utility, mounts its routes and keeps its output out of history',
    (tester) async {
      tester.view.physicalSize = const Size(1180, 1120);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final scratch = await tester.runAsync(
        () => Directory.systemTemp.createTemp('still-ui-shell-'),
      );
      addTearDown(() => scratch!.delete(recursive: true));
      final paths = PortablePaths.discover(root: scratch!.path);
      final bridge = NativeCoreBridge.discover(
        paths: paths,
        libraryPath: library.path,
      );
      const id = 'org.wallpaper.utility.wallpaper-notes';
      final state = StillAppState(
        wallpaperService: WallpaperApplicationService(paths: paths),
        coreBridge: bridge,
      );
      final presentation = ApplicationPresentation(state);
      addTearDown(() {
        presentation.dispose();
        state.dispose();
      });
      await tester.runAsync(() async {
        await bridge.request('sources', {
          'command': 'install_plugin',
          'package': package.path,
          'id': id,
          'version': '0.2.1',
        });
        await state.pluginUi.load();
      });
      state.selectSection(AppSection.plugins);
      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('en'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: MaterialStillShell(
            state: state,
            contributions: presentation.contributions,
          ),
        ),
      );
      await tester.pump();
      final card = find.byKey(
        const ValueKey('open-plugin-org.wallpaper.utility.wallpaper-notes'),
      );
      await tester.ensureVisible(card);
      await tester.tap(card);
      await tester.pump();
      await finish(tester, () => !state.pluginsWorkspace.updates.busy);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.byType(PluginUiPage), findsOneWidget);
      expect(
        tester.widget<PluginUiPage>(find.byType(PluginUiPage)).embedded,
        true,
      );
      expect(state.activePluginPage?.pluginId, 'org.still.core.plugins');
      expect(state.activePluginPage?.pageId, 'plugins');
      final note = find.byWidgetPredicate(
        (widget) =>
            widget is TextField &&
            widget.decoration?.labelText == 'Input text *',
      );
      await tester.ensureVisible(note);
      await tester.enterText(note, '  Text  from the shell. ');
      await tester.ensureVisible(find.text('Enable plugin'));
      await tester.tap(find.text('Enable plugin'));
      await finish(tester, () => state.pluginUi.entry(id)!.enabled);
      expect(tester.takeException(), isNull);
      expect(
        presentation.contributions.destinations.where(
          (entry) => entry.route.pluginId == id,
        ),
        hasLength(1),
      );
      await tester.tap(find.byTooltip('Open menu'));
      await tester.pumpAndSettle();
      final navigation = find.byKey(
        const ValueKey(
          'navigation-plugin:org.wallpaper.utility.wallpaper-notes:notes',
        ),
      );
      expect(navigation, findsOneWidget);
      await tester.ensureVisible(navigation);
      await tester.tap(navigation);
      await tester.pumpAndSettle();
      expect(state.activePluginPage!.pageId, 'notes');
      expect(tester.takeException(), isNull);
      final tab = find.byKey(
        const ValueKey(
          'plugin:org.wallpaper.utility.wallpaper-notes:notes-tab',
        ),
      );
      expect(tab, findsOneWidget);
      await tester.tap(tab);
      await tester.pump();
      expect(state.activePluginPage!.pageId, 'notes-tab');
      expect(tester.takeException(), isNull);
      await tester.ensureVisible(find.text('Format text'));
      await tester.tap(find.text('Format text'));
      await finish(
        tester,
        () => state.pluginUi.entry(id)!.config['preview'] != null,
      );
      expect(
        state.pluginUi.entry(id)!.config['preview'],
        'Text formatting example\n\nText from the shell.',
      );
      state.selectSection(AppSection.history);
      await tester.pump();
      expect(state.pluginUi.regionEntries('history'), isEmpty);
      expect(
        find.text('Text formatting example\n\nText from the shell.'),
        findsNothing,
      );
      // A developer text-formatting example owns no wallpaper-history region.
      // Its result remains available on its own pages and in saved config.
      expect(tester.takeException(), isNull);
      state.selectPluginPage(state.pluginUi.tabEntries.single);
      await tester.pump();
      await tester.ensureVisible(find.text('Enable plugin'));
      await tester.tap(find.text('Enable plugin'));
      await finish(tester, () => !state.pluginUi.entry(id)!.enabled);
      expect(state.activePluginPage!.pluginId, LibraryWorkspacePlugin.id);
      expect(state.activePluginPage!.pageId, 'home');
      expect(
        presentation.contributions.destinations.where(
          (entry) => entry.route.pluginId == id,
        ),
        isEmpty,
      );
      expect(
        state.pluginUi.entry(id)!.config['preview'],
        contains('Text from the shell'),
      );
      await tester.tap(find.byTooltip('Open menu'));
      await tester.pumpAndSettle();
      expect(
        find.byKey(
          const ValueKey(
            'navigation-plugin:org.wallpaper.utility.wallpaper-notes:notes',
          ),
        ),
        findsNothing,
      );
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    },
    skip: !library.existsSync() || !package.existsSync(),
  );
}
