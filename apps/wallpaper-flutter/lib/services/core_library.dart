import 'dart:io';
import 'dart:ui' show Color;

import '../models/wallpaper_asset.dart';
import '../models/wallpaper_metadata_sanitizer.dart';

String canonicalLocalPath(String value) {
  final trimmed = value.trim();
  if (trimmed.isEmpty) return '';
  if (!Platform.isWindows) {
    var path = trimmed;
    while (path.length > 1 && path.endsWith('/')) {
      path = path.substring(0, path.length - 1);
    }
    return path;
  }
  var path = trimmed.replaceAll('/', r'\');
  if (path.startsWith(r'\\?\UNC\')) {
    path = r'\\' + path.substring(8);
  } else if (path.startsWith(r'\\?\')) {
    path = path.substring(4);
  }
  while (path.length > 3 && path.endsWith(r'\')) {
    path = path.substring(0, path.length - 1);
  }
  return path.toLowerCase();
}

String localPathKey(String value) => canonicalLocalPath(value);

/// Stable connected groups, including identities linked through another copy.
/// Local/core projection uses ID and path; the feed additionally folds hashes.
List<List<WallpaperAsset>> assetIdentityGroups(
  Iterable<WallpaperAsset> assets, {
  bool includeContentHash = false,
}) {
  final records = assets.toList();
  final parents = List.generate(records.length, (index) => index);
  int root(int index) {
    while (parents[index] != index) {
      parents[index] = parents[parents[index]];
      index = parents[index];
    }
    return index;
  }

  final identities = <String, int>{};
  for (var index = 0; index < records.length; index++) {
    final asset = records[index];
    final path = localPathKey(asset.assetPath);
    final hash = asset.contentHash?.trim().toLowerCase();
    for (final key in [
      'id:${asset.id}',
      if (path.isNotEmpty) 'path:$path',
      if (includeContentHash && hash != null && hash.isNotEmpty) 'hash:$hash',
    ]) {
      final previous = identities.putIfAbsent(key, () => index);
      final left = root(previous), right = root(index);
      if (left != right) {
        parents[left > right ? left : right] = left < right ? left : right;
      }
    }
  }
  final groups = <int, List<WallpaperAsset>>{};
  for (var index = 0; index < records.length; index++) {
    (groups[root(index)] ??= []).add(records[index]);
  }
  return groups.values.toList();
}

WallpaperAsset coreAsset(Map<String, Object?> json, String? pluginName) {
  final path = json['local_path']! as String;
  final pluginId = json['source_plugin_id'] as String?;
  final attribution = json['attribution'] as Map?;
  final metadata = json['metadata'] as Map?;
  final sourceInstanceId = metadata?['source_instance_id'] as String?;
  final bytes = (metadata?['download.bytes'] as num?)?.toInt();
  final width = (json['width']! as num).toInt();
  final height = (json['height']! as num).toInt();
  final rawThumbnailPath = metadata?['thumbnail_path'] as String?;
  final thumbnailPath =
      rawThumbnailPath != null && rawThumbnailPath.trim().isNotEmpty
      ? rawThumbnailPath
      : null;
  final rawTags = json['tags'];
  final tags = rawTags is List
      ? List<String>.unmodifiable(
          rawTags
              .whereType<String>()
              .map((t) => t.trim())
              .where((t) => t.isNotEmpty),
        )
      : const <String>[];
  final location = _parseLocation(metadata?['location']);
  final rawCreatedAt = json['created_at'] as String?;
  final createdAt = rawCreatedAt == null
      ? null
      : DateTime.tryParse(rawCreatedAt);
  final rawTitle = sanitizeWallpaperTitle(
    json['title'] as String?,
    fallback: fallbackSourceTitle(
      path: path,
      pluginId: pluginId,
      sourceLabel: pluginName,
      sourceItemId: json['source_item_id'] as String?,
    ),
  );
  final downloadOriginal = metadata?['download.original'];
  final downloadUrl =
      _nonEmptyString(metadata?['download.direct_url']) ??
      (downloadOriginal is Map
          ? _nonEmptyString(downloadOriginal['url'])
          : null) ??
      _nonEmptyString(metadata?['download.url']);
  final rawDescription = json['description'] as String?;
  final rawAttributionText = attribution?['text'] as String?;
  final sourceItemId = _nonEmptyString(json['source_item_id']);
  return WallpaperAsset(
    id: json['id']! as String,
    title: rawTitle,
    assetPath: path,
    sourceUri: json['source_page_url'] as String? ?? File(path).uri.toString(),
    downloadUrl: downloadUrl,
    source: pluginId == null
        ? WallpaperSource.local
        : WallpaperSource(pluginId, pluginName ?? pluginId),
    sourcePluginId: pluginId,
    sourceItemId: sourceItemId,
    sourceInstanceId: sourceInstanceId,
    sourceInstanceIds: [
      if (sourceInstanceId != null && sourceInstanceId.isNotEmpty)
        sourceInstanceId,
    ],
    contentHash: json['content_hash'] as String?,
    sourceDetail: pluginName ?? 'localLibrary',
    width: width,
    height: height,
    fileSize: bytes == null ? '' : WallpaperAsset.formatFileSize(bytes),
    author: attribution?['author'] as String? ?? '',
    license: attribution?['license'] as String? ?? '',
    description: sanitizeWallpaperDescription(rawDescription, title: rawTitle),
    attributionText: rawAttributionText,
    tags: tags,
    location: location,
    createdAt: createdAt,
    palette: _parsePalette(metadata?['palette']),
    thumbnailPath: thumbnailPath,
    tileAspectRatio: height == 0
        ? 1.4
        : (width / height).clamp(.72, 1.9).toDouble(),
    isPreview: metadata?['download.is_preview'] == true,
    detailResolved: metadata?['detail.resolved'] == true,
  );
}

String? _parseLocation(Object? raw) {
  if (raw is! Map) return null;
  final parts = <String>[
    for (final key in const ['name', 'city', 'region', 'country'])
      if (raw[key] case final String value when value.trim().isNotEmpty)
        value.trim(),
  ];
  if (parts.isEmpty) return null;
  return parts.toSet().join(', ');
}

List<Color> _parsePalette(Object? raw) {
  if (raw is! List) return const [];
  final colors = <Color>[];
  for (final entry in raw) {
    if (entry is int) {
      colors.add(Color(entry));
    } else if (entry is String) {
      final hex = entry.trim().replaceFirst('#', '');
      if (hex.length == 6 || hex.length == 8) {
        final value = int.tryParse(hex.length == 6 ? 'FF$hex' : hex, radix: 16);
        if (value != null) colors.add(Color(value));
      }
    }
  }
  return colors;
}

String? _nonEmptyString(Object? raw) {
  if (raw is! String) return null;
  final trimmed = raw.trim();
  return trimmed.isEmpty ? null : trimmed;
}
