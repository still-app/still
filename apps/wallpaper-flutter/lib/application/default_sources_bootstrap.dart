import 'dart:io';

import '../features/plugins_workspace/controller.dart';
import '../models/source_instance.dart';
import '../services/core_bridge.dart';
import '../services/source_manager.dart';

const String defaultSourcesBootstrapSettingKey = 'sources.default_bootstrap_v1';
const String defaultSourcesUpgradeV2SettingKey = 'sources.default_bootstrap_v2';

const String _wikimediaDefaultInstanceId =
    '7a9d4e8c-1f2a-5b3c-8d4e-000000000006';
const String _legacyWallhavenStreetQuery =
    '+photography +(street|city|urban|architecture|people) -anime -artwork -"digital art" -illustration -cosplay';
const Set<String> _legacyDefaultWallhavenNames = {
  'Wallhaven',
  'Wallhaven Photography',
  'Wallhaven 人文摄影',
};
const Set<String> _legacyDefaultOnlinePluginIds = {
  'org.wallpaper.source.bing',
  'org.wallpaper.source.unsplash',
  'org.wallpaper.source.wallhaven',
  'org.wallpaper.source.google-earth-view',
  'org.wallpaper.source.nasa-apod',
  'org.wallpaper.source.artstation',
};

class DefaultSourceSpec {
  const DefaultSourceSpec({
    required this.pluginId,
    required this.defaultInstanceId,
    required this.defaultContentId,
    required this.enName,
    required this.zhName,
    required this.enContentName,
    required this.zhContentName,
    this.config,
  });

  final String pluginId;
  final String defaultInstanceId;
  final String defaultContentId;
  final String enName;
  final String zhName;
  final String enContentName;
  final String zhContentName;
  final Map<String, Object?>? config;
}

DefaultSourceSpec _wikimediaSpec() => const DefaultSourceSpec(
  pluginId: 'org.wallpaper.source.mediarss',
  defaultInstanceId: _wikimediaDefaultInstanceId,
  defaultContentId: '7a9d4e8c-1f2a-5b3c-8d4e-000000000106',
  enName: 'Wikimedia Featured',
  zhName: 'Wikimedia 精选摄影',
  enContentName: 'Landscapes 4K',
  zhContentName: '4K 精选风光',
  config: {'preset': 'wikimedia_featured'},
);

Future<void> _createDefaultSource(
  CoreBridge bridge,
  DefaultSourceSpec spec, {
  required bool zh,
}) async {
  final name = zh ? spec.zhName : spec.enName;
  final contentName = zh ? spec.zhContentName : spec.enContentName;
  await bridge.request('sources', {
    'command': 'set_plugin_enabled',
    'plugin_id': spec.pluginId,
    'enabled': true,
  });
  final instanceId = await bridge.request('sources', {
    'command': 'create_instance',
    'id': spec.defaultInstanceId,
    'plugin_id': spec.pluginId,
    'name': name,
    'content_id': spec.defaultContentId,
    'content_name': contentName,
    'create_default_content': true,
  });
  if (instanceId is String &&
      instanceId.isNotEmpty &&
      spec.config != null &&
      spec.config!.isNotEmpty) {
    await bridge.request('sources', {
      'command': 'save_instance',
      'id': instanceId,
      'name': name,
      'enabled': true,
      'use_proxy': false,
      'config': spec.config,
    });
  }
}

bool _hasUnsplashAccessKey(SourceInstance instance) =>
    instance.configuredSecrets.contains('access_key') ||
    ((instance.config['access_key'] as String?)?.trim().isNotEmpty ?? false);

