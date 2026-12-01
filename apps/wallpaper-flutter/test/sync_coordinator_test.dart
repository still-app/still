import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:still_desktop/platform/portable_paths.dart';
import 'package:still_desktop/services/sync_coordinator.dart';
import 'package:still_desktop/services/sync_service.dart';

void main() {
  late Directory directory;
  late PortablePaths paths;

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('still-sync-journal-');
    paths = PortablePaths.discover(root: directory.path);
    await paths.ensureLayout();
  });

  tearDown(() async {
    if (await directory.exists()) await directory.delete(recursive: true);
  });

  test(
    'large imported widget text is split into bounded ordered push batches',
    () async {
      final transport = _MemorySyncTransport();
      final coordinator = PortableSyncCoordinator(
        paths: paths,
        transport: transport,
      );
      final entities = [
        for (var index = 0; index < 3; index++)
          SyncEntity(
            type: 'widget_instance',
            id: 'widget-$index',
            payload: {'text': '文' * 170000},
          ),
      ];
      final result = await coordinator.synchronize(
        enabledEntityTypes: const {'widget_instance'},
        readSnapshot: () async => entities,
        applyRemote: (_) async {},
        persistRemote: () async {},
      );
      expect(result.pushed, 3);
      expect(transport.pushCalls, 3);
      expect(transport.pushed.map((change) => change.entityId), [
        'widget-0',
        'widget-1',
        'widget-2',
      ]);
      expect(transport.batchBytes.every((size) => size < 768 * 1024), isTrue);
    },
  );

  test(
    'journals local changes, pushes once, and applies remote changes',
    () async {
      final transport = _MemorySyncTransport();
      final coordinator = PortableSyncCoordinator(
        paths: paths,
        transport: transport,
        clock: () => DateTime.utc(2026, 8, 5, 12),
      );
      final entities = <String, SyncEntity>{
        'favorite\u0000local': const SyncEntity(
          type: 'favorite',
          id: 'local',
          payload: {'favorite': true},
        ),
      };
      transport.remote = [
        _remote(
          sequence: 1,
          entityType: 'favorite',
          entityId: 'remote',
          payload: const {'favorite': true},
        ),
      ];

      final result = await coordinator.synchronize(
        persistRemote: () async {},
        enabledEntityTypes: const {'favorite'},
        readSnapshot: () async => entities.values.toList(),
        applyRemote: (change) async {
          entities['${change.entityType}\u0000${change.entityId}'] = SyncEntity(
            type: change.entityType,
            id: change.entityId,
            payload: change.payload!,
          );
        },
      );

      expect(result.pushed, 1);
      expect(result.pulled, 1);
      expect(transport.pushed.single.entityId, 'local');
      expect(entities, contains('favorite\u0000remote'));
      expect(await File(paths.syncStateFile).exists(), isTrue);

      transport.remote = const [];
      final second = await coordinator.synchronize(
        persistRemote: () async {},
        enabledEntityTypes: const {'favorite'},
        readSnapshot: () async => entities.values.toList(),
        applyRemote: (_) async {},
      );
      expect(second.pushed, 0);
      expect(transport.pushCalls, 1);

      await File(paths.syncStateFile).rename('${paths.syncStateFile}.bak');
      final recovered = PortableSyncCoordinator(
        paths: paths,
        transport: transport,
      );
      expect(await recovered.lastSyncAt(), isNotNull);
    },
  );

  test(
    'durably defers disabled categories and applies them when enabled',
    () async {
      final transport = _MemorySyncTransport()
        ..remote = [
          _remote(
            sequence: 1,
            entityType: 'rotation_rule',
            entityId: 'rule-1',
            payload: const {'name': 'Morning'},
          ),
        ];
      var applied = 0;
      var coordinator = PortableSyncCoordinator(
        paths: paths,
        transport: transport,
      );

      final disabled = await coordinator.synchronize(
        persistRemote: () async {},
        enabledEntityTypes: const {'favorite'},
        readSnapshot: () async => const [],
        applyRemote: (_) async => applied++,
      );
      expect(applied, 0);
      expect(disabled.deferred, 1);

      transport.remote = const [];
      coordinator = PortableSyncCoordinator(paths: paths, transport: transport);
      final enabled = await coordinator.synchronize(
        persistRemote: () async {},
        enabledEntityTypes: const {'favorite', 'rotation_rule'},
        readSnapshot: () async => const [],
        applyRemote: (_) async => applied++,
      );
      expect(applied, 1);
      expect(enabled.deferred, 0);
    },
  );

  test(
    'does not advance the pull cursor when remote application fails',
    () async {
      final transport = _MemorySyncTransport()
        ..remote = [
          _remote(
            sequence: 1,
            entityType: 'favorite',
            entityId: 'remote',
            payload: const {'favorite': true},
          ),
        ];
      var coordinator = PortableSyncCoordinator(
        paths: paths,
        transport: transport,
      );

      await expectLater(
        coordinator.synchronize(
          persistRemote: () async {},
          enabledEntityTypes: const {'favorite'},
          readSnapshot: () async => const [],
          applyRemote: (_) => throw StateError('disk failed'),
        ),
        throwsStateError,
      );
      expect(transport.pullCursors, [0]);

      coordinator = PortableSyncCoordinator(paths: paths, transport: transport);
      await coordinator.synchronize(
        persistRemote: () async {},
        enabledEntityTypes: const {'favorite'},
        readSnapshot: () async => const [],
        applyRemote: (_) async {},
      );
      expect(transport.pullCursors, [0, 0]);
    },
  );
  test(
    'replays remote changes after business-state persistence fails',
    () async {
      final transport = _MemorySyncTransport()
        ..remote = [
          _remote(
            sequence: 1,
            entityType: 'favorite',
            entityId: 'remote',
            payload: const {'favorite': true},
          ),
        ];
      var applied = false;
      final coordinator = PortableSyncCoordinator(
        paths: paths,
        transport: transport,
      );
      await expectLater(
        coordinator.synchronize(
          enabledEntityTypes: const {'favorite'},
          readSnapshot: () async => const [],
          applyRemote: (_) async {
            applied = true;
          },
          persistRemote: () async {
            if (applied) throw const FileSystemException('disk full');
          },
        ),
        throwsA(isA<FileSystemException>()),
      );

      final recovered = PortableSyncCoordinator(
        paths: paths,
        transport: transport,
      );
      final replayed = <String>[];
      await recovered.synchronize(
        enabledEntityTypes: const {'favorite'},
        readSnapshot: () async => const [],
        applyRemote: (change) async {
          replayed.add(change.entityId);
        },
        persistRemote: () async {},
      );
      expect(transport.pullCursors, [0, 0]);
      expect(replayed, ['remote']);
    },
  );

  test('initial sync pulls before pushing so fresh device defaults never overwrite remote settings', () async {
    final transport = _MemorySyncTransport()
      ..remote = [
        _remote(
          sequence: 1,
          entityType: 'preference',
          entityId: 'general',
          payload: const {'locale': 'zh', 'wifiOnly': true},
        ),
      ];
    var localPrefs = <String, Object?>{'locale': 'en', 'wifiOnly': false};
    final coordinator = PortableSyncCoordinator(
      paths: paths,
      transport: transport,
      clock: () => DateTime.utc(2026, 11, 30, 12),
    );
    final result = await coordinator.synchronize(
      enabledEntityTypes: const {'preference'},
      readSnapshot: () async => [
        SyncEntity(type: 'preference', id: 'general', payload: localPrefs),
      ],
      applyRemote: (change) async {
        localPrefs = Map<String, Object?>.from(change.payload!);
      },
      persistRemote: () async {},
    );
    expect(result.pulled, 1);
    expect(result.pushed, 0);
    expect(localPrefs['locale'], 'zh');
    expect(localPrefs['wifiOnly'], isTrue);
  });

  test('missing plugin deferral parks the change without wedging the pull cursor and history eviction emits no deletes', () async {
    final transport = _MemorySyncTransport()
      ..remote = [
        _remote(
          sequence: 1,
          entityType: 'source',
          entityId: 'org.example.missing',
          payload: const {'enabled': true},
        ),
        _remote(
          sequence: 2,
          entityType: 'favorite',
          entityId: 'fav-1',
          payload: const {'favorite': true},
        ),
      ];
    final appliedFavorites = <String>[];
    var history = <SyncEntity>[
      const SyncEntity(
        type: 'history',
        id: 'h-1',
        payload: {'wallpaperId': 'w-1'},
      ),
    ];
    final coordinator = PortableSyncCoordinator(
      paths: paths,
      transport: transport,
    );
    final first = await coordinator.synchronize(
      enabledEntityTypes: const {'source', 'favorite', 'history'},
      readSnapshot: () async => history,
      applyRemote: (change) async {
        if (change.entityType == 'source') {
          throw SyncDeferredChangeException('plugin missing');
        }
        appliedFavorites.add(change.entityId);
      },
      persistRemote: () async {},
    );
    expect(appliedFavorites, ['fav-1']);
    expect(first.deferred, 1);

    // Evict history item locally: must NOT emit a delete tombstone.
    transport.remote = const [];
    transport.pushed.clear();
    history = const [];
    final second = await coordinator.synchronize(
      enabledEntityTypes: const {'source', 'favorite', 'history'},
      readSnapshot: () async => history,
      applyRemote: (change) async {
        if (change.entityType == 'source') {
          throw SyncDeferredChangeException('still missing');
        }
      },
      persistRemote: () async {},
    );
    expect(second.pushed, 0);
    expect(transport.pushed, isEmpty);
    expect(second.deferred, 1);
  });

  test('stores hash-compacted baselineHashes, migrates legacy baseline, and skips idle disk writes', () async {
    final transport = _MemorySyncTransport();
    final coordinator = PortableSyncCoordinator(
      paths: paths,
      transport: transport,
    );
    final largeEntity = SyncEntity(
      type: 'widget_instance',
      id: 'quote-big',
      payload: {
        'text': '文' * 120000,
        'nested': {'b': 2, 'a': 1},
      },
    );
    final first = await coordinator.synchronize(
      enabledEntityTypes: const {'widget_instance'},
      readSnapshot: () async => [largeEntity],
      applyRemote: (_) async {},
      persistRemote: () async {},
    );
    expect(first.pushed, 1);

    final stateFile = File(paths.syncStateFile);
    final compactSize = await stateFile.length();
    // Full payload is > 360 KiB UTF-8; hash-compacted journal must stay tiny.
    expect(compactSize, lessThan(4096));
    final rawJson = jsonDecode(await stateFile.readAsString()) as Map;
    final data = rawJson['data'] as Map;
    expect(data['baselineHashes'], isA<Map>());
    expect(data.containsKey('baseline'), isFalse);

    // Reordered map keys with identical semantics must hash identically and
    // produce zero disk writes on an idle sync cycle.
    final modifiedBefore = (await stateFile.stat()).modified;
    await Future<void>.delayed(const Duration(milliseconds: 50));
    final reorderedEntity = SyncEntity(
      type: 'widget_instance',
      id: 'quote-big',
      payload: {
        'nested': {'a': 1, 'b': 2},
        'text': '文' * 120000,
      },
    );
    final idle = await coordinator.synchronize(
      enabledEntityTypes: const {'widget_instance'},
      readSnapshot: () async => [reorderedEntity],
      applyRemote: (_) async {},
      persistRemote: () async {},
    );
    expect(idle.pushed, 0);
    expect(idle.pulled, 0);
    expect((await stateFile.stat()).modified, equals(modifiedBefore));

    // Legacy baseline list migrates cleanly on load without re-pushing.
    await stateFile.writeAsString(
      jsonEncode({
        'schemaVersion': PortableSyncCoordinator.schemaVersion,
        'data': {
          'cursor': 5,
          'pending': const <Object?>[],
          'baseline': [
            {
              'type': 'favorite',
              'id': 'fav-legacy',
              'payload': {'favorite': true},
            },
          ],
          'deferred': const <Object?>[],
          'lastSyncAt': DateTime.utc(2026, 11, 30).toIso8601String(),
        },
      }),
    );
    final migratedCoordinator = PortableSyncCoordinator(
      paths: paths,
      transport: transport,
    );
    final migrated = await migratedCoordinator.synchronize(
      enabledEntityTypes: const {'favorite'},
      readSnapshot: () async => const [
        SyncEntity(
          type: 'favorite',
          id: 'fav-legacy',
          payload: {'favorite': true},
        ),
      ],
      applyRemote: (_) async {},
      persistRemote: () async {},
    );
    expect(migrated.pushed, 0);
    expect(await migratedCoordinator.currentCursor(), 5);
    final migratedJson =
        (jsonDecode(await stateFile.readAsString()) as Map)['data'] as Map;
    expect(migratedJson['baselineHashes'], isA<Map>());
    expect(migratedJson.containsKey('baseline'), isFalse);
  });
}

