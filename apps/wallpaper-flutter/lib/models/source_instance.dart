import 'package:flutter/foundation.dart';

import 'source_plugin.dart';

@immutable
class SourceInstance {
  const SourceInstance({
    required this.id,
    required this.pluginId,
    required this.name,
    required this.enabled,
    required this.useProxy,
    required this.config,
    required this.contents,
    required this.configuredSecrets,
    required this.folders,
    this.pluginEnabled = true,
  });

  factory SourceInstance.fromJson(Map<String, Object?> json) {
    final instance = (json['instance'] as Map).cast<String, Object?>();
    return SourceInstance(
      id: instance['id']! as String,
      pluginId: instance['plugin_id']! as String,
      name: instance['name']! as String,
      enabled: instance['enabled']! as bool,
      pluginEnabled: json['pluginEnabled'] != false,
      useProxy: instance['use_proxy']! as bool,
      config: Map.unmodifiable(
        (instance['config'] as Map).cast<String, Object?>(),
      ),
      contents: List.unmodifiable(
        (json['contents'] as List).map(
          (value) =>
              SourceContent.fromJson((value as Map).cast<String, Object?>()),
        ),
      ),
      configuredSecrets: Set.unmodifiable(
        (json['configuredSecrets'] as List).cast<String>(),
      ),
      folders: List.unmodifiable(
        (json['folders'] as List).map(
          (value) => (value as Map)['path']! as String,
        ),
      ),
    );
  }

  final String id;
  final String pluginId;
  final String name;
  final bool enabled;
  final bool pluginEnabled;
  bool get effectiveEnabled => enabled && pluginEnabled;
  final bool useProxy;
  final Map<String, Object?> config;
  final List<SourceContent> contents;
  final Set<String> configuredSecrets;
  final List<String> folders;

  List<PluginSetting> missingSettings(
    SourcePlugin plugin, [
    SourceContent? content,
  ]) {
    final effective = {...config, ...?content?.config};
    final guide = plugin.setupGuide;
    final alternativeReady =
        guide?.credentialsReady(effective, configuredSecrets) ?? false;
    return plugin.settings.where((field) {
      if (!field.required) return false;
      if (alternativeReady &&
          guide!.credentialGroups.any((group) => group.contains(field.id)))
        return false;
      if (field.type == PluginSettingType.secret)
        return !configuredSecrets.contains(field.id);
      final value = effective[field.id] ?? field.defaultValue;
      return value == null ||
          value is String && value.trim().isEmpty ||
          value is List && value.isEmpty;
    }).toList();
  }

  Map<String, Object?> arguments({bool? enabled}) => {
    'id': id,
    'name': name,
    'enabled': enabled ?? this.enabled,
    'use_proxy': useProxy,
    'config': config,
  };
}

@immutable
class SourceContent {
  const SourceContent({
    required this.id,
    required this.name,
    required this.enabled,
    required this.config,
  });
  factory SourceContent.fromJson(Map<String, Object?> json) => SourceContent(
    id: json['id']! as String,
    name: json['name']! as String,
    enabled: json['enabled']! as bool,
    config: Map.unmodifiable((json['config'] as Map).cast<String, Object?>()),
  );
  final String id;
  final String name;
  final bool enabled;
  final Map<String, Object?> config;
}