Future<bool> _applyV2UpgradeMigration({
  required CoreBridge bridge,
  required PluginsWorkspaceController plugins,
  required SourceManager sources,
  required Set<String> installedIds,
  required bool zh,
  required String? v1Marker,
}) async {
  final v2Marker = await bridge.request('get_setting', const {
    'key': defaultSourcesUpgradeV2SettingKey,
  });
  if (v2Marker is String && v2Marker.trim().isNotEmpty) {
    return false;
  }

  final hasDefaultOnlineProfile =
      v1Marker == 'done' ||
      sources.instances.any(
        (instance) => _legacyDefaultOnlinePluginIds.contains(instance.pluginId),
      );
  if (!hasDefaultOnlineProfile) {
    await bridge.request('set_setting', const {
      'key': defaultSourcesUpgradeV2SettingKey,
      'value': 'existing',
    });
    return false;
  }

  var mutated = false;

  // 1. Add Wikimedia Featured (mediarss: wikimedia_featured) if absent.
  final hasWikimediaFeatured = sources.instances.any(
    (instance) =>
        instance.pluginId == 'org.wallpaper.source.mediarss' &&
        (instance.id == _wikimediaDefaultInstanceId ||
            instance.config['preset'] == 'wikimedia_featured'),
  );
  if (!hasWikimediaFeatured &&
      installedIds.contains('org.wallpaper.source.mediarss')) {
    await _createDefaultSource(bridge, _wikimediaSpec(), zh: zh);
    mutated = true;
  }

  // 2. Upgrade uncustomized legacy Wallhaven instances to preset: 'humanistic'.
  for (final instance in sources.instances) {
    if (instance.pluginId != 'org.wallpaper.source.wallhaven') continue;
    final preset = (instance.config['preset'] as String?)?.trim() ?? '';
    final query = (instance.config['query'] as String?)?.trim() ?? '';
    if (preset.isEmpty &&
        (query.isEmpty || query == _legacyWallhavenStreetQuery)) {
      final nextConfig = Map<String, Object?>.from(instance.config)
        ..remove('query')
        ..['preset'] = 'humanistic'
        ..putIfAbsent('sorting', () => 'favorites')
        ..putIfAbsent('categories', () => '100')
        ..putIfAbsent('purity', () => '100')
        ..putIfAbsent('ratios', () => 'landscape')
        ..putIfAbsent('atleast', () => '1920x1080');
      final nextName = _legacyDefaultWallhavenNames.contains(instance.name)
          ? (zh ? 'Wallhaven 人文与胶片' : 'Wallhaven Photography')
          : instance.name;
      await bridge.request('sources', {
        'command': 'save_instance',
        'id': instance.id,
        'name': nextName,
        'enabled': instance.enabled,
        'use_proxy': instance.useProxy,
        'config': nextConfig,
      });
      mutated = true;
    }
  }

  // 3. Disable legacy unconfigured Unsplash instances while preserving keyed setups.
  final unsplashInstances = sources.instances
      .where((instance) => instance.pluginId == 'org.wallpaper.source.unsplash')
      .toList(growable: false);
  final anyHasKey = unsplashInstances.any(_hasUnsplashAccessKey);
  for (final instance in unsplashInstances) {
    if (instance.enabled && !_hasUnsplashAccessKey(instance)) {
      await bridge.request('sources', {
        'command': 'save_instance',
        'id': instance.id,
        'name': instance.name,
        'enabled': false,
        'use_proxy': instance.useProxy,
        'config': instance.config,
      });
      mutated = true;
    }
  }
  if (unsplashInstances.isNotEmpty && !anyHasKey) {
    await bridge.request('sources', {
      'command': 'set_plugin_enabled',
      'plugin_id': 'org.wallpaper.source.unsplash',
      'enabled': false,
    });
    mutated = true;
  }

  await bridge.request('set_setting', const {
    'key': defaultSourcesUpgradeV2SettingKey,
    'value': 'done',
  });
  if (mutated) {
    await plugins.reloadAfterCommit();
  }
  return mutated;
}

