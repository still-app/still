import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:still_desktop/application/default_sources_bootstrap.dart';
import 'package:still_desktop/features/plugins_workspace/controller.dart';
import 'package:still_desktop/platform/portable_paths.dart';
import 'package:still_desktop/services/content_policy_controller.dart';
import 'package:still_desktop/services/core_bridge.dart';
import 'package:still_desktop/services/image_processing_service.dart';
import 'package:still_desktop/services/plugin_ui_service.dart';
import 'package:still_desktop/services/source_manager.dart';
import 'package:still_desktop/services/story_translation_service.dart';

class _FakeBridge implements CoreBridge {
  _FakeBridge({
    List<Map<String, Object?>> initialInstances = const [],
    Map<String, String> initialSettings = const {},
    Map<String, bool> initialPluginEnabled = const {},
    Map<String, List<String>> initialConfiguredSecrets = const {},
  }) {
    for (final inst in initialInstances) {
      instances.add(Map<String, Object?>.from(inst));
    }
    settings.addAll(initialSettings);
    pluginEnabled.addAll(initialPluginEnabled);
    configuredSecretsByInstance.addAll({
      for (final entry in initialConfiguredSecrets.entries)
        entry.key: List<String>.from(entry.value),
    });
  }

  static const installedPluginIds = [
    'org.wallpaper.source.bing',
    'org.wallpaper.source.mediarss',
    'org.wallpaper.source.wallhaven',
    'org.wallpaper.source.google-earth-view',
    'org.wallpaper.source.nasa-apod',
    'org.wallpaper.source.unsplash',
    'org.wallpaper.source.artstation',
  ];
  final Map<String, String> settings = {};
  final Map<String, bool> pluginEnabled = {};
  final List<Map<String, Object?>> instances = [];
  final Map<String, List<String>> configuredSecretsByInstance = {};
  final List<Map<String, Object?>> savedConfigs = [];
  int _seq = 0;

  @override
  bool get available => true;

  @override
  Future<Object?> request(
    String command, [
    Map<String, Object?> arguments = const {},
  ]) async {
    switch (command) {
      case 'get_setting':
        return settings[arguments['key']];
      case 'set_setting':
        settings[arguments['key'] as String] = arguments['value'] as String;
        return null;
      case 'list_source_plugins':
        return {
          'plugins': [
            for (final id in installedPluginIds)
              {
                'manifest': {
                  'id': id,
                  'name': id,
                  'version': '0.3.0',
                  'author': 'Test',
                  'description': 'Test plugin',
                  'allowed_hosts': const <String>[],
                },
                'logo_data_url':
                    'data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAEAAAABACAYAAACqaXHeAAAAkklEQVR4nO3QuxVAAAAEQV3oQKB3tShBKZQg8J71mWDzuxnGad7/3FAPqANQD6gDUA+oA1APqANQD6gDUA+oex3Asq2nAQAAAAAAAAAAAAAA4HkAVw8AAAAAAAAAAAAAABAB1AcAAAAAAAAAAAAAAAAAAAAAAPcDfC0A9YA6APWAOgD1gDoA9YA6APWAOgD1gLoDDqsDDRtZxGwAAAAASUVORK5CYII=',
                'capabilities': {
                  'list': true,
                  'search': false,
                  'random': false,
                  'local_folders': false,
                },
                'config_schema': {'version': 1, 'fields': const <Object>[]},
                'config_ui_schema': {'card': const <Object>[]},
                'content_schema': {'version': 1, 'fields': const <Object>[]},
                'content_ui_schema': {'card': const <Object>[]},
                'activation': {'enabled': pluginEnabled[id] ?? false},
              },
          ],
          'issues': const <Object>[],
        };
      case 'list_image_processors':
      case 'list_content_policies':
      case 'list_text_processors':
      case 'list_plugin_uis':
        return const <Object>[];
      case 'sources':
        final sub = arguments['command'] as String;
        switch (sub) {
          case 'list_instances':
            return [
              for (final inst in instances)
                {
                  'instance': inst,
                  'contents': const <Object>[],
                  'configuredSecrets':
                      configuredSecretsByInstance[inst['id'] as String] ??
                      const <String>[],
                  'folders': const <String>[],
                  'pluginEnabled': pluginEnabled[inst['plugin_id']] ?? true,
                },
            ];
          case 'set_plugin_enabled':
            pluginEnabled[arguments['plugin_id'] as String] =
                arguments['enabled'] as bool;
            return null;
          case 'create_instance':
            final id = (arguments['id'] as String?) ?? 'inst-${++_seq}';
            instances.add({
              'id': id,
              'plugin_id': arguments['plugin_id'],
              'name': arguments['name'],
              'content_id': arguments['content_id'],
              'plugin_version': '0.3.0',
              'enabled': true,
              'use_proxy': false,
              'config_schema_version': 1,
              'config': <String, Object?>{},
              'updated_at': '2026-12-01T00:00:00Z',
            });
            return id;
          case 'save_instance':
            final id = arguments['id'] as String;
            savedConfigs.add(Map<String, Object?>.from(arguments));
            for (final inst in instances) {
              if (inst['id'] == id) {
                if (arguments.containsKey('name')) {
                  inst['name'] = arguments['name'];
                }
                if (arguments.containsKey('enabled')) {
                  inst['enabled'] = arguments['enabled'];
                }
                if (arguments.containsKey('config')) {
                  inst['config'] = Map<String, Object?>.from(
                    arguments['config']! as Map,
                  );
                }
              }
            }
            return null;
        }
    }
    return null;
  }
}

