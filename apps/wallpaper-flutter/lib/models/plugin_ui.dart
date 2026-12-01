import 'package:flutter/foundation.dart';

import 'plugin_catalog_entry.dart';
import 'source_plugin.dart';

typedef UiText = Map<String, String>;
UiText _text(Object? value) => value is Map
    ? Map<String, String>.unmodifiable(value.cast<String, String>())
    : const {};
String pluginUiText(UiText text, String language) =>
    text[language] ??
    text[language.split('-').first] ??
    text['en'] ??
    text.values.firstOrNull ??
    '';

@immutable
class PluginUiCondition {
  const PluginUiCondition(this.json);
  factory PluginUiCondition.fromJson(Map value) => PluginUiCondition(
    Map<String, Object?>.unmodifiable(value.cast<String, Object?>()),
  );
  final Map<String, Object?> json;
  bool evaluate(Map<String, Object?> config) => switch (json['type']) {
    'equals' => config[json['field']] == json['value'],
    'has_value' => switch (config[json['field']]) {
      null => false,
      String value => value.trim().isNotEmpty,
      List value => value.isNotEmpty,
      Map value => value.isNotEmpty,
      _ => true,
    },
    'all' => (json['conditions'] as List).every(
      (v) => PluginUiCondition.fromJson(v as Map).evaluate(config),
    ),
    'any' => (json['conditions'] as List).any(
      (v) => PluginUiCondition.fromJson(v as Map).evaluate(config),
    ),
    'not' => !PluginUiCondition.fromJson(
      json['condition'] as Map,
    ).evaluate(config),
    _ => false,
  };
}

@immutable
class PluginUiNode {
  PluginUiNode.fromJson(Map value)
    : type = value['type'] as String,
      text = _text(value['text']),
      label = _text(value['label']),
      title = _text(value['title']),
      icon = value['icon'] as String? ?? 'document',
      role = value['role'] as String? ?? 'body',
      readOnly = value['read_only'] == true,
      fieldKey = value['key'] as String?,
      context = value['context'] as String?,
      url = value['url'] as String?,
      primary = value['primary'] == true,
      intent = value['intent'] is Map
          ? Map<String, Object?>.unmodifiable(
              (value['intent'] as Map).cast<String, Object?>(),
            )
          : const {},
      children = List.unmodifiable(
        (value['children'] as List? ?? const []).map(
          (v) => PluginUiNode.fromJson(v as Map),
        ),
      ),
      visibleWhen = value['visible_when'] is Map
          ? PluginUiCondition.fromJson(value['visible_when'] as Map)
          : null,
      enabledWhen = value['enabled_when'] is Map
          ? PluginUiCondition.fromJson(value['enabled_when'] as Map)
          : null,
      requiredWhen = value['required_when'] is Map
          ? PluginUiCondition.fromJson(value['required_when'] as Map)
          : null;
  final String type, icon, role;
  final String? fieldKey, url, context;
  final UiText text, label, title;
  final bool primary, readOnly;
  final Map<String, Object?> intent;
  final List<PluginUiNode> children;
  final PluginUiCondition? visibleWhen, enabledWhen, requiredWhen;
  bool visible(Map<String, Object?> config) =>
      visibleWhen?.evaluate(config) ?? true;
  bool enabled(Map<String, Object?> config) =>
      enabledWhen?.evaluate(config) ?? true;
}

@immutable
class PluginUiPageDefinition {
  PluginUiPageDefinition.fromJson(Map value)
    : id = value['id'] as String,
      title = _text(value['title']),
      icon = value['icon'] as String? ?? 'document',
      placement = value['placement'] as String,
      region = value['region'] as String?,
      order = value['order'] as int? ?? 0,
      body = PluginUiNode.fromJson(value['body'] as Map);
  final String id, icon, placement;
  final String? region;
  final int order;
  final UiText title;
  final PluginUiNode body;
}

@immutable
class PluginUiEntry {
  PluginUiEntry.fromJson(Map value)
    : descriptor = Map<String, Object?>.unmodifiable(
        (value['descriptor'] as Map).cast<String, Object?>(),
      ),
      config = Map<String, Object?>.unmodifiable(
        (value['config'] as Map).cast<String, Object?>(),
      ),
      contexts = Map.unmodifiable({
        for (final item in (value['contexts'] as Map? ?? const {}).entries)
          item.key as String: List<Map<String, Object?>>.unmodifiable(
            (item.value as List).map(
              (entry) => Map<String, Object?>.unmodifiable(
                (entry as Map).cast<String, Object?>(),
              ),
            ),
          ),
      }),
      revision = value['revision'] as String,
      fingerprint = value['fingerprint'] as String? ?? '',
      enabled = value['enabled'] == true,
      interactive = value['interactive'] == true,
      hasSecrets = Set.unmodifiable(
        (value['has_secrets'] as List? ?? const []).cast<String>(),
      ) {
    final rawUi = descriptor['ui'] as Map;
    pages = List.unmodifiable(
      (rawUi['pages'] as List).map(
        (v) => PluginUiPageDefinition.fromJson(v as Map),
      ),
    );
    final schema = descriptor['config_schema'] as Map;
    fields = Map.unmodifiable({
      for (final raw in (schema['fields'] as List).cast<Map>())
        raw['key'] as String: PluginSetting.fromJson(
          raw.cast<String, Object?>(),
          PluginSettingWidth.full,
        ),
    });
  }
  final Map<String, Object?> descriptor, config;
  final Map<String, List<Map<String, Object?>>> contexts;
  final bool enabled, interactive;
  final String revision, fingerprint;
  final Set<String> hasSecrets;
  late final List<PluginUiPageDefinition> pages;
  late final Map<String, PluginSetting> fields;
  String get id => (descriptor['manifest'] as Map)['id'] as String;
  String get name => (descriptor['manifest'] as Map)['name'] as String;
  String get description =>
      (descriptor['manifest'] as Map)['description'] as String? ?? '';
  String get version => (descriptor['manifest'] as Map)['version'] as String;
  bool get builtin => (descriptor['manifest'] as Map)['builtin'] == true;
  Map<String, String> get nameI18n => parsePluginI18nMap(
    (descriptor['manifest'] as Map)['name_i18n'],
    maxLength: 160,
  );
  Map<String, String> get descriptionI18n => parsePluginI18nMap(
    (descriptor['manifest'] as Map)['description_i18n'],
    maxLength: 1000,
  );
  String localizedName(String languageCode) =>
      resolveLocalizedPluginText(nameI18n, languageCode, name);
  String localizedDescription(String languageCode) =>
      resolveLocalizedPluginText(descriptionI18n, languageCode, description);
  String get identity => '$fingerprint:$version:${descriptor['ui']}';
  PluginUiPageDefinition? page(String id) =>
      pages.where((page) => page.id == id).firstOrNull;
}

@immutable
class PluginUiRoute {
  const PluginUiRoute({
    required this.pluginId,
    required this.pageId,
    required this.title,
    required this.icon,
    required this.placement,
  });
  final String pluginId, pageId, icon, placement;
  final UiText title;
  String get key => 'plugin:$pluginId:$pageId';
  String label(String language) => pluginUiText(title, language);
}
