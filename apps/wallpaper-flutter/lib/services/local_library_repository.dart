import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:crypto/crypto.dart';

import '../models/asset_identity.dart';
import '../models/wallpaper_asset.dart';
import '../platform/portable_paths.dart';
import 'core_bridge.dart';
import 'local_library_catalog.dart';

abstract interface class LocalLibraryStore {
  Future<List<WallpaperAsset>> scan();

  Future<List<WallpaperAsset>> importFiles(Iterable<String> sourcePaths);

  Stream<FileSystemEvent> watch();
}

abstract interface class LocalLibraryDiagnostics {
  LocalLibraryScanReport? get lastScanReport;

  LocalLibraryImportReport? get lastImportReport;
}

abstract interface class LocalLibraryIdentityMigration {
  Map<String, String> get migratedAssetIds;
}

/// Hashes for every scanned file, including copies hidden by content deduplication.
abstract interface class LocalLibraryContentHashes {
  Map<String, String> get scannedContentHashes;
}

/// Marker for stores whose native watch stream should be re-opened after it
/// ends. Lightweight in-memory stores can use a finite stream without causing
/// retry timers.
abstract interface class RecoverableLocalLibraryWatch {}

/// A new watch connection must reconcile changes made before it was attached.
abstract interface class LocalLibraryWatchRevalidation {}

/// Optional layout preparation before attaching watchers so startup/resume
/// can subscribe once and run a single verified scan without a scan-to-watch gap.
abstract interface class LocalLibraryLayoutPreparation {
  Future<void> ensureReady();
}

/// Optional fast cached catalog read for instant first-paint before full verification.
abstract interface class LocalLibraryCachedSnapshot {
  Future<List<WallpaperAsset>> readCachedSnapshot();
}

class LocalLibraryScanReport {
  const LocalLibraryScanReport({
    required this.available,
    required this.unreadable,
    required this.completedAt,
    this.nativeHashedFiles = 0,
  });

  final int available;
  final int unreadable;
  final DateTime completedAt;
  final int nativeHashedFiles;
}

class LocalLibraryImportReport {
  const LocalLibraryImportReport({
    required this.requested,
    required this.imported,
    required this.duplicates,
    required this.renamed,
    required this.rejected,
    required this.completedAt,
  });

  final int requested;
  final int imported;
  final int duplicates;
  final int renamed;
  final int rejected;
  final DateTime completedAt;

  bool get hasConflicts => duplicates > 0 || renamed > 0 || rejected > 0;
}

