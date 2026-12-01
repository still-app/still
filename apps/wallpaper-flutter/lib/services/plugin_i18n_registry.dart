import 'package:flutter/foundation.dart';

import '../models/plugin_catalog_entry.dart';

@immutable
class PluginFieldTranslation {
  const PluginFieldTranslation({
    this.label,
    this.description,
    this.options = const {},
  });

  factory PluginFieldTranslation.fromJson(Map<Object?, Object?> raw) {
    final label = _trimOrNull(raw['label']);
    final description = _trimOrNull(raw['description']);
    final options = <String, String>{};
    if (raw['options'] case final Map rawOptions) {
      for (final entry in rawOptions.entries) {
        final key = _trimOrNull(entry.key);
        final value = _trimOrNull(entry.value);
        if (key != null && value != null) {
          options[key] = value;
        }
      }
    }
    return PluginFieldTranslation(
      label: label,
      description: description,
      options: options.isEmpty
          ? const {}
          : Map<String, String>.unmodifiable(options),
    );
  }

  final String? label;
  final String? description;
  final Map<String, String> options;
}

@immutable
class PluginLocaleBundle {
  const PluginLocaleBundle({
    this.name,
    this.description,
    this.fields = const {},
    this.strings = const {},
  });

  factory PluginLocaleBundle.fromJson(Map<Object?, Object?> raw) {
    final fields = <String, PluginFieldTranslation>{};
    if (raw['fields'] case final Map rawFields) {
      for (final entry in rawFields.entries) {
        final key = _trimOrNull(entry.key);
        if (key != null && entry.value is Map) {
          fields[key] = PluginFieldTranslation.fromJson(
            entry.value as Map<Object?, Object?>,
          );
        }
      }
    }
    final strings = <String, String>{};
    if (raw['strings'] case final Map rawStrings) {
      for (final entry in rawStrings.entries) {
        final key = _trimOrNull(entry.key);
        final value = _trimOrNull(entry.value);
        if (key != null && value != null) {
          strings[key] = value;
        }
      }
    }
    return PluginLocaleBundle(
      name: _trimOrNull(raw['name']),
      description: _trimOrNull(raw['description']),
      fields: fields.isEmpty
          ? const {}
          : Map<String, PluginFieldTranslation>.unmodifiable(fields),
      strings: strings.isEmpty
          ? const {}
          : Map<String, String>.unmodifiable(strings),
    );
  }

  final String? name;
  final String? description;
  final Map<String, PluginFieldTranslation> fields;
  final Map<String, String> strings;
}

/// Host-side registry integrating self-contained `i18n/<locale>.json` bundles
/// shipped by installed plugins with BCP-47 locale fallback across UN languages.
@immutable
class PluginI18nRegistry {
  const PluginI18nRegistry.empty() : _bundles = const {};

  const PluginI18nRegistry._(this._bundles);

  factory PluginI18nRegistry.fromDescriptors(
    Iterable<Map<String, Object?>> descriptors,
  ) {
    final byPlugin = <String, Map<String, PluginLocaleBundle>>{};
    for (final descriptor in descriptors) {
      final manifest = descriptor['manifest'];
      if (manifest is! Map) continue;
      final pluginId = _trimOrNull(manifest['id']);
      if (pluginId == null) continue;
      final locales = <String, PluginLocaleBundle>{};

      final manifestNames = parsePluginI18nMap(
        manifest['name_i18n'],
        maxLength: 160,
      );
      final manifestDescriptions = parsePluginI18nMap(
        manifest['description_i18n'],
        maxLength: 1000,
      );
      for (final locale in {
        ...manifestNames.keys,
        ...manifestDescriptions.keys,
      }) {
        locales[locale] = PluginLocaleBundle(
          name: manifestNames[locale],
          description: manifestDescriptions[locale],
        );
      }

      if (descriptor['i18n'] case final Map rawI18n) {
        for (final entry in rawI18n.entries) {
          final rawLocale = _trimOrNull(entry.key);
          if (rawLocale == null || entry.value is! Map) continue;
          final locale = rawLocale.toLowerCase().replaceAll('_', '-');
          final bundle = PluginLocaleBundle.fromJson(
            entry.value as Map<Object?, Object?>,
          );
          final existing = locales[locale];
          locales[locale] = PluginLocaleBundle(
            name: bundle.name ?? existing?.name,
            description: bundle.description ?? existing?.description,
            fields: bundle.fields.isNotEmpty
                ? bundle.fields
                : (existing?.fields ?? const {}),
            strings: bundle.strings.isNotEmpty
                ? bundle.strings
                : (existing?.strings ?? const {}),
          );
        }
      }
      if (locales.isNotEmpty) {
        byPlugin[pluginId] = Map<String, PluginLocaleBundle>.unmodifiable(
          locales,
        );
      }
    }
    return byPlugin.isEmpty
        ? const PluginI18nRegistry.empty()
        : PluginI18nRegistry._(
            Map<String, Map<String, PluginLocaleBundle>>.unmodifiable(byPlugin),
          );
  }

  final Map<String, Map<String, PluginLocaleBundle>> _bundles;

  bool hasPlugin(String pluginId) => _bundles.containsKey(pluginId);

  Set<String> localesFor(String pluginId) =>
      _bundles[pluginId]?.keys.toSet() ?? const {};

  String pluginName(String pluginId, String locale, String fallback) =>
      _resolve(pluginId, locale, (bundle) => bundle.name) ?? fallback;

  String pluginDescription(String pluginId, String locale, String fallback) =>
      _resolve(pluginId, locale, (bundle) => bundle.description) ?? fallback;

  String fieldLabel(
    String pluginId,
    String fieldKey,
    String locale,
    String fallback,
  ) =>
      _resolve(pluginId, locale, (bundle) => bundle.fields[fieldKey]?.label) ??
      fallback;

  String fieldDescription(
    String pluginId,
    String fieldKey,
    String locale,
    String fallback,
  ) =>
      _resolve(
        pluginId,
        locale,
        (bundle) => bundle.fields[fieldKey]?.description,
      ) ??
      fallback;

  String optionLabel(
    String pluginId,
    String fieldKey,
    String optionValue,
    String locale,
    String fallback,
  ) =>
      _resolve(
        pluginId,
        locale,
        (bundle) => bundle.fields[fieldKey]?.options[optionValue],
      ) ??
      fallback;

  String string(String pluginId, String key, String locale, String fallback) =>
      _resolve(pluginId, locale, (bundle) => bundle.strings[key]) ?? fallback;

  String? _resolve(
    String pluginId,
    String locale,
    String? Function(PluginLocaleBundle bundle) pick,
  ) {
    final locales = _bundles[pluginId];
    if (locales == null || locales.isEmpty) return null;
    for (final candidate in bcp47FallbackChain(locale)) {
      final bundle = locales[candidate];
      if (bundle == null) continue;
      final value = pick(bundle);
      if (value != null && value.isNotEmpty) return value;
    }
    final english = locales['en'];
    if (english != null) {
      final value = pick(english);
      if (value != null && value.isNotEmpty) return value;
    }
    return null;
  }
}

String? _trimOrNull(Object? value) {
  if (value is! String) return null;
  final trimmed = value.trim();
  return trimmed.isEmpty ? null : trimmed;
}
