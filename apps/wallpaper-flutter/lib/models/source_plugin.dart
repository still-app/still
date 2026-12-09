import 'dart:convert';

import 'package:flutter/foundation.dart';

import 'plugin_catalog_entry.dart';

enum PluginSettingType {
  text,
  number,
  numberMap,
  choice,
  multiChoice,
  toggle,
  secret,
}

enum PluginSettingWidth { full, half, third }

class SourceSetupGuide {
  SourceSetupGuide.fromJson(Map<String, Object?> json)
    : title = _objectMap(json['title']).cast<String, String>(),
      steps = _objectList(json['steps'])
          .map((step) => step.cast<String, String>())
          .toList(),
      links = _objectList(json['links']),
      credentialGroups = (json['credential_groups'] as List? ?? const [])
          .map((group) => (group as List).cast<String>())
          .toList();

  final Map<String, String> title;
  final List<Map<String, String>> steps;
  final List<Map<String, Object?>> links;
  final List<List<String>> credentialGroups;

  static String text(Map<String, String> values, String language) =>
      values[language] ?? values['en'] ?? values.values.firstOrNull ?? '';

  bool credentialsReady(Map<String, Object?> config, Set<String> secrets) =>
      credentialGroups.any(
        (group) =>
            group.isNotEmpty &&
            group.every(
              (key) =>
                  secrets.contains(key) ||
                  config[key] is String &&
                      (config[key]! as String).trim().isNotEmpty,
            ),
      );
}

@immutable
class PluginChoice {
  const PluginChoice({required this.value, required this.label});

  final String value;
  final String label;
}

@immutable
class PluginSetting {
  const PluginSetting({
    required this.id,
    required this.label,
    required this.type,
    required this.required,
    required this.width,
    required this.defaultValue,
    required this.choices,
    this.hint,
    this.minimum,
    this.maximum,
    this.mapItemDefault,
  });

  factory PluginSetting.fromJson(
    Map<String, Object?> field,
    PluginSettingWidth width,
  ) {
    final id = field['key'];
    final label = field['label'];
    final type = field['type'];
    if (id is! String || id.isEmpty || label is! String || type is! String) {
      throw const FormatException('Invalid source plugin setting');
    }
    final settingType = field['sensitive'] == true
        ? PluginSettingType.secret
        : switch (type) {
            'text' ||
            'url' ||
            'color' ||
            'resolution' ||
            'aspect_ratio' => PluginSettingType.text,
            'number' => PluginSettingType.number,
            'number_map' => PluginSettingType.numberMap,
            'select' => PluginSettingType.choice,
            'multi_select' => PluginSettingType.multiChoice,
            'toggle' => PluginSettingType.toggle,
            'secret_reference' => PluginSettingType.secret,
            _ => throw FormatException(
              'Unsupported source setting type: $type',
            ),
          };
    final rawOptions = field['options'];
    final choices =
        settingType == PluginSettingType.choice ||
            settingType == PluginSettingType.multiChoice
        ? _objectList(rawOptions)
              .map((option) {
                final value = option['value'];
                final optionLabel = option['label'];
                if (value is! String || optionLabel is! String) {
                  throw const FormatException('Invalid source setting option');
                }
                return PluginChoice(value: value, label: optionLabel);
              })
              .toList(growable: false)
        : const <PluginChoice>[];
    final defaultValue = switch (settingType) {
      PluginSettingType.toggle => field['default'] as bool,
      PluginSettingType.number => field['default'] as num?,
      PluginSettingType.numberMap => const <String, Object?>{},
      PluginSettingType.text => field['default'] as String?,
      PluginSettingType.choice => choices.isEmpty ? null : choices.first.value,
      PluginSettingType.multiChoice => const <String>[],
      PluginSettingType.secret => null,
    };
    return PluginSetting(
      id: id,
      label: label,
      type: settingType,
      required: field['required'] == true,
      width: width,
      defaultValue: defaultValue,
      choices: choices,
      hint: field['description'] as String?,
      minimum: field['minimum'] as int?,
      maximum: field['maximum'] as int?,
      mapItemDefault: settingType == PluginSettingType.numberMap
          ? field['default'] as int
          : null,
    );
  }

  final String id;
  final String label;
  final PluginSettingType type;
  final bool required;
  final PluginSettingWidth width;
  final Object? defaultValue;
  final String? hint;
  final int? minimum, maximum, mapItemDefault;
  final List<PluginChoice> choices;
}

@immutable
class SourcePlugin {
  const SourcePlugin({
    required this.id,
    required this.name,
    required this.description,
    required this.version,
    required this.logoBytes,
    required this.settings,
    this.nameI18n = const {},
    this.descriptionI18n = const {},
    this.builtin = false,
    this.contentSettings = const [],
    this.localFolders = false,
    this.supportsSearch = false,
    this.supportsResolve = false,
    this.setupGuide,
    this.enabled = true,
  });

