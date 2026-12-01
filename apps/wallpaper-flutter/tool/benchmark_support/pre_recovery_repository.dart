// Frozen round-13 repository for opt-in performance comparison only.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:crypto/crypto.dart';

import 'package:still_desktop/models/asset_identity.dart';
import 'package:still_desktop/models/wallpaper_asset.dart';
import 'package:still_desktop/platform/portable_paths.dart';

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

class LocalLibraryScanReport {
  const LocalLibraryScanReport({
    required this.available,
    required this.unreadable,
    required this.completedAt,
  });

  final int available;
  final int unreadable;
  final DateTime completedAt;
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
        RecoverableLocalLibraryWatch {
  LocalLibraryRepository({required this.paths});

  static const _thumbnailMaximumDimension = 720;

  static const _supportedExtensions = {
    '.jpg',
    '.jpeg',
    '.png',
    '.webp',
    '.bmp',
  };

  final PortablePaths paths;
  final Map<String, int> _changedFiles = {};
  int _changeVersion = 0;

  @override
  Map<String, String> scannedContentHashes = const {};

  @override
  LocalLibraryScanReport? lastScanReport;

  @override
  LocalLibraryImportReport? lastImportReport;

  @override
  Map<String, String> migratedAssetIds = const {};

  @override
  Future<List<WallpaperAsset>> scan() async {
    final scanVersion = _changeVersion;
    await paths.ensureLayout();
    final catalog = await _readCatalog();
    final nextCatalog = <String, _LocalImageMetadata>{};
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

    for (final file in entries) {
      try {
        final stat = await file.stat();
        final name = _basename(file.path);
        final cached = catalog[name];
        final changedVersion = _changedFiles[name];
        final metadata =
            changedVersion == null &&
                cached != null &&
                cached.size == stat.size &&
                cached.modifiedMilliseconds ==
                    stat.modified.toUtc().millisecondsSinceEpoch &&
                cached.palette.isNotEmpty
            ? cached
            : await _inspect(file, stat);
        final thumbnail = await _ensureThumbnail(file, name, metadata);
        retainedThumbnails.add(thumbnail.path);
        nextCatalog[name] = metadata;
        contentHashes[file.path] = metadata.contentHash;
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
    if (!_catalogEquals(catalog, nextCatalog)) {
      await _writeCatalog(nextCatalog);
    }
    await _removeStaleThumbnails(retainedThumbnails);
    lastScanReport = LocalLibraryScanReport(
      available: assets.length,
      unreadable: unreadable,
      completedAt: DateTime.now().toUtc(),
    );
    migratedAssetIds = Map.unmodifiable(migrated);
    scannedContentHashes = Map.unmodifiable(contentHashes);
    _changedFiles.removeWhere(
      (name, version) =>
          version <= scanVersion && !nextCatalog.containsKey(name),
    );
    return assets;
  }

  @override
  Future<List<WallpaperAsset>> importFiles(Iterable<String> sourcePaths) async {
    await paths.ensureLayout();
    final catalog = await _readCatalog();
    final knownHashes = <String>{};
    await for (final entry in Directory(
      paths.libraryItems,
    ).list(followLinks: false)) {
      if (entry is! File || !_isSupported(entry.path)) continue;
      final stat = await entry.stat();
      final cached = catalog[_basename(entry.path)];
      knownHashes.add(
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
    return Directory(paths.libraryItems)
        .watch(events: FileSystemEvent.all)
        .map((event) {
          void invalidate(String path) {
            if (_isSupported(path))
              _changedFiles[_basename(path)] = ++_changeVersion;
          }

          invalidate(event.path);
          if (event is FileSystemMoveEvent && event.destination != null) {
            invalidate(event.destination!);
          }
          return event;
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

  Future<_LocalImageMetadata> _inspect(File file, FileStat stat) async {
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
    return _LocalImageMetadata(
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

  Future<File> _ensureThumbnail(
    File source,
    String name,
    _LocalImageMetadata metadata,
  ) async {
    final identity = sha256
        .convert(
          utf8.encode(
            '$name\u0000${metadata.contentHash}\u0000${metadata.size}\u0000${metadata.modifiedMilliseconds}',
          ),
        )
        .toString()
        .substring(0, 32);
    final target = File(
      '${paths.thumbnails}${Platform.pathSeparator}$identity.png',
    );
    if (await target.exists() && await target.length() > 0) return target;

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

  Future<void> _removeStaleThumbnails(Set<String> retained) async {
    final directory = Directory(paths.thumbnails);
    if (!await directory.exists()) return;
    await for (final entity in directory.list(followLinks: false)) {
      if (entity is File && !retained.contains(entity.path)) {
        try {
          await entity.delete();
        } on FileSystemException {
          // A locked thumbnail can be retried during the next scan.
        }
      }
    }
  }

  WallpaperAsset _toAsset(
    File file,
    _LocalImageMetadata metadata,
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

  Future<Map<String, _LocalImageMetadata>> _readCatalog() async {
    final file = File(paths.libraryCatalogFile);
    if (!await file.exists()) return {};
    try {
      final root = jsonDecode(await file.readAsString());
      if (root is! Map || root['schemaVersion'] != 2 || root['items'] is! Map) {
        return {};
      }
      return {
        for (final entry in (root['items'] as Map).entries)
          if (entry.value is Map)
            entry.key.toString(): _LocalImageMetadata.fromJson(
              (entry.value as Map).cast<String, Object?>(),
            ),
      };
    } on Object {
      return {};
    }
  }

  Future<void> _writeCatalog(Map<String, _LocalImageMetadata> catalog) async {
    final target = File(paths.libraryCatalogFile);
    final temporary = File('${target.path}.tmp');
    final document = const JsonEncoder.withIndent('  ').convert({
      'schemaVersion': 2,
      'items': {
        for (final entry in catalog.entries) entry.key: entry.value.toJson(),
      },
    });
    await temporary.writeAsString('$document\n', flush: true);
    if (await target.exists()) await target.delete();
    await temporary.rename(target.path);
  }

  bool _catalogEquals(
    Map<String, _LocalImageMetadata> left,
    Map<String, _LocalImageMetadata> right,
  ) {
    if (left.length != right.length) return false;
    for (final entry in left.entries) {
      if (right[entry.key] != entry.value) return false;
    }
    return true;
  }

  bool _isSupported(String path) =>
      _supportedExtensions.contains(_extension(path));

  String _extension(String path) {
    final name = _basename(path);
    final index = name.lastIndexOf('.');
    return index < 0 ? '' : name.substring(index).toLowerCase();
  }

  String _basename(String path) => path.split(RegExp(r'[/\\]')).last;

  String _safeFileName(String name) {
    final value = name.replaceAll(RegExp(r'[<>:"/\\|?*\x00-\x1F]'), '_').trim();
    return value.isEmpty ? 'wallpaper.png' : value;
  }
}

class _LocalImageMetadata {
  const _LocalImageMetadata({
    required this.size,
    required this.modifiedMilliseconds,
    required this.width,
    required this.height,
    required this.contentHash,
    this.palette = const [],
  });

  factory _LocalImageMetadata.fromJson(Map<String, Object?> json) {
    final size = json['size'];
    final modified = json['modifiedMilliseconds'];
    final width = json['width'];
    final height = json['height'];
    final contentHash = json['contentHash'];
    final rawPalette = json['palette'];
    if (size is! int ||
        modified is! int ||
        width is! int ||
        height is! int ||
        contentHash is! String ||
        !RegExp(r'^[0-9a-f]{64}$').hasMatch(contentHash) ||
        size < 0 ||
        width <= 0 ||
        height <= 0) {
      throw const FormatException('Invalid local image metadata');
    }
    final palette = rawPalette is List
        ? [
            for (final entry in rawPalette)
              if (entry is String && entry.isNotEmpty) entry,
          ]
        : const <String>[];
    return _LocalImageMetadata(
      size: size,
      modifiedMilliseconds: modified,
      width: width,
      height: height,
      contentHash: contentHash,
      palette: palette,
    );
  }

  final int size;
  final int modifiedMilliseconds;
  final int width;
  final int height;
  final String contentHash;
  final List<String> palette;

  Map<String, Object?> toJson() => {
    'size': size,
    'modifiedMilliseconds': modifiedMilliseconds,
    'width': width,
    'height': height,
    'contentHash': contentHash,
    if (palette.isNotEmpty) 'palette': palette,
  };

  @override
  bool operator ==(Object other) =>
      other is _LocalImageMetadata &&
      size == other.size &&
      modifiedMilliseconds == other.modifiedMilliseconds &&
      width == other.width &&
      height == other.height &&
      contentHash == other.contentHash &&
      palette.length == other.palette.length &&
      [for (var i = 0; i < palette.length; i++) palette[i] == other.palette[i]]
          .every((matched) => matched);

  @override
  int get hashCode => Object.hash(
    size,
    modifiedMilliseconds,
    width,
    height,
    contentHash,
    Object.hashAll(palette),
  );
}
