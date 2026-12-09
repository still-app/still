import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:still_desktop/models/persisted_app_data.dart';
import 'package:still_desktop/models/wallpaper_asset.dart';
import 'package:still_desktop/platform/portable_paths.dart';
import 'package:still_desktop/platform/wallpaper_platform.dart';
import 'package:still_desktop/services/app_state_repository.dart';
import 'package:still_desktop/services/core_bridge.dart';
import 'package:still_desktop/services/local_library_repository.dart';
import 'package:still_desktop/services/sync_service.dart';
import 'package:still_desktop/services/wallpaper_application_service.dart';
import 'package:still_desktop/state/still_app_state.dart';

import 'support/ui_test_core.dart';

void main() {
  test(
    'source sync changes only the plugin master and publishes that state',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'still-source-sync-',
      );
      addTearDown(() => directory.delete(recursive: true));
      final core = _SourceSyncCore();
      for (final enabled in [true, false]) {
        final id = await core.request('sources', {
          'command': 'create_instance',
          'plugin_id': _SourceSyncCore.pluginId,
          'name': 'Local choice $enabled',
        }) as String;
        (core.instances[id]!['instance'] as Map)['enabled'] = enabled;
      }
      final transport = _StateSyncTransport()
        ..remote = [
          RemoteSyncChange(
            sequence: 1,
            deviceId: 'remote-device',
            clientChangeId: '33333333-3333-4333-8333-333333333333',
            entityType: 'source',
            entityId: _SourceSyncCore.pluginId,
            operation: 'upsert',
            payload: const {'enabled': false},
            changedAt: DateTime.utc(2026, 11, 24),
            receivedAt: DateTime.utc(2026, 11, 24, 0, 0, 1),
          ),
        ];
      final state = StillAppState(
        wallpaperService: WallpaperApplicationService(
          paths: PortablePaths.discover(root: directory.path),
          platform: const _SyncWallpaperPlatform(),
        ),
        stateRepository: _SyncMemoryRepository(
          state: const PersistedAppState(),
          settings: const PersistedAppSettings(
            syncEnabled: true,
            syncCategories: {
              'favorites': false,
              'history': false,
              'rotation': false,
              'sources': true,
              'preferences': false,
            },
          ),
        ),
        localLibraryRepository: const _SyncLocalLibrary(),
        coreBridge: core,
        syncService: transport,
        initialWallpapers: const [],
      );
      addTearDown(state.dispose);
      await state.initialize();
      expect(
        state.pluginsWorkspace
            .sourcePluginById(_SourceSyncCore.pluginId)!
            .enabled,
        isFalse,
      );
      expect(state.sources.instances.map((instance) => instance.enabled), [
        true,
        false,
      ]);
      expect(
        state.sources.instances.every((instance) => !instance.effectiveEnabled),
        isTrue,
      );
      expect(
        core.sourceCommands.where((command) => command == 'save_instance'),
        isEmpty,
      );

      await state.sourcesWorkspace.setPluginEnabled(
        _SourceSyncCore.pluginId,
        true,
      );
      await state.accountWorkspace.synchronizeNow();
      final changes = transport.pushed.where(
        (change) =>
            change.entityType == 'source' &&
            change.entityId == _SourceSyncCore.pluginId,
      );
      expect(changes.last.payload, {'enabled': true});
      expect(state.sources.instances.map((instance) => instance.enabled), [
        true,
        false,
      ]);
    },
  );

  test(
    'real sync transport merges portable favorites and safe preferences',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'still-state-sync-',
      );
      addTearDown(() => directory.delete(recursive: true));
      final paths = PortablePaths.discover(root: directory.path);
      final repository = _SyncMemoryRepository(
        state: const PersistedAppState(favoriteIds: {'local-1'}),
        settings: const PersistedAppSettings(
          syncEnabled: true,
          syncCategories: {
            'favorites': true,
            'history': false,
            'rotation': false,
            'sources': false,
            'preferences': true,
          },
        ),
      );
      final transport = _StateSyncTransport()
        ..remote = [
          RemoteSyncChange(
            sequence: 1,
            deviceId: 'remote-device',
            clientChangeId: '11111111-1111-4111-8111-111111111111',
            entityType: 'favorite',
            entityId: 'remote-2',
            operation: 'upsert',
            payload: const {'favorite': true},
            changedAt: DateTime.utc(2026, 8, 5, 12),
            receivedAt: DateTime.utc(2026, 8, 5, 12, 0, 1),
          ),
          RemoteSyncChange(
            sequence: 2,
            deviceId: 'remote-device',
            clientChangeId: '22222222-2222-4222-8222-222222222222',
            entityType: 'preference',
            entityId: 'general',
            operation: 'upsert',
            payload: const {
              'wifiOnly': true,
              'downloadQuality': 'balanced',
              'locale': 'en',
              'rotationIntervalSeconds': 90,
              'rotationFavoritesOnly': true,
              'rotationShuffle': false,
            },
            changedAt: DateTime.utc(2026, 8, 5, 12),
            receivedAt: DateTime.utc(2026, 8, 5, 12, 0, 1),
          ),
        ];
      final state = StillAppState(
        wallpaperService: WallpaperApplicationService(
          paths: paths,
          platform: const _SyncWallpaperPlatform(),
        ),
        stateRepository: repository,
        localLibraryRepository: const _SyncLocalLibrary(),
        coreBridge: const UnavailableCoreBridge('test'),
        syncService: transport,
        initialWallpapers: const [
          WallpaperAsset(
            id: 'local-1',
            title: 'Private local image',
            assetPath: '/private/photos/one.jpg',
            sourceUri: 'file:///private/photos/one.jpg',
            source: WallpaperSource.local,
            sourceDetail: 'localLibrary',
            width: 1920,
            height: 1080,
            fileSize: '1 MB',
            author: 'localFile',
            license: 'userManaged',
            palette: [Colors.black],
          ),
          WallpaperAsset(
            id: 'remote-2',
            title: 'Remote image',
            assetPath: 'assets/remote.jpg',
            sourceUri: 'https://example.test/image',
            source: WallpaperSource(
              'org.wallpaper.source.unsplash',
              'Unsplash',
            ),
            sourceDetail: 'remote',
            width: 1920,
            height: 1080,
            fileSize: '2 MB',
            author: 'Author',
            license: 'License',
            palette: [Colors.white],
          ),
        ],
      );
      addTearDown(state.dispose);

      await state.initialize();

      expect(state.accountWorkspace.signedIn, isTrue);
      expect(state.accountWorkspace.syncEnabled, isTrue);
      expect(state.accountWorkspace.lastSyncAt, isNotNull);
      expect(state.accountWorkspace.syncDeviceCount, 2);
      expect(state.accountWorkspace.syncDevices.map((device) => device.id), [
        'local-device',
        'remote-device',
      ]);
      expect(
        state.accountWorkspace.isCurrentSyncDevice('local-device'),
        isTrue,
      );
      expect(
        state.library.assets
            .singleWhere((item) => item.id == 'remote-2')
            .favorite,
        isTrue,
      );
      expect(state.settingsWorkspace.wifiOnly, isTrue);
      expect(state.settingsWorkspace.downloadQuality, 'balanced');
      expect(state.settingsWorkspace.localePreference, 'en');
      expect(
        state.automationWorkspace.view.interval,
        const Duration(seconds: 90),
      );

      final localFavorite = transport.pushed.singleWhere(
        (change) =>
            change.entityType == 'favorite' && change.entityId == 'local-1',
      );
      expect(localFavorite.payload, isNot(contains('assetPath')));
      expect(localFavorite.payload, isNot(contains('sourceUri')));
      expect(
        await repository.loadState(),
        isA<PersistedAppState>().having(
          (value) => value.favoriteIds,
          'favorites',
          containsAll({'local-1', 'remote-2'}),
        ),
      );

      expect(
        await state.accountWorkspace.revokeSyncDevice('local-device'),
        isFalse,
      );
      expect(
        await state.accountWorkspace.revokeSyncDevice('remote-device'),
        isTrue,
      );
      expect(transport.revokedDeviceIds, ['remote-device']);
      expect(state.accountWorkspace.syncDeviceCount, 1);
      expect(state.accountWorkspace.syncDevices.single.id, 'local-device');
    },
  );

  test('source sync deduplicates remote default source_instance and source_content with matching config', () async {
    final directory = await Directory.systemTemp.createTemp(
      'still-source-dedup-sync-',
    );
    addTearDown(() => directory.delete(recursive: true));
    final core = _SourceSyncCore();
    final localId = await core.request('sources', {
      'command': 'create_instance',
      'plugin_id': _SourceSyncCore.pluginId,
      'name': 'Bing',
    }) as String;
    await core.request('sources', {
      'command': 'save_instance',
      'id': localId,
      'name': 'Bing',
      'enabled': true,
      'use_proxy': false,
      'config': {'market': 'zh-CN', 'quality': 'uhd'},
    });

    const remoteInstanceId = 'remote-bing-instance-uuid';
    const remoteContentId = 'remote-bing-content-uuid';
    final transport = _StateSyncTransport()
      ..remote = [
        RemoteSyncChange(
          sequence: 1,
          deviceId: 'remote-device',
          clientChangeId: '44444444-4444-4444-8444-444444444444',
          entityType: 'source_instance',
          entityId: remoteInstanceId,
          operation: 'upsert',
          payload: const {
            'pluginId': _SourceSyncCore.pluginId,
            'name': 'Bing',
            'enabled': true,
            'config': {'quality': 'uhd', 'market': 'zh-CN'},
          },
          changedAt: DateTime.utc(2026, 12, 3),
          receivedAt: DateTime.utc(2026, 12, 3, 0, 0, 1),
        ),
        RemoteSyncChange(
          sequence: 2,
          deviceId: 'remote-device',
          clientChangeId: '55555555-5555-4555-8555-555555555555',
          entityType: 'source_content',
          entityId: remoteContentId,
          operation: 'upsert',
          payload: const {
            'instanceId': remoteInstanceId,
            'name': 'Daily',
            'enabled': true,
            'config': <String, Object?>{},
          },
          changedAt: DateTime.utc(2026, 12, 3),
          receivedAt: DateTime.utc(2026, 12, 3, 0, 0, 2),
        ),
      ];

    final state = StillAppState(
      wallpaperService: WallpaperApplicationService(
        paths: PortablePaths.discover(root: directory.path),
        platform: const _SyncWallpaperPlatform(),
      ),
      stateRepository: _SyncMemoryRepository(
        state: const PersistedAppState(),
        settings: const PersistedAppSettings(
          syncEnabled: true,
          syncCategories: {
            'favorites': false,
            'history': false,
            'rotation': false,
            'sources': true,
            'preferences': false,
          },
        ),
      ),
      localLibraryRepository: const _SyncLocalLibrary(),
      coreBridge: core,
      syncService: transport,
      initialWallpapers: const [],
    );
    addTearDown(state.dispose);
    await state.initialize();

    expect(state.sources.instances.length, 1);
    expect(state.sources.instances.single.id, localId);
    expect(state.accountWorkspace.lastSyncAt, isNotNull);
    expect(state.accountWorkspace.syncError, isNull);
  });
}

