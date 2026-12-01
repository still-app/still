import 'package:flutter/foundation.dart';

import 'plugin_catalog_entry.dart';

@immutable
class ContentPolicyCandidate {
  const ContentPolicyCandidate(
    this.id, {
    this.sourceInstanceId,
    this.sourceInstanceIds = const [],
  });
  final String id;
  final String? sourceInstanceId;
  final List<String> sourceInstanceIds;
  List<String> get memberships {
    final ids = {
      if (sourceInstanceId case final id? when id.isNotEmpty) id,
      ...sourceInstanceIds.where((id) => id.isNotEmpty),
    }.toList()..sort();
    return List.unmodifiable(ids);
  }

  String? get primarySource => sourceInstanceId ?? memberships.firstOrNull;
  Map<String, Object?> toJson() => {
    'id': id,
    'source_instance_id': primarySource,
    'source_instance_ids': memberships,
  };
}

@immutable
class SourceWeightControl {
  const SourceWeightControl({
    required this.key,
    required this.labels,
    required this.minimum,
    required this.maximum,
    required this.defaultWeight,
  });
  factory SourceWeightControl.fromJson(Map json) => SourceWeightControl(
    key: json['key'] as String,
    labels: (json['label'] as Map).cast<String, String>(),
    minimum: json['minimum'] as int,
    maximum: json['maximum'] as int,
    defaultWeight: json['default'] as int,
  );
  final String key;
  final Map<String, String> labels;
  final int minimum;
  final int maximum;
  final int defaultWeight;
  String label(String language) =>
      labels[language] ?? labels['en'] ?? labels.values.first;
}

@immutable
class ContentPolicyPlugin {
  const ContentPolicyPlugin({
    required this.id,
    required this.name,
    required this.description,
    required this.version,
    required this.scopes,
    required this.controls,
    this.nameI18n = const {},
    this.descriptionI18n = const {},
    this.builtin = false,
  });
  factory ContentPolicyPlugin.fromJson(Map json) {
    final descriptor = json['descriptor'] as Map;
    final manifest = descriptor['manifest'] as Map;
    final policy = descriptor['content_policy'] as Map;
    return ContentPolicyPlugin(
      id: manifest['id'] as String,
      name: manifest['name'] as String,
      description: manifest['description'] as String,
      nameI18n: parsePluginI18nMap(manifest['name_i18n'], maxLength: 160),
      descriptionI18n: parsePluginI18nMap(
        manifest['description_i18n'],
        maxLength: 1000,
      ),
      builtin: manifest['builtin'] == true,
      version: manifest['version'] as String,
      scopes: (policy['scopes'] as List).cast<String>(),
      controls: [
        for (final control in policy['controls'] as List)
          if ((control as Map)['type'] == 'source_instance_weights')
            SourceWeightControl.fromJson(control),
      ],
    );
  }
  final String id;
  final String name;
  final String description;
  final Map<String, String> nameI18n;
  final Map<String, String> descriptionI18n;
  final bool builtin;
  final String version;
  final List<String> scopes;
  final List<SourceWeightControl> controls;

  String localizedName(String languageCode) =>
      resolveLocalizedPluginText(nameI18n, languageCode, name);

  String localizedDescription(String languageCode) =>
      resolveLocalizedPluginText(descriptionI18n, languageCode, description);
}
