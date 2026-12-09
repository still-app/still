import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:still_desktop/features/library_workspace/controller.dart';
import 'package:still_desktop/models/wallpaper_asset.dart';
import 'package:still_desktop/services/automation_controller.dart';
import 'package:still_desktop/services/content_policy_controller.dart';
import 'package:still_desktop/services/core_bridge.dart';
import 'package:still_desktop/services/library_metadata_service.dart';

import 'support/library_workspace_fixture.dart';

class _AutomaticWallpaperCore extends WorkspaceCore {
  int plans = 0;

  @override
  Future<Object?> request(
    String operation, [
    Map<String, Object?> arguments = const {},
  ]) {
    if (operation == 'plan_rules') plans++;
    return super.request(operation, arguments);
  }
}

Future<AutomationController> _attachAutomation(WorkspaceFixture fixture) async {
  final root = await Directory.systemTemp.createTemp(
    'still-library-automatic-',
  );
  final runtime = AutomationController(
    core: fixture.core,
    configurationPath: '${root.path}/automation.json',
    displayIds: () => const [],
    applyAction: (_, _) async {},
  );
  fixture.controller.attachAutomation(runtime);
  await runtime.initialize(const {'intervalSeconds': 5});
  addTearDown(() async {
    await runtime.suspend();
    runtime.dispose();
    await root.delete(recursive: true);
  });
  return runtime;
}

class _MissingNativeCapabilities extends WorkspaceCore {
  @override
  Future<Object?> request(
    String operation, [
    Map<String, Object?> arguments = const {},
  ]) {
    if (const {
      'library_metadata',
      'scan_path',
      'snapshot',
      'content_policy',
    }.contains(operation)) {
      return Future.error(
        CoreBridgeRequestException('Unsupported native operation: $operation'),
      );
    }
    return super.request(operation, arguments);
  }
}

class _PagingCore extends WorkspaceCore {
  _PagingCore() {
    instances['remote-source'] = {
      'instance': {
        'id': 'remote-source',
        'plugin_id': 'source.example',
        'name': 'A real configured source',
        'enabled': true,
        'use_proxy': false,
        'config': <String, Object?>{},
      },
      'contents': [
        {
          'id': 'content-a',
          'name': 'Gallery',
          'enabled': true,
          'config': <String, Object?>{},
        },
      ],
      'configuredSecrets': <String>[],
      'folders': <Object?>[],
    };
  }
  bool failPreview = true;
  @override
  Future<Object?> request(
    String operation, [
    Map<String, Object?> arguments = const {},
  ]) async {
    if (operation == 'sources' && arguments['command'] == 'preview') {
      if (failPreview) throw StateError('Temporary source failure');
      return {
        'items': [
          {'id': 'new-picture'},
        ],
        'preview_token': 'page-one',
        'next_cursor': null,
      };
    }
    if (operation == 'sources' && arguments['command'] == 'import') {
      final imported = workspacePicture(
        id: 'adc3d635-d637-4769-95bd-6c5331bed120',
        file: 'alpine-stillness.png',
      );
      records.add({
        'id': imported.id,
        'local_path': imported.assetPath,
        'source_plugin_id': 'source.example',
        'title': 'Fetched photograph',
        'width': 2560,
        'height': 1440,
      });
      return {'imported': 1, 'reused': 0, 'failed': <String>[]};
    }
    return super.request(operation, arguments);
  }
}

