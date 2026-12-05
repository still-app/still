import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:still_desktop/models/persisted_app_data.dart';
import 'package:still_desktop/platform/portable_paths.dart';
import 'package:still_desktop/platform/wallpaper_platform.dart';
import 'package:still_desktop/state/still_app_state.dart';

import 'support/library_workspace_fixture.dart';
import 'support/ui_test_core.dart';
import 'support/ui_test_persistence.dart';
import 'support/ui_test_platform.dart';

class _DaemonHistoryCore extends MemoryCoreBridge {
  _DaemonHistoryCore({required this.coreAssets, required this.coreHistory});

  final List<Map<String, Object?>> coreAssets;
  final List<Map<String, Object?>> coreHistory;

  @override
  Future<Object?> request(
    String operation, [
    Map<String, Object?> arguments = const {},
  ]) async {
    if (operation == 'snapshot') {
      return {
        'assets': coreAssets,
        'sourceMemberships': const <Object?>[],
        'history': coreHistory,
      };
    }
    return super.request(operation, arguments);
  }
}

class _SingleDisplayPlatform extends RecordingNativePlatform {
  _SingleDisplayPlatform({required String displayId})
    : _displayId = displayId,
      super(
        trackCurrent: true,
        desktopSnapshot: {displayId: '/previous/one.png'},
      );

  final String _displayId;

  @override
  Future<List<DisplayDescriptor>> listDisplays() async => [
    DisplayDescriptor(
      id: _displayId,
      name: 'Single Display',
      width: 2560,
      height: 1440,
      scale: 1,
      isPrimary: true,
    ),
  ];
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('startup restores automation.gallery_order beyond 24 items and reconciles display + selection to newer daemon history', () async {
    final root = await Directory.systemTemp.createTemp('still-daemon-sync-');
    addTearDown(() => root.delete(recursive: true));
    final imagesDir = Directory('${root.path}${Platform.pathSeparator}imgs')
      ..createSync();

    // Build 30 distinct assets; stale state.json points at asset-0 while daemon
    // rotated in the background to asset-27.
    final assets = <Map<String, Object?>>[
      for (var i = 0; i < 30; i++)
        () {
          final img = File(
            '${imagesDir.path}${Platform.pathSeparator}asset-$i.png',
          )..writeAsBytesSync([1, 2, 3, i]);
          return <String, Object?>{
            'id': '00000000-0000-4000-8000-${i.toString().padLeft(12, '0')}',
            'local_path': img.path,
            'title': 'Asset $i',
            'width': 1920,
            'height': 1080,
          };
        }(),
    ];
    final persistedOrder = [
      for (var i = 29; i >= 0; i--)
        '00000000-0000-4000-8000-${i.toString().padLeft(12, '0')}',
    ];
    final staleId = assets[0]['id']! as String;
    final daemonAppliedId = assets[27]['id']! as String;

    final core = _DaemonHistoryCore(
      coreAssets: assets,
      coreHistory: [
        {
          'id': '11111111-1111-4000-8000-000000000002',
          'asset_id': daemonAppliedId,
          'display_id': 'test-1',
          'rule_id': '00000000-0000-4000-8000-000000000001',
          'applied_at': DateTime.utc(2026, 12, 4, 15, 0).toIso8601String(),
          'succeeded': true,
          'error_code': null,
        },
      ],
    );
    core.settings['automation.gallery_order'] = jsonEncode(persistedOrder);

    final persistence = MemoryAppStateRepository(
      state: PersistedAppState(
        selectedWallpaperId: staleId,
        desktopWallpaperIdsByDisplay: {'test-1': staleId},
        history: [
          PersistedHistoryItem(
            id: '11111111-1111-4000-8000-000000000001',
            wallpaperId: staleId,
            action: 'desktop',
            occurredAt: DateTime.utc(2026, 12, 4, 14, 0),
            displayId: 'test-1',
          ),
        ],
      ),
    );
    const platform = FakeWallpaperPlatform();
    final state = StillAppState(
      coreBridge: core,
      wallpaperService: FakeWallpaperApplicationService(
        paths: PortablePaths.discover(root: root.path),
        platform: platform,
      ),
      stateRepository: persistence,
      localLibraryRepository: WorkspaceStore(),
      coreCacheStore: RecordingCoreCacheStore(),
      portableDataStore: RecordingPortableDataStore(),
      startupService: MemoryStartupService(),
      logSink: const MemoryLogSink(),
    );
    addTearDown(() async {
      await state.prepareToQuit();
      state.dispose();
    });

    await state.initialize();

    // Exact persisted order is preserved across all 30 items before any new local item.
    expect(
      state.library.allMatched.take(30).map((asset) => asset.id).toList(),
      persistedOrder,
    );
    // Display binding and library selection reconcile to daemon's newer apply.
    expect(
      state.wallpaperSession.displays.data.stableBindings['test-1'],
      daemonAppliedId,
    );
    expect(state.library.view.selected?.id, daemonAppliedId);
  });

