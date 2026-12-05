import '../../models/app_state_models.dart';
import '../../models/source_plugin.dart';
import '../../models/story_translation.dart';
import '../../models/wallpaper_asset.dart';
import '../../services/plugin_updates.dart';
import '../../services/story_translation_service.dart';
import '../../services/sync_coordinator.dart';
import '../../services/sync_service.dart';
import '../automation_workspace/controller.dart';
import '../library_workspace/controller.dart';
import '../plugins_workspace/controller.dart';
import '../settings_workspace/controller.dart';
import '../sources_workspace/controller.dart';
import '../wallpaper_session/controller.dart';
import '../widgets_workspace/controller.dart';
import 'metadata_override_sync.dart';
import 'sync_data.dart';
import 'widget_sync.dart';

const _sensitiveQueryKeys = <String>{
  'api_key',
  'apikey',
  'token',
  'access_token',
  'auth',
  'authorization',
  'key',
  'secret',
  'password',
  'pass',
  'sig',
  'signature',
  'client_secret',
};

/// Sanitizes an external source URI before syncing across devices: rejects
/// `file:` URIs, strips embedded userinfo, and removes sensitive query params.
String? sanitizeSyncSourceUri(String? raw) {
  if (raw == null) return null;
  final trimmed = raw.trim();
  if (trimmed.isEmpty) return null;
  final uri = Uri.tryParse(trimmed);
  if (uri == null) return null;
  final scheme = uri.scheme.toLowerCase();
  if (scheme != 'https' && scheme != 'http') return null;
  if (uri.host.isEmpty) return null;
  Map<String, List<String>>? filteredQuery;
  if (uri.hasQuery) {
    filteredQuery = <String, List<String>>{};
    for (final entry in uri.queryParametersAll.entries) {
      if (_sensitiveQueryKeys.contains(entry.key.toLowerCase())) continue;
      filteredQuery[entry.key] = entry.value;
    }
  }
  return Uri(
    scheme: uri.scheme,
    host: uri.host,
    port: uri.hasPort ? uri.port : null,
    path: uri.path,
    queryParameters: filteredQuery != null && filteredQuery.isNotEmpty
        ? filteredQuery
        : null,
  ).toString();
}

Map<String, Object?> _sanitizePluginConfig(
  Map<String, Object?> raw,
  SourcePlugin plugin,
) {
  final secretKeys = {
    for (final field in plugin.settings)
      if (field.type == PluginSettingType.secret) field.id,
  };
  final result = <String, Object?>{};
  for (final entry in raw.entries) {
    if (secretKeys.contains(entry.key)) continue;
    final value = entry.value;
    if (value is String) {
      final trimmed = value.trim();
      if (trimmed.startsWith('db:') ||
          trimmed.toLowerCase().startsWith('file:')) {
        continue;
      }
    }
    result[entry.key] = value;
  }
  return result;
}

/// Safe metadata projection over domain-owned state. It owns no mutable catalog,
/// credentials or write queue; the account workspace owns replication.
final class WorkspaceSyncData implements AccountSyncData {
  WorkspaceSyncData({
    required this.library,
    required this.wallpaper,
    required this.automation,
    required this.sources,
    required this.settings,
    this.widgets,
    this.plugins,
    this.storyTranslation,
    required Future<void> Function() persist,
  }) : _persist = persist;

  final LibraryWorkspaceController library;
  final WallpaperSession wallpaper;
  final AutomationWorkspaceController automation;
  final SourcesWorkspaceController sources;
  final SettingsWorkspaceController settings;
  final WidgetsWorkspaceController? widgets;
  final PluginsWorkspaceController? plugins;
  final StoryTranslationService? storyTranslation;
  final Future<void> Function() _persist;
  final Set<String> _deduplicatedRemoteInstanceIds = {};

  static bool _deepConfigEquals(Object? a, Object? b) {
    if (identical(a, b)) return true;
    if (a is Map && b is Map) {
      if (a.length != b.length) return false;
      for (final entry in a.entries) {
        if (!b.containsKey(entry.key) ||
            !_deepConfigEquals(entry.value, b[entry.key])) {
          return false;
        }
      }
      return true;
    }
    if (a is List && b is List) {
      if (a.length != b.length) return false;
      for (var i = 0; i < a.length; i++) {
        if (!_deepConfigEquals(a[i], b[i])) return false;
      }
      return true;
    }
    return a == b;
  }

  @override
  Future<void> persistRemote() => _persist();

