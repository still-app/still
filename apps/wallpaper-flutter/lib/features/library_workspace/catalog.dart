import '../../models/wallpaper_asset.dart';
import '../../services/library_metadata_service.dart';
import '../../services/library_projection.dart';

class LibraryCatalogSnapshot {
  LibraryCatalogSnapshot(
    Iterable<WallpaperAsset> assets, {
    Iterable<String> remoteOnlyIds = const [],
  }) : assets = List.unmodifiable(assets),
       byId = Map.unmodifiable({for (final asset in assets) asset.id: asset}),
       remoteOnlyIds = Set.unmodifiable(remoteOnlyIds);
  final List<WallpaperAsset> assets;
  final Map<String, WallpaperAsset> byId;
  final Set<String> remoteOnlyIds;
}

/// Raw scan inputs and core records are retained independently of the rendered
/// projection. A metadata edit can never become tomorrow's source original.
class LibraryCatalog {
  LibraryCatalog({
    required this.metadata,
    Iterable<WallpaperAsset> initialAssets = const [],
  }) : _seeds = initialAssets.toList();
  final LibraryMetadataService metadata;
  final List<WallpaperAsset> _seeds;
  List<WallpaperAsset> _local = [];
  List<Map<String, Object?>> _core = [];
  List<Map<String, Object?>>? _memberships;
  Map<String, String> _sourceLabels = {};
  Set<String> _invalidThumbnails = {};
  LibraryCatalogSnapshot snapshot = LibraryCatalogSnapshot(const []);

  void replaceLocal(Iterable<WallpaperAsset> assets) {
    final next = assets.toList();
    final ids = {
      ..._local.map((asset) => asset.id),
      ...next.map((asset) => asset.id),
    };
    _seeds.removeWhere((asset) => ids.contains(asset.id));
    _local = next;
    _invalidThumbnails.removeAll(
      next.map((asset) => asset.thumbnailPath).whereType<String>(),
    );
  }

  void replaceCore(
    List<Map<String, Object?>> records,
    List<Map<String, Object?>>? memberships,
  ) {
    _core = records;
    _memberships = memberships;
  }

  void setSourceLabels(Iterable<WallpaperSource> sources) {
    _sourceLabels = {for (final source in sources) source.name: source.label};
  }

  void invalidateThumbnails(Set<String> paths) =>
      _invalidThumbnails.addAll(paths);

  LibraryCatalogSnapshot project(Set<String> favorites) {
    final local = [..._seeds, ..._local];
    // The service receives actual scan text first, then authoritative core text
    // for overlaps. Later metadata-only repaints always begin from these inputs.
    metadata.projectOriginals(local);
    final documents = {
      for (final id in {
        ...local.map((asset) => asset.id),
        ..._core.map((row) => row['id'] as String),
      })
        if (metadata.document(id) case final document?) id: document,
    };
    final projection = LibraryProjection.project(
      localAssets: local,
      coreRecords: _core,
      sourceLabels: _sourceLabels,
      sourceMemberships: _memberships,
      metadataDocuments: documents,
      projectOriginal: metadata.projectOriginal,
    );
    snapshot = LibraryCatalogSnapshot([
      for (final asset in projection.assets)
        asset.copyWith(
          favorite: favorites.contains(asset.id),
          clearThumbnail: _invalidThumbnails.contains(asset.thumbnailPath),
        ),
    ], remoteOnlyIds: projection.coreAssetIds);
    return snapshot;
  }
}
