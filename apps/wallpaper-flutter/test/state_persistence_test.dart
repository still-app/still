import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:still_desktop/models/persisted_app_data.dart';
import 'package:still_desktop/models/rotation_rule.dart';
import 'package:still_desktop/models/wallpaper_asset.dart';
import 'package:still_desktop/platform/portable_paths.dart';
import 'package:still_desktop/platform/wallpaper_platform.dart';
import 'package:still_desktop/services/app_state_repository.dart';
import 'package:still_desktop/services/core_bridge.dart';
import 'package:still_desktop/services/local_library_repository.dart';
import 'package:still_desktop/services/portable_data_service.dart';
import 'package:still_desktop/services/startup_service.dart';
import 'package:still_desktop/services/sync_service.dart';
import 'package:still_desktop/services/wallpaper_application_service.dart';
import 'package:still_desktop/state/still_app_state.dart';

import 'fixtures/wallpapers.dart';
import 'support/state_fixture_actions.dart';
import 'support/wallpaper_transaction_fixture.dart';

class _MetadataOnlyLeaseBridge implements CoreBridge, RootLeaseBridge {
  @override
  bool get available => false;
  @override
  Future<T> withExclusiveRootLease<T>(Future<T> Function() action) => action();
  @override
  Future<Object?> request(
    String operation, [
    Map<String, Object?> arguments = const {},
  ]) => throw StateError('Metadata fixture has no SQLite');
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'keeps lightweight history when the original asset is unavailable',
    () async {
      final root = Directory.systemTemp.createTempSync(
        'still-missing-history-',
      );
      final repository = _MemoryRepository(
        state: PersistedAppState(
          history: [
            PersistedHistoryItem(
              id: 'removed-history',
              wallpaperId: 'removed-local-file',
              action: 'desktop',
              occurredAt: DateTime.utc(2026, 8, 5, 12),
              title: 'Removed local file',
              assetPath: '/portable/library/removed.jpg',
            ),
          ],
        ),
        settings: const PersistedAppSettings(),
      );
      final model = StillAppState(
        initialWallpapers: _wallpapersWithTestFilePaths(demoWallpapers),
        wallpaperService: WallpaperApplicationService(
          paths: PortablePaths.discover(root: root.path),
          platform: const _ModelTestPlatform(),
        ),
        stateRepository: repository,
        localLibraryRepository: const _EmptyLibraryStore(),
      );
      addTearDown(() => _disposeInitializedModel(model, root));

      final firstInitialization = model.initialize();
      final secondInitialization = model.initialize();
      expect(secondInitialization, same(firstInitialization));
      await Future.wait([firstInitialization, secondInitialization]);

      expect(model.wallpaperSession.history.entries, hasLength(1));
      expect(
        model.wallpaperSession.history.entries.single.wallpaperId,
        'removed-local-file',
      );
      expect(
        model.wallpaperSession.history.entries.single.title,
        'Removed local file',
      );
      expect(
        model.library.assets.any((asset) => asset.id == 'removed-local-file'),
        isFalse,
      );
    },
  );

  test('restores remembered sync authorization without prompting', () async {
    final root = Directory.systemTemp.createTempSync('still-sync-model-');
    final service = _MemorySyncService(
      session: const SyncAccountSession(
        accountId: 'account-1',
        displayName: 'Authorized account',
      ),
    );
    final repository = _MemoryRepository(
      state: const PersistedAppState(),
      settings: const PersistedAppSettings(syncEnabled: true),
    );
    final model = StillAppState(
      wallpaperService: WallpaperApplicationService(
        paths: PortablePaths.discover(root: root.path),
        platform: const _ModelTestPlatform(),
      ),
      stateRepository: repository,
      localLibraryRepository: const _EmptyLibraryStore(),
      syncService: service,
    );
    addTearDown(() => _disposeInitializedModel(model, root));

    await model.initialize();

    expect(service.restoreCalls, 1);
    expect(model.accountWorkspace.signedIn, isTrue);
    expect(model.accountWorkspace.syncEnabled, isTrue);
    expect(model.accountWorkspace.syncAccountDisplayName, 'Authorized account');

    await model.accountWorkspace.signOut();
    await Future<void>.delayed(const Duration(milliseconds: 350));
    expect(service.session, isNull);
    expect(model.accountWorkspace.signedIn, isFalse);
    expect(repository.settings.syncEnabled, isFalse);
  });

  test('queued manual rotation steps commit every target and a failed step preserves bindings', () async {
    final root = Directory.systemTemp.createTempSync('still-rotation-model-');
    final platform = _RecordingWallpaperPlatform();
    final secondScreenEntered = Completer<void>();
    final releaseSecondScreen = Completer<void>();
    platform.beforeDesktop = (id) async {
      if (id == 'two' && !secondScreenEntered.isCompleted) {
        secondScreenEntered.complete();
        await releaseSecondScreen.future;
      }
    };
    final wallpapers = _wallpapersWithTestFilePaths(
      demoWallpapers,
      assetIds: const {
        'iceland': '00000000-0000-4000-8000-000000000001',
        'alpine': '00000000-0000-4000-8000-000000000002',
        'concrete': '00000000-0000-4000-8000-000000000003',
        'salt': '00000000-0000-4000-8000-000000000004',
      },
    );
    final bridge = _RuleExecutingBridge(
      startup: false,
      manualSteps: [wallpapers[0], wallpapers[1], wallpapers[2]],
    );
    final model = StillAppState(
      initialWallpapers: wallpapers,
      wallpaperService: WallpaperApplicationService(
        paths: PortablePaths.discover(root: root.path),
        platform: platform,
      ),
      stateRepository: _MemoryRepository(
        state: const PersistedAppState(),
        settings: const PersistedAppSettings(rotationShuffle: false),
      ),
      localLibraryRepository: const _EmptyLibraryStore(),
      coreBridge: bridge,
    );
    addTearDown(() => _disposeInitializedModel(model, root));
    await model.initialize();
    expect(model.automationWorkspace.view.enabled, isFalse);
    expect(model.basicRotationEnabled, isTrue);

    final firstRotation = model.automationWorkspace.rotateNow();
    final overlappingRotation = model.automationWorkspace.rotateNow();
    addTearDown(() {
      if (!releaseSecondScreen.isCompleted) releaseSecondScreen.complete();
    });
    await secondScreenEntered.future;
    expect(model.automationWorkspace.view.applying, isTrue);
    expect(model.desktopWallpaperFor(1), isNull);
    expect(model.desktopWallpaperFor(2), isNull);
    expect(model.wallpaperSession.history.entries, isEmpty);
    expect(
      bridge.recordedResults,
      isEmpty,
      reason:
          'A multi-screen batch is committed only after every target finishes',
    );
    releaseSecondScreen.complete();
    await Future.wait([firstRotation, overlappingRotation]);

    expect(
      platform.desktopCalls,
      hasLength(4),
      reason: model.wallpaperSession.error,
    );
    expect(platform.desktopCalls.map((call) => call.displayId), [
      'one',
      'two',
      'one',
      'two',
    ]);
    expect(platform.desktopCalls.map((call) => call.imagePath), [
      wallpapers[0].assetPath,
      wallpapers[0].assetPath,
      wallpapers[1].assetPath,
      wallpapers[1].assetPath,
    ]);
    expect(model.library.view.selected?.id, wallpapers[1].id);
    expect(model.desktopWallpaperFor(1)?.id, wallpapers[1].id);
    expect(model.desktopWallpaperFor(2)?.id, wallpapers[1].id);
    expect(model.wallpaperSession.history.entries, hasLength(4));
    expect(
      model.wallpaperSession.history.entries.every(
        (entry) => entry.action == HistoryAction.rotation,
      ),
      isTrue,
    );
    // One operation timestamps its targets together. Stable event ID breaks
    // that tie; physical screen numbering is not their history ordering key.
    expect(
      model.wallpaperSession.history.entries
          .take(2)
          .map((entry) => entry.displayTarget)
          .toSet(),
      {1, 2},
    );
    expect(
      model.wallpaperSession.history.entries
          .skip(2)
          .map((entry) => entry.displayTarget)
          .toSet(),
      {1, 2},
    );
    expect(
      model.wallpaperSession.history.entries
          .take(2)
          .map((entry) => entry.operationId)
          .toSet(),
      hasLength(1),
    );
    expect(
      model.wallpaperSession.history.entries
          .skip(2)
          .map((entry) => entry.operationId)
          .toSet(),
      hasLength(1),
    );
    expect(
      model.wallpaperSession.history.entries.first.operationId,
      isNot(model.wallpaperSession.history.entries.last.operationId),
    );
    expect(bridge.recordedResults.map((result) => result['asset_id']), [
      wallpapers[0].id,
      wallpapers[0].id,
      wallpapers[1].id,
      wallpapers[1].id,
    ]);
    expect(
      bridge.recordedResults.every((result) => result['succeeded'] == true),
      isTrue,
    );
    expect(bridge.manualPolicyIds, [
      bridge.defaultPolicyId,
      bridge.defaultPolicyId,
    ]);

    final committedHistoryLength =
        model.wallpaperSession.history.entries.length;
    platform.failDesktop = true;
    await model.automationWorkspace.rotateNow();

    expect(model.library.view.selected?.id, wallpapers[1].id);
    expect(model.desktopWallpaperFor(1)?.id, wallpapers[1].id);
    expect(model.desktopWallpaperFor(2)?.id, wallpapers[1].id);
    expect(
      model.wallpaperSession.history.entries,
      hasLength(committedHistoryLength + 2),
    );
    expect(
      model.wallpaperSession.history.entries.first.action,
      HistoryAction.rotation,
    );
    expect(model.wallpaperSession.history.entries.first.success, isFalse);
    expect(model.wallpaperSession.history.entries.first.error, isNotNull);
    expect(model.wallpaperSession.error, isNotNull);
    expect(model.automationWorkspace.view.applying, isFalse);
    expect(bridge.recordedResults, hasLength(6));
    expect(bridge.wallpaperTransactions.values.last['state'], 'in_doubt');
    expect(
      (bridge.wallpaperTransactions.values.last['failure']
          as Map)['compensation'],
      'unverified',
      reason: 'The fixture platform supplies no exact native rollback evidence',
    );
    expect(
      bridge.recordedResults
          .skip(4)
          .every((result) => result['succeeded'] == false),
      isTrue,
    );
    expect(
      platform.desktopCalls,
      hasLength(5),
      reason: 'The failed first target aborts the remaining native batch',
    );
  });

  test(
    'startup rules execute through the real platform path and record results',
    () async {
      final root = Directory.systemTemp.createTempSync('still-rule-execution-');
      final platform = _RecordingWallpaperPlatform();
      final bridge = _RuleExecutingBridge();
      final model = StillAppState(
        wallpaperService: WallpaperApplicationService(
          paths: PortablePaths.discover(root: root.path),
          platform: platform,
        ),
        stateRepository: _MemoryRepository(
          state: const PersistedAppState(),
          settings: const PersistedAppSettings(),
        ),
        localLibraryRepository: const _EmptyLibraryStore(),
        coreBridge: bridge,
      );
      // Closing the scheduler's directory watcher is asynchronous. Follow the
      // same shutdown barrier as the real application before removing its root.
      addTearDown(() => _disposeInitializedModel(model, root));

      await model.initialize();

      expect(platform.desktopCalls, hasLength(2));
      expect(platform.desktopCalls.map((call) => call.displayId), [
        'one',
        'two',
      ]);
      expect(bridge.recordedResults, hasLength(2));
      expect(bridge.planEvents, ['startup', 'timer']);
      expect(bridge.recordedResults.map((result) => result['display_id']), [
        'one',
        'two',
      ]);
      expect(
        bridge.recordedResults.every(
          (result) => result['rule_id'] == bridge.rule.id,
        ),
        isTrue,
      );
      expect(
        bridge.recordedResults.every((result) => result['succeeded'] == true),
        isTrue,
      );
      expect(model.wallpaperSession.history.entries, hasLength(2));
      expect(
        model.wallpaperSession.history.entries.every(
          (entry) => entry.title == 'Rule image',
        ),
        isTrue,
      );
    },
  );

  test(
    'wake and display events reach the serialized rule scheduler once',
    () async {
      final root = Directory.systemTemp.createTempSync('still-rule-events-');
      final platform = _MutableDisplayPlatform();
      final bridge = _RuleExecutingBridge(lifecycleActions: true);
      final model = StillAppState(
        wallpaperService: WallpaperApplicationService(
          paths: PortablePaths.discover(root: root.path),
          platform: platform,
        ),
        stateRepository: _MemoryRepository(
          state: const PersistedAppState(),
          settings: const PersistedAppSettings(),
        ),
        localLibraryRepository: const _EmptyLibraryStore(),
        coreBridge: bridge,
      );
      addTearDown(() => _disposeInitializedModel(model, root));

      await model.initialize();
      expect(platform.desktopCalls, ['one', 'two']);
      bridge.planEvents.clear();
      await Future.wait([
        model.handleSystemResume(),
        model.handleSystemResume(),
      ]);
      expect(bridge.planEvents, ['wake', 'timer']);
      expect(platform.desktopCalls, ['one', 'two', 'one', 'two']);

      platform.displays = [
        ...platform.displays,
        const DisplayDescriptor(
          id: 'three',
          name: 'Three',
          width: 3840,
          height: 2160,
          scale: 1,
          isPrimary: false,
        ),
      ];
      model.handleDisplayMetricsChanged();
      model.handleDisplayMetricsChanged();
      await Future<void>.delayed(const Duration(milliseconds: 650));
      expect(bridge.planEvents, [
        'wake',
        'timer',
        'display_connected',
        'timer',
      ]);
      expect(platform.desktopCalls, [
        'one',
        'two',
        'one',
        'two',
        'one',
        'two',
        'three',
      ]);
      expect(
        bridge.recordedResults,
        hasLength(7),
        reason:
            'Timer replanning must not duplicate a lifecycle native operation',
      );
    },
  );

  test(
    'wallpaper selection only invalidates changed tiles and detail fields',
    () {
      final root = Directory.systemTemp.createTempSync(
        'still-selection-model-',
      );
      final model = StillAppState(
        initialWallpapers: _wallpapersWithTestFilePaths(demoGalleryWallpapers),
        wallpaperService: WallpaperApplicationService(
          paths: PortablePaths.discover(root: root.path),
          platform: const _ModelTestPlatform(),
        ),
        stateRepository: _MemoryRepository(
          state: const PersistedAppState(),
          settings: const PersistedAppSettings(),
        ),
        localLibraryRepository: const _EmptyLibraryStore(),
      );
      addTearDown(() async {
        model.dispose();
        await _deleteDirectoryWithRetry(root);
      });

      final alpineSelection = model.library.selectionFor('alpine');
      final saltSelection = model.library.selectionFor('salt');
      var galleryInvalidations = 0;
      var detailInvalidations = 0;
      var alpineInvalidations = 0;
      var saltInvalidations = 0;
      model.galleryListenable.addListener(() => galleryInvalidations++);
      model.detailListenable.addListener(() => detailInvalidations++);
      alpineSelection.addListener(() => alpineInvalidations++);
      saltSelection.addListener(() => saltInvalidations++);

      model.library.select('alpine');
      model.library.select('salt');

      expect(galleryInvalidations, 0);
      expect(detailInvalidations, 2);
      expect(alpineInvalidations, 2);
      expect(saltInvalidations, 1);
      expect(alpineSelection.value, isFalse);
      expect(saltSelection.value, isTrue);
    },
  );

  test(
    'restores and persists user-owned state through the application model',
    () async {
      final root = Directory.systemTemp.createTempSync('still-state-model-');
      final repository = _MemoryRepository(
        state: PersistedAppState(
          favoriteIds: const {'alpine'},
          history: [
            PersistedHistoryItem(
              id: 'alpine-history',
              wallpaperId: 'alpine',
              action: 'desktop',
              displayTarget: 2,
              occurredAt: DateTime.utc(2026, 8, 5, 12),
            ),
          ],
          desktopWallpaperIds: const {2: 'alpine'},
          selectedWallpaperId: 'alpine',
          displayTarget: 2,
          rotationEnabled: true,
        ),
        settings: const PersistedAppSettings(
          launchAtStartup: true,
          cacheLimitGb: 24,
          locale: 'en',
          rotationIntervalSeconds: 90,
          rotationFavoritesOnly: true,
          rotationShuffle: false,
          displayFits: {2: 'contain'},
        ),
      );
      final startup = _MemoryStartupService();
      final model = StillAppState(
        initialWallpapers: _wallpapersWithTestFilePaths(demoGalleryWallpapers),
        wallpaperService: WallpaperApplicationService(
          paths: PortablePaths.discover(root: root.path),
          platform: const _ModelTestPlatform(),
        ),
        stateRepository: repository,
        localLibraryRepository: const _EmptyLibraryStore(),
        startupService: startup,
      );
      addTearDown(() => _disposeInitializedModel(model, root));

      await model.initialize();

      expect(model.initializationComplete, isTrue);
      expect(model.library.view.selected?.id, 'alpine');
      expect(model.library.view.selected?.favorite, isTrue);
      expect(
        model.wallpaperSession.history.entries.single.action,
        HistoryAction.desktop,
      );
      expect(model.desktopWallpaperFor(2)?.id, 'alpine');
      expect(model.wallpaperSession.displays.view.targetIndex, 2);
      expect(model.automationWorkspace.view.enabled, isTrue);
      expect(
        model.automationWorkspace.view.interval,
        const Duration(seconds: 90),
      );
      expect(model.automationWorkspace.view.favoritesOnly, isTrue);
      expect(model.automationWorkspace.view.shuffle, isFalse);
      expect(
        model.wallpaperSession.displays.fitForIndex(2),
        WallpaperFit.contain,
      );
      expect(model.settingsWorkspace.launchAtStartup, isTrue);
      expect(startup.enabled, isTrue);
      expect(model.settingsWorkspace.cacheLimitGb, 24);
      expect(model.settingsWorkspace.localePreference, 'en');
      expect(model.settingsWorkspace.locale.value?.languageCode, 'en');

      model.library.toggleFavorite('alpine');
      model.settingsWorkspace.setCacheLimitGb(40);
      model.settingsWorkspace.setLocalePreference('zh');
      await Future<void>.delayed(const Duration(milliseconds: 350));

      expect(repository.state.favoriteIds, isNot(contains('alpine')));
      expect(repository.state.selectedWallpaperId, 'alpine');
      expect(repository.settings.cacheLimitGb, 40);
      expect(repository.settings.locale, 'zh');
    },
  );

  test(
    'display state follows stable IDs across reorder and reconnect',
    () async {
      final root = Directory.systemTemp.createTempSync('still-display-state-');
      final platform = _MutableDisplayPlatform();
      final repository = _MemoryRepository(
        state: const PersistedAppState(
          desktopWallpaperIdsByDisplay: {'1': 'alpine'},
          displayTarget: 2,
          displayTargetId: '1',
        ),
        settings: const PersistedAppSettings(
          displayFitsByDisplay: {'1': 'contain'},
        ),
      );
      final model = StillAppState(
        initialWallpapers: _wallpapersWithTestFilePaths(demoWallpapers),
        wallpaperService: WallpaperApplicationService(
          paths: PortablePaths.discover(root: root.path),
          platform: platform,
        ),
        stateRepository: repository,
        localLibraryRepository: const _EmptyLibraryStore(),
        coreBridge: const UnavailableCoreBridge('test'),
        startupService: _MemoryStartupService(),
      );
      addTearDown(() => _disposeInitializedModel(model, root));

      await model.initialize();
      expect(model.wallpaperSession.displays.view.targetIndex, 2);
      expect(model.desktopWallpaperFor(2)?.id, 'alpine');
      expect(
        model.wallpaperSession.displays.fitForIndex(2),
        WallpaperFit.contain,
      );
      expect(repository.settings.displayIdAliases, {'0': 'one', '1': 'two'});

      platform.displays = [platform.displays[1], platform.displays[0]];
      model.handleDisplayMetricsChanged();
      await Future<void>.delayed(const Duration(milliseconds: 650));

      expect(model.wallpaperSession.displays.view.displays.first.id, 'two');
      expect(model.wallpaperSession.displays.view.targetIndex, 1);
      expect(model.desktopWallpaperFor(1)?.id, 'alpine');
      expect(
        model.wallpaperSession.displays.fitForIndex(1),
        WallpaperFit.contain,
      );

      model.wallpaperSession.displays.setFit(1, WallpaperFit.center);
      await Future<void>.delayed(const Duration(milliseconds: 350));
      expect(repository.settings.displayFitsByDisplay['two'], 'center');
      expect(repository.state.displayTargetId, 'two');
      expect(repository.settings.displayIdAliases['1'], 'two');
      expect(
        repository.settings.displayFitsByDisplay.containsKey('1'),
        isFalse,
      );

      final observedDisplays = <List<String>>[];
      model.addListener(() {
        observedDisplays.add(
          model.wallpaperSession.displays.view.displays
              .map((d) => d.id)
              .toList(),
        );
      });
      final disconnected = platform.displays.first;
      platform.displays = [platform.displays.last];
      model.handleDisplayMetricsChanged();
      await Future<void>.delayed(const Duration(milliseconds: 650));
      expect(observedDisplays, isNotEmpty);
      expect(observedDisplays.last, ['one']);
      expect(repository.state.displayTargetId, 'two');

      platform.displays = [disconnected, ...platform.displays];
      model.handleDisplayMetricsChanged();
      await Future<void>.delayed(const Duration(milliseconds: 650));
      expect(observedDisplays.last, ['two', 'one']);
      expect(model.wallpaperSession.displays.view.targetIndex, 1);
      expect(model.desktopWallpaperFor(1)?.id, 'alpine');
      expect(
        model.wallpaperSession.displays.fitForIndex(1),
        WallpaperFit.center,
      );
    },
  );

  test(
    'library watch interruption is visible and reconnects automatically',
    () async {
      final root = Directory.systemTemp.createTempSync('still-watch-recovery-');
      final library = _RecoveringLibraryStore();
      final model = StillAppState(
        wallpaperService: WallpaperApplicationService(
          paths: PortablePaths.discover(root: root.path),
          platform: const _ModelTestPlatform(),
        ),
        stateRepository: _MemoryRepository(
          state: const PersistedAppState(),
          settings: const PersistedAppSettings(),
        ),
        localLibraryRepository: library,
        coreBridge: const UnavailableCoreBridge('test'),
        startupService: _MemoryStartupService(),
      );
      addTearDown(
        () =>
            _disposeInitializedModel(model, root, beforeDelete: library.close),
      );

      await model.initialize();
      expect(model.library.view.watchHealth, LocalLibraryWatchHealth.watching);
      expect(library.watchCalls, 1);

      library.interrupt();
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(
        model.library.view.watchHealth,
        LocalLibraryWatchHealth.recovering,
      );
      expect(model.library.view.watchError, isNotNull);

      await Future<void>.delayed(const Duration(milliseconds: 2100));
      expect(library.watchCalls, 2);
      expect(library.scanCalls, greaterThanOrEqualTo(2));
      expect(model.library.view.watchHealth, LocalLibraryWatchHealth.watching);
      expect(model.library.view.watchError, isNull);
    },
  );

  test(
    'restored files survive shutdown and library watch stays paused',
    () async {
      final root = await Directory.systemTemp.createTemp(
        'still-restore-shutdown-',
      );
      final paths = PortablePaths.discover(root: root.path);
      final repository = PortableAppStateRepository(paths: paths);
      final library = _RecoveringLibraryStore();
      final model = StillAppState(
        wallpaperService: WallpaperApplicationService(
          paths: paths,
          platform: const _ModelTestPlatform(),
        ),
        stateRepository: repository,
        portableDataStore: PortableDataService(
          paths: paths,
          coreBridge: _MetadataOnlyLeaseBridge(),
        ),
        localLibraryRepository: library,
        coreBridge: const UnavailableCoreBridge('test'),
        startupService: _MemoryStartupService(),
      );
      var disposed = false;
      addTearDown(() async {
        if (!disposed) model.dispose();
        await library.close();
        await _deleteDirectoryWithRetry(root);
      });
      await model.initialize();
      await model.settingsWorkspace.createPortableBackup();
      expect(model.settingsWorkspace.portableDataError, isNull);
      expect(model.dataOperationsPaused, isFalse);
      expect(library.watchCalls, 2);
      model.settingsWorkspace.setLocalePreference('en');
      await Future<void>.delayed(const Duration(milliseconds: 350));
      expect((await repository.loadSettings()).locale, 'en');

      await model.settingsWorkspace.restorePortableBackup(
        model.settingsWorkspace.portableBackups.single.path,
      );
      expect(model.settingsWorkspace.portableDataError, isNull);
      expect(model.settingsWorkspace.portableDataRestartRequired, isTrue);
      expect(model.dataOperationsPaused, isTrue);
      model.dispose();
      disposed = true;
      await Future<void>.delayed(const Duration(milliseconds: 350));
      expect((await repository.loadSettings()).locale, 'system');
      expect(library.watchCalls, 2);
    },
  );
}