  @override
  Future<List<SyncEntity>> readSnapshot() async {
    final entities = <SyncEntity>[];
    if (widgets case final workspace?) {
      entities.addAll(
        buildWidgetSyncEntities(
          instances: workspace.instances,
          plugins: workspace.plugins,
        ),
      );
    }
    for (final id in library.savedState.favoriteIds) {
      final asset = library.assets.where((value) => value.id == id).firstOrNull;
      final safeUri = asset != null && asset.source != WallpaperSource.local
          ? sanitizeSyncSourceUri(asset.sourceUri)
          : null;
      entities.add(
        SyncEntity(
          type: 'favorite',
          id: id,
          payload: {
            'favorite': true,
            if (asset != null) ...{
              'title': asset.title,
              'source': asset.source.name,
              if (asset.sourcePluginId != null)
                'sourcePluginId': asset.sourcePluginId,
              if (asset.contentHash != null && asset.contentHash!.isNotEmpty)
                'contentHash': asset.contentHash,
              if (safeUri != null) 'sourceUri': safeUri,
            },
          },
        ),
      );
    }
    for (final id in library.savedState.bannedIds) {
      final asset = library.asset(id);
      entities.add(
        SyncEntity(
          type: 'hidden_asset',
          id: id,
          payload: {
            'hidden': true,
            if (asset?.contentHash != null && asset!.contentHash!.isNotEmpty)
              'contentHash': asset.contentHash,
          },
        ),
      );
    }
    entities.addAll(
      buildMetadataOverrideEntities(
        documents: library.metadata.documents,
        lookupAsset: library.asset,
      ),
    );
    for (final entry in wallpaper.history.entries) {
      final asset = library.asset(entry.wallpaperId);
      final safeUri = sanitizeSyncSourceUri(entry.sourceUri);
      final displayName = entry.displayName?.trim();
      entities.add(
        SyncEntity(
          type: 'history',
          id: entry.id,
          payload: {
            'wallpaperId': entry.wallpaperId,
            'action': entry.action.name,
            'occurredAt': entry.occurredAt.toUtc().toIso8601String(),
            'success': entry.success,
            'title': entry.title,
            if (displayName != null && displayName.isNotEmpty)
              'displayName': displayName,
            if (entry.displayTarget == 0) 'allDisplays': true,
            if (asset?.contentHash != null && asset!.contentHash!.isNotEmpty)
              'contentHash': asset.contentHash,
            if (safeUri != null) 'sourceUri': safeUri,
          },
        ),
      );
    }
    for (final rule in automation.view.rules) {
      final portable = Map<String, Object?>.from(rule.toJson())
        ..remove('target_display_ids');
      entities.add(
        SyncEntity(type: 'rotation_rule', id: rule.id, payload: portable),
      );
    }
    for (final plugin in sources.plugins) {
      entities.add(
        SyncEntity(
          type: 'source',
          id: plugin.id,
          payload: {'enabled': plugin.enabled},
        ),
      );
    }
    for (final instance in sources.instances) {
      final plugin = sources.pluginById(instance.pluginId);
      if (plugin == null || plugin.localFolders) continue;
      entities.add(
        SyncEntity(
          type: 'source_instance',
          id: instance.id,
          payload: {
            'pluginId': instance.pluginId,
            'name': instance.name,
            'enabled': instance.enabled,
            'config': _sanitizePluginConfig(instance.config, plugin),
          },
        ),
      );
      for (final content in instance.contents) {
        entities.add(
          SyncEntity(
            type: 'source_content',
            id: content.id,
            payload: {
              'instanceId': instance.id,
              'name': content.name,
              'enabled': content.enabled,
              'config': _sanitizePluginConfig(content.config, plugin),
            },
          ),
        );
      }
    }
    if (library.taste.signalCount > 0 || !library.taste.enabled) {
      entities.add(
        SyncEntity(
          type: 'taste_profile',
          id: 'default',
          payload: library.taste.toJson(),
        ),
      );
    }
    if (plugins case final pluginsWorkspace?) {
      entities.add(
        SyncEntity(
          type: 'plugin_channel',
          id: 'default',
          payload: {
            'channels': pluginsWorkspace.updates.channels,
            'automatic': pluginsWorkspace.updates.automatic,
          },
        ),
      );
    }
    for (final policy in library.contentPolicy.plugins) {
      entities.add(
        SyncEntity(
          type: 'content_policy',
          id: policy.id,
          payload: {
            'enabled': library.contentPolicy.activePluginId == policy.id,
            'config': library.contentPolicy.configFor(policy.id),
          },
        ),
      );
    }
    if (storyTranslation case final translation?) {
      for (final plugin in translation.plugins) {
        final cfg = plugin.configuration;
        final safeEndpoint =
            sanitizeSyncSourceUri(cfg.endpoint) ?? cfg.endpoint;
        entities.add(
          SyncEntity(
            type: 'story_translation',
            id: plugin.id,
            payload: {
              'enabled': translation.activePluginId == plugin.id,
              'execution': cfg.execution,
              'endpoint': safeEndpoint,
              'model': cfg.model,
            },
          ),
        );
      }
    }
    entities.add(
      SyncEntity(
        type: 'preference',
        id: 'general',
        payload: {
          'wifiOnly': settings.wifiOnly,
          'downloadQuality': settings.downloadQuality,
          'importLandscapeOnly': settings.importLandscapeOnly,
          'importMinResolution': settings.importMinResolution,
          'locale': settings.localePreference,
          'rotationIntervalSeconds': automation.view.interval.inSeconds,
          'rotationFavoritesOnly': automation.view.favoritesOnly,
          'rotationShuffle': automation.view.shuffle,
          'rotationFavoriteWeight': automation.view.favoriteWeight,
        },
      ),
    );
    return entities;
  }

