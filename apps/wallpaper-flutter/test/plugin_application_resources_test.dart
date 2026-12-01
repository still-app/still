import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:still_desktop/platform/application_resources.dart';
import 'package:still_desktop/platform/portable_paths.dart';
import 'package:still_desktop/services/core_bridge.dart';
import 'package:still_desktop/services/download_policy.dart';
import 'package:still_desktop/services/plugin_updates.dart';

const _pluginId = 'org.example.source.offline';

class _ResourceBridge implements CoreBridge {
  String? settings;
  String? installedVersion;

  @override
  bool get available => true;

  @override
  Future<Object?> request(
    String operation, [
    Map<String, Object?> arguments = const {},
  ]) async {
    switch (operation) {
      case 'get_setting':
        return settings;
      case 'set_setting':
        settings = arguments['value'] as String;
        return null;
      case 'list_source_plugins':
        return {
          'plugins': [
            if (installedVersion != null)
              {
                'manifest': {'id': _pluginId, 'version': installedVersion},
              },
          ],
          'issues': <Object>[],
        };
    }
    throw StateError('Unexpected bridge operation: $operation');
  }
}

class _ResourcesFixture {
  _ResourcesFixture(this.scratch, this.paths, this.resources, this.payloads);

  final Directory scratch;
  final PortablePaths paths;
  final ApplicationResources resources;
  final Map<String, List<int>> payloads;
  final bridge = _ResourceBridge();
  final installations = <Map<String, Object?>>[];

  static Future<_ResourcesFixture> create() async {
    final scratch = await Directory.systemTemp.createTemp('still-resources-');
    addTearDown(() => scratch.delete(recursive: true));
    final bundle = Directory('${scratch.path}/只读应用 Still');
    final paths = PortablePaths.discover(root: '${scratch.path}/用户目录/图库');
    await paths.ensureLayout();
    final resources = ApplicationResources.discover(
      executablePath: '${bundle.path}/still_desktop',
    );
    final payloads = await writePackage(resources.pluginPackages, _pluginId);
    // The old data-relative location must never contribute to discovery.
    await writePackage(
      Directory('${paths.root}/../plugin-packages'),
      'org.example.source.wrong-location',
    );
    return _ResourcesFixture(scratch, paths, resources, payloads);
  }

  Future<Object?> install(Map<String, Object?> arguments) async {
    final stage = Directory(arguments['package'] as String);
    expect(stage.path, startsWith(paths.temporary));
    expect(arguments['id'], _pluginId);
    expect(arguments['version'], '1.1.0');
    for (final entry in payloads.entries) {
      expect(
        await File('${stage.path}/${entry.key}').readAsBytes(),
        entry.value,
      );
    }
    installations.add(Map.of(arguments));
    bridge.installedVersion = arguments['version'] as String;
    return {
      'descriptor': {
        'manifest': {'id': _pluginId, 'version': bridge.installedVersion},
      },
    };
  }

  Future<void> expectClean() async {
    expect(await Directory(paths.temporary).list().toList(), isEmpty);
    for (final entry in payloads.entries) {
      expect(
        await File('${resources.pluginPackages.path}/$_pluginId/${entry.key}')
            .readAsBytes(),
        entry.value,
      );
    }
  }
}

Future<Map<String, List<int>>> writePackage(
  Directory packages,
  String id,
) async {
  final payloads = {
    for (final name in ['plugin.toml', 'plugin.wasm', 'logo.png', 'README.md'])
      name: utf8.encode('$id: $name'),
  };
  final directory = await Directory('${packages.path}/$id')
      .create(recursive: true);
  for (final entry in payloads.entries) {
    await File('${directory.path}/${entry.key}').writeAsBytes(entry.value);
  }
  await File('${packages.path}/catalog.json').writeAsString(
    jsonEncode({
      'schema_version': 1,
      'plugins': [
        {
          'id': id,
          'name': 'Offline resource',
          'kind': 'source',
          'version': '1.1.0',
          'files': {
            for (final entry in payloads.entries)
              entry.key: sha256.convert(entry.value).toString(),
          },
        },
      ],
    }),
  );
  return payloads;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  for (final scenario in ['no channels', 'network failure', 'Wi-Fi paused']) {
    test(
      'separate Unicode application/data roots support offline discovery and installation: $scenario',
      () async {
        final fixture = await _ResourcesFixture.create();
        var downloads = 0;
        final updates = PluginUpdates(
          fixture.bridge,
          fixture.paths,
          resources: fixture.resources,
          install: fixture.install,
          download: (url, maxBytes) async {
            downloads++;
            if (scenario == 'Wi-Fi paused') throw const WifiRequired();
            throw const SocketException('offline');
          },
        );
        addTearDown(updates.dispose);
        await updates.configure(
          channels: scenario == 'no channels'
              ? []
              : ['https://unreachable.example/catalog.json'],
        );
        await updates.browse();
        final selected = updates.catalog.single;
        expect(selected.id, _pluginId);
        expect(selected.channel, isNull);
        expect(downloads, scenario == 'no channels' ? 0 : 1);
        if (scenario == 'network failure') {
          expect(updates.catalogIssues.single, contains('offline'));
        }
        if (scenario == 'Wi-Fi paused') expect(updates.waitingForWifi, isTrue);
        await updates.install(selected);
        expect(fixture.installations.single['command'], 'install_plugin');
        await fixture.expectClean();
      },
    );
  }

  test('offline application packages still upgrade installed plugins with remote checks disabled', () async {
    final fixture = await _ResourcesFixture.create();
    fixture.bridge.installedVersion = '1.0.0';
    final updates = PluginUpdates(
      fixture.bridge,
      fixture.paths,
      resources: fixture.resources,
      install: fixture.install,
      download: (_, _) => throw StateError('Network must not be used'),
    );
    addTearDown(updates.dispose);
    await updates.configure(channels: [], enabled: false);
    expect(await updates.check(remote: false), 1);
    expect(fixture.installations.single['command'], 'update_plugin');
    expect(fixture.installations.single['previous_version'], '1.0.0');
    await fixture.expectClean();
  });

  test(
    'explicit package injection retains precedence over discovered resources',
    () async {
      final fixture = await _ResourcesFixture.create();
      final overridden = Directory('${fixture.scratch.path}/指定插件');
      await writePackage(overridden, 'org.example.source.override');
      final updates = PluginUpdates(
        fixture.bridge,
        fixture.paths,
        packages: overridden,
        resources: fixture.resources,
        download: (_, _) => throw StateError('Network must not be used'),
      );
      addTearDown(updates.dispose);
      await updates.configure(channels: []);
      await updates.browse();
      expect(updates.catalog.single.id, 'org.example.source.override');
    },
  );
}
