import 'dart:ui' show Color;

import 'package:flutter/foundation.dart';

@immutable
class WallpaperSource {
  const WallpaperSource(this.name, this.label);

  static const local = WallpaperSource('local', 'Local');

  final String name;
  final String label;

  @override
  bool operator ==(Object other) =>
      other is WallpaperSource && other.name == name;
  @override
  int get hashCode => name.hashCode;
}

@immutable
class WallpaperAsset {
  const WallpaperAsset({
    required this.id,
    required this.title,
    required this.assetPath,
    required this.sourceUri,
    this.downloadUrl,
    required this.source,
    required this.sourceDetail,
    required this.width,
    required this.height,
    required this.fileSize,
    required this.author,
    required this.license,
    required this.palette,
    this.thumbnailPath,
    this.sourcePluginId,
    this.sourceItemId,
    this.sourceInstanceId,
    this.sourceInstanceIds = const [],
    this.contentHash,
    this.description,
    this.attributionText,
    this.tags = const [],
    this.location,
    this.createdAt,
    this.tileAspectRatio = 1.4,
    this.favorite = false,
    this.isPreview = false,
    this.detailResolved = false,
  });

  final String id;
  final String title;
  final String assetPath;
  final String sourceUri;
  final String? downloadUrl;
  final WallpaperSource source;
  final String? sourcePluginId;
  final String? sourceItemId;
  final String? sourceInstanceId;
  final List<String> sourceInstanceIds;
  final String? contentHash;
  final String sourceDetail;
  final int width;
  final int height;
  final String fileSize;
  final String author;
  final String license;
  final String? description;
  final String? attributionText;
  final List<String> tags;
  final String? location;
  final DateTime? createdAt;
  final List<Color> palette;
  final String? thumbnailPath;
  final double tileAspectRatio;
  final bool favorite;
  final bool isPreview;
  final bool detailResolved;

  String get resolution => '$width × $height';
  double get aspectRatio => height <= 0 ? 1.0 : width / height;

  static String formatFileSize(int bytes) {
    const megabyte = 1024 * 1024;
    if (bytes >= megabyte) return '${(bytes / megabyte).toStringAsFixed(1)} MB';
    return '${(bytes / 1024).toStringAsFixed(0)} KB';
  }

  WallpaperAsset copyWith({
    bool? favorite,
    List<String>? sourceInstanceIds,
    String? sourceInstanceId,
    bool clearSourceInstance = false,
    String? thumbnailPath,
    bool clearThumbnail = false,
    String? title,
    String? sourceUri,
    String? downloadUrl,
    String? author,
    String? license,
    String? description,
    bool clearDescription = false,
    String? attributionText,
    bool clearAttributionText = false,
    List<String>? tags,
    String? location,
    DateTime? createdAt,
    bool? isPreview,
    bool? detailResolved,
  }) {
    return WallpaperAsset(
      id: id,
      title: title ?? this.title,
      assetPath: assetPath,
      sourceUri: sourceUri ?? this.sourceUri,
      downloadUrl: downloadUrl ?? this.downloadUrl,
      source: source,
      sourcePluginId: sourcePluginId,
      sourceItemId: sourceItemId,
      sourceInstanceId: clearSourceInstance
          ? null
          : sourceInstanceId ?? this.sourceInstanceId,
      sourceInstanceIds: sourceInstanceIds ?? this.sourceInstanceIds,
      contentHash: contentHash,
      sourceDetail: sourceDetail,
      width: width,
      height: height,
      fileSize: fileSize,
      author: author ?? this.author,
      license: license ?? this.license,
      description: clearDescription ? null : description ?? this.description,
      attributionText: clearAttributionText
          ? null
          : attributionText ?? this.attributionText,
      tags: tags ?? this.tags,
      location: location ?? this.location,
      createdAt: createdAt ?? this.createdAt,
      palette: palette,
      thumbnailPath: clearThumbnail
          ? null
          : thumbnailPath ?? this.thumbnailPath,
      tileAspectRatio: tileAspectRatio,
      favorite: favorite ?? this.favorite,
      isPreview: isPreview ?? this.isPreview,
      detailResolved: detailResolved ?? this.detailResolved,
    );
  }
}

enum AppSection {
  library,
  localLibrary,
  favorites,
  history,
  rotation,
  displays,
  sources,
  plugins,
  accountSync,
  settings,
}
