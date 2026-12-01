import 'dart:typed_data';

import '../../models/content_policy.dart';
import '../../models/image_processor.dart';
import '../../models/plugin_catalog_entry.dart';
import '../../models/plugin_ui.dart';
import '../../models/source_plugin.dart';
import '../../models/story_translation.dart';
import '../../models/widget_plugin.dart';

/// One identity across installed capabilities and subscribed catalogs. Category
/// determines the adapter, never card prominence, navigation or recommendation.
class PluginCenterEntry {
  PluginCenterEntry({
    required this.id,
    required this.name,
    required this.version,
    this.description = '',
    this.nameI18n = const {},
    this.descriptionI18n = const {},
    this.builtin = false,
    this.logo,
    this.source,
    this.processor,
    this.policy,
    this.text,
    this.widget,
    this.nativeUi,
    this.catalog,
    this.descriptor,
  });
  final String id, name, version, description;
  final Map<String, String> nameI18n, descriptionI18n;
  final bool builtin;
  final Uint8List? logo;
  final SourcePlugin? source;
  final ImageProcessorPlugin? processor;
  final ContentPolicyPlugin? policy;
  final StoryTranslationPlugin? text;
  final WidgetPluginDescriptor? widget;
  final PluginUiEntry? nativeUi;
  final Map<String, Object?>? descriptor;
  final PluginCatalogEntry? catalog;
  bool get installed =>
      source != null ||
      processor != null ||
      policy != null ||
      text != null ||
      widget != null ||
      nativeUi != null ||
      descriptor != null;

  bool get canUninstall => installed && !builtin;

  String localizedName(String languageCode) =>
      resolveLocalizedPluginText(nameI18n, languageCode, name);

  String localizedDescription(String languageCode) =>
      resolveLocalizedPluginText(descriptionI18n, languageCode, description);

  bool matches(String query) {
    final needle = query.trim().toLowerCase();
    if (needle.isEmpty) return true;
    final haystack = [
      name,
      description,
      id,
      catalog?.name ?? '',
      catalog?.description ?? '',
      ...nameI18n.values,
      ...descriptionI18n.values,
    ].join(' ').toLowerCase();
    return haystack.contains(needle);
  }
}

Map<String, String> _mergeI18n(Iterable<Map<String, String>> maps) {
  final merged = <String, String>{};
  for (final map in maps) {
    for (final item in map.entries) {
      merged.putIfAbsent(item.key, () => item.value);
    }
  }
  return merged.isEmpty ? const {} : Map<String, String>.unmodifiable(merged);
}

String _firstNonEmpty(Iterable<String?> values) {
  for (final value in values) {
    if (value != null && value.trim().isNotEmpty) return value.trim();
  }
  return '';
}

List<PluginCenterEntry> collectPluginCenterEntries({
  List<SourcePlugin> sources = const [],
  List<ImageProcessorPlugin> processors = const [],
  List<ContentPolicyPlugin> policies = const [],
  List<StoryTranslationPlugin> texts = const [],
  List<WidgetPluginDescriptor> widgets = const [],
  List<PluginUiEntry> nativeUi = const [],
  List<PluginCatalogEntry> catalog = const [],
  List<Map<String, Object?>> descriptors = const [],
  bool includeBuiltin = false,
}) {
  final sourceById = {for (final value in sources) value.id: value};
  final processorById = {for (final value in processors) value.id: value};
  final policyById = {for (final value in policies) value.id: value};
  final textById = {for (final value in texts) value.id: value};
  final widgetById = {for (final value in widgets) value.id: value};
  final uiById = {for (final value in nativeUi) value.id: value};
  final availableById = {for (final value in catalog) value.id: value};
  final descriptorById = {
    for (final value in descriptors)
      (value['manifest'] as Map)['id'] as String: value,
  };
  final ids = {
    ...sourceById.keys,
    ...processorById.keys,
    ...policyById.keys,
    ...textById.keys,
    ...widgetById.keys,
    ...uiById.keys,
    ...availableById.keys,
    ...descriptorById.keys,
  };
  final entries = <PluginCenterEntry>[];
  for (final id in ids) {
    final source = sourceById[id];
    final processor = processorById[id];
    final policy = policyById[id];
    final text = textById[id];
    final widget = widgetById[id];
    final ui = uiById[id];
    final available = availableById[id];
    final descriptor = descriptorById[id];
    final manifest =
        (descriptor?['manifest'] ?? ui?.descriptor['manifest']) as Map?;
    final isBuiltin =
        manifest?['builtin'] == true ||
        source?.builtin == true ||
        processor?.builtin == true ||
        policy?.builtin == true ||
        text?.builtin == true ||
        widget?.builtin == true ||
        ui?.builtin == true ||
        available?.builtin == true;
    if (!includeBuiltin && isBuiltin) continue;
    final logo =
        (source?.logoBytes.isNotEmpty == true ? source!.logoBytes : null) ??
        decodePluginLogoDataUrl(descriptor?['logo_data_url']) ??
        decodePluginLogoDataUrl(ui?.descriptor['logo_data_url']) ??
        decodePluginLogoDataUrl(widget?.logoDataUrl) ??
        available?.logoBytes;
    final manifestNameI18n = parsePluginI18nMap(
      manifest?['name_i18n'],
      maxLength: 160,
    );
    final manifestDescriptionI18n = parsePluginI18nMap(
      manifest?['description_i18n'],
      maxLength: 1000,
    );
    final nameI18n = _mergeI18n([
      manifestNameI18n,
      if (source != null) source.nameI18n,
      if (ui != null) ui.nameI18n,
      if (processor != null) processor.nameI18n,
      if (policy != null) policy.nameI18n,
      if (text != null) text.nameI18n,
      if (widget != null) widget.nameI18n,
      if (available != null) available.nameI18n,
    ]);
    final descriptionI18n = _mergeI18n([
      manifestDescriptionI18n,
      if (source != null) source.descriptionI18n,
      if (ui != null) ui.descriptionI18n,
      if (processor != null) processor.descriptionI18n,
      if (policy != null) policy.descriptionI18n,
      if (text != null) text.descriptionI18n,
      if (widget != null) widget.descriptionI18n,
      if (available != null) available.descriptionI18n,
    ]);
    entries.add(
      PluginCenterEntry(
        id: id,
        name:
            manifest?['name'] as String? ??
            source?.name ??
            ui?.name ??
            processor?.name ??
            policy?.name ??
            text?.name ??
            widget?.name ??
            available!.name,
        version:
            manifest?['version'] as String? ??
            source?.version ??
            ui?.version ??
            processor?.version ??
            policy?.version ??
            text?.version ??
            widget?.version ??
            available!.version,
        description: _firstNonEmpty([
          source?.description,
          manifest?['description'] as String?,
          processor?.description,
          policy?.description,
          text?.description,
          widget?.description,
          ui?.description,
          available?.description,
        ]),
        nameI18n: nameI18n,
        descriptionI18n: descriptionI18n,
        builtin: isBuiltin,
        logo: logo,
        source: source,
        processor: processor,
        policy: policy,
        text: text,
        widget: widget,
        nativeUi: ui,
        catalog: available,
        descriptor: descriptor,
      ),
    );
  }
  entries.sort((a, b) {
    final name = a.name.toLowerCase().compareTo(b.name.toLowerCase());
    return name == 0 ? a.id.compareTo(b.id) : name;
  });
  return entries;
}