List<WallpaperAsset> _wallpapersWithTestFilePaths(
  Iterable<WallpaperAsset> wallpapers, {
  Map<String, String> assetIds = const {},
}) => wallpapers
    .map((asset) {
      final file = File(asset.assetPath);
      if (file.isAbsolute && !assetIds.containsKey(asset.id)) return asset;
      return WallpaperAsset(
        id: assetIds[asset.id] ?? asset.id,
        title: asset.title,
        assetPath: file.absolute.path,
        sourceUri: asset.sourceUri,
        source: asset.source,
        sourcePluginId: asset.sourcePluginId,
        sourceDetail: asset.sourceDetail,
        width: asset.width,
        height: asset.height,
        fileSize: asset.fileSize,
        author: asset.author,
        license: asset.license,
        palette: asset.palette,
        thumbnailPath: asset.thumbnailPath,
        tileAspectRatio: asset.tileAspectRatio,
        favorite: asset.favorite,
      );
    })
    .toList(growable: false);

class _MemoryStartupService implements StartupService {
  bool enabled = false;

  @override
  Future<bool> isEnabled() async => enabled;

  @override
  Future<void> setEnabled(bool value) async {
    enabled = value;
  }
}

class _EmptyLibraryStore implements LocalLibraryStore {
  const _EmptyLibraryStore();

