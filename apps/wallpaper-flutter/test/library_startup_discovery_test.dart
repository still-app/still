import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:still_desktop/platform/portable_paths.dart';
import 'package:still_desktop/platform/wallpaper_platform.dart';
import 'package:still_desktop/state/still_app_state.dart';

import 'support/library_workspace_fixture.dart';
import 'support/ui_test_core.dart';
import 'support/ui_test_persistence.dart';
import 'support/ui_test_platform.dart';

const _downloadId = 'e0d72b52-3a5f-4556-a58b-2b0fbebccdad';
const _sourceId = 'startup-apod';
const _pluginId = 'org.wallpaper.source.nasa-apod';

/// Only the provider request is stalled. Catalog reads and platform discovery
/// remain real State operations, so an accidental await of fetching is visible.
class _PausedSourceCore extends MemoryCoreBridge {
  _PausedSourceCore() {
    instances[_sourceId] = {
      'instance': {
        'id': _sourceId,
        'plugin_id': _pluginId,
        'name': 'NASA APOD',
        'enabled': true,
        'use_proxy': false,
        'config': <String, Object?>{},
      },
      'contents': [
        {
          'id': 'daily',
          'name': 'Daily image',
          'enabled': true,
          'config': <String, Object?>{},
        },
      ],
      'configuredSecrets': <String>[],
      'folders': <Object?>[],
    };
  }

  final started = Completer<void>();
  final release = Completer<void>();
  int previewCalls = 0, importCalls = 0;
  bool imported = false;

  @override
  Future<Object?> request(
    String operation, [
    Map<String, Object?> arguments = const {},
  ]) async {
    if (operation == 'sources' && arguments['command'] == 'preview') {
      previewCalls++;
      if (!started.isCompleted) started.complete();
      await release.future;
      return {
        'items': [
          {'id': 'daily-photo', 'title': 'New source photograph'},
        ],
        'preview_token': 'startup-preview',
        'next_cursor': null,
      };
    }
    if (operation == 'sources' && arguments['command'] == 'import') {
      importCalls++;
      imported = true;
      return {'imported': 1, 'reused': 0, 'failed': <String>[]};
    }
    if (operation == 'snapshot') {
      return {
        'assets': [
          if (imported)
            {
              'id': _downloadId,
              'local_path': File('test/fixtures/images/alpine-stillness.png')
                  .absolute
                  .path,
              'title': 'New source photograph',
              'description': 'The source story arrived with the photograph.',
              'source_plugin_id': _pluginId,
              'source_page_url': 'https://example.com/daily-photo',
              'width': 128,
              'height': 128,
            },
        ],
        'sourceMemberships': [
          if (imported) {'assetId': _downloadId, 'sourceInstanceId': _sourceId},
        ],
      };
    }
    return super.request(operation, arguments);
  }
}

class _DiscoveryPlatform extends FakeWallpaperPlatform {
  int capabilityReads = 0, displayReads = 0;

  @override
  Future<WallpaperPlatformCapabilities> capabilities() {
    capabilityReads++;
    return super.capabilities();
  }

  @override
  Future<List<DisplayDescriptor>> listDisplays() {
    displayReads++;
    return super.listDisplays();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('startup discovers displays while its first source page is pending', () async {
    final root = await Directory.systemTemp.createTemp('still-startup-feed-');
    final core = _PausedSourceCore();
    final platform = _DiscoveryPlatform();
    final store = WorkspaceStore();
    final state = StillAppState(
      coreBridge: core,
      wallpaperService: FakeWallpaperApplicationService(
        paths: PortablePaths.discover(root: root.path),
        platform: platform,
      ),
      stateRepository: MemoryAppStateRepository(),
      localLibraryRepository: store,
      coreCacheStore: RecordingCoreCacheStore(),
      portableDataStore: RecordingPortableDataStore(),
      startupService: MemoryStartupService(),
      logSink: const MemoryLogSink(),
    );
    final initialization = state.initialize();
    try {
      // No widget/scroll event starts this request: initialization must ask the
      // feed owner to load missing sources even when a cached image exists.
      await core.started.future.timeout(const Duration(seconds: 5));
      await initialization.timeout(const Duration(seconds: 2));
      expect(core.release.isCompleted, isFalse);
      expect(state.initializationComplete, isTrue);
      expect(platform.capabilityReads, greaterThan(0));
      expect(platform.displayReads, greaterThan(0));
      expect(state.wallpaperSession.view.canSetDesktop, isTrue);
      expect(state.wallpaperSession.displays.view.displays.first.width, 2560);
      expect(state.wallpaperSession.displays.view.displays.first.height, 1440);
      expect(
        state.library.view.visible.map((asset) => asset.id),
        contains(workspaceAssetId),
      );
      expect(
        state.library.assets.map((asset) => asset.id),
        isNot(contains(_downloadId)),
      );

      var reentrantFinished = false;
      final reentrant = state.library.ensureMore(nearEnd: true).then((_) {
        reentrantFinished = true;
      });
      var drained = false;
      final pending = state.library.pending.then((_) => drained = true);
      await Future<void>.delayed(Duration.zero);
      expect(core.previewCalls, 1);
      expect(reentrantFinished, isFalse);
      expect(drained, isFalse);

      core.release.complete();
      await Future.wait([pending, reentrant])
          .timeout(const Duration(seconds: 5));
      expect(core.importCalls, 1);
      expect(state.sources.busy, isFalse);
      expect(state.library.view.feed.loading, isFalse);
      expect(
        state.library.view.visible.map((asset) => asset.id),
        containsAll([workspaceAssetId, _downloadId]),
      );
      final downloaded = state.library.asset(_downloadId)!;
      expect(downloaded.sourceInstanceIds, [_sourceId]);
      expect(
        downloaded.description,
        'The source story arrived with the photograph.',
      );
    } finally {
      if (!core.release.isCompleted) core.release.complete();
      await initialization;
      await state.library.pending;
      state.dispose();
      await store.changes.close();
      await root.delete(recursive: true);
    }
  });
}
