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
  _FakeBridge({List<Map<String, Object?>> initialInstances = const []}) {
    instances.addAll(initialInstances);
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
                'logo_data_url': 'data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAEAAAABACAYAAACqaXHeAAAAkklEQVR4nO3QuxVAAAAEQV3oQKB3tShBKZQg8J71mWDzuxnGad7/3FAPqANQD6gDUA+oA1APqANQD6gDUA+oex3Asq2nAQAAAAAAAAAAAAAA4HkAVw8AAAAAAAAAAAAAABAB1AcAAAAAAAAAAAAAAAAAAAAAAPcDfC0A9YA6APWAOgD1gDoA9YA6APWAOgD1gLoDDqsDDRtZxGwAAAAASUVORK5CYII=',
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
                  'configuredSecrets': const <String>[],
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
            savedConfigs.add(Map<String, Object?>.from(arguments));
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

  test('never modifies an existing profile that already has sources', () async {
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
    expect(bridge.instances.length, 1);
  });
}