  @override
  Future<List<WallpaperAsset>> importFiles(
    Iterable<String> sourcePaths,
  ) async => const [];

  @override
  Future<List<WallpaperAsset>> scan() async => const [];

  @override
  Stream<FileSystemEvent> watch() => const Stream.empty();
}

class _RecoveringLibraryStore
    implements LocalLibraryStore, RecoverableLocalLibraryWatch {
  final List<StreamController<FileSystemEvent>> _controllers = [
    StreamController<FileSystemEvent>(),
    StreamController<FileSystemEvent>(),
  ];
  int watchCalls = 0;
  int scanCalls = 0;

  @override
  Future<List<WallpaperAsset>> importFiles(
    Iterable<String> sourcePaths,
  ) async => const [];

  @override
  Future<List<WallpaperAsset>> scan() async {
    scanCalls++;
    return const [];
  }

  @override
  Stream<FileSystemEvent> watch() {
    final index = watchCalls.clamp(0, _controllers.length - 1);
    watchCalls++;
    return _controllers[index].stream;
  }

  void interrupt() {
    _controllers.first.addError(
      const FileSystemException('library watch interrupted'),
    );
  }

  Future<void> close() async {
    for (final controller in _controllers) {
      await controller.close();
    }
  }
}

class _MemoryRepository implements AppStateRepository {
  _MemoryRepository({required this.state, required this.settings});