class _SourceSyncCore extends MemoryCoreBridge {
  static const pluginId = 'org.wallpaper.source.bing';
  bool enabled = true;
  @override
  Future<Object?> request(
    String operation, [
    Map<String, Object?> arguments = const {},
  ]) async {
    if (operation == 'list_source_plugins') {
      return {
        'plugins': [
          {
            ...testPluginDescriptor(pluginId, 'Bing'),
            'activation': {'enabled': enabled},
          },
        ],
        'issues': <Object?>[],
      };
    }
    if (operation == 'sources' &&
        arguments['command'] == 'set_plugin_enabled') {
      sourceCommands.add('set_plugin_enabled');
      enabled = arguments['enabled'] == true;
      return null;
    }
    final result = await super.request(operation, arguments);
    if (operation == 'sources' && arguments['command'] == 'list_instances') {
      return (result as List)
          .map((value) => {...(value as Map), 'pluginEnabled': enabled})
          .toList();
    }
    return result;
  }
}

class _SyncMemoryRepository implements AppStateRepository {
  _SyncMemoryRepository({required this.state, required this.settings});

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

class _SyncLocalLibrary implements LocalLibraryStore {
  const _SyncLocalLibrary();

  @override
  Future<List<WallpaperAsset>> importFiles(
    Iterable<String> sourcePaths,
  ) async => const [];

