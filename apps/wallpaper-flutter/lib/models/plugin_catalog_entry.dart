import 'dart:convert';

import 'package:flutter/foundation.dart';

final RegExp pluginI18nFilePattern = RegExp(
  r'^i18n/[a-z]{2,3}(?:-[A-Za-z0-9]{2,8})?\.json$',
);
const int maxPluginI18nFiles = 32;
const int maxPluginI18nBytes = 64 * 1024;

const _pngDataUrlPrefix = 'data:image/png;base64,';
const _maxLogoDataUrlLength = 512 * 1024;

List<String> bcp47FallbackChain(String languageCode) {
  final normalized = languageCode.trim().toLowerCase().replaceAll('_', '-');
  if (normalized.isEmpty) return const [];
  final parts = normalized.split('-').where((part) => part.isNotEmpty).toList();
  final candidates = <String>[];
  void add(String tag) {
    if (tag.isNotEmpty && !candidates.contains(tag)) candidates.add(tag);
  }

  for (var len = parts.length; len >= 1; len--) {
    final tag = parts.sublist(0, len).join('-');
    add(tag);
    if (len == 2 &&
        parts[0] == 'zh' &&
        const {'tw', 'hk', 'mo', 'hant'}.contains(parts[1])) {
      add('zh-hant');
    }
  }
  return candidates;
}

Map<String, String> parsePluginI18nMap(Object? raw, {int maxLength = 1000}) {
  if (raw is! Map) return const {};
  final result = <String, String>{};
  for (final entry in raw.entries) {
    final key = entry.key;
    final value = entry.value;
    if (key is! String || value is! String) continue;
    final normalizedKey = key.trim().toLowerCase().replaceAll('_', '-');
    final trimmed = value.trim();
    if (normalizedKey.isEmpty || trimmed.isEmpty) continue;
    result[normalizedKey] = trimmed.substring(
      0,
      trimmed.length.clamp(0, maxLength),
    );
  }
  return result.isEmpty ? const {} : Map<String, String>.unmodifiable(result);
}

String resolveLocalizedPluginText(
  Map<String, String> localized,
  String languageCode,
  String fallback,
) {
  if (localized.isEmpty) return fallback;
  for (final candidate in bcp47FallbackChain(languageCode)) {
    final match = localized[candidate];
    if (match != null && match.isNotEmpty) return match;
  }
  final english = localized['en'];
  if (english != null && english.isNotEmpty) return english;
  return fallback.isNotEmpty ? fallback : (localized.values.firstOrNull ?? '');
}

Uint8List? decodePluginLogoDataUrl(Object? raw) {
  if (raw is! String ||
      !raw.startsWith(_pngDataUrlPrefix) ||
      raw.length > _maxLogoDataUrlLength) {
    return null;
  }
  try {
    final bytes = base64Decode(raw.substring(_pngDataUrlPrefix.length));
    if (bytes.length < 24 ||
        !listEquals(bytes.sublist(0, 8), const [
          137,
          80,
          78,
          71,
          13,
          10,
          26,
          10,
        ])) {
      return null;
    }
    return bytes;
  } catch (_) {
    return null;
  }
}

/// A channel selection, including the exact package checksums the user saw.
@immutable
class PluginCatalogEntry {
  const PluginCatalogEntry({
    required this.id,
    required this.name,
    required this.version,
    required this.kind,
    required this.files,
    this.description = '',
    this.nameI18n = const {},
    this.descriptionI18n = const {},
    this.logoDataUrl = '',
    this.builtin = false,
    this.bundled = false,
    this.channel,
  });

  final String id;
  final String name;
  final String description;
  final Map<String, String> nameI18n;
  final Map<String, String> descriptionI18n;
  final String logoDataUrl;
  final bool builtin;
  final bool bundled;
  final String version;
  final String kind;
  final Map<String, String> files;

  /// Null means the packages shipped beside the application, available offline.
  final String? channel;

  Uint8List? get logoBytes => decodePluginLogoDataUrl(logoDataUrl);

  String localizedName(String languageCode) =>
      resolveLocalizedPluginText(nameI18n, languageCode, name);

  String localizedDescription(String languageCode) =>
      resolveLocalizedPluginText(descriptionI18n, languageCode, description);