  factory SourcePlugin.fromDescriptor(Map<String, Object?> descriptor) {
    final manifest = _objectMap(descriptor['manifest']);
    final id = manifest['id'];
    final name = manifest['name'];
    final description = manifest['description'];
    final version = manifest['version'];
    final logoDataUrl = descriptor['logo_data_url'];
    const prefix = 'data:image/png;base64,';
    if (id is! String ||
        id.isEmpty ||
        name is! String ||
        description is! String ||
        version is! String ||
        logoDataUrl is! String ||
        !logoDataUrl.startsWith(prefix)) {
      throw const FormatException('Invalid source plugin descriptor');
    }
    final settings = _settings(
      descriptor['config_schema'],
      descriptor['config_ui_schema'],
    );
    final contentSettings = descriptor['content_schema'] == null
        ? const <PluginSetting>[]
        : _settings(
            descriptor['content_schema'],
            descriptor['content_ui_schema'],
          );
    final logoBytes = base64Decode(logoDataUrl.substring(prefix.length));
    if (logoBytes.length < 24 ||
        !listEquals(logoBytes.sublist(0, 8), const [
          137,
          80,
          78,
          71,
          13,
          10,
          26,
          10,
        ])) {
      throw const FormatException('Invalid source plugin PNG logo');
    }
    final pngHeader = logoBytes.buffer.asByteData(
      logoBytes.offsetInBytes,
      logoBytes.lengthInBytes,
    );
    if (pngHeader.getUint32(16) != 64 || pngHeader.getUint32(20) != 64) {
      throw const FormatException('Source plugin logo must be 64x64');
    }
    return SourcePlugin(
      id: id,
      name: name,
      description: description,
      version: version,
      logoBytes: logoBytes,
      settings: settings,
      nameI18n: parsePluginI18nMap(manifest['name_i18n'], maxLength: 160),
      descriptionI18n: parsePluginI18nMap(
        manifest['description_i18n'],
        maxLength: 1000,
      ),
      builtin: manifest['builtin'] == true,
      contentSettings: contentSettings,
      enabled: (descriptor['activation'] as Map?)?['enabled'] != false,
      localFolders:
          descriptor['capabilities'] is Map &&
          (descriptor['capabilities'] as Map)['local_folders'] == true,
      supportsSearch:
          descriptor['capabilities'] is Map &&
          (descriptor['capabilities'] as Map)['search'] == true,
      supportsResolve:
          descriptor['capabilities'] is Map &&
          (descriptor['capabilities'] as Map)['resolve'] == true,
      setupGuide: descriptor['setup_guide'] is Map
          ? SourceSetupGuide.fromJson(_objectMap(descriptor['setup_guide']))
          : null,
    );
  }

  static List<PluginSetting> _settings(Object? rawSchema, Object? rawUi) {
    final schema = _objectMap(rawSchema);
    final fields = {
      for (final field in _objectList(schema['fields']))
        if (field['key'] case final String key) key: field,
    };
    final uiSchema = _objectMap(rawUi);
    final settings = <PluginSetting>[];
    for (final placement in _objectList(uiSchema['card'])) {
      final key = placement['field_key'];
      final widthName = placement['width'];
      if (key is! String || !fields.containsKey(key) || widthName is! String) {
        throw const FormatException('Invalid source plugin card layout');
      }
      final width = switch (widthName) {
        'full' => PluginSettingWidth.full,
        'half' => PluginSettingWidth.half,
        'third' => PluginSettingWidth.third,
        _ => throw FormatException('Invalid source setting width: $widthName'),
      };
      settings.add(PluginSetting.fromJson(fields.remove(key)!, width));
    }
    if (fields.isNotEmpty) {
      throw const FormatException('Source plugin card layout is incomplete');
    }
    return List.unmodifiable(settings);
  }

  final String id;
  final String name;
  final String description;
  final String version;
  final Uint8List logoBytes;
  final List<PluginSetting> settings;
  final Map<String, String> nameI18n;
  final Map<String, String> descriptionI18n;
  final bool builtin;
  final List<PluginSetting> contentSettings;
  final bool localFolders;
  final bool supportsSearch;
  final bool supportsResolve;
  final bool enabled;
  final SourceSetupGuide? setupGuide;

  String localizedName(String languageCode) =>
      resolveLocalizedPluginText(nameI18n, languageCode, name);

  String localizedDescription(String languageCode) =>
      resolveLocalizedPluginText(descriptionI18n, languageCode, description);
}

Map<String, Object?> _objectMap(Object? value) {
  if (value is! Map) throw const FormatException('Expected an object');
  return value.cast<String, Object?>();
}

List<Map<String, Object?>> _objectList(Object? value) {
  if (value is! List) throw const FormatException('Expected a list');
  return value.map(_objectMap).toList(growable: false);
}
