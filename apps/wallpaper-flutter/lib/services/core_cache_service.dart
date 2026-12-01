import 'dart:io';

import '../platform/portable_paths.dart';

class CoreCacheUsage {
  const CoreCacheUsage({required this.bytes, required this.fileCount});

  static const empty = CoreCacheUsage(bytes: 0, fileCount: 0);

  final int bytes;
  final int fileCount;
}

class CoreCacheMutation {
  const CoreCacheMutation({required this.usage, this.removedPaths = const {}});

  final CoreCacheUsage usage;
  final Set<String> removedPaths;
}

abstract interface class CoreCacheStore {
  Future<CoreCacheUsage> inspect();

  Future<CoreCacheMutation> enforceLimit(int maximumBytes);

  Future<CoreCacheMutation> clear();
}

/// Owns only cache files created by the Flutter core. Source plugins retain
/// full ownership of their own cache namespaces and cleanup policies.
class PortableCoreCacheStore implements CoreCacheStore {
  PortableCoreCacheStore({required this.paths});

  final PortablePaths paths;

  @override
  Future<CoreCacheUsage> inspect() async {
    final entries = await _entries();
    return _usage(entries);
  }

  @override
  Future<CoreCacheMutation> enforceLimit(int maximumBytes) async {
    final limit = maximumBytes.clamp(0, 1 << 62);
    final entries = await _entries();
    var bytes = entries.fold<int>(0, (total, entry) => total + entry.size);
    if (bytes <= limit) {
      return CoreCacheMutation(usage: _usage(entries));
    }

    entries.sort((left, right) {
      final byTime = left.modified.compareTo(right.modified);
      return byTime != 0 ? byTime : left.file.path.compareTo(right.file.path);
    });
    final removed = <String>{};
    var remainingFiles = entries.length;
    for (final entry in entries) {
      if (bytes <= limit) break;
      try {
        await entry.file.delete();
        removed.add(entry.file.path);
        bytes -= entry.size;
        remainingFiles--;
      } on FileSystemException {
        // A file currently used by the image decoder stays in cache and will
        // be considered again at the next limit enforcement.
      }
    }
    return CoreCacheMutation(
      usage: CoreCacheUsage(bytes: bytes, fileCount: remainingFiles),
      removedPaths: removed,
    );
  }

  @override
  Future<CoreCacheMutation> clear() async {
    final entries = await _entries();
    final removed = <String>{};
    for (final entry in entries) {
      try {
        await entry.file.delete();
        removed.add(entry.file.path);
      } on FileSystemException {
        // Report the actual remaining usage below instead of claiming the
        // clear succeeded for locked files.
      }
    }
    return CoreCacheMutation(usage: await inspect(), removedPaths: removed);
  }

  Future<List<_CacheEntry>> _entries() async {
    await paths.ensureLayout();
    final entries = <_CacheEntry>[];
    final sep = Platform.pathSeparator;
    final roots = <String>[
      paths.thumbnails,
      '${paths.cache}${sep}processed',
      '${paths.cache}${sep}enhanced',
      '${paths.cache}${sep}widget-text',
    ];
    for (final rootPath in roots) {
      final directory = Directory(rootPath);
      if (!await directory.exists()) continue;
      await for (final entity in directory.list(
        recursive: true,
        followLinks: false,
      )) {
        if (entity is! File) continue;
        // Renderers publish complete images atomically. Their in-progress files
        // are not cache entries and must survive concurrent cache maintenance.
        if (entity.uri.pathSegments.last.endsWith('.tmp')) continue;
        try {
          final stat = await entity.stat();
          entries.add(
            _CacheEntry(
              file: entity,
              size: stat.size,
              modified: stat.modified.toUtc(),
            ),
          );
        } on FileSystemException {
          // A concurrently removed file is no longer part of the snapshot.
        }
      }
    }
    return entries;
  }

  CoreCacheUsage _usage(List<_CacheEntry> entries) => CoreCacheUsage(
    bytes: entries.fold<int>(0, (total, entry) => total + entry.size),
    fileCount: entries.length,
  );
}

class _CacheEntry {
  const _CacheEntry({
    required this.file,
    required this.size,
    required this.modified,
  });

  final File file;
  final int size;
  final DateTime modified;
}
