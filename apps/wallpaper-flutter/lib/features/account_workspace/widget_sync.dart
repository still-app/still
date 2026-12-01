import 'dart:convert';

import '../../models/source_plugin.dart';
import '../../models/widget_plugin.dart';
import '../../services/sync_coordinator.dart';
import '../../services/sync_service.dart';

const _maxWidgetPayloadBytes = 512 * 1024;

typedef RemoteWidgetWriter = Future<void> Function({
  required String id,
  required bool deleted,
  Map<String, Object?>? payload,
});

/// Replicates portable intent, never rendered content, credentials, downloaded
/// caches or physical monitor identities. Native widget persistence remains the
/// single authority for validation and durable commits.
List<SyncEntity> buildWidgetSyncEntities({
  required Iterable<WidgetInstance> instances,
  required Iterable<WidgetPluginDescriptor> plugins,
}) {
  final descriptors = {for (final plugin in plugins) plugin.id: plugin};
  return [
    for (final plugin in plugins.where((plugin) => plugin.enabledConfigured))
      SyncEntity(
        type: 'widget_plugin',
        id: plugin.id,
        payload: {'enabled': plugin.enabled},
      ),
    for (final instance in instances)
      if (descriptors[instance.pluginId] case final descriptor?)
        SyncEntity(
          type: 'widget_instance',
          id: instance.id,
          payload: portableWidgetPayload(instance.toJson(), descriptor),
        ),
  ];
}

Map<String, Object?> portableWidgetPayload(
  Map<String, Object?> instance,
  WidgetPluginDescriptor descriptor,
) {
  final placement = _map(instance['placement']);
  placement.remove('display_id');
  final payload = <String, Object?>{
    'schemaVersion': 1,
    for (final key in [
      'id',
      'plugin_id',
      'name',
      'enabled',
      'binding',
      'surface',
    ])
      key: instance[key],
    'config': _portableConfig(_map(instance['config']), descriptor),
    'style': WidgetStyle.fromJson(_map(instance['style'])).toJson(),
    'placement': placement,
    'text_sources': _textSources(instance['text_sources']),
  };
  if (utf8.encode(jsonEncode(payload)).length > _maxWidgetPayloadBytes) {
    throw const FormatException('Widget synchronization exceeds 512 KiB');
  }
  return payload;
}

Future<void> applyRemoteWidgetChange({
  required RemoteSyncChange change,
  required WidgetPluginDescriptor? Function(String) lookupPlugin,
  required WidgetInstance? Function(String) lookupInstance,
  required RemoteWidgetWriter applyInstance,
  required Future<void> Function(String, bool) setPluginEnabled,
}) async {
  if (change.entityType == 'widget_plugin') {
    if (lookupPlugin(change.entityId) == null) {
      throw SyncDeferredChangeException('Widget plugin is not installed');
    }
    final enabled = change.payload?['enabled'];
    if (change.operation != 'delete' && enabled is! bool) {
      throw const FormatException('Invalid widget plugin synchronization');
    }
    await setPluginEnabled(
      change.entityId,
      change.operation != 'delete' && enabled == true,
    );
    return;
  }
  if (change.entityType != 'widget_instance') {
    throw const FormatException('Unsupported widget synchronization');
  }
  if (change.operation == 'delete') {
    await applyInstance(id: change.entityId, deleted: true);
    return;
  }
  final incoming = change.payload;
  if (incoming == null ||
      incoming['schemaVersion'] != 1 ||
      incoming['id'] != change.entityId) {
    throw const FormatException('Invalid widget synchronization payload');
  }
  final pluginId = incoming['plugin_id'];
  final descriptor = pluginId is String ? lookupPlugin(pluginId) : null;
  if (descriptor == null) {
    throw SyncDeferredChangeException('Widget plugin is not installed');
  }
  final current = lookupInstance(change.entityId);
  if (current != null && current.pluginId != pluginId) {
    throw const FormatException('Widget plugin identity changed');
  }
  final portable = portableWidgetPayload(incoming, descriptor)
    ..remove('schemaVersion');
  final config = _map(portable['config']);
  for (final field in descriptor.fields.where(
    (field) => field.type == PluginSettingType.secret,
  )) {
    if (current?.config.containsKey(field.id) == true) {
      config[field.id] = current!.config[field.id];
    }
  }
  portable['config'] = config;
  portable['placement'] = {
    ..._map(portable['placement']),
    'display_id': current?.placement.displayId,
  };
  await applyInstance(id: change.entityId, deleted: false, payload: portable);
}

