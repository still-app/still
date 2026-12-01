// Opt-in Release AOT measurement of real file codecs, caches and native SQLite.
// This entry point does not run the application UI or touch the desktop.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:still_desktop/features/library_workspace/controller.dart';
import 'package:still_desktop/models/wallpaper_asset.dart';
import 'package:still_desktop/platform/portable_paths.dart';
import 'package:still_desktop/services/content_policy_controller.dart';
import 'package:still_desktop/services/core_bridge.dart';
import 'package:still_desktop/services/library_metadata_service.dart';
import 'package:still_desktop/services/local_library_repository.dart';

import 'benchmark_support/pre_recovery_repository.dart' as previous;

void require(bool condition, String message) {
  if (!condition) throw StateError(message);
}

Future<Map<String, List<int>>> thumbnailStats(PortablePaths paths) async => {
  for (final entry in await Directory(paths.thumbnails).list().toList())
    if (entry is File)
      entry.path: [
        await entry.length(),
        (await entry.lastModified()).microsecondsSinceEpoch,
      ],
};

Future<void> main(List<String> arguments) async {
  WidgetsFlutterBinding.ensureInitialized();
  final env = Platform.environment;
  final root = Directory(env['STILL_BENCH_ROOT']!).absolute;
  final mode = env['STILL_BENCH_MODE']!;
  final output = File('${root.path}/$mode.json');
  require(!await output.exists(), 'Use a fresh output mode/root');
  require(kReleaseMode, 'Benchmark must be compiled in release mode');
  final manifest = jsonDecode(
    await File('${root.path}/fixtures.json').readAsString(),
  ) as Map;
  final expected = (manifest['files'] as List).cast<Map>();
  final paths = PortablePaths.discover(root: '${root.path}/profile');
  final library = File(env['STILL_TEST_CORE_LIBRARY']!).absolute;
  final report = <String, Object?>{
    'passed': false,
    'platform': Platform.operatingSystem,
    'os': Platform.operatingSystemVersion,
    'release_aot': kReleaseMode,
    'mode': mode,
    'image_count': expected.length,
    'image_bytes': manifest['total_bytes'],
    'native_library_sha256': sha256
        .convert(await library.readAsBytes())
        .toString(),
    'gui_exercised': false,
    'network_exercised': false,
    'os_file_cache_flushed': false,
  };
  final metrics = <String, Object?>{};
  report['metrics'] = metrics;
  final core = NativeCoreBridge.discover(
    paths: paths,
    libraryPath: library.path,
  );
  final repository = LocalLibraryRepository(paths: paths, core: core);
  LibraryWorkspaceController? controller;
  StreamSubscription<FileSystemEvent>? watch;
  Future<T> timed<T>(String name, Future<T> Function() action) async {
    final timer = Stopwatch()..start();
    var ticks = 0, largestLag = 0;
    var last = timer.elapsedMicroseconds;
    final heartbeat = Timer.periodic(const Duration(milliseconds: 10), (_) {
      final now = timer.elapsedMicroseconds;
      final gap = now - last;
      last = now;
      if (gap > largestLag) largestLag = gap;
      ticks++;
    });
    try {
      return await action();
    } finally {
      final tail = timer.elapsedMicroseconds - last;
      if (tail > largestLag) largestLag = tail;
      heartbeat.cancel();
      timer.stop();
      metrics[name] = {
        'elapsed_ms': timer.elapsedMicroseconds / 1000,
        'heartbeat_ticks': ticks,
        'largest_observed_heartbeat_gap_ms': largestLag / 1000,
      };
    }
  }

  void checkAssets(List<WallpaperAsset> assets) {
    require(assets.length == expected.length, 'Visible item count changed');
    final hashes = assets.map((a) => a.contentHash).toSet();
    require(
      expected.every((e) => hashes.contains(e['sha256'])),
      'Content identity mismatch',
    );
  }

  try {
    if (mode == 'prepare') {
      final assets = await timed(
        manifest['cache_seeded'] == true
            ? 'prepare_verify_seeded_cache'
            : 'initial_inspect_and_thumbnails',
        repository.scan,
      );
      checkAssets(assets);
      await timed(
        'initial_native_index',
        () => core.request('scan_path', {
          'path': paths.libraryItems,
          'known_content_hashes': repository.scannedContentHashes,
        }),
      );
      await core.request('set_favorite', {
        'asset_id': assets.first.id,
        'favorite': true,
      });
      final metadata = LibraryMetadataService(core);
      final doc = await metadata.read(assets.first);
      await metadata.save(
        assets.first,
        expectedRevision: doc.revision,
        patch: {LibraryMetadataField.title: 'Benchmark preserved title'},
      );
      report['edited_asset_id'] = assets.first.id;
      metadata.dispose();
    } else {
      final prepared = jsonDecode(
        await File('${root.path}/prepare.json').readAsString(),
      ) as Map;
      require(prepared['passed'] == true, 'Prepare must succeed first');
      final before = await thumbnailStats(paths);
      final catalogDigest = sha256
          .convert(await File(paths.libraryCatalogFile).readAsBytes())
          .toString();
      checkAssets(await timed('current_cold_repository_scan', repository.scan));
      report['cold_scan_native_hashes'] =
          repository.lastScanReport!.nativeHashedFiles;
      require(
        repository.lastScanReport!.nativeHashedFiles == expected.length,
        'Native hashing fast path not exercised',
      );
      final legacy = previous.LocalLibraryRepository(paths: paths);
      final baseline = await timed(
        'pre_recovery_stat_only_repository_scan',
        legacy.scan,
      );
      require(
        baseline.length == expected.length,
        'Baseline item count mismatch',
      );
      watch = repository.watch().listen((_) {});
      checkAssets(
        await timed('current_watch_attach_reconciliation', repository.scan),
      );
      for (var i = 0; i < 3; i++) {
        checkAssets(
          await timed('current_continuous_watch_scan_$i', repository.scan),
        );
      }
      report['continuous_scan_native_hashes'] =
          repository.lastScanReport!.nativeHashedFiles;
      require(
        repository.lastScanReport!.nativeHashedFiles == 0,
        'Continuous watch unexpectedly rehashed files',
      );
      await watch.cancel();
      watch = null;
      checkAssets(
        await timed('current_disconnected_repository_scan', repository.scan),
      );
      controller = LibraryWorkspaceController(
        core: core,
        localStore: LocalLibraryRepository(paths: paths, core: core),
        libraryItemsPath: paths.libraryItems,
        metadata: LibraryMetadataService(core),
        contentPolicy: ContentPolicyController(core),
      );
      double? firstPaintCachedMs;
      final initWatch = Stopwatch()..start();
      void captureFirstPaint() {
        if (firstPaintCachedMs == null &&
            controller!.assets.length == expected.length) {
          firstPaintCachedMs = initWatch.elapsedMicroseconds / 1000;
        }
      }

      controller.addListener(captureFirstPaint);
      await timed('current_workspace_initialize_and_watch_reconcile', () async {
        await controller!.initialize();
        await controller!.pending;
      });
      controller.removeListener(captureFirstPaint);
      initWatch.stop();
      metrics['current_workspace_first_paint_cached_ms'] = firstPaintCachedMs;
      checkAssets(controller.assets);
      void checkEdit() {
        final a = controller!.asset(prepared['edited_asset_id'] as String);
        require(
          a != null && a.favorite && a.title == 'Benchmark preserved title',
          'Persisted favorite/title lost',
        );
      }

      checkEdit();
      await timed('current_workspace_hot_refresh', controller.refreshLocal);
      await controller.suspend();
      await timed('current_workspace_resume_and_watch_reconcile', () async {
        await controller!.resume();
        await controller!.pending;
      });
      checkAssets(controller.assets);
      checkEdit();
      await controller.suspend();
      controller.dispose();
      controller = null;
      final after = await thumbnailStats(paths);
      require(
        mapEquals(
          before.map((k, v) => MapEntry(k, v.join(':'))),
          after.map((k, v) => MapEntry(k, v.join(':'))),
        ),
        'Cached thumbnails were rewritten',
      );
      require(
        sha256
                .convert(await File(paths.libraryCatalogFile).readAsBytes())
                .toString() ==
            catalogDigest,
        'Unchanged catalog was rewritten',
      );
      report['unchanged_thumbnail_count'] = after.length;
      report['thumbnail_metadata_unchanged'] = true;
      report['catalog_digest_unchanged'] = true;
      report['favorite_and_title_retained'] = true;
    }
    report['passed'] = true;
  } catch (error, stack) {
    report['error'] = error.toString();
    report['stack'] = stack.toString();
  } finally {
    await watch?.cancel();
    if (controller != null) {
      await controller.suspend();
      controller.dispose();
    }
    await core.closeUnusedProfileLease();
    report['process_max_rss_bytes'] = ProcessInfo.maxRss;
    report['process_rss_bytes_at_exit'] = ProcessInfo.currentRss;
    await output.writeAsString(
      const JsonEncoder.withIndent('  ').convert(report),
    );
  }
  exit(report['passed'] == true ? 0 : 1);
}
