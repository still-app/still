import 'dart:io';

import '../../models/source_instance.dart';
import '../../models/wallpaper_asset.dart';
import '../../platform/portable_paths.dart';
import '../../services/core_bridge.dart';
import 'media_io.dart';
import 'models.dart';

/// Pulls missing source-feed assets from paired LAN peers with full SHA-256
/// and image-magic verification before falling back to upstream plugins.
class PeerFeedHydrator {
  PeerFeedHydrator({
    required this.paths,
    required this.bridge,
    required this.listLocalAssets,
    required this.onlinePeers,
    required this.requestFeedManifest,
    required this.downloadPeerBlob,
    this.maxItemsPerRun = 12,
  });

  final PortablePaths paths;
  final CoreBridge bridge;
  final List<WallpaperAsset> Function() listLocalAssets;
  final List<LanPeer> Function() onlinePeers;
  final Future<List<Map<String, Object?>>> Function({
    required LanPeer peer,
    required List<String> sourcePluginIds,
    required List<String> excludeHashes,
    int limit,
    SyncCancelToken? cancelToken,
  })
  requestFeedManifest;
  final Future<int> Function({
    required LanPeer peer,
    required String sha256,
    required IOSink sink,
    void Function(int receivedBytes, int totalBytes)? onProgress,
    SyncCancelToken? cancelToken,
  })
  downloadPeerBlob;
  final int maxItemsPerRun;

  Future<({int imported, int reused})> hydrateForInstances(
    List<SourceInstance> instances, {
    SyncCancelToken? cancelToken,
  }) async {
    if (!bridge.available || instances.isEmpty) {
      return (imported: 0, reused: 0);
    }
    final peers = onlinePeers();
    if (peers.isEmpty) return (imported: 0, reused: 0);

    final instanceByPlugin = <String, SourceInstance>{};
    for (final instance in instances) {
      if (!instance.effectiveEnabled) continue;
      if (instance.contents.any((c) => c.enabled)) {
        instanceByPlugin.putIfAbsent(instance.pluginId, () => instance);
      }
    }
    if (instanceByPlugin.isEmpty) return (imported: 0, reused: 0);

    final knownHashes = <String>{
      for (final asset in listLocalAssets())
        if (asset.contentHash != null &&
            isValidSha256Hex(asset.contentHash!.toLowerCase()))
          asset.contentHash!.toLowerCase(),
    };
    final excludeHashes = knownHashes.take(512).toList(growable: false);
    final pluginIds = instanceByPlugin.keys.toList(growable: false);

    final staging = await Directory(paths.temporary)
        .create(recursive: true)
        .then((dir) => dir.createTemp('peer-feed-'));
    var totalImported = 0;
    var totalReused = 0;
    try {
      final candidates = <({LanPeer peer, Map<String, Object?> entry})>[];
      final seenHashes = Set<String>.of(knownHashes);
      for (final peer in peers) {
        if (cancelToken?.isCancelled == true ||
            candidates.length >= maxItemsPerRun) {
          break;
        }
        try {
          final manifest = await requestFeedManifest(
            peer: peer,
            sourcePluginIds: pluginIds,
            excludeHashes: excludeHashes,
            limit: maxItemsPerRun,
            cancelToken: cancelToken,
          );
          for (final entry in manifest) {
            final hash = optionalSyncString(entry['sha256'])?.toLowerCase();
            final pluginId = optionalSyncString(entry['source_plugin_id']);
            if (hash == null ||
                !isValidSha256Hex(hash) ||
                pluginId == null ||
                !instanceByPlugin.containsKey(pluginId) ||
                !seenHashes.add(hash)) {
              continue;
            }
            candidates.add((peer: peer, entry: entry));
            if (candidates.length >= maxItemsPerRun) break;
          }
        } on Object {
          // Best-effort peer manifest query; continue with next peer.
        }
      }
      if (candidates.isEmpty) return (imported: 0, reused: 0);

      final batch = <Map<String, Object?>>[];
      final tempFiles = <File>[];
      final token = cancelToken ?? SyncCancelToken();
      for (var i = 0; i < candidates.length; i++) {
        if (token.isCancelled) break;
        final candidate = candidates[i];
        final entry = candidate.entry;
        final hash = (entry['sha256']! as String).toLowerCase();
        final pluginId = entry['source_plugin_id']! as String;
        final targetInstance = instanceByPlugin[pluginId]!;
        final contentId =
            targetInstance.contents.where((c) => c.enabled).firstOrNull?.id ??
            'default';
        try {
          await withVerifiedDownloadedWallpaper<void>(
            tempDirectory: staging.path,
            eventId: 'peerfeed-${DateTime.now().microsecondsSinceEpoch}',
            itemIndex: i,
            expectedSha256: hash,
            verifyExactSha256: true,
            cancelToken: token,
            writeBlob: (sink) => downloadPeerBlob(
              peer: candidate.peer,
              sha256: hash,
              sink: sink,
              cancelToken: token,
            ),
            onVerified: (verifiedPath, actualHash) async {
              final srcFile = File(verifiedPath);
              final ext = switch (detectImageMimeType(
                await readHeaderBytes(srcFile),
              )) {
                'image/png' => '.png',
                'image/jpeg' => '.jpg',
                'image/webp' => '.webp',
                'image/bmp' => '.bmp',
                'image/gif' => '.gif',
                'image/avif' => '.avif',
                _ => '.bin',
              };
              final stagedFile = await srcFile.copy(
                '${staging.path}${Platform.pathSeparator}$actualHash$ext',
              );
              tempFiles.add(stagedFile);
              batch.add({
                'temp_path': stagedFile.path,
                'expected_sha256': actualHash,
                'source_plugin_id': pluginId,
                'source_instance_id': targetInstance.id,
                'source_content_id': contentId,
                'source_item_id':
                    optionalSyncString(entry['source_item_id']) ?? actualHash,
                'source_page_url':
                    optionalSyncString(entry['source_page_url']) ?? '',
                'title':
                    optionalSyncString(entry['title']) ?? 'Synced Wallpaper',
                if (optionalSyncString(entry['description']) != null)
                  'description': entry['description'],
                if (optionalSyncString(entry['author']) != null)
                  'author': entry['author'],
                if (optionalSyncString(entry['license']) != null)
                  'license': entry['license'],
                if (optionalSyncString(entry['attribution_text']) != null)
                  'attribution_text': entry['attribution_text'],
                if (entry['tags'] is List) 'tags': entry['tags'],
                'download_quality': 'preview',
                'download_original': false,
              });
            },
          );
        } on Object {
          // Skip tampered, corrupt, or dropped peer blobs gracefully.
        }
      }
      if (batch.isNotEmpty) {
        final result = await bridge.importPeerSourceAssets(batch);
        totalImported = (result['imported'] as num?)?.toInt() ?? 0;
        totalReused = (result['reused'] as num?)?.toInt() ?? 0;
      }
    } finally {
      try {
        if (await staging.exists()) await staging.delete(recursive: true);
      } on Object {
        // Best-effort temp cleanup.
      }
    }
    return (imported: totalImported, reused: totalReused);
  }
}
