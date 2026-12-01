import 'package:flutter/foundation.dart';

import 'plugin_ui.dart';

@immutable
class WidgetTextInputDefinition {
  const WidgetTextInputDefinition({
    required this.key,
    required this.label,
    required this.formats,
    required this.allowRemote,
    required this.allowImport,
    required this.maxBytes,
    required this.maxEntries,
    this.configKey,
    this.activeValues = const [],
  });
  factory WidgetTextInputDefinition.fromJson(Map value) {
    final condition = value['active_when'] as Map?;
    return WidgetTextInputDefinition(
      key: value['key'] as String,
      label: Map<String, String>.unmodifiable(
        (value['label'] as Map).cast<String, String>(),
      ),
      formats: List<String>.unmodifiable(
        (value['formats'] as List).cast<String>(),
      ),
      allowRemote: value['allow_remote'] == true,
      allowImport: value['allow_import'] == true,
      maxBytes: (value['max_bytes'] as num).toInt(),
      maxEntries: (value['max_entries'] as num).toInt(),
      configKey: condition?['config_key'] as String?,
      activeValues: List<String>.unmodifiable(
        (condition?['values'] as List? ?? const []).cast<String>(),
      ),
    );
  }
  final String key;
  final UiText label;
  final List<String> formats, activeValues;
  final bool allowRemote, allowImport;
  final int maxBytes, maxEntries;
  final String? configKey;
  bool active(Map<String, Object?> config) =>
      configKey == null || activeValues.contains(config[configKey]);
}

@immutable
class WidgetTextSource {
  const WidgetTextSource({
    required this.type,
    required this.id,
    required this.label,
    this.url = '',
    this.format = 'rss',
    this.refreshSeconds = 3600,
    this.entries = const [],
  });
  factory WidgetTextSource.fromJson(Map value) => WidgetTextSource(
    type: value['type'] as String,
    id: value['id'] as String,
    label: value['label'] as String,
    url: value['url'] as String? ?? '',
    format: value['format'] as String? ?? 'rss',
    refreshSeconds: (value['refresh_seconds'] as num?)?.toInt() ?? 3600,
    entries: List<Map<String, Object?>>.unmodifiable([
      for (final entry in value['entries'] as List? ?? const [])
        Map<String, Object?>.unmodifiable(
          (entry as Map).cast<String, Object?>(),
        ),
    ]),
  );
  final String type, id, label, url, format;
  final int refreshSeconds;
  final List<Map<String, Object?>> entries;
  Map<String, Object?> toJson() => {
    'type': type,
    'id': id,
    'label': label,
    if (type == 'remote') ...{
      'url': url,
      'format': format,
      'refresh_seconds': refreshSeconds,
    },
    if (type == 'imported') 'entries': entries,
  };
}

@immutable
class WidgetTextSourceStatus {
  const WidgetTextSourceStatus({
    required this.id,
    required this.label,
    this.count = 0,
    this.stale = false,
    this.error,
  });
  factory WidgetTextSourceStatus.fromJson(Map value) => WidgetTextSourceStatus(
    id: value['id'] as String,
    label: value['label'] as String,
    count: (value['count'] as num?)?.toInt() ?? 0,
    stale: value['stale'] == true,
    error: value['error'] as String?,
  );
  final String id, label;
  final int count;
  final bool stale;
  final String? error;
}
