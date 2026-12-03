import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:still_desktop/features/library_workspace/controller.dart';
import 'package:still_desktop/features/library_workspace/watch_coordinator.dart';
import 'package:still_desktop/models/wallpaper_asset.dart';
import 'package:still_desktop/platform/portable_paths.dart';
import 'package:still_desktop/services/content_policy_controller.dart';
import 'package:still_desktop/services/core_bridge.dart';
import 'package:still_desktop/services/library_metadata_service.dart';
import 'package:still_desktop/services/local_library_repository.dart';

import 'support/solid_png.dart';
import 'support/ui_test_core.dart';

class _CountingLocalRepository extends LocalLibraryRepository {
  _CountingLocalRepository({required super.paths});
  int scans = 0;

  @override
  Future<List<WallpaperAsset>> scan() {
    scans++;
    return super.scan();
  }
}

class _OlderHashBridge implements CoreBridge {
  _OlderHashBridge(this.malformed);
  final bool malformed;
  int calls = 0;
  @override
  bool get available => true;
  @override
  Future<Object?> request(
    String operation, [
    Map<String, Object?> arguments = const {},
  ]) async {
    calls++;
    if (!malformed) throw UnsupportedError('hash_files');
    return {
      'hashes': {
        for (final path in arguments['paths'] as List) path: 'invalid',
      },
    };
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory root;
  late PortablePaths paths;
  late LocalLibraryRepository repository;

  setUp(() {
    root = Directory.systemTemp.createTempSync('still-local-library-');
    paths = PortablePaths.discover(root: root.path);
    repository = LocalLibraryRepository(paths: paths);
  });

  tearDown(() {
    if (root.existsSync()) root.deleteSync(recursive: true);
  });

  test(
    'POSIX literal backslash names keep independent cached image identities',
    () async {
      await paths.ensureLayout();
      final a = solidPng(220, 40, 10), b = solidPng(25, 40, 230);
      final files = [
        File('${paths.libraryItems}/${r'a\b.png'}'),
        File('${paths.libraryItems}/b.png'),
      ];
      await files[0].writeAsBytes(a, flush: true);
      await files[1].writeAsBytes(b, flush: true);
      final stamp = DateTime.utc(2026);
      for (final file in files) {
        await file.setLastModified(stamp);
      }
      final hashes = {
        files[0].path: sha256.convert(a).toString(),
        files[1].path: sha256.convert(b).toString(),
      };
      final watching = repository.watch().listen((_) {});
      try {
        for (var pass = 0; pass < 3; pass++) {
          final assets = await repository.scan();
          expect(assets, hasLength(2), reason: 'scan $pass');
          expect({
            for (final asset in assets) asset.assetPath: asset.contentHash,
          }, hashes);
          expect(
            assets.map((asset) => asset.thumbnailPath).toSet(),
            hasLength(2),
          );
        }
        final catalog = jsonDecode(
          await File(paths.libraryCatalogFile).readAsString(),
        ) as Map;
        expect(
          (catalog['items'] as Map).keys,
          unorderedEquals([r'a\b.png', 'b.png']),
        );
      } finally {
        await watching.cancel();
      }
      expect(await LocalLibraryRepository(paths: paths).scan(), hasLength(2));
    },
    skip: Platform.isWindows
        ? 'Backslash is a path separator on Windows'
        : false,
  );

  test(
    'unsupported or malformed native hashes keep same-stat validation correct',
    () async {
      await paths.ensureLayout();
      final image = File('${paths.libraryItems}/fallback.png');
      final a = solidPng(220, 40, 10), b = solidPng(25, 40, 230);
      for (final malformed in [false, true]) {
        await image.writeAsBytes(a, flush: true);
        await repository.scan();
        final stamp = await image.lastModified();
        await image.writeAsBytes(b, flush: true);
        await image.setLastModified(stamp);
        final bridge = _OlderHashBridge(malformed);
        final fresh = LocalLibraryRepository(paths: paths, core: bridge);
        final asset = (await fresh.scan()).single;
        expect(asset.contentHash, sha256.convert(b).toString());
        expect(bridge.calls, 1);
        expect(fresh.lastScanReport!.nativeHashedFiles, 0);
      }
    },
  );

  test(
    'disconnected scans and fresh owners revalidate cached content hashes',
    () async {
      await paths.ensureLayout();
      final image = File('${paths.libraryItems}/offline.png');
      final a = solidPng(220, 40, 10), b = solidPng(25, 40, 230);
      await image.writeAsBytes(a, flush: true);
      final original = (await repository.scan()).single;
      final stamp = await image.lastModified();
      final watching = repository.watch().listen((_) {});
      await repository.scan();
      await watching.cancel();
      await image.writeAsBytes(b, flush: true);
      await image.setLastModified(stamp);
      final resumed = (await repository.scan()).single;
      expect(resumed.id, isNot(original.id));
      expect(resumed.contentHash, sha256.convert(b).toString());
      await image.writeAsBytes(a, flush: true);
      await image.setLastModified(stamp);
      final reopened = (await LocalLibraryRepository(
        paths: paths,
      ).scan()).single;
      expect(reopened.id, original.id);
      expect(reopened.contentHash, original.contentHash);
    },
  );

  test(
    'watch attachment reconciles changes made after the preceding scan',
    () async {
      await paths.ensureLayout();
      final image = File('${paths.libraryItems}/handoff.png');
      await image.writeAsBytes(solidPng(220, 40, 10), flush: true);
      await repository.scan();
      final stamp = await image.lastModified();
      final replacement = solidPng(25, 40, 230);
      // No watch exists yet, so this change cannot produce a received event.
      await image.writeAsBytes(replacement, flush: true);
      await image.setLastModified(stamp);
      final reconciled = Completer<String>();
      final watch = LibraryWatchCoordinator(
        store: repository,
        refresh: () async {
          final asset = (await repository.scan()).single;
          if (!reconciled.isCompleted) reconciled.complete(asset.contentHash!);
        },
        onChanged: () {},
      );
      try {
        watch.start();
        expect(
          await reconciled.future.timeout(const Duration(seconds: 10)),
          sha256.convert(replacement).toString(),
        );
      } finally {
        await watch.suspend();
        watch.dispose();
      }
    },
  );

  test('real watch invalidates same-size same-mtime content and thumbnails', () async {
    await paths.ensureLayout();
    final image = File('${paths.libraryItems}/same-stat.png');
    final firstBytes = solidPng(220, 40, 10);
    final secondBytes = solidPng(25, 40, 230);
    expect(firstBytes.length, secondBytes.length);
    await image.writeAsBytes(firstBytes, flush: true);
    final before = (await repository.scan()).single;
    final thumbnailBefore = await File(before.thumbnailPath!).readAsBytes();
    final stamp = await image.lastModified();
    final notified = Completer<void>();
    final subscription = repository.watch().listen((event) {
      if (!notified.isCompleted) notified.complete();
    });
    try {
      await image.writeAsBytes(secondBytes, flush: true);
      await image.setLastModified(stamp);
      await notified.future.timeout(const Duration(seconds: 10));
      final after = (await repository.scan()).single;
      expect(after.id, isNot(before.id));
      expect(after.contentHash, sha256.convert(secondBytes).toString());
      expect(after.palette, isNot(before.palette));
      expect(after.thumbnailPath, isNot(before.thumbnailPath));
      expect(
        await File(after.thumbnailPath!).readAsBytes(),
        isNot(thumbnailBefore),
      );
      // A second scan retains the newly derived identity and cached thumbnail.
      final cached = (await repository.scan()).single;
      expect(cached.id, after.id);
      expect(cached.thumbnailPath, after.thumbnailPath);
    } finally {
      await subscription.cancel();
    }
  });

  test(
    'imports an image into the portable library and restores metadata',
    () async {
      final source = File('test/fixtures/images/iceland-coast.png').absolute;

      final imported = await repository.importFiles([source.path]);
      final restored = await repository.scan();

      expect(imported, hasLength(1));
      expect(restored, hasLength(1));
      expect(restored.single.id, imported.single.id);
      expect(restored.single.assetPath, startsWith(paths.libraryItems));
      expect(restored.single.width, greaterThan(0));
      expect(restored.single.height, greaterThan(0));
      expect(restored.single.sourceUri, startsWith('file:'));
      expect(restored.single.thumbnailPath, isNotNull);
      expect(restored.single.thumbnailPath, startsWith(paths.thumbnails));
      expect(File(restored.single.thumbnailPath!).existsSync(), isTrue);
      expect(File(paths.libraryCatalogFile).existsSync(), isTrue);
      final renamed = File(restored.single.assetPath)
          .renameSync('${paths.libraryItems}/renamed.png');
      expect((await repository.scan()).single.id, imported.single.id);
      final duplicate = renamed.copySync('${root.path}/another-name.png');
      expect(await repository.importFiles([duplicate.path]), hasLength(1));
      expect(repository.lastImportReport?.duplicates, 1);
    },
  );

  test('deduplicates repeated imports and ignores unreadable images', () async {
    final source = File('test/fixtures/images/alpine-stillness.png').absolute;
    await repository.importFiles([source.path, source.path]);
    File('${paths.libraryItems}${Platform.pathSeparator}broken.png')
        .writeAsStringSync('not an image');

    final restored = await repository.scan();

    expect(restored, hasLength(1));
    expect(
      Directory(paths.libraryItems)
          .listSync()
          .whereType<File>()
          .where((file) => file.path.endsWith('.png')),
      hasLength(2),
    );
    expect(repository.lastImportReport?.requested, 2);
    expect(repository.lastImportReport?.imported, 1);
    expect(repository.lastImportReport?.duplicates, 1);
    expect(repository.lastScanReport?.available, 1);
    expect(repository.lastScanReport?.unreadable, 1);
  });

  test('renames same-name imports with different contents', () async {
    final firstDirectory = Directory('${root.path}/first')..createSync();
    final secondDirectory = Directory('${root.path}/second')..createSync();
    final first = File('${firstDirectory.path}/wallpaper.png');
    final second = File('${secondDirectory.path}/wallpaper.png');
    File('test/fixtures/images/iceland-coast.png').copySync(first.path);
    File('test/fixtures/images/alpine-stillness.png').copySync(second.path);

    final restored = await repository.importFiles([first.path, second.path]);

    expect(restored, hasLength(2));
    expect(restored.map((asset) => asset.id).toSet(), hasLength(2));
    expect(
      restored.map((asset) => File(asset.assetPath).uri.pathSegments.last),
      containsAll(<String>['wallpaper.png', 'wallpaper-2.png']),
    );
    expect(repository.lastImportReport?.imported, 2);
    expect(repository.lastImportReport?.renamed, 1);
    expect(repository.lastImportReport?.hasConflicts, isTrue);
  });

  test(
    'reuses persistent thumbnails and removes stale thumbnail files',
    () async {
      final source = File('test/fixtures/images/iceland-coast.png').absolute;
      final imported = await repository.importFiles([source.path]);
      final thumbnailPath = imported.single.thumbnailPath!;
      final firstModified = File(thumbnailPath).lastModifiedSync();

      final restored = await repository.scan();
      expect(restored.single.thumbnailPath, thumbnailPath);
      expect(File(thumbnailPath).lastModifiedSync(), firstModified);

      File(restored.single.assetPath).deleteSync();
      expect(await repository.scan(), isEmpty);
      expect(File(thumbnailPath).existsSync(), isFalse);
    },
  );

  test('workspace initialize and resume perform a single verified scan and expose cached snapshot first', () async {
    await paths.ensureLayout();
    final image = File('${paths.libraryItems}/startup.png');
    final first = solidPng(220, 40, 10);
    final second = solidPng(25, 40, 230);
    await image.writeAsBytes(first, flush: true);
    final seeded = (await repository.scan()).single;
    final cached = await repository.readCachedSnapshot();
    expect(cached, hasLength(1));
    expect(cached.single.id, seeded.id);
    expect(cached.single.thumbnailPath, seeded.thumbnailPath);

    final counting = _CountingLocalRepository(paths: paths);
    final core = MemoryCoreBridge();
    final controller = LibraryWorkspaceController(
      core: core,
      localStore: counting,
      libraryItemsPath: paths.libraryItems,
      metadata: LibraryMetadataService(core),
      contentPolicy: ContentPolicyController(core),
    );
    try {
      await controller.initialize();
      await controller.pending;
      expect(counting.scans, 1);
      expect(controller.assets.single.id, seeded.id);

      // Replace with identical byte length & mtime while suspended.
      await controller.suspend();
      final stamp = await image.lastModified();
      await image.writeAsBytes(second, flush: true);
      await image.setLastModified(stamp);

      await controller.resume();
      await controller.pending;
      expect(counting.scans, 2);
      expect(
        controller.assets.single.contentHash,
        sha256.convert(second).toString(),
      );
      expect(controller.assets.single.id, isNot(seeded.id));
    } finally {
      await controller.suspend();
      controller.dispose();
    }
  });

  test('scan preserves Rust source thumbnails and image-preview renders in shared thumbnails directory', () async {
    await paths.ensureLayout();
    final image = File('${paths.libraryItems}/local.png');
    await image.writeAsBytes(solidPng(30, 80, 140), flush: true);

    final sourceThumb = File('${paths.thumbnails}/src-abc123.jpg');
    final previewRender = File('${paths.thumbnails}/image-preview-xyz.png');
    final staleLocal = File(
      '${paths.thumbnails}/0123456789abcdef0123456789abcdef.png',
    );
    await sourceThumb.writeAsBytes(const [1, 2, 3, 4], flush: true);
    await previewRender.writeAsBytes(const [5, 6, 7, 8], flush: true);
    await staleLocal.writeAsBytes(const [9, 10, 11, 12], flush: true);

    final assets = await repository.scan();
    expect(assets, hasLength(1));
    expect(sourceThumb.existsSync(), isTrue);
    expect(previewRender.existsSync(), isTrue);
    expect(staleLocal.existsSync(), isFalse);
  });
}
