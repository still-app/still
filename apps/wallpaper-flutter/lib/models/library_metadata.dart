import 'dart:io';

import 'package:flutter/foundation.dart';

import 'wallpaper_asset.dart';
import 'wallpaper_metadata_sanitizer.dart';

enum LibraryMetadataField {
  title,
  description,
  author,
  license,
  sourceUri,
  attributionText,
}

@immutable
class LibraryMetadataValues {
  LibraryMetadataValues(Map<LibraryMetadataField, String?> values)
    : _values = Map.unmodifiable(values);

  factory LibraryMetadataValues.fromJson(Map value) => LibraryMetadataValues({
    for (final field in LibraryMetadataField.values)
      field: value[field.name] as String?,
  });

  factory LibraryMetadataValues.fromAsset(WallpaperAsset asset) =>
      LibraryMetadataValues({
        LibraryMetadataField.title: asset.title,
        LibraryMetadataField.description: asset.description,
        LibraryMetadataField.author: asset.author,
        LibraryMetadataField.license: asset.license,
        LibraryMetadataField.sourceUri: asset.sourceUri,
        LibraryMetadataField.attributionText: asset.attributionText,
      });

  final Map<LibraryMetadataField, String?> _values;
  String? operator [](LibraryMetadataField field) => _values[field];
  Map<LibraryMetadataField, String?> toMap() => _values;

  /// Only text is projected; rendering state and physical identity stay on
  /// the caller's current asset.
  WallpaperAsset applyTo(WallpaperAsset asset) {
    final description = this[LibraryMetadataField.description];
    final attribution = this[LibraryMetadataField.attributionText];
    return asset.copyWith(
      title:
          this[LibraryMetadataField.title] ??
          fallbackFilenameFromPath(asset.assetPath),
      sourceUri:
          this[LibraryMetadataField.sourceUri] ??
          File(asset.assetPath).uri.toString(),
      author: this[LibraryMetadataField.author] ?? '',
      license: this[LibraryMetadataField.license] ?? '',
      description: description,
      clearDescription: description == null,
      attributionText: attribution,
      clearAttributionText: attribution == null,
    );
  }
}

@immutable
class LibraryMetadataDocument {
  LibraryMetadataDocument({
    required this.assetId,
    required this.revision,
    required this.original,
    required Map<LibraryMetadataField, String> overrides,
  }) : overrides = Map.unmodifiable(overrides);

  factory LibraryMetadataDocument.fromJson(Map value) {
    final overrides = value['overrides'] as Map;
    return LibraryMetadataDocument(
      assetId: value['assetId'] as String,
      revision: value['revision'] as String,
      original: LibraryMetadataValues.fromJson(value['original'] as Map),
      overrides: {
        for (final field in LibraryMetadataField.values)
          if (overrides.containsKey(field.name))
            field: overrides[field.name] as String,
      },
    );
  }

  final String assetId, revision;
  final LibraryMetadataValues original;
  final Map<LibraryMetadataField, String> overrides;

  String? value(LibraryMetadataField field) =>
      overrides[field] ?? original[field];
  LibraryMetadataValues get effective => LibraryMetadataValues({
    for (final field in LibraryMetadataField.values) field: value(field),
  });

  /// Physical identity, dimensions, provenance and rendering state belong to
  /// the current asset. Only the six supported text fields are projected.
  WallpaperAsset applyTo(WallpaperAsset asset) {
    if (asset.id != assetId)
      throw ArgumentError('Metadata belongs to another image');
    return effective.applyTo(asset);
  }
}

class LibraryMetadataConflictException implements Exception {
  const LibraryMetadataConflictException(this.cause);
  final Object cause;
  @override
  String toString() => cause.toString();
}