class _RecoveringSnapshotCore extends WorkspaceCore {
  bool ready = false;
  @override
  Future<Object?> request(
    String operation, [
    Map<String, Object?> arguments = const {},
  ]) {
    if (operation == 'snapshot' && !ready)
      return Future.error(StateError('Snapshot temporarily unavailable'));
    return super.request(operation, arguments);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('disabled sources keep their saved image identity without offering unused providers', () async {
    final fixture = await WorkspaceFixture.create();
    fixture.controller.setSourceCatalog(
      const [],
      knownSources: const [
        WallpaperSource('source.example', 'Example photographs'),
        WallpaperSource('source.unused', 'Unused provider'),
      ],
    );
    expect(
      fixture.controller.assets.single.source.label,
      'Example photographs',
    );
    expect(
      fixture.controller.sourceChoices.map((source) => source.label),
      contains('Example photographs'),
    );
    expect(
      fixture.controller.sourceChoices.map((source) => source.name),
      isNot(contains('source.unused')),
    );
    fixture.controller.setQuery(
      const LibraryQuery(sourceFilters: {'source.example'}),
    );
    await fixture.controller.ensureMore(nearEnd: true);
    expect(fixture.controller.view.visible.single.id, workspaceAssetId);
  });

  test('a healthy source reread clears its old capability failure and hydrates original source text', () async {
    final backend = _RecoveringSnapshotCore();
    final fixture = await WorkspaceFixture.create(backend: backend);
    expect(fixture.controller.view.error, contains('sources:'));
    expect(fixture.controller.assets.single.title, 'Local filename');
    backend.ready = true;
    await fixture.controller.refreshSources();
    expect(fixture.controller.assets.single.title, 'Source title');
    expect(fixture.controller.view.error, isNull);
  });

  test(
    'near-end checks without buffered pages or fetch work do not notify',
    () async {
      final fixture = await WorkspaceFixture.create();
      var notifications = 0;
      fixture.controller.addListener(() => notifications++);
      await fixture.controller.ensureMore(nearEnd: true);
      await fixture.controller.ensureMore(nearEnd: true);
      expect(notifications, 0);
    },
  );

  test('home source retry exposes precise failure ownership and publishes fetched pictures through the workspace', () async {
    final backend = _PagingCore();
    final fixture = await WorkspaceFixture.create(backend: backend);
    await fixture.sources.load();
    await fixture.controller.updateSources();
    final failed = fixture.controller.view.feed.instances.single;
    expect(failed.id, 'remote-source');
    expect(failed.failures.keys, ['content-a']);
    expect(failed.failures['content-a'], contains('Temporary source failure'));
    expect(fixture.controller.assets, hasLength(1));
    backend.failPreview = false;
    await fixture.controller.retrySources();
    expect(fixture.controller.assets, hasLength(2));
    expect(fixture.controller.view.visible.map((asset) => asset.title), [
      'Source title',
      'Fetched photograph',
    ]);
    expect(fixture.controller.view.feed.instances.single.failures, isEmpty);
    expect(fixture.controller.view.feed.hasUnfetched, isFalse);
    expect(fixture.controller.view.feed.hasMore, isFalse);
  });

  test('missing native metadata and auxiliary services report failure while local originals remain browsable', () async {
    final fixture = await WorkspaceFixture.create(
      backend: _MissingNativeCapabilities(),
      restored: const LibrarySavedState(
        favoriteIds: {workspaceAssetId},
        selectedAssetId: workspaceAssetId,
      ),
    );
    final library = fixture.controller;
    expect(library.assets.single.id, workspaceAssetId);
    expect(library.view.visible.single.assetPath, workspacePicture().assetPath);
    expect(library.view.visible.single.title, 'Local filename');
    expect(library.view.visible.single.favorite, isTrue);
    expect(library.view.selected?.id, workspaceAssetId);
    expect(library.metadata.available, isFalse);
    expect(library.metadata.loadError, contains('library_metadata'));
    expect(library.coreFavoritesReady, isFalse);
    expect(
      library.view.error,
      allOf(
        contains('metadata:'),
        contains('index:'),
        contains('sources:'),
        contains('ordering:'),
      ),
    );
    expect(library.view.watchHealth, LibraryWatchHealth.watching);
    await library.refreshLocal();
    expect(library.view.visible.single.id, workspaceAssetId);
    expect(library.view.error, contains('metadata:'));
  });

  test('scan/source/metadata refreshes keep raw originals, membership, favorite and stable selection', () async {
    final fixture = await WorkspaceFixture.create(
      restored: const LibrarySavedState(
        favoriteIds: {workspaceAssetId},
        selectedAssetId: workspaceAssetId,
      ),
    );
    final library = fixture.controller;
    expect(library.view.visible.single.sourceInstanceIds, ['a', 'b']);
    expect(library.view.selected?.id, workspaceAssetId);
    final document = await library.metadata.read(library.view.selected!);
    await library.metadata.save(
      library.view.selected!,
      expectedRevision: document.revision,
      patch: {LibraryMetadataField.title: 'My title'},
    );
    fixture.core.memberships = ['b'];
    await library.refreshLocal();
    expect(library.assets.single.title, 'My title');
    expect(library.assets.single.description, 'Source story');
    expect(library.assets.single.sourceInstanceIds, ['b']);
    expect(library.assets.single.favorite, isTrue);
    expect(library.view.selected?.id, workspaceAssetId);
    expect(fixture.store.assets.single.title, 'Local filename');
    expect(fixture.core.records.single['title'], 'Source title');
    expect(library.coreFavoritesReady, isTrue);
    expect(library.savedState.favoriteIds, {workspaceAssetId});
    expect(() => library.catalog.assets.clear(), throwsUnsupportedError);
    expect(
      fixture.events.any(
        (event) => event.domains.contains(LibraryChangeDomain.catalog),
      ),
      isTrue,
    );
  });

  test('each view owns query and scroll; filtering/removing favorites updates selection immediately', () async {
    final fixture = await WorkspaceFixture.create();
    final library = fixture.controller;
    library.setView(LibraryView.saved);
    library.setQuery(
      const LibraryQuery(search: 'source story', scrollOffset: 12),
    );
    expect(library.view.visible, hasLength(1));
    library.select(workspaceAssetId);
    await library.setFavorite(workspaceAssetId, true);
    library.setView(LibraryView.favorites);
    var scrollNotifications = 0;
    library.addListener(() => scrollNotifications++);
    final assetsBeforeScroll = library.view.assets;
    final visibleBeforeScroll = library.view.visible;
    library.setScrollOffset(90, view: LibraryView.saved);
    library.setScrollOffset(140, view: LibraryView.favorites);
    expect(scrollNotifications, 0);
    expect(identical(library.view.assets, assetsBeforeScroll), isTrue);
    expect(identical(library.view.visible, visibleBeforeScroll), isTrue);
    expect(library.view.query.scrollOffset, 140);
    expect(library.view.queries[LibraryView.saved]!.scrollOffset, 90);
    expect(library.view.queries[LibraryView.saved]!.search, 'source story');
    await library.setFavorite(workspaceAssetId, false);
    expect(library.view.visible, isEmpty);
    expect(library.view.selected, isNull);
    expect(library.selectionFor(workspaceAssetId).value, isFalse);
    library.setView(LibraryView.saved);
    expect(library.view.query.search, 'source story');
    library.setQuery(const LibraryQuery(sourceFilters: {}));
    expect(library.view.visible, isEmpty);
  });

  test('local library shows only local and local-folders assets and excludes online sources', () async {
    final fixture = await WorkspaceFixture.create();
    final localFolderImg = workspacePicture(
      id: '11111111-1111-4111-8111-111111111111',
      file: 'alpine-stillness.png',
    );
    final onlineImg = workspacePicture(
      id: '22222222-2222-4222-8222-222222222222',
      file: 'alpine-stillness.png',
    );
    fixture.core.records.addAll([
      {
        'id': localFolderImg.id,
        'local_path': localFolderImg.assetPath,
        'source_plugin_id': 'org.wallpaper.source.local-folders',
        'title': 'Mounted folder photo',
        'width': 1920,
        'height': 1080,
      },
      {
        'id': onlineImg.id,
        'local_path': onlineImg.assetPath,
        'source_plugin_id': 'org.wallpaper.source.unsplash',
        'title': 'Remote Unsplash photo',
        'width': 1920,
        'height': 1080,
      },
    ]);
    await fixture.controller.refreshSources();
    fixture.controller.setView(LibraryView.saved);
    final savedIds = fixture.controller.view.visible.map((a) => a.id).toList();
    expect(savedIds, contains(workspaceAssetId));
    expect(savedIds, contains(localFolderImg.id));
    expect(savedIds, isNot(contains(onlineImg.id)));
  });

  test('dock and automatic workspace share one master; browsing never plans a wallpaper', () async {
    final core = _AutomaticWallpaperCore();
    final fixture = await WorkspaceFixture.create(backend: core);
    final runtime = await _attachAutomation(fixture);
    final second = workspacePicture(
      id: '33333333-3333-4333-8333-333333333333',
      file: 'alpine-stillness.png',
      title: 'Second picture',
    );
    fixture.store.assets = [workspacePicture(), second];
    await fixture.controller.refreshLocal();
    fixture.controller.setView(LibraryView.saved);
    final visibleIds = fixture.controller.view.visible
        .map((a) => a.id)
        .toList();
    expect(visibleIds, hasLength(2));

    expect(await fixture.controller.setPlaying(true), isTrue);
    await Future<void>.delayed(const Duration(milliseconds: 10));
    expect(fixture.controller.view.playing, isTrue);
    expect(runtime.enabled, isTrue);
    expect(core.automationConfig!['enabled'], isTrue);
    final plans = core.plans;
    final intent = runtime.intentGeneration;
    fixture.controller.select(visibleIds[0]);
    fixture.controller.stepSelection(1);
    expect(fixture.controller.view.selected?.id, visibleIds[1]);
    expect(core.plans, plans);
    expect(runtime.intentGeneration, intent);
    expect(runtime.enabled, isTrue);
    fixture.controller.stepSelection(1);
    expect(fixture.controller.view.selected?.id, visibleIds[0]);
    await runtime.setEnabled(false);
    expect(fixture.controller.view.playing, isFalse);
    expect(fixture.controller.playbackStripListenable.value.playing, isFalse);
    expect(await fixture.controller.setPlaying(true), isTrue);
    expect(await fixture.controller.setPlaying(false), isTrue);
    expect(runtime.enabled, isFalse);
  });

  test('maintenance resumes the shared automatic scheduler without changing its saved master', () async {
    final core = _AutomaticWallpaperCore();
    final fixture = await WorkspaceFixture.create(backend: core);
    final runtime = await _attachAutomation(fixture);
    expect(await fixture.controller.setPlaying(true), isTrue);
    await Future<void>.delayed(const Duration(milliseconds: 10));
    await runtime.suspend();
    await fixture.controller.suspend();
    final plans = core.plans;
    expect(await fixture.controller.setPlaying(false), isFalse);
    expect(core.automationConfig!['enabled'], isTrue);
    await fixture.controller.resume();
    await runtime.resume();
    await Future<void>.delayed(const Duration(milliseconds: 10));
    expect(runtime.enabled, isTrue);
    expect(fixture.controller.view.playing, isTrue);
    expect(core.plans, greaterThan(plans));
  });

  test(
    'failed old favorite writes cannot roll back a newer accepted intent',
    () async {
      final fixture = await WorkspaceFixture.create();
      final library = fixture.controller;
      final gate = Completer<Object?>();
      final started = Completer<void>();
      fixture.core
        ..favoriteGate = gate
        ..favoriteStarted = started;
      final first = library.setFavorite(workspaceAssetId, true);
      await started.future;
      final second = library.setFavorite(workspaceAssetId, false);
      gate.completeError(StateError('first write failed'));
      expect(await first, isFalse);
      expect(await second, isTrue);
      expect(library.assets.single.favorite, isFalse);
      expect(library.savedState.favoriteIds, isEmpty);
      expect(fixture.core.favoriteCalls, [true, false]);
    },
  );

  test(
    'taste learns committed favorite changes, excluding failures and repeats',
    () async {
      final fixture = await WorkspaceFixture.create();
      final gate = Completer<Object?>();
      final started = Completer<void>();
      fixture.core
        ..favoriteGate = gate
        ..favoriteStarted = started;
      final failed = fixture.controller.setFavorite(workspaceAssetId, true);
      await started.future;
      gate.completeError(StateError('favorite write failed'));
      expect(await failed, isFalse);
      expect(fixture.controller.taste.signalCount, 0);
      expect(
        await fixture.controller.setFavorite(workspaceAssetId, true),
        isTrue,
      );
      expect(fixture.controller.taste.signalCount, 1);
      expect(
        await fixture.controller.setFavorite(workspaceAssetId, true),
        isTrue,
      );
      expect(fixture.controller.taste.signalCount, 1);
    },
  );

  test('a scan favorite read cannot erase an intent accepted while its snapshot was in flight', () async {
    final fixture = await WorkspaceFixture.create();
    final gate = Completer<void>();
    final started = Completer<void>();
    fixture.core
      ..favoriteRestoreGate = gate
      ..favoriteReadStarted = started;
    final refresh = fixture.controller.refreshLocal();
    await started.future;
    expect(
      await fixture.controller.setFavorite(workspaceAssetId, true),
      isTrue,
    );
    gate.complete();
    await refresh;
    expect(fixture.controller.assets.single.favorite, isTrue);
    expect(fixture.controller.savedState.favoriteIds, {workspaceAssetId});
  });

  for (final desired in [true, false]) {
    test(
      'a committed favorite $desired survives an older snapshot waiting on hidden restoration',
      () async {
        final core = _HiddenRestoreGatedCore();
        final fixture = await WorkspaceFixture.create(backend: core);
        if (!desired) {
          expect(
            await fixture.controller.setFavorite(workspaceAssetId, true),
            isTrue,
          );
        }
        final gate = Completer<void>(), started = Completer<void>();
        core
          ..hiddenGate = gate
          ..hiddenStarted = started;
        final refresh = fixture.controller.refreshLocal();
        await started.future;
        expect(
          await fixture.controller.setFavorite(workspaceAssetId, desired),
          isTrue,
        );
        expect(core.favorites.contains(workspaceAssetId), desired);
        gate.complete();
        await refresh;
        expect(fixture.controller.assets.single.favorite, desired);
        expect(
          fixture.controller.savedState.favoriteIds.contains(workspaceAssetId),
          desired,
        );
        expect(core.favorites.contains(workspaceAssetId), desired);
        expect(core.favoriteCalls.last, desired);
      },
    );
  }

  test('suspend drains an accepted import, rejects new ingress, and resume fresh reads before reopening', () async {
    final fixture = await WorkspaceFixture.create();
    final library = fixture.controller;
    final gate = Completer<List<WallpaperAsset>>();
    fixture.store.importing = gate;
    final importing = library.importFiles(['/incoming/photo.png']);
    await fixture.store.importStarted.future;
    expect(library.view.importing, isTrue);
    var suspended = false;
    final suspension = library.suspend().then((_) => suspended = true);
    await Future<void>.delayed(Duration.zero);
    expect(suspended, isFalse);
    expect(await library.importFiles(['/rejected.png']), isNull);
    expect(fixture.store.imports, 1);
    gate.complete([workspacePicture()]);
    expect(await importing, isNotNull);
    await suspension;
    expect(library.view.watchHealth, LibraryWatchHealth.suspended);
    expect(await library.setFavorite(workspaceAssetId, true), isFalse);
    fixture.core.records = [];
    fixture.store.assets = [];
    await library.resume();
    expect(library.assets, isEmpty);
    expect(library.view.selected, isNull);
    expect(library.view.watchHealth, LibraryWatchHealth.watching);
    expect(library.view.error, isNull);
    expect(fixture.store.scans, 2);
    expect(fixture.store.watches, 2);
  });

  test('identity migration is a typed event and maps only the library-owned restored state', () async {
    final fixture = await WorkspaceFixture.create(
      restored: const LibrarySavedState(
        favoriteIds: {'old-local'},
        selectedAssetId: 'old-local',
      ),
      migrations: const {'old-local': workspaceAssetId},
    );
    expect(fixture.controller.view.selected?.id, workspaceAssetId);
    expect(fixture.controller.savedState.favoriteIds, {workspaceAssetId});
    expect(
      fixture.events
          .where((event) => event.identityMigration.isNotEmpty)
          .single
          .identityMigration,
      {'old-local': workspaceAssetId},
    );
    expect(fixture.controller.identityMigration, {
      'old-local': workspaceAssetId,
    });
  });

  test('watch events coalesce, errors rescan and reconnect, and suspension cancels retries', () async {
    final fixture = await WorkspaceFixture.create();
    fixture.store.changes
      ..add(FileSystemCreateEvent('/image.png', false))
      ..add(FileSystemCreateEvent('/second.png', false));
    await Future<void>.delayed(const Duration(milliseconds: 230));
    await fixture.controller.pending;
    expect(fixture.store.scans, 2);
    fixture.store.changes.addError(StateError('watch interrupted'));
    await Future<void>.delayed(Duration.zero);
    expect(fixture.controller.view.watchHealth, LibraryWatchHealth.recovering);
    await Future<void>.delayed(const Duration(milliseconds: 2050));
    await fixture.controller.pending;
    expect(fixture.store.watches, 2);
    expect(fixture.store.scans, 3);
    await fixture.controller.suspend();
    fixture.store.changes.add(FileSystemCreateEvent('/ignored.png', false));
    await Future<void>.delayed(const Duration(milliseconds: 220));
    expect(fixture.store.scans, 3);
  });

  test('LibraryQuery matches tags, location, colorFilter, portraitOnly, and 4K resolution', () {
    const assetA = WallpaperAsset(
      id: 'a',
      title: 'Mountain Dawn',
      assetPath: '/tmp/a.jpg',
      sourceUri: 'https://example.com/a',
      source: WallpaperSource('org.wallpaper.source.unsplash', 'Unsplash'),
      sourceDetail: 'Unsplash',
      width: 3840,
      height: 2160,
      fileSize: '4.2 MB',
      author: 'Alice',
      license: 'Unsplash',
      palette: [Color(0xFF2B6CB0)],
      tags: ['alpine', 'sunrise'],
      location: 'Dolomites, Italy',
    );
    const assetB = WallpaperAsset(
      id: 'b',
      title: 'Desert Night',
      assetPath: '/tmp/b.jpg',
      sourceUri: 'https://example.com/b',
      source: WallpaperSource.local,
      sourceDetail: 'Local',
      width: 1080,
      height: 1920,
      fileSize: '1.1 MB',
      author: 'Bob',
      license: 'CC0',
      palette: [Color(0xFFD64545)],
      tags: ['stars', 'sand'],
      location: 'Atacama, Chile',
    );

    expect(const LibraryQuery(search: 'alpine').matches(assetA), isTrue);
    expect(const LibraryQuery(search: 'alpine').matches(assetB), isFalse);
    expect(const LibraryQuery(search: 'dolomites').matches(assetA), isTrue);
    expect(
      const LibraryQuery(colorFilter: WallpaperColorFilter.blue)
          .matches(assetA),
      isTrue,
    );
    expect(
      const LibraryQuery(colorFilter: WallpaperColorFilter.blue)
          .matches(assetB),
      isFalse,
    );
    expect(
      const LibraryQuery(colorFilter: WallpaperColorFilter.red).matches(assetB),
      isTrue,
    );
    expect(const LibraryQuery(portraitOnly: true).matches(assetB), isTrue);
    expect(const LibraryQuery(portraitOnly: true).matches(assetA), isFalse);
    expect(
      const LibraryQuery(resolutionFilter: WallpaperResolutionFilter.uhd4k)
          .matches(assetA),
      isTrue,
    );
    expect(
      const LibraryQuery(resolutionFilter: WallpaperResolutionFilter.uhd4k)
          .matches(assetB),
      isFalse,
    );
  });

  test('LibraryWorkspaceController.searchOnline dispatches preview and import with query', () async {
    final recorded = <Map<String, Object?>>[];
    final bridge = _OnlineSearchBridge(recorded);
    final fixture = await WorkspaceFixture.create(backend: bridge);
    await fixture.sources.load();
    fixture.sources.setSearchablePlugins(const [
      'org.wallpaper.source.wallhaven',
    ]);
    expect(fixture.controller.canSearchOnline, isTrue);

    final result = await fixture.controller.searchOnline('cyberpunk');
    expect(result.imported, 1);
    expect(recorded.map((c) => c['command']), [
      'list_instances',
      'preview',
      'import',
    ]);
    expect(recorded[1]['query'], 'cyberpunk');
    expect(recorded[2]['query'], 'cyberpunk');
    expect(recorded[2]['preview_token'], 'search-tok');
  });

  test('LibraryWorkspaceController.ensureMore does not toggle feed loading or fetch online when home already has a cached page', () async {
    final recorded = <Map<String, Object?>>[];
    final tempDir = await Directory.systemTemp.createTemp('still-cached-page-');
    addTearDown(() => tempDir.delete(recursive: true));
    final sampleBytes = File('test/fixtures/images/iceland-coast.png')
        .readAsBytesSync();
    final snapshotAssets = [
      for (var i = 0; i < 28; i++)
        () {
          final file = File('${tempDir.path}/cached-$i.png')
            ..writeAsBytesSync(sampleBytes);
          return {
            'id': '00000000-0000-4000-8000-${i.toString().padLeft(12, '0')}',
            'local_path': file.absolute.path,
            'source_plugin_id': 'org.wallpaper.source.wallhaven',
            'title': 'Cached $i',
            'width': 1920,
            'height': 1080,
          };
        }(),
    ];
    final bridge = _OnlineSearchBridge(
      recorded,
      snapshotAssets: snapshotAssets,
    );
    final fixture = await WorkspaceFixture.create(backend: bridge);
    fixture.controller.setSourceCatalog(const [
      WallpaperSource('org.wallpaper.source.wallhaven', 'Wallhaven'),
    ]);
    await fixture.sources.load();
    await fixture.controller.ensureMore(nearEnd: false);
    expect(fixture.controller.view.visible.length, 24);
    expect(fixture.controller.view.feed.hasBuffered, isTrue);
    recorded.clear();

    var masonryRebuilds = 0;
    var feedUpdates = 0;
    fixture.controller.masonryListenable.addListener(() => masonryRebuilds++);
    fixture.controller.feedStateListenable.addListener(() => feedUpdates++);

    await fixture.controller.ensureMore(nearEnd: false);

    expect(masonryRebuilds, 0);
    expect(feedUpdates, 0);
    expect(fixture.controller.view.feed.loading, isFalse);
    expect(
      recorded.where(
        (call) => call['command'] == 'preview' || call['command'] == 'import',
      ),
      isEmpty,
    );
  });

  test('clearSelectionIfHidden preserves a catalog selection outside the first Home page', () async {
    final recorded = <Map<String, Object?>>[];
    final tempDir = await Directory.systemTemp.createTemp('still-hidden-sel-');
    addTearDown(() => tempDir.delete(recursive: true));
    final sampleBytes = File('test/fixtures/images/iceland-coast.png')
        .readAsBytesSync();
    final snapshotAssets = [
      for (var i = 0; i < 30; i++)
        () {
          final file = File('${tempDir.path}/item-$i.png')
            ..writeAsBytesSync(sampleBytes);
          return {
            'id': '00000000-0000-4000-8000-${i.toString().padLeft(12, '0')}',
            'local_path': file.absolute.path,
            'title': 'Asset $i',
            'source_plugin_id': 'org.wallpaper.source.wallhaven',
            'source_page_url': 'https://example.com/$i',
            'width': 1920,
            'height': 1080,
          };
        }(),
    ];
    final targetId = snapshotAssets.last['id']! as String;
    final bridge = _OnlineSearchBridge(
      recorded,
      snapshotAssets: snapshotAssets,
    );
    final fixture = await WorkspaceFixture.create(
      backend: bridge,
      restored: LibrarySavedState(selectedAssetId: targetId),
    );
    fixture.controller.setSourceCatalog(const [
      WallpaperSource('org.wallpaper.source.wallhaven', 'Wallhaven'),
    ]);
    await fixture.sources.load();
    await fixture.controller.ensureMore(nearEnd: false);
    expect(
      fixture.controller.view.visible.any((asset) => asset.id == targetId),
      isFalse,
    );
    expect(fixture.controller.view.selected?.id, targetId);
    fixture.controller.clearSelectionIfHidden();
    expect(fixture.controller.view.selected?.id, targetId);
  });

  test('setTileSize updates view.tileSize, forwards changes, and notifies bootstrap', () async {
    final root = await Directory.systemTemp.createTemp('still-tile-size-');
    addTearDown(() => root.delete(recursive: true));
    final core = WorkspaceCore();
    final store = WorkspaceStore();
    final events = <LibraryChange>[];
    var tileSize = 'comfortable';
    var bootstrapping = true;
    final controller = LibraryWorkspaceController(
      core: core,
      localStore: store,
      libraryItemsPath: root.path,
      metadata: LibraryMetadataService(core),
      contentPolicy: ContentPolicyController(core),
      tileSize: () => tileSize,
      onTileSizeChanged: (next) => tileSize = next,
      isBootstrapping: () => bootstrapping,
      onChanged: events.add,
    );
    addTearDown(() async {
      controller.dispose();
      await store.changes.close();
    });

    expect(controller.view.tileSize, 'comfortable');
    expect(controller.bootstrapping, isTrue);

    var masonryNotifications = 0;
    controller.masonryListenable.addListener(() => masonryNotifications++);

    controller.setTileSize('compact');
    expect(tileSize, 'compact');
    expect(controller.view.tileSize, 'compact');
    expect(events.last.domains, contains(LibraryChangeDomain.diagnostics));
    expect(masonryNotifications, 1);

    controller.setTileSize('large');
    expect(tileSize, 'large');
    expect(controller.view.tileSize, 'large');
    expect(masonryNotifications, 2);

    bootstrapping = false;
    controller.notifyBootstrapChanged();
    expect(controller.bootstrapping, isFalse);
    expect(masonryNotifications, 3);
  });
}

class _OnlineSearchBridge extends WorkspaceCore {
  _OnlineSearchBridge(this.recorded, {this.snapshotAssets = const []});
  final List<Map<String, Object?>> recorded;
  final List<Map<String, Object?>> snapshotAssets;