  /// Enriches a catalog entry from an older remote channel with fallback
  /// icons, descriptions, localization tables, and built-in markers from a
  /// secondary catalog (such as the bundled offline catalog).
  PluginCatalogEntry withFallbackPresentation(PluginCatalogEntry fallback) {
    final mergedNameI18n = fallback.nameI18n.isEmpty
        ? nameI18n
        : Map<String, String>.unmodifiable({...fallback.nameI18n, ...nameI18n});
    final mergedDescriptionI18n = fallback.descriptionI18n.isEmpty
        ? descriptionI18n
        : Map<String, String>.unmodifiable({
            ...fallback.descriptionI18n,
            ...descriptionI18n,
          });
    return PluginCatalogEntry(
      id: id,
      name: name,
      version: version,
      kind: kind,
      files: files,
      description: description.isNotEmpty ? description : fallback.description,
      nameI18n: mergedNameI18n,
      descriptionI18n: mergedDescriptionI18n,
      logoDataUrl: logoDataUrl.isNotEmpty ? logoDataUrl : fallback.logoDataUrl,
      builtin: builtin || fallback.builtin,
      bundled: bundled,
      channel: channel,
    );
  }

  factory PluginCatalogEntry.fromJson(
    Map entry, {
    String? channel,
    bool bundled = false,
  }) {
    final id = entry['id'];
    final version = entry['version'];
    if (id is! String ||
        id.length > 128 ||
        !RegExp(r'^[a-z][a-z0-9]*(?:[.-][a-z0-9]+)+$').hasMatch(id) ||
        version is! String ||
        !RegExp(r'^(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$')
            .hasMatch(version)) {
      throw const FormatException('Invalid plugin identity or version');
    }
    final rawFiles = entry['files'] as Map;
    final files = <String, String>{};
    for (final filename in [
      'plugin.toml',
      'plugin.wasm',
      'logo.png',
      'README.md',
    ]) {
      final checksum = rawFiles[filename];
      if (checksum is! String ||
          !RegExp(r'^[a-f0-9]{64}$').hasMatch(checksum)) {
        throw const FormatException('Missing package checksum');
      }
      files[filename] = checksum;
    }
    var i18nCount = 0;
    for (final item in rawFiles.entries) {
      final key = item.key;
      final checksum = item.value;
      if (key is! String || !pluginI18nFilePattern.hasMatch(key)) continue;
      if (i18nCount >= maxPluginI18nFiles) {
        throw const FormatException('Too many plugin i18n files');
      }
      if (checksum is! String ||
          !RegExp(r'^[a-f0-9]{64}$').hasMatch(checksum)) {
        throw const FormatException('Invalid i18n file checksum');
      }
      files[key] = checksum;
      i18nCount++;
    }
    final kind = entry['kind'] ?? 'source';
    if (!const {
      'source',
      'image_processor',
      'content_policy',
      'text_processor',
      'utility',
      'widget',
    }.contains(kind)) {
      throw const FormatException('Unsupported plugin category');
    }
    final name = entry['name'];
    final rawDescription = entry['description'];
    final description =
        rawDescription is String && rawDescription.trim().isNotEmpty
        ? rawDescription.trim().substring(
            0,
            rawDescription.trim().length.clamp(0, 1000),
          )
        : '';
    final rawLogo = entry['logo_data_url'];
    final logoDataUrl =
        rawLogo is String &&
            rawLogo.startsWith(_pngDataUrlPrefix) &&
            rawLogo.length <= _maxLogoDataUrlLength
        ? rawLogo
        : '';
    return PluginCatalogEntry(
      id: id,
      version: version,
      name: name is String && name.trim().isNotEmpty
          ? name.trim().substring(0, name.trim().length.clamp(0, 160))
          : id,
      description: description,
      nameI18n: parsePluginI18nMap(entry['name_i18n'], maxLength: 160),
      descriptionI18n: parsePluginI18nMap(
        entry['description_i18n'],
        maxLength: 1000,
      ),
      logoDataUrl: logoDataUrl,
      builtin: entry['builtin'] == true,
      bundled: bundled,
      kind: kind as String,
      files: Map.unmodifiable(files),
      channel: channel,
    );
  }
}
