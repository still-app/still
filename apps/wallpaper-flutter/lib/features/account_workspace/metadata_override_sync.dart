import 'dart:convert';

import '../../models/wallpaper_asset.dart';
import '../../services/library_metadata_service.dart';
import '../../services/sync_coordinator.dart';
import '../../services/sync_service.dart';

const _maxMetadataOverridePayloadBytes = 60 * 1024;

/// Projects user-edited image metadata overrides into portable sync entities,
/// stripping any `file:` URI so local paths never leave the device and bounding
/// each entity safely under the 64 KiB cloud payload limit.
List<SyncEntity> buildMetadataOverrideEntities({
  required Iterable<LibraryMetadataDocument> documents,
  required WallpaperAsset? Function(String assetId) lookupAsset,
}) {
  final entities = <SyncEntity>[];
  for (final document in documents) {
    if (document.overrides.isEmpty) continue;
    final safeOverrides = <String, String>{};
    for (final entry in document.overrides.entries) {
      if (entry.value.trim().toLowerCase().startsWith('file:')) continue;
      safeOverrides[entry.key.name] = entry.value;
    }
    if (safeOverrides.isEmpty) continue;
    final contentHash = lookupAsset(document.assetId)?.contentHash;
    final payload = <String, Object?>{
      'assetId': document.assetId,
      if (contentHash != null && contentHash.isNotEmpty)
        'contentHash': contentHash,
      'overrides': safeOverrides,
    };
    if (utf8.encode(jsonEncode(payload)).length >
        _maxMetadataOverridePayloadBytes) {
      // Bound oversized story/description overrides to fit the 64 KiB server cap.
      final trimmed = <String, String>{};
      for (final entry in safeOverrides.entries) {
        final value = entry.value;
        trimmed[entry.key] = value.length > 8192
            ? value.substring(0, 8192)
            : value;
      }
      payload['overrides'] = trimmed;
      if (utf8.encode(jsonEncode(payload)).length >
          _maxMetadataOverridePayloadBytes) {
        continue;
      }
    }
    entities.add(
      SyncEntity(
        type: 'metadata_override',
        id: document.assetId,
        payload: payload,
      ),
    );
  }
  return entities;
}

/// Applies a remote `metadata_override` change to a matching local asset (by
/// `assetId` first, falling back to `contentHash`), stripping any `file:` URI.
/// If the target asset is not yet in the local library, defers the change so
/// the coordinator retries it automatically once the wallpaper arrives.
Future<void> applyRemoteMetadataOverride({
  required RemoteSyncChange change,
  required LibraryMetadataService metadata,
  required WallpaperAsset? Function(String assetId) lookupById,
  required Iterable<WallpaperAsset> assets,
}) async {
  if (!metadata.available) return;
  final payload = change.payload;
  final assetId = (payload?['assetId'] as String?) ?? change.entityId;
  final contentHash = payload?['contentHash'] as String?;
  var target = lookupById(assetId);
  if (target == null && contentHash != null && contentHash.isNotEmpty) {
    target = assets
        .where((asset) => asset.contentHash == contentHash)
        .firstOrNull;
  }
  if (target == null) {
    throw SyncDeferredChangeException(
      'Metadata override target asset is not yet in local library',
    );
  }
  if (change.operation == 'delete') {
    final current = await metadata.read(target);
    if (current.overrides.isNotEmpty) {
      await metadata.clear(target, expectedRevision: current.revision);
    }
    return;
  }
  final rawOverrides = payload?['overrides'];
  if (rawOverrides is! Map) return;
  final patch = <LibraryMetadataField, String?>{};
  for (final field in LibraryMetadataField.values) {
    final raw = rawOverrides[field.name];
    if (raw is String && !raw.trim().toLowerCase().startsWith('file:')) {
      patch[field] = raw;
    } else {
      patch[field] = null;
    }
  }
  final current = await metadata.read(target);
  await metadata.save(target, expectedRevision: current.revision, patch: patch);
}