  @override
  Future<Object?> request(
    String operation, [
    Map<String, Object?> arguments = const {},
  ]) async {
    if (operation == 'snapshot' && snapshotAssets.isNotEmpty) {
      return {'assets': snapshotAssets, 'sourceMemberships': const <Object?>[]};
    }
    if (operation == 'sources') {
      recorded.add(Map<String, Object?>.from(arguments));
      final cmd = arguments['command'];
      if (cmd == 'list_instances') {
        return [
          {
            'instance': {
              'id': 'inst-wh',
              'plugin_id': 'org.wallpaper.source.wallhaven',
              'name': 'Wallhaven',
              'enabled': true,
              'use_proxy': false,
              'config': <String, Object?>{},
            },
            'contents': [
              {
                'id': 'c1',
                'name': 'Feed',
                'enabled': true,
                'config': <String, Object?>{},
              },
            ],
            'configuredSecrets': <String>[],
            'folders': <Object?>[],
            'pluginEnabled': true,
          },
        ];
      }
      if (cmd == 'preview') {
        return {
          'items': [
            {'id': 'wh-1'},
          ],
          'next_cursor': null,
          'preview_token': 'search-tok',
        };
      }
      if (cmd == 'import') {
        return {
          'imported': 1,
          'reused': 0,
          'failed': <String>[],
          'assetIds': ['a1'],
          'nextCursor': null,
          'retryAfterMs': 0,
        };
      }
    }
    return super.request(operation, arguments);
  }
}

class _HiddenRestoreGatedCore extends WorkspaceCore {
  Completer<void>? hiddenGate, hiddenStarted;

  @override
  Future<Object?> request(
    String operation, [
    Map<String, Object?> arguments = const {},
  ]) async {
    if (operation == 'import_hidden_assets') {
      final gate = hiddenGate;
      hiddenGate = null;
      hiddenStarted?.complete();
      hiddenStarted = null;
      await gate?.future;
      return <String>[];
    }
    return super.request(operation, arguments);
  }
}
