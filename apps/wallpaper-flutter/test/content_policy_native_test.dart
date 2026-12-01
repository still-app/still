import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:still_desktop/models/content_policy.dart';
import 'package:still_desktop/platform/portable_paths.dart';
import 'package:still_desktop/services/content_policy_controller.dart';
import 'package:still_desktop/services/core_bridge.dart';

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
    '../../dist/plugins/org.wallpaper.policy.source-frequency',
  ).absolute;
  test(
    'real installed Wasm policy weights gallery appends and disabling preserves its saved configuration',
    () async {
      final scratch = await Directory.systemTemp.createTemp(
        'still-policy-native-',
      );
      addTearDown(() => scratch.delete(recursive: true));
      final paths = PortablePaths.discover(root: scratch.path);
      final bridge = NativeCoreBridge.discover(
        paths: paths,
        libraryPath: library.path,
      );
      const id = 'org.wallpaper.policy.source-frequency';
      await bridge.request('sources', {
        'command': 'install_plugin',
        'package': package.path,
      });
      await expectLater(
        bridge.request('sources', {
          'command': 'create_instance',
          'plugin_id': id,
          'name': 'invalid source',
        }),
        throwsA(
          predicate(
            (Object error) => error.toString().contains('Content policies'),
          ),
        ),
      );
      final controller = ContentPolicyController(bridge);
      addTearDown(controller.dispose);
      await controller.load();
      expect(controller.plugins.single.id, id);
      expect(controller.activePluginId, isNull);
      expect(controller.plugins.single.scopes, ['gallery']);
      await controller.configure(
        id,
        enabled: true,
        config: {
          'weights': {'instance-a': 4, 'instance-b': 1},
          'future': {'preserve': true},
        },
      );
      final candidates = [
        for (var i = 0; i < 40; i++) ...[
          ContentPolicyCandidate('a-$i', sourceInstanceId: 'instance-a'),
          ContentPolicyCandidate('b-$i', sourceInstanceId: 'instance-b'),
        ],
      ];
      final seen = <String>{};
      for (var batch = 0; batch < 4; batch++) {
        final next = await controller.appendCandidates(candidates, limit: 5);
        expect(next.where((id) => id.startsWith('a-')).length, 4);
        expect(next.where((id) => id.startsWith('b-')).length, 1);
        for (final id in next) {
          expect(seen.add(id), true);
        }
      }
      final prior = controller.visibleIds;
      await controller.configure(id, enabled: false);
      expect(controller.visibleIds, prior);
      final basic = await controller.appendCandidates(candidates, limit: 3);
      expect(
        basic,
        ['b-4', 'a-16', 'b-5'],
        reason: 'Disabling weights resumes fair mixing of remaining instances, without moving earlier pages',
      );
      final reloaded = ContentPolicyController(bridge);
      addTearDown(reloaded.dispose);
      await reloaded.load();
      expect(reloaded.activePluginId, isNull);
      expect(reloaded.configFor(id)['weights'], {
        'instance-a': 4,
        'instance-b': 1,
      });
      expect(reloaded.configFor(id)['future'], {'preserve': true});
      await reloaded.configure(id, enabled: true);
      final weighted = await reloaded.appendCandidates(candidates, limit: 5);
      expect(weighted.where((id) => id.startsWith('a-')).length, 4);
      expect(
        (await bridge.request('sources', {'command': 'list_instances'})
            as List),
        isEmpty,
      );
      final snapshot = await bridge.request('snapshot') as Map;
      expect(
        snapshot['assets'],
        isEmpty,
        reason: 'Ordering must not insert or duplicate library images',
      );
    },
    skip:
        !library.existsSync() ||
            !File('${package.path}/plugin.wasm').existsSync()
        ? 'Build wallpaper-flutter-bridge and package source-frequency for the native Wasm integration'
        : false,
    timeout: const Timeout(Duration(minutes: 2)),
  );
}
