import 'dart:io';

import '../features/plugins_workspace/controller.dart';
import '../services/core_bridge.dart';
import '../services/source_manager.dart';

const String defaultSourcesBootstrapSettingKey = 'sources.default_bootstrap_v1';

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

/// Pre-configures curated zero-setup wallpaper sources (Bing, Wikimedia
/// Featured, Wallhaven, Google Earth View, NASA APOD) once on a fresh profile
/// so the Home gallery populates immediately on first launch without requiring
/// API keys. Existing profiles and subsequent launches after a user disables or
/// removes any source are never modified.
Future<bool> bootstrapDefaultSources({
  required CoreBridge bridge,
  required PluginsWorkspaceController plugins,
  required SourceManager sources,
  String? localeTag,
}) async {
  if (!bridge.available) return false;
  final marker = await bridge.request('get_setting', {
    'key': defaultSourcesBootstrapSettingKey,
  });
  if (marker is String && marker.trim().isNotEmpty) {
    return false;
  }

  if (sources.instances.isNotEmpty) {
    await bridge.request('set_setting', {
      'key': defaultSourcesBootstrapSettingKey,
      'value': 'existing',
    });
    return false;
  }

  final installedIds = {for (final plugin in plugins.sourcePlugins) plugin.id};
  final rawLocale = (localeTag ?? Platform.localeName).toLowerCase();
  final zh = rawLocale.startsWith('zh');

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
    const DefaultSourceSpec(
      pluginId: 'org.wallpaper.source.mediarss',
      defaultInstanceId: '7a9d4e8c-1f2a-5b3c-8d4e-000000000006',
      defaultContentId: '7a9d4e8c-1f2a-5b3c-8d4e-000000000106',
      enName: 'Wikimedia Featured',
      zhName: 'Wikimedia 精选摄影',
      enContentName: 'Landscapes 4K',
      zhContentName: '4K 精选风光',
      config: {'preset': 'wikimedia_featured'},
    ),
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
    createdCount++;
  }

  if (createdCount == 0) {
    return false;
  }

  await bridge.request('set_setting', {
    'key': defaultSourcesBootstrapSettingKey,
    'value': 'done',
  });
  await plugins.reloadAfterCommit();
  return true;
}
