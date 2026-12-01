import 'package:flutter/foundation.dart';

import 'plugin_catalog_entry.dart';

@immutable
class ImageProcessingChoice {
  const ImageProcessingChoice({
    required this.pluginId,
    required this.id,
    required this.labels,
    required this.descriptions,
    this.usesEnhancement = false,
  });
  final String pluginId;
  final String id;
  final Map<String, String> labels;
  final Map<String, String> descriptions;
  final bool usesEnhancement;
  String get key => '$pluginId::$id';
  String _resolve(Map<String, String> map, String language, String fallback) {
    if (map.isEmpty) return fallback;
    final normalized = <String, String>{
      for (final entry in map.entries)
        entry.key.trim().toLowerCase().replaceAll('_', '-'): entry.value,
    };
    return resolveLocalizedPluginText(normalized, language, fallback);
  }

  String label(String language) =>
      _resolve(labels, language, labels.values.firstOrNull ?? id);
  String description(String language) => _resolve(descriptions, language, '');
}

@immutable
class ImageProcessorPlugin {
  const ImageProcessorPlugin({
    required this.id,
    required this.name,
    required this.version,
    required this.options,
    this.description = '',
    this.nameI18n = const {},
    this.descriptionI18n = const {},
    this.builtin = false,
    this.enhancement,
  });
  factory ImageProcessorPlugin.fromJson(Map<String, Object?> json) {
    final manifest = json['manifest']! as Map;
    final processor = json['image_processor']! as Map;
    final id = manifest['id']! as String;
    return ImageProcessorPlugin(
      id: id,
      name: manifest['name']! as String,
      description: manifest['description'] as String? ?? '',
      nameI18n: parsePluginI18nMap(manifest['name_i18n'], maxLength: 160),
      descriptionI18n: parsePluginI18nMap(
        manifest['description_i18n'],
        maxLength: 1000,
      ),
      builtin: manifest['builtin'] == true,
      version: manifest['version']! as String,
      enhancement: (processor['enhancement'] as Map?)?.cast<String, Object?>(),
      options: List.unmodifiable(
        (processor['options']! as List).map((raw) {
          final option = raw as Map;
          return ImageProcessingChoice(
            pluginId: id,
            id: option['id']! as String,
            labels: Map.unmodifiable(
              (option['label']! as Map).cast<String, String>(),
            ),
            descriptions: Map.unmodifiable(
              (option['description']! as Map).cast<String, String>(),
            ),
            usesEnhancement: processor['enhancement'] != null,
          );
        }),
      ),
    );
  }
  final String id;
  final String name;
  final String description;
  final Map<String, String> nameI18n;
  final Map<String, String> descriptionI18n;
  final bool builtin;
  final String version;
  final List<ImageProcessingChoice> options;
  final Map<String, Object?>? enhancement;

  String localizedName(String languageCode) =>
      resolveLocalizedPluginText(nameI18n, languageCode, name);

  String localizedDescription(String languageCode) =>
      resolveLocalizedPluginText(descriptionI18n, languageCode, description);
}