  PersistedAppState state;
  PersistedAppSettings settings;

  @override
  Future<PersistedAppSettings> loadSettings() async => settings;

  @override
  Future<PersistedAppState> loadState() async => state;

  @override
  Future<void> saveSettings(PersistedAppSettings value) async {
    settings = value;
  }

  @override
  Future<void> saveState(PersistedAppState value) async {
    state = value;
  }
}

class _ModelTestPlatform implements WallpaperPlatform {
  const _ModelTestPlatform();

  @override
  Future<WallpaperPlatformCapabilities> capabilities() async =>
      const WallpaperPlatformCapabilities(
        adapter: 'test',
        desktop: true,
        lockScreen: true,
        perDisplay: true,
        placements: {...WallpaperPlacement.values},
      );

  @override
  Future<Map<String, String>> currentDesktopWallpapers() async => const {};

  @override
  Future<String?> currentLockScreenWallpaper() async => null;

  @override
  Future<List<DisplayDescriptor>> listDisplays() async => const [
    DisplayDescriptor(
      id: 'one',
      name: 'One',
      width: 2560,
      height: 1440,
      scale: 1,
      isPrimary: true,
    ),
    DisplayDescriptor(
      id: 'two',
      name: 'Two',
      width: 1920,
      height: 1080,
      scale: 1,
      isPrimary: false,
    ),
  ];

