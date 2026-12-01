import 'dart:convert';

import 'plugin_catalog_entry.dart';

/// Host-owned connection settings. A local service is loopback-only and never
/// downloads a model or silently falls back to a remote API.
class StoryTranslationConfiguration {
  const StoryTranslationConfiguration({
    this.execution = 'local_service',
    this.endpoint = 'http://127.0.0.1:1234/v1',
    this.model = '',
  });
  final String execution;
  final String endpoint;
  final String model;
  factory StoryTranslationConfiguration.fromJson(Map value) =>
      StoryTranslationConfiguration(
        execution: value['execution'] as String? ?? 'local_service',
        endpoint: value['endpoint'] as String? ?? 'http://127.0.0.1:1234/v1',
        model: value['model'] as String? ?? '',
      );
  Map<String, Object?> toJson() => {
    'execution': execution,
    'endpoint': endpoint,
    'model': model,
  };
}

class StoryTranslationPlugin {
  const StoryTranslationPlugin({
    required this.id,
    required this.name,
    required this.version,
    required this.configuration,
    required this.enabled,
    required this.hasSecret,
    this.description = '',
    this.nameI18n = const {},
    this.descriptionI18n = const {},
    this.builtin = false,
    this.revision = '',
  });
  final String id;
  final String name;
  final String description;
  final Map<String, String> nameI18n;
  final Map<String, String> descriptionI18n;
  final bool builtin;
  final String version;
  final StoryTranslationConfiguration configuration;
  final bool enabled;
  final bool hasSecret;
  final String revision;
  String get configurationIdentity =>
      jsonEncode([version, revision, configuration.toJson()]);
  String localizedName(String languageCode) =>
      resolveLocalizedPluginText(nameI18n, languageCode, name);
  String localizedDescription(String languageCode) =>
      resolveLocalizedPluginText(descriptionI18n, languageCode, description);
  factory StoryTranslationPlugin.fromJson(Map value) {
    final manifest = (value['descriptor'] as Map)['manifest'] as Map;
    return StoryTranslationPlugin(
      id: manifest['id'] as String,
      name: manifest['name'] as String,
      description: manifest['description'] as String? ?? '',
      nameI18n: parsePluginI18nMap(manifest['name_i18n'], maxLength: 160),
      descriptionI18n: parsePluginI18nMap(
        manifest['description_i18n'],
        maxLength: 1000,
      ),
      builtin: manifest['builtin'] == true,
      version: manifest['version'] as String,
      configuration: StoryTranslationConfiguration.fromJson(
        value['config'] as Map? ?? const {},
      ),
      enabled: value['enabled'] == true,
      hasSecret: value['has_secret'] == true,
      revision: value['revision'] as String? ?? '',
    );
  }
}

class StoryTranslation {
  const StoryTranslation({
    required this.original,
    required this.translated,
    required this.targetLanguage,
    required this.pluginId,
    required this.execution,
    required this.cacheHit,
  });
  final String original;
  final String translated;
  final String targetLanguage;
  final String pluginId;
  final String execution;
  final bool cacheHit;
  factory StoryTranslation.fromJson(Map value) => StoryTranslation(
    original: value['original'] as String,
    translated: value['translated'] as String,
    targetLanguage: value['target_language'] as String,
    pluginId: value['plugin_id'] as String,
    execution: value['execution'] as String,
    cacheHit: value['cache_hit'] == true,
  );
}
