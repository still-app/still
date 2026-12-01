import 'package:flutter/foundation.dart';

import 'plugin_catalog_entry.dart';
import 'plugin_ui.dart';
import 'source_plugin.dart';
import 'widget_appearance.dart';
import 'widget_text_input.dart';

export 'widget_appearance.dart';

@immutable
class WidgetSize {
  const WidgetSize({required this.width, required this.height});
  factory WidgetSize.fromJson(Map value) => WidgetSize(
    width: (value['width'] as num?)?.toInt() ?? 360,
    height: (value['height'] as num?)?.toInt() ?? 180,
  );
  final int width, height;
}

@immutable
class WidgetUpdatePolicy {
  const WidgetUpdatePolicy({
    required this.type,
    this.minSeconds,
    this.defaultSeconds,
  });
  factory WidgetUpdatePolicy.fromJson(Map value) => WidgetUpdatePolicy(
    type: value['type'] as String? ?? 'static',
    minSeconds: (value['min_seconds'] as num?)?.toInt(),
    defaultSeconds: (value['default_seconds'] as num?)?.toInt(),
  );
  final String type;
  final int? minSeconds, defaultSeconds;
}

@immutable
class WidgetPluginDescriptor {
  const WidgetPluginDescriptor({
    required this.id,
    required this.name,
    required this.version,
    required this.description,
    required this.enabled,
    required this.instanceCount,
    required this.defaultTitle,
    required this.supportedSurfaces,
    required this.supportedBindings,
    required this.updatePolicy,
    required this.defaultSize,
    required this.supportsManualRefresh,
    required this.maxBlocks,
    required this.fields,
    required this.logoDataUrl,
    this.nameI18n = const {},
    this.descriptionI18n = const {},
    this.builtin = false,
    this.textInputs = const [],
    this.enabledConfigured = false,
  });

  factory WidgetPluginDescriptor.fromJson(Map value) {
    final descriptor = (value['descriptor'] as Map).cast<String, Object?>();
    final manifest = (descriptor['manifest'] as Map).cast<String, Object?>();
    final widget = (descriptor['widget'] as Map).cast<String, Object?>();
    final schema =
        (descriptor['config_schema'] as Map?)?.cast<String, Object?>() ??
        const {};
    final rawFields = (schema['fields'] as List? ?? const []).cast<Map>();
    return WidgetPluginDescriptor(
      id: manifest['id'] as String,
      name: manifest['name'] as String,
      version: manifest['version'] as String,
      description: manifest['description'] as String? ?? '',
      nameI18n: parsePluginI18nMap(manifest['name_i18n'], maxLength: 160),
      descriptionI18n: parsePluginI18nMap(
        manifest['description_i18n'],
        maxLength: 1000,
      ),
      builtin: manifest['builtin'] == true,
      textInputs: List.unmodifiable([
        for (final input in widget['text_inputs'] as List? ?? const [])
          WidgetTextInputDefinition.fromJson(input as Map),
      ]),
      enabled: value['enabled'] == true,
      enabledConfigured: value['enabled_configured'] == true,
      instanceCount: (value['instance_count'] as num?)?.toInt() ?? 0,
      defaultTitle: Map<String, String>.unmodifiable(
        (widget['default_title'] as Map? ?? const {}).cast<String, String>(),
      ),
      supportedSurfaces: List.unmodifiable(
        (widget['supported_surfaces'] as List? ?? const ['in_app'])
            .cast<String>(),
      ),
      supportedBindings: List.unmodifiable(
        (widget['supported_bindings'] as List? ?? const ['none'])
            .cast<String>(),
      ),
      updatePolicy: WidgetUpdatePolicy.fromJson(
        widget['update_policy'] as Map? ?? const {'type': 'static'},
      ),
      defaultSize: WidgetSize.fromJson(
        widget['default_size'] as Map? ?? const {'width': 360, 'height': 180},
      ),
      supportsManualRefresh: widget['supports_manual_refresh'] == true,
      maxBlocks: (widget['max_blocks'] as num?)?.toInt() ?? 8,
      fields: List.unmodifiable(
        rawFields.map(
          (item) => PluginSetting.fromJson(
            item.cast<String, Object?>(),
            PluginSettingWidth.full,
          ),
        ),
      ),
      logoDataUrl: descriptor['logo_data_url'] as String? ?? '',
    );
  }

  final String id, name, version, description, logoDataUrl;
  final Map<String, String> nameI18n, descriptionI18n;
  final bool enabled, supportsManualRefresh, builtin;
  final bool enabledConfigured;
  final int instanceCount, maxBlocks;
  final UiText defaultTitle;
  final List<String> supportedSurfaces, supportedBindings;
  final WidgetUpdatePolicy updatePolicy;
  final WidgetSize defaultSize;
  final List<PluginSetting> fields;
  final List<WidgetTextInputDefinition> textInputs;

  String localizedName(String languageCode) =>
      resolveLocalizedPluginText(nameI18n, languageCode, name);

  String localizedDescription(String languageCode) =>
      resolveLocalizedPluginText(descriptionI18n, languageCode, description);

  String label(String language) => pluginUiText(defaultTitle, language).isEmpty
      ? localizedName(language)
      : pluginUiText(defaultTitle, language);
}