  @override
  Future<List<WallpaperAsset>> scan() async => const [];

  @override
  Stream<FileSystemEvent> watch() => const Stream.empty();
}

class _StateSyncTransport implements SyncDataService {
  List<RemoteSyncChange> remote = const [];
  final List<SyncChange> pushed = [];
  final List<String> revokedDeviceIds = [];
  final List<SyncDevice> devices = [
    SyncDevice(
      id: 'local-device',
      name: 'Local',
      platform: 'linux',
      clientVersion: '0.1.0',
      lastSeenAt: DateTime.utc(2026, 8, 5, 0, 1),
      revoked: false,
    ),
    SyncDevice(
      id: 'remote-device',
      name: 'Remote',
      platform: 'windows',
      clientVersion: '0.1.0',
      lastSeenAt: DateTime.utc(2026, 8, 5),
      revoked: false,
    ),
  ];

  @override
  bool get available => true;

  @override
  String get deviceId => 'local-device';

  @override
  Future<List<SyncDevice>> listDevices() async => List.of(devices);

  @override
  Future<SyncPullResult> pullChanges({
    required int cursor,
    int limit = 200,
  }) async {
    final changes = remote.where((item) => item.sequence > cursor).toList();
    return SyncPullResult(
      cursor: changes.isEmpty ? cursor : changes.last.sequence,
      hasMore: false,
      changes: changes,
    );
  }