/// Pre-configures curated zero-setup wallpaper sources (Bing, Wikimedia
/// Featured, Wallhaven, Google Earth View, NASA APOD) once on a fresh profile,
/// and applies a one-time idempotent `v2` upgrade migration for existing online
/// profiles so upgraded installations receive Wikimedia Featured, curated
/// Wallhaven presets, and disabled unconfigured Unsplash without overwriting
/// user customizations.
Future<bool> bootstrapDefaultSources({
  required CoreBridge bridge,
  required PluginsWorkspaceController plugins,
  required SourceManager sources,
  String? localeTag,
}) async {
  if (!bridge.available) return false;
  final rawV1Marker = await bridge.request('get_setting', const {
    'key': defaultSourcesBootstrapSettingKey,
  });
  final v1Marker = rawV1Marker is String && rawV1Marker.trim().isNotEmpty
      ? rawV1Marker.trim()
      : null;

  final installedIds = {for (final plugin in plugins.sourcePlugins) plugin.id};
  final rawLocale = (localeTag ?? Platform.localeName).toLowerCase();
  final zh = rawLocale.startsWith('zh');

  if (v1Marker != null || sources.instances.isNotEmpty) {
    if (v1Marker == null) {
      await bridge.request('set_setting', const {
        'key': defaultSourcesBootstrapSettingKey,
        'value': 'existing',
      });
    }
    return _applyV2UpgradeMigration(
      bridge: bridge,
      plugins: plugins,
      sources: sources,
      installedIds: installedIds,
      zh: zh,
      v1Marker: v1Marker,
    );
  }

  final specs = <DefaultSourceSpec>[
    DefaultSourceSpec(
      pluginId: 'org.wallpaper.source.bing',
      defaultInstanceId: '7a9d4e8c-1f2a-5b3c-8d4e-000000000001',
      defaultContentId: '7a9d4e8c-1f2a-5b3c-8d4e-000000000101',
      enName: 'Bing',
      zhName: '必应每日壁纸',
      enContentName: 'Daily',
      zhContentName: '每日精选',
      config: {'market': zh ? 'zh-CN' : 'en-US', 'quality': 'uhd'},
    ),
    _wikimediaSpec(),
    const DefaultSourceSpec(
      pluginId: 'org.wallpaper.source.wallhaven',
      defaultInstanceId: '7a9d4e8c-1f2a-5b3c-8d4e-000000000004',
      defaultContentId: '7a9d4e8c-1f2a-5b3c-8d4e-000000000104',
      enName: 'Wallhaven Photography',
      zhName: 'Wallhaven 人文与胶片',
      enContentName: 'Humanistic & Film',
      zhContentName: '人文与胶片摄影',
      config: {
        'preset': 'humanistic',
        'sorting': 'favorites',
        'categories': '100',
        'purity': '100',
        'ratios': 'landscape',
        'atleast': '1920x1080',
      },
    ),
    const DefaultSourceSpec(
      pluginId: 'org.wallpaper.source.google-earth-view',
      defaultInstanceId: '7a9d4e8c-1f2a-5b3c-8d4e-000000000005',
      defaultContentId: '7a9d4e8c-1f2a-5b3c-8d4e-000000000105',
      enName: 'Google Earth View',
      zhName: 'Google 地球航拍',
      enContentName: 'Archive',
      zhContentName: '航拍精选',
    ),
    const DefaultSourceSpec(
      pluginId: 'org.wallpaper.source.nasa-apod',
      defaultInstanceId: '7a9d4e8c-1f2a-5b3c-8d4e-000000000002',
      defaultContentId: '7a9d4e8c-1f2a-5b3c-8d4e-000000000102',
      enName: 'NASA APOD',
      zhName: 'NASA 每日天文一图',
      enContentName: 'Archive',
      zhContentName: '天文图库',
      config: {'history_days': 730},
    ),
  ];

  var createdCount = 0;
  for (final spec in specs) {
    if (!installedIds.contains(spec.pluginId)) continue;
    await _createDefaultSource(bridge, spec, zh: zh);
    createdCount++;
  }

  if (createdCount == 0) {
    return false;
  }

  await bridge.request('set_setting', const {
    'key': defaultSourcesBootstrapSettingKey,
    'value': 'done',
  });
  await bridge.request('set_setting', const {
    'key': defaultSourcesUpgradeV2SettingKey,
    'value': 'done',
  });
  await plugins.reloadAfterCommit();
  return true;
}