  @override
  Future<void> applyRemote(RemoteSyncChange change) async {
    switch (change.entityType) {
      case 'favorite':
        await _applyRemoteFavorite(change);
      case 'hidden_asset':
        await _applyRemoteHiddenAsset(change);
      case 'metadata_override':
        await _applyRemoteMetadataOverride(change);
      case 'history':
        _applyRemoteHistory(change);
      case 'rotation_rule':
        await _applyRemoteRotationRule(change);
      case 'source':
        await _applyRemoteSource(change);
      case 'source_instance':
        await _applyRemoteSourceInstance(change);
      case 'source_content':
        await _applyRemoteSourceContent(change);
      case 'taste_profile':
        _applyRemoteTasteProfile(change);
      case 'plugin_channel':
        await _applyRemotePluginChannel(change);
      case 'content_policy':
        await _applyRemoteContentPolicy(change);
      case 'story_translation':
        await _applyRemoteStoryTranslation(change);
      case 'preference':
        await _applyRemotePreference(change);
      case 'widget_instance':
      case 'widget_plugin':
        final workspace = widgets;
        if (workspace == null) {
          throw SyncDeferredChangeException(
            'Widget synchronization is not available',
          );
        }
        await applyRemoteWidgetChange(
          change: change,
          lookupPlugin: workspace.pluginById,
          lookupInstance: (id) =>
              workspace.instances.where((item) => item.id == id).firstOrNull,
          applyInstance: workspace.applyRemoteInstance,
          setPluginEnabled: workspace.setPluginEnabled,
        );
      default:
        throw FormatException('Unsupported sync entity ${change.entityType}');
    }
  }

  Future<void> _applyRemoteFavorite(RemoteSyncChange change) async {
    final favorite =
        change.operation != 'delete' && (change.payload?['favorite'] == true);
    final contentHash = change.payload?['contentHash'] as String?;
    if (!await library.applyRemoteFavorite(
      change.entityId,
      favorite,
      contentHash: contentHash,
    )) {
      throw StateError(library.view.error ?? 'Favorite synchronization failed');
    }
  }

  Future<void> _applyRemoteHiddenAsset(RemoteSyncChange change) async {
    final hidden =
        change.operation != 'delete' && (change.payload?['hidden'] == true);
    final contentHash = change.payload?['contentHash'] as String?;
    await library.applyRemoteHidden(
      change.entityId,
      hidden,
      contentHash: contentHash,
    );
  }

  Future<void> _applyRemoteMetadataOverride(RemoteSyncChange change) =>
      applyRemoteMetadataOverride(
        change: change,
        metadata: library.metadata,
        lookupById: library.asset,
        assets: library.assets,
      );