  @override
  Future<void> setDesktop({
    required String imagePath,
    required WallpaperPlacement placement,
    String? displayId,
  }) async {}

  @override
  Future<void> setLockScreen({required String imagePath}) async {}
}

class _MutableDisplayPlatform implements WallpaperPlatform {
  final List<String?> desktopCalls = [];
  List<DisplayDescriptor> displays = const [
    DisplayDescriptor(
      id: 'one',
      name: 'One',
      width: 2560,
      height: 1440,
      scale: 1,
      isPrimary: true,
    ),
    DisplayDescriptor(
      id: 'two',
      name: 'Two',
      width: 1920,
      height: 1080,
      scale: 1,
      isPrimary: false,
    ),
  ];

  @override
  Future<WallpaperPlatformCapabilities> capabilities() async =>
      const WallpaperPlatformCapabilities(
        adapter: 'mutable',
        desktop: true,
        lockScreen: false,
        perDisplay: true,
        placements: {...WallpaperPlacement.values},
      );

  @override
  Future<Map<String, String>> currentDesktopWallpapers() async => const {};

  @override
  Future<String?> currentLockScreenWallpaper() async => null;

  @override
  Future<List<DisplayDescriptor>> listDisplays() async => [
    for (final (index, display) in displays.indexed)
      DisplayDescriptor(
        id: display.id,
        name: display.name,
        width: display.width,
        height: display.height,
        scale: display.scale,
        isPrimary: display.isPrimary,
        legacyIds: ['$index'],
      ),
  ];