RemoteSyncChange _remote({
  required int sequence,
  required String entityType,
  required String entityId,
  required Map<String, Object?> payload,
}) => RemoteSyncChange(
  sequence: sequence,
  deviceId: 'remote-device',
  clientChangeId:
      '00000000-0000-4000-8000-${sequence.toString().padLeft(12, '0')}',
  entityType: entityType,
  entityId: entityId,
  operation: 'upsert',
  payload: payload,
  changedAt: DateTime.utc(2026, 8, 5, 11, sequence),
  receivedAt: DateTime.utc(2026, 8, 5, 11, sequence, 1),
);

class _MemorySyncTransport implements SyncDataService {
  List<RemoteSyncChange> remote = const [];
  final List<SyncChange> pushed = [];
  final List<int> pullCursors = [];
  final List<int> batchBytes = [];
  int pushCalls = 0;

  @override
  bool get available => true;

  @override
  String get deviceId => 'local-device';

  @override
  Future<List<SyncDevice>> listDevices() async => const [];

  @override
  Future<SyncPullResult> pullChanges({
    required int cursor,
    int limit = 200,
  }) async {
    pullCursors.add(cursor);
    final changes = remote
        .where((change) => change.sequence > cursor)
        .take(limit)
        .toList();
    return SyncPullResult(
      cursor: changes.isEmpty ? cursor : changes.last.sequence,
      hasMore: false,
      changes: changes,
    );
  }

  @override
  Future<SyncPushResult> pushChanges(List<SyncChange> changes) async {
    pushCalls++;
    batchBytes.add(
      utf8
          .encode(
            jsonEncode({
              'deviceId': deviceId,
              'changes': changes.map((change) => change.toJson()).toList(),
            }),
          )
          .length,
    );
    pushed.addAll(changes);
    return SyncPushResult(
      cursor: 100,
      acceptedIds: changes.map((change) => change.clientChangeId).toSet(),
    );
  }

  @override
  Future<void> revokeDevice(String id) async {}

  @override
  Future<SyncAccountSession?> restoreSession() async =>
      const SyncAccountSession(accountId: 'account', displayName: 'Account');

  @override
  Future<SyncAccountSession> signIn() async =>
      const SyncAccountSession(accountId: 'account', displayName: 'Account');

  @override
  Future<void> signOut() async {}
}
