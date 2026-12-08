import 'dart:ui' show Color;

import '../models/library_metadata.dart';
import '../models/wallpaper_asset.dart';
import 'core_library.dart';

/// A view of local and core records. Physical/core identities and source text
/// stay authoritative; local rendering state and explicit edits are overlays.
final class LibraryProjection {
  LibraryProjection._(
    Iterable<WallpaperAsset> assets,
    Iterable<String> coreAssetIds,
  ) : assets = List.unmodifiable(assets),
      coreAssetIds = Set.unmodifiable(coreAssetIds);

  final List<WallpaperAsset> assets;
  final Set<String> coreAssetIds;

  static LibraryProjection project({
    required Iterable<WallpaperAsset> localAssets,
    required Iterable<Map<String, Object?>> coreRecords,
    required Map<String, String> sourceLabels,
    Iterable<Map<String, Object?>>? sourceMemberships,
    Map<String, LibraryMetadataDocument> metadataDocuments = const {},
    WallpaperAsset Function(WallpaperAsset)? projectOriginal,
  }) {
    final core = [
      for (final record in coreRecords)
        coreAsset(record, sourceLabels[record['source_plugin_id']]),
    ];
    final authoritative = core.toSet();
    final memberships = <String, Set<String>>{};
    if (sourceMemberships != null) {
      for (final row in sourceMemberships) {
        final assetId = row['assetId'], instanceId = row['sourceInstanceId'];
        if (assetId is! String || instanceId is! String || instanceId.isEmpty) {
          throw const FormatException('Invalid source membership');
        }
        (memberships[assetId] ??= {}).add(instanceId);
      }
    }
    final assets = <WallpaperAsset>[];
    final coreIds = <String>{};
    for (final group in assetIdentityGroups([...core, ...localAssets])) {
      final original = group.first;
      final isCore = authoritative.contains(original);
      final local = group
          .where((asset) => !authoritative.contains(asset))
          .toList();
      final ids = <String>{};
      for (final asset in group) {
        if (sourceMemberships == null) {
          ids.addAll([
            if (asset.sourceInstanceId case final id? when id.isNotEmpty) id,
            ...asset.sourceInstanceIds.where((id) => id.isNotEmpty),
          ]);
        } else {
          ids.addAll(memberships[asset.id] ?? const {});
        }
      }
      final orderedIds = List<String>.unmodifiable(ids.toList()..sort());
      final primary = ids.contains(original.sourceInstanceId)
          ? original.sourceInstanceId
          : orderedIds.firstOrNull;
      final identity = local.firstOrNull?.id ?? original.id;
      final mergedPalette = original.palette.isNotEmpty
          ? original.palette
          : local
                .map((asset) => asset.palette)
                .firstWhere(
                  (palette) => palette.isNotEmpty,
                  orElse: () => const [],
                );
      var asset = _withIdentity(original, identity, palette: mergedPalette)
          .copyWith(
            sourceInstanceId: primary,
            clearSourceInstance: primary == null,
            sourceInstanceIds: orderedIds,
            thumbnailPath:
                local
                    .map((asset) => asset.thumbnailPath)
                    .whereType<String>()
                    .firstOrNull ??
                original.thumbnailPath,
            favorite: group.any((asset) => asset.favorite),
          );
      if (isCore) {
        if (local.isEmpty) coreIds.add(asset.id);
        // Register only actual source text, never a local edited projection.
        asset = projectOriginal?.call(asset) ?? asset;
      }
      final overrides = <LibraryMetadataField, String>{};
      for (final duplicate in group) {
        for (final entry
            in metadataDocuments[duplicate.id]?.overrides.entries ??
                const <MapEntry<LibraryMetadataField, String>>[]) {
          overrides.putIfAbsent(entry.key, () => entry.value);
        }
      }
      overrides.addAll(metadataDocuments[asset.id]?.overrides ?? const {});
      if (overrides.isNotEmpty) {
        asset = LibraryMetadataValues({
          ...LibraryMetadataValues.fromAsset(asset).toMap(),
          ...overrides,
        }).applyTo(asset);
      }
      assets.add(asset);
    }
    return LibraryProjection._(assets, coreIds);
  }
}

/// Preserve the scanned local identity used by editing, favorites and history,
/// while taking physical attributes and source text from the core record.
WallpaperAsset _withIdentity(
  WallpaperAsset asset,
  String id, {
  List<Color>? palette,
}) {
  final resolvedPalette = palette ?? asset.palette;
  if (asset.id == id && identical(resolvedPalette, asset.palette)) {
    return asset;
  }
  return WallpaperAsset(
    id: id,
    title: asset.title,
    assetPath: asset.assetPath,
    sourceUri: asset.sourceUri,
    downloadUrl: asset.downloadUrl,
    source: asset.source,
    sourcePluginId: asset.sourcePluginId,
    sourceInstanceId: asset.sourceInstanceId,
    sourceInstanceIds: asset.sourceInstanceIds,
    contentHash: asset.contentHash,
    sourceDetail: asset.sourceDetail,
    width: asset.width,
    height: asset.height,
    fileSize: asset.fileSize,
    author: asset.author,
    license: asset.license,
    description: asset.description,
    attributionText: asset.attributionText,
    tags: asset.tags,
    location: asset.location,
    createdAt: asset.createdAt,
    palette: resolvedPalette,
    thumbnailPath: asset.thumbnailPath,
    tileAspectRatio: asset.tileAspectRatio,
    favorite: asset.favorite,
    isPreview: asset.isPreview,
  );
}