  @override
  Future<void> setDesktop({
    required String imagePath,
    required WallpaperPlacement placement,
    String? displayId,
  }) async {
    desktopCalls.add(displayId);
  }

  @override
  Future<void> setLockScreen({required String imagePath}) async {}
}

class _RecordingDesktopCall {
  const _RecordingDesktopCall({
    required this.displayId,
    required this.imagePath,
  });

  final String? displayId;
  final String imagePath;
}

class _RecordingWallpaperPlatform implements WallpaperPlatform {
  final List<_RecordingDesktopCall> desktopCalls = [];
  bool failDesktop = false;
  Future<void> Function(String?)? beforeDesktop;

  @override
  Future<WallpaperPlatformCapabilities> capabilities() async =>
      const WallpaperPlatformCapabilities(
        adapter: 'recording',
        desktop: true,
        lockScreen: true,
        perDisplay: true,
        placements: {...WallpaperPlacement.values},
      );

  @override
  Future<Map<String, String>> currentDesktopWallpapers() async => const {};

  @override
  Future<String?> currentLockScreenWallpaper() async => null;

  @override
  Future<List<DisplayDescriptor>> listDisplays() async => const [
    DisplayDescriptor(
      id: 'one',
      name: 'One',
      width: 2560,
      height: 1440,
      scale: 1,
      isPrimary: true,
    ),
    DisplayDescriptor(
      id: 'two',
      name: 'Two',
      width: 1920,
      height: 1080,
      scale: 1,
      isPrimary: false,
    ),
  ];

