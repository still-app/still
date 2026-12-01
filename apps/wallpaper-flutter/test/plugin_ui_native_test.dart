import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:still_desktop/platform/portable_paths.dart';
import 'package:still_desktop/services/core_bridge.dart';
import 'package:still_desktop/services/plugin_ui_service.dart';
import 'package:still_desktop/widgets/plugin_ui_page.dart';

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
    'installed real Wasm utility contributes native pages, conditionally prepares, executes, disables and uninstalls',
    (tester) async {
      tester.view.physicalSize = const Size(400, 1900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final scratch = await tester.runAsync(
        () => Directory.systemTemp.createTemp('still-ui-native-'),
      );
      addTearDown(() => scratch!.delete(recursive: true));
      final bridge = NativeCoreBridge.discover(
        paths: PortablePaths.discover(root: scratch!.path),
        libraryPath: library.path,
      );
      const id = 'org.wallpaper.utility.wallpaper-notes';
      final service = PluginUiService(bridge, openLink: (url) async => false);
      addTearDown(service.dispose);
      await tester.runAsync(() async {
        await bridge.request('sources', {
          'command': 'install_plugin',
          'package': package.path,
          'id': id,
          'version': '0.2.1',
        });
        await service.load();
      });
      expect(service.entries.single.id, id);
      expect(service.settingsEntries.length, 1);
      expect(service.navigationEntries, isEmpty);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: PluginUiPage(service: service, pluginId: id, pageId: 'setup'),
          ),
        ),
      );
      await tester.pump();
      Finder input(String label) => find.byWidgetPredicate(
        (widget) =>
            widget is TextField && widget.decoration?.labelText == label,
      );
      expect(input('Footer text'), findsNothing);
      expect(input('Input text *'), findsOneWidget);
      await tester.enterText(input('Heading *'), 'Example heading');
      await tester.enterText(
        input('Input text *'),
        '  Multiple  spaces become readable.  ',
      );
      await tester.ensureVisible(find.text('Append a footer'));
      await tester.tap(find.text('Append a footer'));
      await tester.pump();
      expect(input('Footer text *'), findsOneWidget);
      await tester.runAsync(() async {
        await expectLater(
          service.setEnabled(id, true),
          throwsA(
            predicate((Object error) => error.toString().contains('required')),
          ),
        );
      });
      await tester.pump();
      expect(service.entry(id)!.enabled, false);
      await tester.enterText(input('Footer text *'), 'Optional footer');
      await tester.runAsync(() => service.setEnabled(id, true));
      await tester.pump();
      expect(service.navigationEntries.single.pluginId, id);
      expect(service.tabEntries.length, 1);
      await tester.ensureVisible(find.text('Format text'));
      await tester.tap(find.text('Format text'));
      for (var i = 0; i < 200 && service.busy(id); i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
        await tester.pump();
      }
      // One pump lets the queued action enter before inspecting its completion.
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 60)),
      );
      await tester.pump();
      for (var i = 0; i < 200 && service.busy(id); i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
        await tester.pump();
      }
      expect(service.errors[id], isNull);
      expect(
        service.entry(id)!.config['preview'],
        'Example heading\n\nMultiple spaces become readable.\n— Optional footer',
      );
      expect(
        find.text(
          'Example heading\n\nMultiple spaces become readable.\n— Optional footer',
        ),
        findsOneWidget,
      );
      await tester.ensureVisible(find.text('Try private credential storage'));
      await tester.tap(find.text('Try private credential storage'));
      await tester.pump();
      expect(input('Private value *'), findsOneWidget);
      await tester.enterText(input('Private value *'), 'dummy-private-fixture');
      await tester.pump();
      expect(
        find.text('New value will be saved privately with the configuration'),
        findsOneWidget,
      );
      expect(service.entry(id)!.hasSecrets, isNot(contains('private_value')));
      await tester.runAsync(() => service.save(id));
      await tester.pump();
      expect(service.entry(id)!.hasSecrets, contains('private_value'));
      expect(service.pendingSecret(id, 'private_value'), '');
      final catalog = await tester.runAsync(
        () => bridge.request('plugin_ui', {'command': 'catalog'}),
      );
      expect(jsonEncode(catalog), isNot(contains('dummy-private-fixture')));
      // Invalid active-branch save must not partially replace the private value.
      final captured = service.entry(id)!.revision;
      await tester.runAsync(() async {
        await expectLater(
          bridge.request('plugin_ui', {
            'command': 'save',
            'plugin_id': id,
            'expected_revision': captured,
            'config': {...service.entry(id)!.config, 'note': ''},
            'secrets': {'private_value': 'replacement-not-committed'},
          }),
          throwsA(
            predicate((Object error) => error.toString().contains('required')),
          ),
        );
      });
      final unchanged = await tester.runAsync(
        () => bridge.request('plugin_ui', {'command': 'catalog'}),
      ) as Map;
      expect(
        ((unchanged['plugins'] as List).single as Map)['revision'],
        captured,
      );
      service.openPage(id, 'notes');
      await tester.runAsync(() => service.setEnabled(id, false));
      await tester.pump();
      expect(service.activeRouteKey, isNull);
      expect(service.navigationEntries, isEmpty);
      expect(service.entry(id)!.hasSecrets, contains('private_value'));
      expect(
        service.entry(id)!.config['preview'],
        contains('Multiple spaces become readable'),
      );
      await tester.pumpWidget(const SizedBox());
      await tester.runAsync(() async {
        await service.suspend();
        await bridge.withExclusiveRootLease(
          () =>
              Directory('${scratch.path}/plugins/$id').delete(recursive: true),
        );
        await service.load();
      });
      expect(service.entries, isEmpty);
      expect(service.settingsEntries, isEmpty);
      expect(service.tabEntries, isEmpty);
      expect(tester.takeException(), isNull);
    },
    skip: !library.existsSync() || !package.existsSync(),
  );
}
