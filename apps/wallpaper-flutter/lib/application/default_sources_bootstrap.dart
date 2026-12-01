import 'dart:io';

import '../features/plugins_workspace/controller.dart';
import '../services/core_bridge.dart';
import '../services/source_manager.dart';

const String defaultSourcesBootstrapSettingKey = 'sources.default_bootstrap_v1';

class DefaultSourceSpec {
  const DefaultSourceSpec({
    required this.pluginId,
    required this.enName,
    required this.zhName,
    required this.enContentName,
    required this.zhContentName,
    this.config,
  });

  final String pluginId;
  final String enName;
  final String zhName;
  final String enContentName;
  final String zhContentName;
  final Map<String, Object?>? config;
}

/// Pre-configures curated zero-setup wallpaper sources (Bing, NASA APOD,
/// Unsplash) once on a fresh profile so the Home gallery populates immediately
/// on first launch. Existing profiles and subsequent launches after a user
/// disables or removes any source are never modified.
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

  final installedIds = {
    for (final plugin in plugins.sourcePlugins) plugin.id,
  };
  final rawLocale = (localeTag ?? Platform.localeName).toLowerCase();
  final zh = rawLocale.startsWith('zh');

  final specs = <DefaultSourceSpec>[
    DefaultSourceSpec(
      pluginId: 'org.wallpaper.source.bing',
      enName: 'Bing',
      zhName: '必应每日壁纸',
      enContentName: 'Daily',
      zhContentName: '每日精选',
      config: {
        'market': zh ? 'zh-CN' : 'en-US',
        'quality': 'uhd',
      },
    ),
    const DefaultSourceSpec(
      pluginId: 'org.wallpaper.source.nasa-apod',
      enName: 'NASA APOD',
      zhName: 'NASA 每日天文一图',
      enContentName: 'Archive',
      zhContentName: '天文图库',
      config: {
        'history_days': 730,
      },
    ),
    const DefaultSourceSpec(
      pluginId: 'org.wallpaper.source.unsplash',
      enName: 'Unsplash',
      zhName: 'Unsplash',
      enContentName: 'Wallpapers',
      zhContentName: '高清壁纸',
      config: {
        'mode': 'topic',
        'identifier': 'wallpapers',
        'content_filter': 'high',
      },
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
      'plugin_id': spec.pluginId,
      'name': name,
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