  @override
  Future<void> setDesktop({
    required String imagePath,
    required WallpaperPlacement placement,
    String? displayId,
  }) async {
    desktopCalls.add(
      _RecordingDesktopCall(displayId: displayId, imagePath: imagePath),
    );
    await beforeDesktop?.call(displayId);
    if (failDesktop) throw StateError('desktop rejected');
  }

  @override
  Future<void> setLockScreen({required String imagePath}) async {}
}

class _RuleExecutingBridge implements CoreBridge {
  _RuleExecutingBridge({
    this.startup = true,
    this.lifecycleActions = false,
    this.manualSteps = const [],
  }) : rule = RotationRuleRecord(
         id: '63efcb6d-7604-4d07-922d-90acfbaab06b',
         name: 'Startup rule',
         enabled: true,
         priority: 1,
         targetDisplayIds: const [],
         triggerKind: RotationTriggerKind.startup,
         triggerValue: null,
         candidateKind: RotationCandidateKind.localLibrary,
         selectionMode: RotationSelectionMode.random,
         avoidRecentCount: 5,
         placement: 'fill',
         updatedAt: DateTime.utc(2026, 8, 5),
       );

  final bool startup, lifecycleActions;
  final List<WallpaperAsset> manualSteps;
  final RotationRuleRecord rule;
  final List<Map<String, Object?>> recordedResults = [];
  late final transactionFixture = WallpaperTransactionFixture(
    recordedResults: recordedResults,
  );
  Map<String, Map<String, Object?>> get wallpaperTransactions =>
      transactionFixture.records;
  final List<String> planEvents = [];
  final List<Object?> manualPolicyIds = [];
  final String defaultPolicyId = '27d43416-ed90-4cba-bbaf-78e6d588689d';
  Map<String, Object?>? _config;
  int _revision = 1, _manualStep = 0;

  Map<String, Object?> _copy(Map<String, Object?> value) =>
      (jsonDecode(jsonEncode(value)) as Map).cast<String, Object?>();
  Map<String, Object?> get _document => {
    'config': _copy(_config!),
    'revision': 'revision-$_revision',
  };