Future<(PluginsWorkspaceController, SourceManager, Directory)> _buildHarness(
  _FakeBridge bridge,
) async {
  final dir = await Directory.systemTemp.createTemp('still-bootstrap-test-');
  final paths = PortablePaths.discover(root: dir.path);
  final sources = SourceManager(bridge);
  final plugins = PluginsWorkspaceController(
    bridge: bridge,
    paths: paths,
    sources: sources,
    processing: ImageProcessingService(bridge, paths),
    policy: ContentPolicyController(bridge),
    translation: StoryTranslationService(bridge),
    ui: PluginUiService(bridge),
    onCatalogChanged: () {},
    onError: (_, _) {},
  );
  await plugins.reload();
  await sources.load();
  return (plugins, sources, dir);
}

void main() {
  test(
    'bootstraps Bing, Wikimedia Featured, Wallhaven, Google Earth View, and NASA APOD once on a fresh profile',
    () async {
      final bridge = _FakeBridge();
      final (plugins, sources, dir) = await _buildHarness(bridge);
      addTearDown(() async {
        plugins.dispose();
        sources.dispose();
        await dir.delete(recursive: true);
      });

      final created = await bootstrapDefaultSources(
        bridge: bridge,
        plugins: plugins,
        sources: sources,
        localeTag: 'zh-CN',
      );
      expect(created, isTrue);
      expect(bridge.settings[defaultSourcesBootstrapSettingKey], 'done');
      expect(bridge.settings[defaultSourcesUpgradeV2SettingKey], 'done');
      expect(bridge.instances.map((e) => e['plugin_id']), [
        'org.wallpaper.source.bing',
        'org.wallpaper.source.mediarss',
        'org.wallpaper.source.wallhaven',
        'org.wallpaper.source.google-earth-view',
        'org.wallpaper.source.nasa-apod',
      ]);
      expect(bridge.instances.map((e) => e['id']), [
        '7a9d4e8c-1f2a-5b3c-8d4e-000000000001',
        '7a9d4e8c-1f2a-5b3c-8d4e-000000000006',
        '7a9d4e8c-1f2a-5b3c-8d4e-000000000004',
        '7a9d4e8c-1f2a-5b3c-8d4e-000000000005',
        '7a9d4e8c-1f2a-5b3c-8d4e-000000000002',
      ]);
      expect(bridge.instances.map((e) => e['content_id']), [
        '7a9d4e8c-1f2a-5b3c-8d4e-000000000101',
        '7a9d4e8c-1f2a-5b3c-8d4e-000000000106',
        '7a9d4e8c-1f2a-5b3c-8d4e-000000000104',
        '7a9d4e8c-1f2a-5b3c-8d4e-000000000105',
        '7a9d4e8c-1f2a-5b3c-8d4e-000000000102',
      ]);
      expect(bridge.pluginEnabled['org.wallpaper.source.bing'], isTrue);
      expect(bridge.pluginEnabled['org.wallpaper.source.mediarss'], isTrue);
      expect(bridge.pluginEnabled['org.wallpaper.source.wallhaven'], isTrue);
      expect(
        bridge.pluginEnabled['org.wallpaper.source.google-earth-view'],
        isTrue,
      );
      expect(bridge.pluginEnabled['org.wallpaper.source.nasa-apod'], isTrue);
      expect(bridge.pluginEnabled['org.wallpaper.source.unsplash'], isNot(true));
      expect(
        bridge.pluginEnabled['org.wallpaper.source.artstation'],
        isNot(true),
      );

      final bingConfig =
          bridge.savedConfigs.firstWhere(
                (e) => e['id'] == '7a9d4e8c-1f2a-5b3c-8d4e-000000000001',
              )['config']
              as Map;
      expect(bingConfig['market'], 'zh-CN');
      expect(bingConfig['quality'], 'uhd');

      final mediarssConfig =
          bridge.savedConfigs.firstWhere(
                (e) => e['id'] == '7a9d4e8c-1f2a-5b3c-8d4e-000000000006',
              )['config']
              as Map;
      expect(mediarssConfig['preset'], 'wikimedia_featured');

      final wallhavenConfig =
          bridge.savedConfigs.firstWhere(
                (e) => e['id'] == '7a9d4e8c-1f2a-5b3c-8d4e-000000000004',
              )['config']
              as Map;
      expect(wallhavenConfig['preset'], 'humanistic');
      expect(wallhavenConfig.containsKey('query'), isFalse);
      expect(wallhavenConfig['sorting'], 'favorites');
      expect(wallhavenConfig['categories'], '100');
      expect(wallhavenConfig['purity'], '100');
      expect(wallhavenConfig['ratios'], 'landscape');
      expect(wallhavenConfig['atleast'], '1920x1080');

      final nasaConfig =
          bridge.savedConfigs.firstWhere(
                (e) => e['id'] == '7a9d4e8c-1f2a-5b3c-8d4e-000000000002',
              )['config']
              as Map;
      expect(nasaConfig['history_days'], 730);

      // Second launch never recreates even if the user removed all instances.
      bridge.instances.clear();
      await sources.load();
      final secondRun = await bootstrapDefaultSources(
        bridge: bridge,
        plugins: plugins,
        sources: sources,
        localeTag: 'zh-CN',
      );
      expect(secondRun, isFalse);
      expect(bridge.instances, isEmpty);
    },
  );

  test(
    'never modifies an existing local-only profile that already has sources',
    () async {
      final bridge = _FakeBridge(
        initialInstances: [
          {
            'id': 'user-custom-1',
            'plugin_id': 'org.wallpaper.source.local-folders',
            'name': 'My Photos',
            'plugin_version': '0.1.1',
            'enabled': true,
            'use_proxy': false,
            'config_schema_version': 1,
            'config': <String, Object?>{},
            'updated_at': '2026-12-01T00:00:00Z',
          },
        ],
      );
      final (plugins, sources, dir) = await _buildHarness(bridge);
      addTearDown(() async {
        plugins.dispose();
        sources.dispose();
        await dir.delete(recursive: true);
      });

      final created = await bootstrapDefaultSources(
        bridge: bridge,
        plugins: plugins,
        sources: sources,
        localeTag: 'en-US',
      );
      expect(created, isFalse);
      expect(bridge.settings[defaultSourcesBootstrapSettingKey], 'existing');
      expect(bridge.settings[defaultSourcesUpgradeV2SettingKey], 'existing');
      expect(bridge.instances.length, 1);
    },
  );

  test(
    'upgrades existing v0.1.4 online profile once: adds Wikimedia Featured, migrates legacy Wallhaven to humanistic preset, disables unconfigured Unsplash',
    () async {
      final bridge = _FakeBridge(
        initialSettings: {defaultSourcesBootstrapSettingKey: 'done'},
        initialPluginEnabled: {
          'org.wallpaper.source.bing': true,
          'org.wallpaper.source.wallhaven': true,
          'org.wallpaper.source.unsplash': true,
        },
        initialInstances: [
          {
            'id': '7a9d4e8c-1f2a-5b3c-8d4e-000000000001',
            'plugin_id': 'org.wallpaper.source.bing',
            'name': '必应每日壁纸',
            'plugin_version': '0.1.3',
            'enabled': true,
            'use_proxy': false,
            'config_schema_version': 1,
            'config': {'market': 'zh-CN', 'quality': 'uhd'},
            'updated_at': '2026-12-06T00:00:00Z',
          },
          {
            'id': '7a9d4e8c-1f2a-5b3c-8d4e-000000000004',
            'plugin_id': 'org.wallpaper.source.wallhaven',
            'name': 'Wallhaven',
            'plugin_version': '0.2.1',
            'enabled': true,
            'use_proxy': false,
            'config_schema_version': 1,
            'config': {
              'sorting': 'favorites',
              'categories': '100',
              'purity': '100',
              'ratios': 'landscape',
              'atleast': '1920x1080',
            },
            'updated_at': '2026-12-06T00:00:00Z',
          },
          {
            'id': '7a9d4e8c-1f2a-5b3c-8d4e-000000000003',
            'plugin_id': 'org.wallpaper.source.unsplash',
            'name': 'Unsplash',
            'plugin_version': '0.3.4',
            'enabled': true,
            'use_proxy': false,
            'config_schema_version': 2,
            'config': {'mode': 'topic', 'identifier': 'wallpapers'},
            'updated_at': '2026-12-06T00:00:00Z',
          },
        ],
      );
      final (plugins, sources, dir) = await _buildHarness(bridge);
      addTearDown(() async {
        plugins.dispose();
        sources.dispose();
        await dir.delete(recursive: true);
      });

      final migrated = await bootstrapDefaultSources(
        bridge: bridge,
        plugins: plugins,
        sources: sources,
        localeTag: 'zh-CN',
      );
      expect(migrated, isTrue);
      expect(bridge.settings[defaultSourcesUpgradeV2SettingKey], 'done');

      final wikimedia = bridge.instances.firstWhere(
        (e) => e['plugin_id'] == 'org.wallpaper.source.mediarss',
      );
      expect(wikimedia['id'], '7a9d4e8c-1f2a-5b3c-8d4e-000000000006');
      expect((wikimedia['config'] as Map)['preset'], 'wikimedia_featured');
      expect(bridge.pluginEnabled['org.wallpaper.source.mediarss'], isTrue);

      final wallhaven = bridge.instances.firstWhere(
        (e) => e['plugin_id'] == 'org.wallpaper.source.wallhaven',
      );
      expect(wallhaven['name'], 'Wallhaven 人文与胶片');
      expect((wallhaven['config'] as Map)['preset'], 'humanistic');
      expect((wallhaven['config'] as Map).containsKey('query'), isFalse);

      final unsplash = bridge.instances.firstWhere(
        (e) => e['plugin_id'] == 'org.wallpaper.source.unsplash',
      );
      expect(unsplash['enabled'], isFalse);
      expect(bridge.pluginEnabled['org.wallpaper.source.unsplash'], isFalse);

      // Re-running after user removes Wikimedia never re-adds it.
      bridge.instances.removeWhere(
        (e) => e['plugin_id'] == 'org.wallpaper.source.mediarss',
      );
      await sources.load();
      final secondRun = await bootstrapDefaultSources(
        bridge: bridge,
        plugins: plugins,
        sources: sources,
        localeTag: 'zh-CN',
      );
      expect(secondRun, isFalse);
      expect(
        bridge.instances.where(
          (e) => e['plugin_id'] == 'org.wallpaper.source.mediarss',
        ),
        isEmpty,
      );
    },
  );

  test(
    'v2 upgrade preserves custom Wallhaven queries and configured Unsplash access_key',
    () async {
      final bridge = _FakeBridge(
        initialSettings: {defaultSourcesBootstrapSettingKey: 'done'},
        initialPluginEnabled: {
          'org.wallpaper.source.wallhaven': true,
          'org.wallpaper.source.unsplash': true,
        },
        initialConfiguredSecrets: {
          'user-unsplash': ['access_key'],
        },
        initialInstances: [
          {
            'id': 'user-wallhaven',
            'plugin_id': 'org.wallpaper.source.wallhaven',
            'name': 'My Alpine Feed',
            'plugin_version': '0.2.2',
            'enabled': true,
            'use_proxy': false,
            'config_schema_version': 1,
            'config': {'query': 'alpine peaks', 'sorting': 'toplist'},
            'updated_at': '2026-12-06T00:00:00Z',
          },
          {
            'id': 'user-unsplash',
            'plugin_id': 'org.wallpaper.source.unsplash',
            'name': 'Unsplash Personal',
            'plugin_version': '0.3.6',
            'enabled': true,
            'use_proxy': false,
            'config_schema_version': 2,
            'config': {'mode': 'topic', 'identifier': 'wallpapers'},
            'updated_at': '2026-12-06T00:00:00Z',
          },
        ],
      );
      final (plugins, sources, dir) = await _buildHarness(bridge);
      addTearDown(() async {
        plugins.dispose();
        sources.dispose();
        await dir.delete(recursive: true);
      });

      final migrated = await bootstrapDefaultSources(
        bridge: bridge,
        plugins: plugins,
        sources: sources,
        localeTag: 'en-US',
      );
      expect(migrated, isTrue);

      final wallhaven = bridge.instances.firstWhere(
        (e) => e['id'] == 'user-wallhaven',
      );
      expect(wallhaven['name'], 'My Alpine Feed');
      expect((wallhaven['config'] as Map)['query'], 'alpine peaks');
      expect((wallhaven['config'] as Map).containsKey('preset'), isFalse);

      final unsplash = bridge.instances.firstWhere(
        (e) => e['id'] == 'user-unsplash',
      );
      expect(unsplash['enabled'], isTrue);
      expect(bridge.pluginEnabled['org.wallpaper.source.unsplash'], isTrue);
    },
  );
}