class LocalLibraryRepository
    implements
        LocalLibraryStore,
        LocalLibraryDiagnostics,
        LocalLibraryIdentityMigration,
        LocalLibraryContentHashes,
        LocalLibraryWatchRevalidation,
        LocalLibraryLayoutPreparation,
        LocalLibraryCachedSnapshot,
        RecoverableLocalLibraryWatch {
  LocalLibraryRepository({required this.paths, this.core});

  static const _thumbnailMaximumDimension = 1280;
  static const _ioBatchSize = 32;
  static final _localThumbnailPattern = RegExp(r'^[0-9a-f]{32}\.png$');

  static const _supportedExtensions = {
    '.jpg',
    '.jpeg',
    '.png',
    '.webp',
    '.bmp',
  };

  final PortablePaths paths;
  final CoreBridge? core;
  final Map<String, int> _changedFiles = {};
  int _changeVersion = 0;
  int _watchEpoch = 0, _activeWatchers = 0;
  final Map<String, int> _verifiedInEpoch = {};

  @override
  Map<String, String> scannedContentHashes = const {};

  @override
  LocalLibraryScanReport? lastScanReport;

  @override
  LocalLibraryImportReport? lastImportReport;

  @override
  Map<String, String> migratedAssetIds = const {};

  @override
  Future<void> ensureReady() => paths.ensureLayout();

  @override
  Future<List<WallpaperAsset>> readCachedSnapshot() async {
    final catalog = await readLocalLibraryCatalog(paths.libraryCatalogFile);
    if (catalog.isEmpty) return const [];
    final names = catalog.keys.toList()..sort();
    final contentIds = <String>{};
    final assets = <WallpaperAsset>[];
    for (final name in names) {
      if (!_isSupported(name)) continue;
      final metadata = catalog[name]!;
      final file = File('${paths.libraryItems}${Platform.pathSeparator}$name');
      final asset = _toAsset(file, metadata, _thumbnailPath(name, metadata));
      if (contentIds.add(asset.id)) assets.add(asset);
    }
    return assets;
  }

  @override
  Future<List<WallpaperAsset>> scan() async {
    final scanVersion = _changeVersion;
    await paths.ensureLayout();
    final catalog = await readLocalLibraryCatalog(paths.libraryCatalogFile);
    final nextCatalog = <String, LocalImageMetadata>{};
    final assets = <WallpaperAsset>[];
    final retainedThumbnails = <String>{};
    final migrated = <String, String>{};
    final contentIds = <String>{};
    final contentHashes = <String, String>{};
    var unreadable = 0;
    final entries = await Directory(paths.libraryItems)
        .list(followLinks: false)
        .where((entry) => entry is File && _isSupported(entry.path))
        .cast<File>()
        .toList();
    entries.sort((a, b) => a.path.compareTo(b.path));
    final preflight = await (
      _nativeHashes(
        entries.where((file) {
          final name = _basename(file.path);
          return catalog.containsKey(name) &&
              (_activeWatchers == 0 || _verifiedInEpoch[name] != _watchEpoch);
        }),
      ),
      _statFiles(entries),
      _existingThumbnails(),
    ).wait;
    final nativeHashes = preflight.$1;
    final stats = preflight.$2;
    final existingThumbnails = preflight.$3;

    for (var i = 0; i < entries.length; i++) {
      final file = entries[i];
      try {
        final stat = stats[i] ?? await file.stat();
        final name = _basename(file.path);
        final cached = catalog[name];
        final changedVersion = _changedFiles[name];
        final epoch = _watchEpoch;
        final metadata =
            changedVersion == null &&
                cached != null &&
                cached.size == stat.size &&
                cached.modifiedMilliseconds ==
                    stat.modified.toUtc().millisecondsSinceEpoch &&
                cached.palette.isNotEmpty &&
                ((_activeWatchers > 0 && _verifiedInEpoch[name] == epoch) ||
                    (nativeHashes[file.path] ??
                            (await sha256.bind(file.openRead()).first)
                                .toString()) ==
                        cached.contentHash)
            ? cached
            : await _inspect(file, stat);
        final thumbnail = await _ensureThumbnail(
          file,
          name,
          metadata,
          existingThumbnails: existingThumbnails,
        );
        retainedThumbnails.add(thumbnail.path);
        nextCatalog[name] = metadata;
        contentHashes[file.path] = metadata.contentHash;
        _verifiedInEpoch[name] = epoch;
        // A notification arriving during decoding belongs to the next scan.
        if (_changedFiles[name] == changedVersion) _changedFiles.remove(name);
        final asset = _toAsset(file, metadata, thumbnail.path);
        migrated['local-${sha256.convert(utf8.encode(name)).toString().substring(0, 24)}'] =
            asset.id;
        if (contentIds.add(asset.id)) assets.add(asset);
      } on Exception {
        // Keep an unreadable image in the user's directory but omit it here.
        unreadable++;
      }
    }
    if (!localLibraryCatalogEquals(catalog, nextCatalog)) {
      await writeLocalLibraryCatalog(paths.libraryCatalogFile, nextCatalog);
    }
    await _removeStaleThumbnails(
      retainedThumbnails,
      existingPaths: existingThumbnails.keys,
    );
    lastScanReport = LocalLibraryScanReport(
      available: assets.length,
      unreadable: unreadable,
      completedAt: DateTime.now().toUtc(),
      nativeHashedFiles: nativeHashes.length,
    );
    migratedAssetIds = Map.unmodifiable(migrated);
    scannedContentHashes = Map.unmodifiable(contentHashes);
    _verifiedInEpoch.removeWhere((name, _) => !nextCatalog.containsKey(name));
    _changedFiles.removeWhere(
      (name, version) =>
          version <= scanVersion && !nextCatalog.containsKey(name),
    );
    return assets;
  }

  Future<List<FileStat?>> _statFiles(List<File> files) async {
    final result = List<FileStat?>.filled(files.length, null);
    for (var start = 0; start < files.length; start += _ioBatchSize) {
      final end = (start + _ioBatchSize).clamp(0, files.length);
      final batch = await Future.wait([
        for (var i = start; i < end; i++)
          files[i].stat().then<FileStat?>((stat) => stat, onError: (_) => null),
      ]);
      for (var i = 0; i < batch.length; i++) {
        result[start + i] = batch[i];
      }
    }
    return result;
  }

  Future<Map<String, int>> _existingThumbnails() async {
    final directory = Directory(paths.thumbnails);
    if (!await directory.exists()) return const {};
    final files = await directory
        .list(followLinks: false)
        .where(
          (entry) =>
              entry is File &&
              _localThumbnailPattern.hasMatch(_basename(entry.path)),
        )
        .cast<File>()
        .toList();
    if (files.isEmpty) return const {};
    final stats = await _statFiles(files);
    return {
      for (var i = 0; i < files.length; i++) files[i].path: stats[i]?.size ?? 0,
    };
  }

  Future<Map<String, String>> _nativeHashes(Iterable<File> files) async {
    final bridge = core;
    if (bridge == null || !bridge.available) return const {};
    final paths = files.map((file) => file.path).toList();
    final hashes = <String, String>{};
    for (var start = 0; start < paths.length; start += 256) {
      final batch = paths.sublist(start, (start + 256).clamp(0, paths.length));
      try {
        final result = await bridge.request('hash_files', {'paths': batch});
        if (result is! Map || result['hashes'] is! Map) break;
        final values = result['hashes'] as Map;
        for (final path in batch) {
          final hash = values[path];
          if (hash is String && RegExp(r'^[0-9a-f]{64}$').hasMatch(hash)) {
            hashes[path] = hash;
          }
        }
      } catch (_) {
        // Older/unavailable bridges retain the local content-verification path.
        break;
      }
    }
    return hashes;
  }

  @override
  Future<List<WallpaperAsset>> importFiles(Iterable<String> sourcePaths) async {
    await paths.ensureLayout();
    final catalog = await readLocalLibraryCatalog(paths.libraryCatalogFile);
    final knownHashes = <String>{};
    await for (final entry in Directory(
      paths.libraryItems,
    ).list(followLinks: false)) {
      if (entry is! File || !_isSupported(entry.path)) continue;
      final stat = await entry.stat();
      final cached = catalog[_basename(entry.path)];
      knownHashes.add(
        _activeWatchers > 0 &&
                _verifiedInEpoch[_basename(entry.path)] == _watchEpoch &&
                !_changedFiles.containsKey(_basename(entry.path)) &&
                cached != null &&
                cached.size == stat.size &&
                cached.modifiedMilliseconds ==
                    stat.modified.toUtc().millisecondsSinceEpoch
            ? cached.contentHash
            : (await sha256.bind(entry.openRead()).first).toString(),
      );
    }
    final requestedPaths = sourcePaths.toList(growable: false);
    var imported = 0;
    var duplicates = 0;
    var renamed = 0;
    var rejected = 0;
    for (final sourcePath in requestedPaths) {
      final source = File(sourcePath).absolute;
      if (!await source.exists() || !_isSupported(source.path)) {
        rejected++;
        continue;
      }
      final resolvedSource = await source.resolveSymbolicLinks();
      final sourceFile = File(resolvedSource);
      final digest = (await sha256.bind(sourceFile.openRead()).first)
          .toString();
      if (knownHashes.contains(digest)) {
        duplicates++;
        continue;
      }
      final baseName = _safeFileName(_basename(sourceFile.path));
      var target = File(
        '${paths.libraryItems}${Platform.pathSeparator}$baseName',
      );
      if (await target.exists()) {
        target = await _availableTarget(baseName);
        renamed++;
      }
      final temporary = File('${target.path}.importing');
      await sourceFile.openRead().pipe(temporary.openWrite());
      await temporary.rename(target.path);
      knownHashes.add(digest);
      imported++;
    }
    final assets = await scan();
    lastImportReport = LocalLibraryImportReport(
      requested: requestedPaths.length,
      imported: imported,
      duplicates: duplicates,
      renamed: renamed,
      rejected: rejected,
      completedAt: DateTime.now().toUtc(),
    );
    return assets;
  }

  @override
  Stream<FileSystemEvent> watch() {
    return Stream<FileSystemEvent>.multi((sink) {
      _watchEpoch++;
      _activeWatchers++;
      var ended = false;
      void endWatch() {
        if (ended) return;
        ended = true;
        _activeWatchers--;
        _watchEpoch++;
      }

      final subscriptions = <StreamSubscription<FileSystemEvent>>[];
      void failed(Object error, StackTrace stack) {
        if (ended) return;
        endWatch();
        sink.addError(error, stack);
        sink.close();
      }

      void finished() {
        if (ended) return;
        endWatch();
        sink.close();
      }

      try {
        // Windows can keep following the old directory handle after a rename.
        // Observe its entry in the parent so replacement reconnects both watches.
        final rootName = _basename(paths.libraryItems);
        bool isRoot(String path) => Platform.isWindows
            ? _basename(path).toLowerCase() == rootName.toLowerCase()
            : _basename(path) == rootName;
        subscriptions.add(
          Directory(paths.libraryItems).parent
              .watch(
                events:
                    FileSystemEvent.create |
                    FileSystemEvent.delete |
                    FileSystemEvent.move,
              )
              .listen(
                (event) {
                  if (isRoot(event.path) ||
                      (event is FileSystemMoveEvent &&
                          event.destination != null &&
                          isRoot(event.destination!))) {
                    finished();
                  }
                },
                onError: failed,
                onDone: finished,
              ),
        );
        subscriptions.add(
          Directory(paths.libraryItems)
              .watch(events: FileSystemEvent.all)
              .listen(
                (event) {
                  if (ended) return;
                  void invalidate(String path) {
                    if (_isSupported(path))
                      _changedFiles[_basename(path)] = ++_changeVersion;
                  }

                  invalidate(event.path);
                  if (event is FileSystemMoveEvent &&
                      event.destination != null) {
                    invalidate(event.destination!);
                  }
                  sink.add(event);
                },
                onError: failed,
                onDone: finished,
              ),
        );
      } catch (error, stack) {
        failed(error, stack);
      }
      sink.onCancel = () async {
        endWatch();
        await Future.wait(
          subscriptions.map((subscription) => subscription.cancel()),
        );
      };
    });
  }

  Future<File> _availableTarget(String baseName) async {
    final extension = _extension(baseName);
    final stem = baseName.substring(0, baseName.length - extension.length);
    for (var suffix = 2; suffix < 10000; suffix++) {
      final candidate = File(
        '${paths.libraryItems}${Platform.pathSeparator}$stem-$suffix$extension',
      );
      if (!await candidate.exists()) return candidate;
    }
    throw const FileSystemException('Unable to allocate a library filename');
  }

  Future<LocalImageMetadata> _inspect(File file, FileStat stat) async {
    final bytes = await file.readAsBytes();
    final codec = await ui.instantiateImageCodec(bytes);
    late final int width;
    late final int height;
    try {
      final frame = await codec.getNextFrame();
      width = frame.image.width;
      height = frame.image.height;
      frame.image.dispose();
      if (width <= 0 || height <= 0) {
        throw const FormatException('Image has invalid dimensions');
      }
    } finally {
      codec.dispose();
    }
    final palette = await _extractPalette(bytes);
    return LocalImageMetadata(
      size: stat.size,
      modifiedMilliseconds: stat.modified.toUtc().millisecondsSinceEpoch,
      width: width,
      height: height,
      contentHash: sha256.convert(bytes).toString(),
      palette: palette,
    );
  }

  Future<List<String>> _extractPalette(Uint8List bytes) async {
    ui.Codec? sampleCodec;
    try {
      sampleCodec = await ui.instantiateImageCodec(
        bytes,
        targetWidth: 24,
        targetHeight: 24,
      );
      final frame = await sampleCodec.getNextFrame();
      try {
        final raw = await frame.image.toByteData(
          format: ui.ImageByteFormat.rawRgba,
        );
        if (raw == null) return const [];
        final data = raw.buffer.asUint8List(
          raw.offsetInBytes,
          raw.lengthInBytes,
        );
        final buckets = <int, (int count, int r, int g, int b)>{};
        for (var i = 0; i + 3 < data.length; i += 4) {
          if (data[i + 3] < 128) continue;
          final r = data[i], g = data[i + 1], b = data[i + 2];
          final key = ((r >> 5) << 6) | ((g >> 5) << 3) | (b >> 5);
          final prev = buckets[key];
          buckets[key] = prev == null
              ? (1, r, g, b)
              : (prev.$1 + 1, prev.$2 + r, prev.$3 + g, prev.$4 + b);
        }
        final top = buckets.values.toList()
          ..sort((a, b) => b.$1.compareTo(a.$1));
        return [
          for (final entry in top.take(5))
            '#${(entry.$2 ~/ entry.$1).toRadixString(16).padLeft(2, '0')}'
                '${(entry.$3 ~/ entry.$1).toRadixString(16).padLeft(2, '0')}'
                '${(entry.$4 ~/ entry.$1).toRadixString(16).padLeft(2, '0')}',
        ];
      } finally {
        frame.image.dispose();
      }
    } on Object {
      return const [];
    } finally {
      sampleCodec?.dispose();
    }
  }

  String _thumbnailPath(String name, LocalImageMetadata metadata) {
    final identity = sha256
        .convert(
          utf8.encode(
            '$name\u0000${metadata.contentHash}\u0000${metadata.size}\u0000${metadata.modifiedMilliseconds}',
          ),
        )
        .toString()
        .substring(0, 32);
    return '${paths.thumbnails}${Platform.pathSeparator}$identity.png';
  }

  Future<File> _ensureThumbnail(
    File source,
    String name,
    LocalImageMetadata metadata, {
    Map<String, int>? existingThumbnails,
  }) async {
    final target = File(_thumbnailPath(name, metadata));
    if (existingThumbnails != null) {
      if ((existingThumbnails[target.path] ?? 0) > 0) return target;
    } else if (await target.exists() && await target.length() > 0) {
      return target;
    }

    final bytes = await source.readAsBytes();
    final landscape = metadata.width >= metadata.height;
    final codec = await ui.instantiateImageCodec(
      bytes,
      targetWidth: landscape
          ? metadata.width.clamp(1, _thumbnailMaximumDimension)
          : null,
      targetHeight: landscape
          ? null
          : metadata.height.clamp(1, _thumbnailMaximumDimension),
      allowUpscaling: false,
    );
    try {
      final frame = await codec.getNextFrame();
      try {
        final encoded = await frame.image.toByteData(
          format: ui.ImageByteFormat.png,
        );
        if (encoded == null) {
          throw const FormatException('Unable to encode thumbnail');
        }
        final temporary = File('${target.path}.tmp');
        await temporary.writeAsBytes(
          encoded.buffer.asUint8List(
            encoded.offsetInBytes,
            encoded.lengthInBytes,
          ),
          flush: true,
        );
        if (await target.exists()) await target.delete();
        await temporary.rename(target.path);
      } finally {
        frame.image.dispose();
      }
    } finally {
      codec.dispose();
    }
    return target;
  }

  Future<void> _removeStaleThumbnails(
    Set<String> retained, {
    Iterable<String>? existingPaths,
  }) async {
    final stale = <File>[];
    if (existingPaths != null) {
      for (final path in existingPaths) {
        if (_localThumbnailPattern.hasMatch(_basename(path)) &&
            !retained.contains(path)) {
          stale.add(File(path));
        }
      }
    } else {
      final directory = Directory(paths.thumbnails);
      if (!await directory.exists()) return;
      await for (final entity in directory.list(followLinks: false)) {
        if (entity is File &&
            _localThumbnailPattern.hasMatch(_basename(entity.path)) &&
            !retained.contains(entity.path)) {
          stale.add(entity);
        }
      }
    }
    for (var start = 0; start < stale.length; start += _ioBatchSize) {
      final batch = stale.sublist(
        start,
        (start + _ioBatchSize).clamp(0, stale.length),
      );
      await Future.wait(
        batch.map((file) async {
          try {
            await file.delete();
          } on FileSystemException {
            // A locked thumbnail can be retried during the next scan.
          }
        }),
      );
    }
  }

  WallpaperAsset _toAsset(
    File file,
    LocalImageMetadata metadata,
    String thumbnailPath,
  ) {
    final name = _basename(file.path);
    final extension = _extension(name);
    final rawTitle = name.substring(0, name.length - extension.length);
    final aspect = metadata.width / metadata.height;
    return WallpaperAsset(
      id: localAssetId(metadata.contentHash),
      contentHash: metadata.contentHash,
      title: rawTitle.replaceAll(RegExp(r'[_-]+'), ' ').trim(),
      assetPath: file.absolute.path,
      sourceUri: file.absolute.uri.toString(),
      source: WallpaperSource.local,
      sourceDetail: 'localLibrary',
      width: metadata.width,
      height: metadata.height,
      fileSize: WallpaperAsset.formatFileSize(metadata.size),
      author: 'localFile',
      license: 'userManaged',
      palette: [
        for (final hex in metadata.palette)
          if (int.tryParse('FF${hex.replaceFirst('#', '')}', radix: 16)
              case final argb?)
            ui.Color(argb),
      ],
      thumbnailPath: thumbnailPath,
      tileAspectRatio: aspect.clamp(0.72, 1.9).toDouble(),
    );
  }

  bool _isSupported(String path) =>
      _supportedExtensions.contains(_extension(path));

  String _extension(String path) {
    final name = _basename(path);
    final index = name.lastIndexOf('.');
    return index < 0 ? '' : name.substring(index).toLowerCase();
  }

  // Backslash is a legal filename character on POSIX, not a separator.
  String _basename(String path) => Platform.isWindows
      ? path.split(RegExp(r'[/\\]')).last
      : path.split('/').last;

  String _safeFileName(String name) {
    final value = name.replaceAll(RegExp(r'[<>:"/\\|?*\x00-\x1F]'), '_').trim();
    return value.isEmpty ? 'wallpaper.png' : value;
  }
}