  @override
  Future<SyncPushResult> pushChanges(List<SyncChange> changes) async {
    pushed.addAll(changes);
    return SyncPushResult(
      cursor: 10,
      acceptedIds: changes.map((change) => change.clientChangeId).toSet(),
    );
  }

  @override
  Future<void> revokeDevice(String id) async {
    revokedDeviceIds.add(id);
    devices.removeWhere((device) => device.id == id);
  }

  @override
  Future<SyncAccountSession?> restoreSession() async =>
      const SyncAccountSession(
        accountId: 'account-1',
        displayName: 'Account',
        planName: 'pro',
      );

  @override
  Future<SyncAccountSession> signIn() async => const SyncAccountSession(
    accountId: 'account-1',
    displayName: 'Account',
    planName: 'pro',
  );

  @override
  Future<void> signOut() async {}
}

class _SyncWallpaperPlatform implements WallpaperPlatform {
  const _SyncWallpaperPlatform();

  @override
  Future<WallpaperPlatformCapabilities> capabilities() async =>
      const WallpaperPlatformCapabilities(
        adapter: 'test',
        desktop: true,
        lockScreen: false,
        perDisplay: false,
        placements: {WallpaperPlacement.fill},
      );

  @override
  Future<Map<String, String>> currentDesktopWallpapers() async => const {};

  @override
  Future<String?> currentLockScreenWallpaper() async => null;

  @override
  Future<List<DisplayDescriptor>> listDisplays() async => const [
    DisplayDescriptor(
      id: 'display-1',
      name: 'Display 1',
      width: 1920,
      height: 1080,
      scale: 1,
      isPrimary: true,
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
