import '../models/library_metadata.dart';
import '../models/wallpaper_asset.dart';
import 'core_bridge.dart';

abstract interface class LibraryMetadataRepository {
  bool get available;
  Future<List<LibraryMetadataDocument>> load();
  Future<LibraryMetadataDocument> read(WallpaperAsset asset);
  Future<LibraryMetadataDocument> save(
    WallpaperAsset asset, {
    required String expectedRevision,
    required Map<LibraryMetadataField, String?> patch,
  });
  Future<LibraryMetadataDocument> clear(
    WallpaperAsset asset, {
    required String expectedRevision,
  });
}

/// All metadata writes use the existing native profile session and database.
/// Offline clients have no JSON side channel that could become a second store.
class CoreLibraryMetadataRepository implements LibraryMetadataRepository {
  CoreLibraryMetadataRepository(this.bridge);
  final CoreBridge bridge;
  @override
  bool get available => bridge.available;

  Future<Object?> _request(
    String command, [
    Map<String, Object?> values = const {},
  ]) async {
    if (!available)
      throw const CoreBridgeUnavailableException(
        'The core is required to edit image metadata',
      );
    try {
      return await bridge.request('library_metadata', {
        'command': command,
        ...values,
      });
    } on Object catch (error) {
      if (error.toString().contains('metadata_conflict:')) {
        throw LibraryMetadataConflictException(error);
      }
      rethrow;
    }
  }

  Map<String, Object?> _identity(WallpaperAsset asset) => {
    'asset_id': asset.id,
    'path': asset.assetPath,
  };

  @override
  Future<List<LibraryMetadataDocument>> load() async {
    final value = await _request('list');
    if (value is! List)
      throw const FormatException('Invalid library metadata list');
    return value
        .map((row) => LibraryMetadataDocument.fromJson(row as Map))
        .toList();
  }

  @override
  Future<LibraryMetadataDocument> read(WallpaperAsset asset) async =>
      LibraryMetadataDocument.fromJson(
        await _request('read', _identity(asset)) as Map,
      );

  @override
  Future<LibraryMetadataDocument> save(
    WallpaperAsset asset, {
    required String expectedRevision,
    required Map<LibraryMetadataField, String?> patch,
  }) async => LibraryMetadataDocument.fromJson(
    await _request('save', {
      ..._identity(asset),
      'expected_revision': expectedRevision,
      'patch': {for (final entry in patch.entries) entry.key.name: entry.value},
    }) as Map,
  );

  @override
  Future<LibraryMetadataDocument> clear(
    WallpaperAsset asset, {
    required String expectedRevision,
  }) async => LibraryMetadataDocument.fromJson(
    await _request('clear', {
      ..._identity(asset),
      'expected_revision': expectedRevision,
    }) as Map,
  );
}
