import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:still_desktop/models/persisted_app_data.dart';
import 'package:still_desktop/platform/portable_paths.dart';
import 'package:still_desktop/services/app_state_repository.dart';

void main() {
  late Directory root;
  late PortablePaths paths;
  late PortableAppStateRepository repository;

  setUp(() {
    root = Directory.systemTemp.createTempSync('still-persistence-');
    paths = PortablePaths.discover(root: root.path);
    repository = PortableAppStateRepository(paths: paths);
  });

  tearDown(() {
    if (root.existsSync()) root.deleteSync(recursive: true);
  });

  test('round-trips portable state and settings with atomic files', () async {
    final state = PersistedAppState(
      favoriteIds: const {'coast', 'forest'},
      history: [
        PersistedHistoryItem(
          id: 'coast-history',
          wallpaperId: 'coast',
          action: 'desktop',
          displayTarget: 2,
          occurredAt: DateTime.utc(2026, 8, 5, 12, 30),
          success: false,
          error: 'adapter rejected request',
          title: 'Coast',
          assetPath: '/portable/library/coast.jpg',
          sourceUri: 'https://source.invalid/coast',
        ),
      ],
      desktopWallpaperIds: const {1: 'forest', 2: 'coast'},
      desktopWallpaperIdsByDisplay: const {
        'display-a': 'forest',
        'display-b': 'coast',
      },
      lockScreenWallpaperId: 'coast',
      selectedWallpaperId: 'forest',
      displayTarget: 2,
      displayTargetId: 'display-b',
      rotationEnabled: true,
    );
    const settings = PersistedAppSettings(
      launchAtStartup: true,
      wifiOnly: true,
      cacheLimitGb: 24,
      downloadQuality: 'UHD',
      rotationIntervalSeconds: 90,
      rotationFavoritesOnly: true,
      rotationShuffle: false,
      displayFits: {1: 'cover', 2: 'contain'},
      displayFitsByDisplay: {'display-a': 'cover', 'display-b': 'contain'},
      locale: 'zh-Hans',
      syncEnabled: true,
      syncCategories: {'favorites': true, 'history': false},
    );

    await repository.saveState(state);
    await repository.saveSettings(settings);

    final restoredState = await repository.loadState();
    final restoredSettings = await repository.loadSettings();
    expect(restoredState.favoriteIds, state.favoriteIds);
    expect(restoredState.history.single.wallpaperId, 'coast');
    expect(
      restoredState.history.single.occurredAt,
      DateTime.utc(2026, 8, 5, 12, 30),
    );
    expect(restoredState.history.single.success, isFalse);
    expect(restoredState.history.single.error, 'adapter rejected request');
    expect(restoredState.history.single.title, 'Coast');
    expect(
      restoredState.history.single.assetPath,
      '/portable/library/coast.jpg',
    );
    expect(
      restoredState.history.single.sourceUri,
      'https://source.invalid/coast',
    );
    expect(restoredState.desktopWallpaperIds, state.desktopWallpaperIds);
    expect(
      restoredState.desktopWallpaperIdsByDisplay,
      state.desktopWallpaperIdsByDisplay,
    );
    expect(restoredState.displayTargetId, 'display-b');
    expect(restoredState.rotationEnabled, isTrue);
    expect(restoredSettings.launchAtStartup, isTrue);
    expect(restoredSettings.rotationIntervalSeconds, 90);
    expect(restoredSettings.displayFits, const {1: 'cover', 2: 'contain'});
    expect(restoredSettings.displayFitsByDisplay, const {
      'display-a': 'cover',
      'display-b': 'contain',
    });
    expect(restoredSettings.locale, 'zh-Hans');
    expect(File('${paths.stateFile}.tmp').existsSync(), isFalse);
    expect(File('${paths.stateFile}.bak').existsSync(), isFalse);
    expect(File('${paths.settingsFile}.tmp').existsSync(), isFalse);
    expect(File('${paths.settingsFile}.bak').existsSync(), isFalse);
  });

  test('quarantines malformed data without interrupting startup', () async {
    await paths.ensureLayout();
    final stateFile = File(paths.stateFile)..writeAsStringSync('{broken');

    final restored = await repository.loadState();

    expect(restored.favoriteIds, isEmpty);
    expect(stateFile.existsSync(), isFalse);
    expect(
      root.listSync().whereType<File>().where(
        (file) => file.path.contains('state.json.corrupt-'),
      ),
      hasLength(1),
    );
  });

  test(
    'propagates FileSystemException without quarantining valid path',
    () async {
      await paths.ensureLayout();
      final blockedDir = Directory(paths.stateFile)
        ..createSync(recursive: true);
      expect(blockedDir.existsSync(), isTrue);

      await expectLater(
        repository.loadState(),
        throwsA(isA<FileSystemException>()),
      );
      expect(blockedDir.existsSync(), isTrue);
      expect(
        root.listSync().where((e) => e.path.contains('state.json.corrupt-')),
        isEmpty,
      );
    },
  );

  test(
    'moving portable state updates owned history paths and file URIs',
    () async {
      final original = root.path;
      final owned = File('$original/sources/instance/wall.jpg');
      owned.parent.createSync(recursive: true);
      owned.writeAsBytesSync([1, 2, 3]);
      await repository.saveState(
        PersistedAppState(
          history: [
            PersistedHistoryItem(
              id: 'event',
              wallpaperId: 'stable-id',
              action: 'desktop',
              occurredAt: DateTime.utc(2026),
              assetPath: owned.path,
              sourceUri: owned.uri.toString(),
            ),
            PersistedHistoryItem(
              id: 'external',
              wallpaperId: 'external-id',
              action: 'desktop',
              occurredAt: DateTime.utc(2026),
              assetPath: '$original-external/wall.jpg',
            ),
          ],
        ),
      );
      root = root.renameSync('$original-moved');
      final movedPaths = PortablePaths.discover(root: root.path);
      final moved = PortableAppStateRepository(paths: movedPaths);
      final restored = await moved.loadState();
      expect(restored.history.first.wallpaperId, 'stable-id');
      expect(
        restored.history.first.assetPath,
        File('${root.path}/sources/instance/wall.jpg').path,
      );
      expect(
        restored.history.first.sourceUri,
        File('${root.path}/sources/instance/wall.jpg').uri.toString(),
      );
      expect(restored.history.last.assetPath, '$original-external/wall.jpg');

      final envelope = jsonDecode(
        File(movedPaths.stateFile).readAsStringSync(),
      ) as Map<String, Object?>;
      envelope.remove('portableRoot');
      File(movedPaths.stateFile).writeAsStringSync(jsonEncode(envelope));
      final legacy = await moved.loadState();
      expect(legacy.history.first.assetPath, restored.history.first.assetPath);
    },
  );

  test(
    'serializes overlapping saves and reads the latest complete state',
    () async {
      final saves = [
        for (var index = 0; index < 20; index++)
          repository.saveState(
            PersistedAppState(favoriteIds: {'asset-$index'}),
          ),
      ];
      final restored = repository.loadState();

      await Future.wait(saves);
      expect((await restored).favoriteIds, {'asset-19'});
      expect(File('${paths.stateFile}.tmp').existsSync(), isFalse);
      expect(File('${paths.stateFile}.bak').existsSync(), isFalse);
    },
  );

  test(
    'recovers the last committed state after an interrupted replacement',
    () async {
      await repository.saveState(
        const PersistedAppState(favoriteIds: {'saved'}),
      );
      await File(paths.stateFile).rename('${paths.stateFile}.bak');
      await File('${paths.stateFile}.tmp').writeAsString('{unfinished');

      expect((await repository.loadState()).favoriteIds, {'saved'});
      await repository.saveState(
        const PersistedAppState(favoriteIds: {'next'}),
      );
      expect((await repository.loadState()).favoriteIds, {'next'});
    },
  );

  test('a failed write does not block later repository operations', () async {
    await paths.ensureLayout();
    final blockingDirectory = Directory('${paths.stateFile}.tmp');
    await blockingDirectory.create();
    await expectLater(
      repository.saveState(const PersistedAppState()),
      throwsA(isA<FileSystemException>()),
    );
    await blockingDirectory.delete();

    await repository.saveState(const PersistedAppState(favoriteIds: {'retry'}));
    expect((await repository.loadState()).favoriteIds, {'retry'});
  });

  test('parallel layout checks use independent write probes', () async {
    await Future.wait([
      for (var index = 0; index < 20; index++) paths.ensureLayout(),
    ]);
    expect(Directory(paths.temporary).listSync(), isEmpty);
  });

  test('rejects unknown schemas and bounds unsafe numeric settings', () async {
    await paths.ensureLayout();
    File(paths.stateFile).writeAsStringSync(
      jsonEncode({'schemaVersion': 99, 'data': <String, Object?>{}}),
    );
    File(paths.settingsFile).writeAsStringSync(
      jsonEncode({
        'schemaVersion': 1,
        'data': {'cacheLimitGb': 99999, 'rotationIntervalSeconds': 1},
      }),
    );

    final state = await repository.loadState();
    final settings = await repository.loadSettings();

    expect(state.favoriteIds, isEmpty);
    expect(settings.cacheLimitGb, 512);
    expect(settings.rotationIntervalSeconds, 5);
  });
}