  void _applyRemoteHistory(RemoteSyncChange change) {
    if (change.operation == 'delete') {
      wallpaper.history.merge(change.entityId, null);
      return;
    }
    final payload = change.payload;
    if (payload == null) throw const FormatException('Missing history payload');
    final wallpaperId = payload['wallpaperId'];
    final actionName = payload['action'];
    final occurredAt = DateTime.tryParse(
      payload['occurredAt']?.toString() ?? '',
    );
    final action = HistoryAction.values
        .where((value) => value.name == actionName)
        .firstOrNull;
    if (wallpaperId is! String || action == null || occurredAt == null) {
      throw const FormatException('Invalid history payload');
    }
    final displayName = (payload['displayName'] as String?)?.trim();
    final safeUri = sanitizeSyncSourceUri(payload['sourceUri'] as String?);
    final title = payload['title'] as String?;
    final matched = library.resolveAsset(
      id: wallpaperId,
      contentHash: payload['contentHash'] as String?,
      sourceUri: safeUri,
      title: title,
    );
    wallpaper.history.merge(
      change.entityId,
      WallpaperHistoryEntry(
        id: change.entityId,
        wallpaperId: matched?.id ?? wallpaperId,
        action: action,
        displayTarget: payload['allDisplays'] == true ? 0 : null,
        displayName: displayName != null && displayName.isNotEmpty
            ? displayName
            : null,
        occurredAt: occurredAt.toLocal(),
        success: payload['success'] != false,
        title: title ?? matched?.title,
        assetPath: matched?.assetPath,
        sourceUri: safeUri ?? matched?.sourceUri,
      ),
    );
  }

  Future<void> _applyRemoteRotationRule(RemoteSyncChange change) =>
      automation.applyRemoteRule(
        id: change.entityId,
        deleted: change.operation == 'delete',
        payload: change.payload,
      );

  Future<void> _applyRemoteSource(RemoteSyncChange change) async {
    final plugin = sources.pluginById(change.entityId);
    if (plugin == null) {
      throw SyncDeferredChangeException(
        'Unknown source plugin ${change.entityId}',
      );
    }
    final enabled =
        change.operation != 'delete' && change.payload?['enabled'] == true;
    await sources.setPluginEnabled(plugin.id, enabled);
  }

  Future<void> _applyRemoteSourceInstance(RemoteSyncChange change) async {
    if (change.operation == 'delete') {
      if (sources.instanceById(change.entityId) != null) {
        await sources.removeInstance(change.entityId);
      }
      return;
    }
    final payload = change.payload;
    final pluginId = payload?['pluginId'];
    final name = payload?['name'];
    if (payload == null || pluginId is! String || name is! String) {
      throw const FormatException('Invalid source instance payload');
    }
    final plugin = sources.pluginById(pluginId);
    if (plugin == null) {
      throw SyncDeferredChangeException(
        'Source plugin $pluginId not installed',
      );
    }
    if (plugin.localFolders) return;
    final rawConfig = payload['config'] is Map
        ? (payload['config']! as Map).cast<String, Object?>()
        : const <String, Object?>{};
    final sanitizedConfig = _sanitizePluginConfig(rawConfig, plugin);
    if (sources.instanceById(change.entityId) == null) {
      final matchingLocal = sources.instances.where((existing) {
        return existing.pluginId == pluginId &&
            existing.name.trim() == name.trim() &&
            _deepConfigEquals(
              _sanitizePluginConfig(existing.config, plugin),
              sanitizedConfig,
            );
      }).firstOrNull;
      if (matchingLocal != null) {
        _deduplicatedRemoteInstanceIds.add(change.entityId);
        return;
      }
    }
    await sources.applyRemoteInstance(
      id: change.entityId,
      pluginId: pluginId,
      name: name,
      enabled: payload['enabled'] != false,
      config: sanitizedConfig,
    );
  }

  Future<void> _applyRemoteSourceContent(RemoteSyncChange change) async {
    final payload = change.payload;
    if (change.operation == 'delete') {
      for (final instance in sources.instances) {
        if (instance.contents.any((c) => c.id == change.entityId)) {
          await sources.removeContent(instance.id, change.entityId);
          return;
        }
      }
      return;
    }
    final instanceId = payload?['instanceId'];
    final name = payload?['name'];
    if (payload == null || instanceId is! String || name is! String) {
      throw const FormatException('Invalid source content payload');
    }
    if (_deduplicatedRemoteInstanceIds.contains(instanceId)) {
      return;
    }
    final instance = sources.instanceById(instanceId);
    if (instance == null) {
      throw SyncDeferredChangeException(
        'Source instance $instanceId not yet present',
      );
    }
    final plugin = sources.pluginById(instance.pluginId);
    if (plugin == null) {
      throw SyncDeferredChangeException(
        'Source plugin ${instance.pluginId} not installed',
      );
    }
    if (plugin.localFolders) return;
    final rawConfig = payload['config'] is Map
        ? (payload['config']! as Map).cast<String, Object?>()
        : const <String, Object?>{};
    await sources.applyRemoteContent(
      instanceId: instanceId,
      id: change.entityId,
      name: name,
      enabled: payload['enabled'] != false,
      config: _sanitizePluginConfig(rawConfig, plugin),
    );
  }