  Map<String, Object?> _action({
    required List<String> displays,
    WallpaperAsset? asset,
  }) => {
    'ruleId': asset == null ? rule.id : defaultPolicyId,
    'ruleName': asset == null ? rule.name : 'Default rotation',
    'assetId': asset?.id ?? '1ac736d7-e46a-4a4b-874a-f490aa9e4a91',
    'title': asset?.title ?? 'Rule image',
    'imagePath':
        asset?.assetPath ??
        File('test/fixtures/images/iceland-coast.png').absolute.path,
    'sourcePageUrl': asset?.sourceUri ?? 'https://example.invalid/rule-image',
    'displayIds': displays,
    'placement': 'fill',
    'adaptation': {'type': 'display_default'},
  };

  @override
  bool get available => true;

  @override
  Future<Object?> request(
    String operation, [
    Map<String, Object?> arguments = const {},
  ]) async {
    switch (operation) {
      case 'checkpoint':
        // This scripted bridge has no persistent SQLite connection to flush.
        return null;
      case 'wallpaper_transactions':
        return transactionFixture.handle(arguments);
      case 'list_source_plugins':
        return {'plugins': <Object?>[], 'issues': <Object?>[]};
      case 'sources':
        if (arguments['command'] == 'list_instances') return <Object?>[];
        throw StateError(
          'Unexpected source operation: ${arguments['command']}',
        );
      case 'snapshot':
        return {
          'assets': <Object?>[],
          'favorites': <Object?>[],
          'history': <Object?>[],
          'rules': <Object?>[],
        };
      case 'import_favorites':
        return <Object?>[];
      case 'get_setting':
        return null;
      case 'get_automation':
        if (_config == null) {
          final legacy = arguments['legacy'] as Map? ?? const {};
          final basic = RotationRuleRecord(
            id: defaultPolicyId,
            name: 'Default rotation',
            enabled: legacy['enabled'] == true || !startup,
            priority: -2147483648,
            targetDisplayIds: const [],
            triggerKind: RotationTriggerKind.interval,
            triggerValue: legacy['intervalSeconds'] ?? 30,
            candidateKind: legacy['favoritesOnly'] == true
                ? RotationCandidateKind.favorites
                : RotationCandidateKind.localLibrary,
            selectionMode: legacy['shuffle'] == false
                ? RotationSelectionMode.sequential
                : RotationSelectionMode.random,
            avoidRecentCount: 1,
            placement: 'fill',
            updatedAt: DateTime.now().toUtc(),
            adaptation: const {'type': 'display_default'},
          );
          _config = {
            'schemaVersion': 1,
            'enabled': legacy['enabled'] == true || startup,
            'defaultPolicyId': defaultPolicyId,
            'rules': [if (startup) rule.toJson(), basic.toJson()],
          };
        }
        return _document;
      case 'save_automation':
        if (arguments['expected_revision'] != 'revision-$_revision') {
          throw StateError('Stale automation revision');
        }
        _config = _copy((arguments['config'] as Map).cast<String, Object?>());
        _revision++;
        return _document;
      case 'list_rules':
        return [rule.toJson()];
      case 'scan_path':
        return {'discovered': 0, 'assetIds': <String>[]};
      case 'set_favorite_by_path':
        return '00000000-0000-4000-8000-000000000000';
      case 'plan_rules':
        final event = arguments['event']! as String;
        planEvents.add(event);
        final displays = (arguments['display_ids'] as List).cast<String>();
        // Scripts specify what the Rust planner returned, not how to select an
        // image. These tests cover Dart ordering, native writes and history.
        Map<String, Object?>? action;
        if (event == 'manual') {
          manualPolicyIds.add(arguments['force_rule_id']);
          if (_manualStep < manualSteps.length) {
            action = _action(
              displays: displays,
              asset: manualSteps[_manualStep++],
            );
          }
        } else if (startup && event == 'startup' ||
            lifecycleActions &&
                const {'wake', 'display_connected'}.contains(event)) {
          action = _action(displays: displays);
        }
        return {
          'actions': [if (action != null) action],
          'nextCheckSeconds': 3600,
          'decisions': <Object?>[],
        };
      default:
        throw StateError('Unsupported rule bridge operation: $operation');
    }
  }
}

class _MemorySyncService implements SyncService {
  _MemorySyncService({this.session});

  SyncAccountSession? session;
  int restoreCalls = 0;

  @override
  bool get available => true;

  @override
  Future<SyncAccountSession?> restoreSession() async {
    restoreCalls++;
    return session;
  }

  @override
  Future<SyncAccountSession> signIn() async =>
      session = const SyncAccountSession(
        accountId: 'account-1',
        displayName: 'Authorized account',
      );

  @override
  Future<void> signOut() async => session = null;
}

Future<void> _disposeInitializedModel(
  StillAppState model,
  Directory root, {
  Future<void> Function()? beforeDelete,
}) async {
  try {
    await model.prepareToQuit();
  } finally {
    model.dispose();
  }
  if (beforeDelete != null) {
    await beforeDelete();
  }
  await _deleteDirectoryWithRetry(root);
}

Future<void> _deleteDirectoryWithRetry(Directory root) async {
  for (var attempt = 0; attempt < 10; attempt++) {
    if (!root.existsSync()) return;
    try {
      await root.delete(recursive: true);
      return;
    } on FileSystemException {
      if (attempt == 9) rethrow;
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
  }
}