@immutable
class WidgetInstance {
  const WidgetInstance({
    required this.id,
    required this.pluginId,
    required this.name,
    this.enabled = true,
    this.binding = 'none',
    this.surface = 'in_app',
    this.config = const {},
    this.textSources = const {},
    this.style = const WidgetStyle(),
    this.placement = const WidgetPlacement(),
  });

  factory WidgetInstance.fromJson(Map value) => WidgetInstance(
    id: value['id'] as String,
    pluginId: value['plugin_id'] as String,
    name: value['name'] as String,
    enabled: value['enabled'] != false,
    binding: value['binding'] as String? ?? 'none',
    surface: value['surface'] as String? ?? 'in_app',
    config: Map<String, Object?>.unmodifiable(
      (value['config'] as Map? ?? const {}).cast<String, Object?>(),
    ),
    textSources: Map<String, List<WidgetTextSource>>.unmodifiable({
      for (final entry in (value['text_sources'] as Map? ?? const {}).entries)
        entry.key as String: List<WidgetTextSource>.unmodifiable([
          for (final source in entry.value as List)
            WidgetTextSource.fromJson(source as Map),
        ]),
    }),
    style: WidgetStyle.fromJson(value['style'] as Map? ?? const {}),
    placement: WidgetPlacement.fromJson(value['placement'] as Map? ?? const {}),
  );

  final String id, pluginId, name, binding, surface;
  final bool enabled;
  final Map<String, Object?> config;
  final Map<String, List<WidgetTextSource>> textSources;
  final WidgetStyle style;
  final WidgetPlacement placement;

  WidgetInstance copyWith({
    String? name,
    bool? enabled,
    String? binding,
    String? surface,
    Map<String, Object?>? config,
    Map<String, List<WidgetTextSource>>? textSources,
    WidgetStyle? style,
    WidgetPlacement? placement,
  }) => WidgetInstance(
    id: id,
    pluginId: pluginId,
    name: name ?? this.name,
    enabled: enabled ?? this.enabled,
    binding: binding ?? this.binding,
    surface: surface ?? this.surface,
    config: config == null
        ? this.config
        : Map<String, Object?>.unmodifiable(config),
    style: style ?? this.style,
    textSources: textSources ?? this.textSources,
    placement: placement ?? this.placement,
  );

  Map<String, Object?> toJson() => {
    'id': id,
    'plugin_id': pluginId,
    'name': name,
    'enabled': enabled,
    'binding': binding,
    'surface': surface,
    'config': config,
    'text_sources': {
      for (final entry in textSources.entries)
        entry.key: [for (final source in entry.value) source.toJson()],
    },
    'style': style.toJson(),
    'placement': placement.toJson(),
  };
}

@immutable
class WidgetBlock {
  const WidgetBlock({
    required this.type,
    this.text,
    this.maxLines,
    this.attribution,
    this.label,
    this.value,
  });
  factory WidgetBlock.fromJson(Map value) => WidgetBlock(
    type: value['type'] as String? ?? 'body',
    text: value['text'] as String?,
    maxLines: (value['max_lines'] as num?)?.toInt(),
    attribution: value['attribution'] as String?,
    label: value['label'] as String?,
    value: value['value'] as String?,
  );
  final String type;
  final String? text, attribution, label, value;
  final int? maxLines;

  Map<String, Object?> toJson() => {
    'type': type,
    if (text != null) 'text': text,
    if (maxLines != null) 'max_lines': maxLines,
    if (attribution != null) 'attribution': attribution,
    if (label != null) 'label': label,
    if (value != null) 'value': value,
  };
}

@immutable
class WidgetEmptyState {
  const WidgetEmptyState({required this.title, this.detail});
  factory WidgetEmptyState.fromJson(Map value) => WidgetEmptyState(
    title: value['title'] as String? ?? '',
    detail: value['detail'] as String?,
  );
  final String title;
  final String? detail;

  Map<String, Object?> toJson() => {
    'title': title,
    if (detail != null) 'detail': detail,
  };
}

@immutable
class WidgetContentResult {
  const WidgetContentResult({
    this.blocks = const [],
    this.emptyState,
    this.nextRefreshSeconds,
    this.contentHash = '',
  });
  factory WidgetContentResult.fromBridgeJson(Map value) {
    final result = (value['result'] as Map? ?? const {})
        .cast<String, Object?>();
    return WidgetContentResult(
      blocks: List.unmodifiable(
        (result['blocks'] as List? ?? const []).map(
          (item) => WidgetBlock.fromJson(item as Map),
        ),
      ),
      emptyState: result['empty_state'] is Map
          ? WidgetEmptyState.fromJson(result['empty_state'] as Map)
          : null,
      nextRefreshSeconds: (result['next_refresh_seconds'] as num?)?.toInt(),
      contentHash: value['content_hash'] as String? ?? '',
    );
  }
  final List<WidgetBlock> blocks;
  final WidgetEmptyState? emptyState;
  final int? nextRefreshSeconds;
  final String contentHash;

  Map<String, Object?> toSurfaceJson() => {
    'blocks': [for (final block in blocks) block.toJson()],
    'emptyState': emptyState?.toJson(),
  };
}