  void _applyRemoteTasteProfile(RemoteSyncChange change) {
    if (change.operation == 'delete') {
      library.taste.reset();
      return;
    }
    final payload = change.payload;
    if (payload == null) return;
    library.taste.applyRemoteJson(payload);
  }

  Future<void> _applyRemotePluginChannel(RemoteSyncChange change) async {
    final pluginsWorkspace = plugins;
    if (pluginsWorkspace == null || change.operation == 'delete') return;
    final payload = change.payload;
    if (payload == null) return;
    final rawChannels = payload['channels'];
    List<String>? validChannels;
    if (rawChannels is List) {
      validChannels = <String>[];
      for (final item in rawChannels) {
        if (item is! String) continue;
        try {
          validChannels.add(normalizeChannel(item).toString());
        } on Object {
          // Ignore malformed or non-HTTPS channels.
        }
      }
    }
    final automatic = payload['automatic'] is bool
        ? payload['automatic']! as bool
        : null;
    await pluginsWorkspace.updates.configure(
      channels: validChannels,
      enabled: automatic,
    );
  }

  Future<void> _applyRemoteContentPolicy(RemoteSyncChange change) async {
    final policy = library.contentPolicy;
    if (!policy.plugins.any((item) => item.id == change.entityId)) {
      throw SyncDeferredChangeException(
        'Content policy plugin ${change.entityId} not installed',
      );
    }
    if (change.operation == 'delete') {
      if (policy.activePluginId == change.entityId) {
        await policy.configure(change.entityId, enabled: false);
      }
      return;
    }
    final payload = change.payload;
    if (payload == null) return;
    final enabled = payload['enabled'] is bool
        ? payload['enabled']! as bool
        : null;
    final config = payload['config'] is Map
        ? (payload['config']! as Map).cast<String, Object?>()
        : null;
    await policy.configure(change.entityId, enabled: enabled, config: config);
  }

  Future<void> _applyRemoteStoryTranslation(RemoteSyncChange change) async {
    final translation = storyTranslation;
    if (translation == null) return;
    if (!translation.plugins.any((item) => item.id == change.entityId)) {
      throw SyncDeferredChangeException(
        'Story translation plugin ${change.entityId} not installed',
      );
    }
    if (change.operation == 'delete') {
      if (translation.activePluginId == change.entityId) {
        await translation.configure(change.entityId, enabled: false);
      }
      return;
    }
    final payload = change.payload;
    if (payload == null) return;
    final enabled = payload['enabled'] is bool
        ? payload['enabled']! as bool
        : null;
    final config = StoryTranslationConfiguration(
      execution: payload['execution'] as String? ?? 'local_service',
      endpoint:
          sanitizeSyncSourceUri(payload['endpoint'] as String?) ??
          'http://127.0.0.1:1234/v1',
      model: payload['model'] as String? ?? '',
    );
    await translation.configure(
      change.entityId,
      enabled: enabled,
      configuration: config,
    );
  }

  Future<void> _applyRemotePreference(RemoteSyncChange change) async {
    if (change.operation == 'delete') return;
    final payload = change.payload;
    if (payload == null) {
      throw const FormatException('Missing preference payload');
    }
    await settings.applySharedPreferences(
      wifiOnly: payload['wifiOnly'] is bool
          ? payload['wifiOnly']! as bool
          : null,
      downloadQuality: switch (payload['downloadQuality']) {
        final String value => value,
        _ => null,
      },
      importLandscapeOnly: payload['importLandscapeOnly'] is bool
          ? payload['importLandscapeOnly']! as bool
          : null,
      importMinResolution: switch (payload['importMinResolution']) {
        final String value => value,
        _ => null,
      },
      locale: switch (payload['locale']) {
        final String value => value,
        _ => null,
      },
    );
    await automation.applySharedPreferences(
      intervalSeconds: switch (payload['rotationIntervalSeconds']) {
        final num value when value >= 5 && value <= 86400 => value.toInt(),
        _ => null,
      },
      favoritesOnly: payload['rotationFavoritesOnly'] is bool
          ? payload['rotationFavoritesOnly']! as bool
          : null,
      shuffle: payload['rotationShuffle'] is bool
          ? payload['rotationShuffle']! as bool
          : null,
      favoriteWeight: switch (payload['rotationFavoriteWeight']) {
        final num value when value >= 1 && value <= 10 => value.round(),
        _ => null,
      },
    );
  }
}