  test('startup aligns dock selection when stableBindings matches desktop despite stale selectedWallpaperId', () async {
    final root = await Directory.systemTemp.createTemp('still-stale-sel-');
    addTearDown(() => root.delete(recursive: true));
    final imagesDir = Directory('${root.path}${Platform.pathSeparator}imgs')
      ..createSync();
    final staleFile = File('${imagesDir.path}${Platform.pathSeparator}a.png')
      ..writeAsBytesSync([1, 2, 3, 4]);
    final activeFile = File('${imagesDir.path}${Platform.pathSeparator}b.png')
      ..writeAsBytesSync([5, 6, 7, 8]);
    const staleId = '00000000-0000-4000-8000-000000000001';
    const activeId = '00000000-0000-4000-8000-000000000002';

    final core = _DaemonHistoryCore(
      coreAssets: [
        {
          'id': staleId,
          'local_path': staleFile.path,
          'title': 'Stale',
          'width': 1920,
          'height': 1080,
        },
        {
          'id': activeId,
          'local_path': activeFile.path,
          'title': 'Active',
          'width': 1920,
          'height': 1080,
        },
      ],
      coreHistory: [
        {
          'id': '11111111-1111-4000-8000-000000000010',
          'asset_id': activeId,
          'display_id': 'test-1',
          'rule_id': '00000000-0000-4000-8000-000000000099',
          'applied_at': DateTime.utc(2026, 12, 4, 15, 0).toIso8601String(),
          'succeeded': true,
          'error_code': null,
        },
      ],
    );
    final persistence = MemoryAppStateRepository(
      state: PersistedAppState(
        selectedWallpaperId: staleId,
        desktopWallpaperIdsByDisplay: const {'test-1': activeId},
        history: [
          PersistedHistoryItem(
            id: '11111111-1111-4000-8000-000000000010',
            wallpaperId: activeId,
            action: 'rotation',
            occurredAt: DateTime.utc(2026, 12, 4, 15, 0),
            displayId: 'test-1',
          ),
        ],
      ),
    );
    final state = StillAppState(
      coreBridge: core,
      wallpaperService: FakeWallpaperApplicationService(
        paths: PortablePaths.discover(root: root.path),
        platform: const FakeWallpaperPlatform(),
      ),
      stateRepository: persistence,
      localLibraryRepository: WorkspaceStore(),
      coreCacheStore: RecordingCoreCacheStore(),
      portableDataStore: RecordingPortableDataStore(),
      startupService: MemoryStartupService(),
      logSink: const MemoryLogSink(),
    );
    addTearDown(() async {
      await state.prepareToQuit();
      state.dispose();
    });

    await state.initialize();

    expect(state.library.view.selected?.id, activeId);
  });

  test('startup aligns single display and dock selection from legacy_monitor_ history and syncs reopen after hidden rotation', () async {
    final root = await Directory.systemTemp.createTemp('still-reopen-sync-');
    addTearDown(() => root.delete(recursive: true));
    final imagesDir = Directory('${root.path}${Platform.pathSeparator}imgs')
      ..createSync();
    final firstFile = File('${imagesDir.path}${Platform.pathSeparator}a.png')
      ..writeAsBytesSync([1, 2, 3, 4]);
    final secondFile = File('${imagesDir.path}${Platform.pathSeparator}b.png')
      ..writeAsBytesSync([5, 6, 7, 8]);
    const firstId = '00000000-0000-4000-8000-000000000001';
    const secondId = '00000000-0000-4000-8000-000000000002';
    const displayId = r'\\?\DISPLAY#SINGLE#1';

    final core = _DaemonHistoryCore(
      coreAssets: [
        {
          'id': firstId,
          'local_path': firstFile.path,
          'title': 'First',
          'width': 1920,
          'height': 1080,
        },
        {
          'id': secondId,
          'local_path': secondFile.path,
          'title': 'Second',
          'width': 1920,
          'height': 1080,
        },
      ],
      coreHistory: [
        {
          'id': '11111111-1111-4000-8000-000000000020',
          'asset_id': firstId,
          'display_id': 'legacy_monitor_0',
          'rule_id': '00000000-0000-4000-8000-000000000099',
          'applied_at': DateTime.utc(2026, 12, 4, 15, 0).toIso8601String(),
          'succeeded': true,
          'error_code': null,
        },
      ],
    );
    final persistence = MemoryAppStateRepository(
      state: const PersistedAppState(selectedWallpaperId: secondId),
    );
    final platform = _SingleDisplayPlatform(displayId: displayId);
    final state = StillAppState(
      coreBridge: core,
      wallpaperService: FakeWallpaperApplicationService(
        paths: PortablePaths.discover(root: root.path),
        platform: platform,
      ),
      stateRepository: persistence,
      localLibraryRepository: WorkspaceStore(),
      coreCacheStore: RecordingCoreCacheStore(),
      portableDataStore: RecordingPortableDataStore(),
      startupService: MemoryStartupService(),
      logSink: const MemoryLogSink(),
    );
    addTearDown(() async {
      await state.prepareToQuit();
      state.dispose();
    });

    await state.initialize();
    expect(
      state.wallpaperSession.displays.data.stableBindings[displayId],
      firstId,
    );
    expect(state.library.view.selected?.id, firstId);

    // Simulate closing/hiding to tray while an automatic rotation applies secondId.
    state.setWindowVisible(false);
    core.nextActions = [
      {
        'ruleId': '00000000-0000-4000-8000-000000000099',
        'assetId': secondId,
        'title': 'Second',
        'imagePath': secondFile.path,
        'displayIds': [displayId],
        'placement': 'fill',
        'adaptation': {'type': 'display_default'},
        'sequenceSlot': 1,
      },
    ];
    await state.automationWorkspace.rotateNow();
    // Hidden window defers UI selection until it becomes visible again.
    expect(state.library.view.selected?.id, firstId);

    state.setWindowVisible(true);
    expect(state.library.view.selected?.id, secondId);
  });
}
