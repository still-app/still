import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:still_desktop/models/content_policy.dart';
import 'package:still_desktop/platform/portable_paths.dart';
import 'package:still_desktop/services/content_policy_controller.dart';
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
  const id = 'org.wallpaper.policy.source-frequency';
  testWidgets(
    'real capability UI edits dynamic source weights and drives initial mixed gallery, preserves old config and disable',
    (tester) async {
      tester.view.physicalSize = const Size(420, 1800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final scratch = await tester.runAsync(
        () => Directory.systemTemp.createTemp('still-frequency-native-'),
      );
      addTearDown(() => scratch!.delete(recursive: true));
      final bridge = NativeCoreBridge.discover(
        paths: PortablePaths.discover(root: scratch!.path),
        libraryPath: library.path,
      );
      late ContentPolicyController controller;
      late PluginUiService service;
      late String first, second;
      await tester.runAsync(() async {
        // The queue must live in the real event loop alongside FFI futures.
        controller = ContentPolicyController(bridge);
        service = PluginUiService(
          bridge,
          onConfigurationCommitted: (_) => controller.load(),
        );
        for (final plugin in [id, 'org.wallpaper.source.local-folders']) {
          final distPackage = Directory('../../dist/plugins/$plugin');
          final packageDir = distPackage.existsSync()
              ? distPackage
              : Directory('assets/bundled-plugins/$plugin');
          await bridge.request('sources', {
            'command': 'install_plugin',
            'package': packageDir.absolute.path,
          });
        }
        Future<String> create(String name) async =>
            await bridge.request('sources', {
              'command': 'create_instance',
              'plugin_id': 'org.wallpaper.source.local-folders',
              'name': name,
            }) as String;
        first = await create('My landscapes');
        second = await create('My illustrations');
        // The legacy editor and new UI intentionally use the same stored map.
        await bridge.request('content_policy', {
          'command': 'configure',
          'plugin_id': id,
          'enabled': true,
          'config': {
            'weights': {first: 2, second: 1},
          },
        });
        await service.load();
        debugPrint('frequency native: installed and loaded shared UI');
        await controller.load();
        debugPrint('frequency native: loaded existing policy');
      });
      addTearDown(service.dispose);
      addTearDown(controller.dispose);
      expect(service.entry(id)!.interactive, true);
      expect(service.entry(id)!.enabled, true);
      expect(service.entry(id)!.config['weights'], {first: 2, second: 1});
      expect(service.regionEntries('sources').single.pluginId, id);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: PluginUiPage(
              service: service,
              pluginId: id,
              pageId: 'source_frequency',
              embedded: true,
            ),
          ),
        ),
      );
      await tester.pump();
      debugPrint('frequency native: dynamic form rendered');
      expect(find.text('My landscapes'), findsOneWidget);
      expect(find.text('My illustrations'), findsOneWidget);
      expect(find.byType(Slider), findsNWidgets(2));
      final slider = tester.widget<Slider>(find.byType(Slider).first);
      slider.onChanged!(4);
      slider.onChangeEnd?.call(4);
      await tester.pump();
      debugPrint('frequency native: weight draft edited');
      await tester.ensureVisible(find.text('Save frequency'));
      // Start the native mutation in runAsync, the same zone that owns both
      // service queues. The ordinary widget suite covers pointer hit testing.
      await tester.runAsync(() async {
        tester
            .widget<FilledButton>(
              find.widgetWithText(FilledButton, 'Save frequency'),
            )
            .onPressed!();
      });
      debugPrint('frequency native: save tapped');
      await tester.pump();
      for (
        var attempt = 0;
        attempt < 300 && (service.busy(id) || service.dirty(id));
        attempt++
      ) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
        await tester.pump();
      }
      expect(service.busy(id), false);
      expect(service.errors[id], isNull);
      expect((service.entry(id)!.config['weights'] as Map)[first], 4);
      debugPrint('frequency native: saved and callback completed');
      await tester.runAsync(() async {
        final candidates = [
          for (var i = 0; i < 40; i++) ...[
            ContentPolicyCandidate('landscape-$i', sourceInstanceId: first),
            ContentPolicyCandidate('illustration-$i', sourceInstanceId: second),
          ],
        ];
        final initial = await controller.appendCandidates(
          candidates,
          limit: 10,
        );
        expect(initial.where((item) => item.startsWith('landscape')).length, 8);
        expect(initial.toSet().length, 10);
        await service.setEnabled(id, false);
        expect(controller.activePluginId, isNull);
        expect((controller.configFor(id)['weights'] as Map)[first], 4);
        expect(controller.visibleIds, initial);
        final continued = await controller.appendCandidates(
          candidates,
          limit: 10,
        );
        expect(continued.toSet().intersection(initial.toSet()), isEmpty);
        await service.load();
        expect(service.entry(id)!.enabled, false);
        expect(service.regionEntries('sources'), isEmpty);
      });
      await tester.pumpWidget(const SizedBox());
    },
    skip: !library.existsSync(),
  );
}