Map<String, Object?> _portableConfig(
  Map<String, Object?> config,
  WidgetPluginDescriptor descriptor,
) {
  final result = <String, Object?>{};
  for (final field in descriptor.fields) {
    if (field.type == PluginSettingType.secret || !config.containsKey(field.id))
      continue;
    final value = config[field.id];
    _rejectLocalResource(value);
    result[field.id] = value;
  }
  return result;
}

void _rejectLocalResource(Object? value) {
  if (value is String &&
      (value.trimLeft().toLowerCase().startsWith('file:') ||
          RegExp(r'^(?:[A-Za-z]:[\\/]|\\\\|/(?:home|Users|tmp|var|mnt)/)')
              .hasMatch(value.trimLeft()))) {
    throw const FormatException(
      'Local widget files must be imported as content before synchronization',
    );
  }
  if (value is String) {
    final uri = Uri.tryParse(value);
    if (uri != null && ['https', 'http'].contains(uri.scheme)) {
      _publicUrl(value);
    }
  }
  if (value is Map)
    for (final child in value.values) {
      _rejectLocalResource(child);
    }
  if (value is List)
    for (final child in value) {
      _rejectLocalResource(child);
    }
}

Map<String, Object?> _textSources(Object? raw) {
  if (raw == null) return {};
  final slots = _map(raw);
  if (slots.length > 4 ||
      slots.values.fold<int>(
            0,
            (count, sources) => count + (sources is List ? sources.length : 9),
          ) >
          8) {
    throw const FormatException(
      'A widget supports at most eight text sources across four inputs',
    );
  }
  return {for (final slot in slots.entries) slot.key: _sourceList(slot.value)};
}

List<Map<String, Object?>> _sourceList(Object? raw) {
  if (raw is! List) throw const FormatException('Invalid widget text sources');
  return [
    for (final item in raw)
      () {
        final source = _map(item);
        final type = source['type'];
        final result = <String, Object?>{
          'type': type,
          'id': _string(source, 'id'),
          'label': _string(source, 'label'),
        };
        if (type == 'remote') {
          result['url'] = _publicUrl(source['url']);
          result['format'] = _string(source, 'format');
          final refresh = source['refresh_seconds'];
          if (refresh is! int || refresh < 1)
            throw const FormatException('Invalid widget source refresh period');
          result['refresh_seconds'] = refresh;
        } else if (type == 'imported') {
          final entries = source['entries'];
          if (entries is! List || entries.length > 256) {
            throw const FormatException(
              'Widget text source exceeds 256 entries',
            );
          }
          result['entries'] = [
            for (final rawEntry in entries)
              () {
                final entry = _map(rawEntry);
                return <String, Object?>{
                  'text': _string(entry, 'text'),
                  for (final key in ['author', 'source'])
                    if (entry[key] != null) key: _string(entry, key),
                  if (entry['source_url'] != null)
                    'source_url': _publicUrl(entry['source_url']),
                };
              }(),
          ];
        } else {
          throw const FormatException('Unsupported widget text source');
        }
        return result;
      }(),
  ];
}

String _publicUrl(Object? value) {
  final uri = value is String ? Uri.tryParse(value) : null;
  const secretKeys = {
    'key',
    'api_key',
    'apikey',
    'token',
    'access_token',
    'password',
    'authorization',
    'secret',
    'signature',
  };
  if (uri == null ||
      !uri.hasAuthority ||
      uri.host.isEmpty ||
      !['https', 'http'].contains(uri.scheme) ||
      uri.userInfo.isNotEmpty ||
      uri.queryParameters.keys.any(
        (key) => secretKeys.contains(key.toLowerCase()),
      )) {
    throw const FormatException(
      'Only public widget source URLs can be synchronized; keep credentials in the credential store',
    );
  }
  return uri.toString();
}

Map<String, Object?> _map(Object? value) {
  if (value == null) return {};
  if (value is! Map)
    throw const FormatException('Invalid widget synchronization object');
  return Map<String, Object?>.from(value);
}

String _string(Map<String, Object?> value, String key) {
  final field = value[key];
  if (field is! String) throw FormatException('Invalid widget $key');
  return field;
}
