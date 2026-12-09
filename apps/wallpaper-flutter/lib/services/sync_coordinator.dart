import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';

import '../platform/portable_paths.dart';
import 'sync_service.dart';

class SyncEntity {
  const SyncEntity({
    required this.type,
    required this.id,
    required this.payload,
  });

  factory SyncEntity.fromJson(Map<String, Object?> json) => SyncEntity(
    type: _string(json, 'type'),
    id: _string(json, 'id'),
    payload: _map(json['payload']),
  );

  final String type;
  final String id;
  final Map<String, Object?> payload;

  String get key => '$type\u0000$id';

  Map<String, Object?> toJson() => {'type': type, 'id': id, 'payload': payload};
}

class SyncRunResult {
  const SyncRunResult({
    required this.completedAt,
    required this.pushed,
    required this.pulled,
    required this.deferred,
  });

  final DateTime completedAt;
  final int pushed;
  final int pulled;
  final int deferred;
}

typedef SyncSnapshotReader = Future<List<SyncEntity>> Function();
typedef RemoteSyncApplier = Future<void> Function(RemoteSyncChange change);

bool isForeignDeviceScopedEntity(
  String entityType,
  String entityId,
  String localDeviceId,
) =>
    entityType == 'preference' &&
    entityId.startsWith('device:') &&
    entityId != 'device:$localDeviceId';

/// Non-fatal deferral signaled when a remote change depends on a plugin or
/// parent entity not yet present on this device. The coordinator parks the
/// change in its durable deferred queue without blocking the pull cursor.
class SyncDeferredChangeException extends StateError {
  SyncDeferredChangeException(super.message);
}

/// Durable local-first journal around the incremental cloud transport.
///
/// The journal is written before network access. Accepted pushes are removed
/// only after the server acknowledges their immutable client IDs; pull cursors
/// advance only after every change in a page was applied or durably deferred.
class PortableSyncCoordinator {
  PortableSyncCoordinator({
    required this.paths,
    required this.transport,
    DateTime Function()? clock,
    Duration Function()? serverClockOffset,
  }) : _clock = clock ?? DateTime.now,
       _serverClockOffset =
           serverClockOffset ??
           (() => transport is PortableOidcSyncService
               ? transport.serverClockOffset
               : Duration.zero);

  static const schemaVersion = 1;
  static const _maximumPendingChanges = 10000;

  final PortablePaths paths;
  final SyncDataService transport;
  final DateTime Function() _clock;
  final Duration Function() _serverClockOffset;
  _SyncJournal? _journal;
  Future<void> _serialTail = Future<void>.value();

  DateTime _calibratedUtcNow() => _clock().toUtc().add(_serverClockOffset());

  Future<SyncRunResult> synchronize({
    required Set<String> enabledEntityTypes,
    required SyncSnapshotReader readSnapshot,
    required RemoteSyncApplier applyRemote,
    required Future<void> Function() persistRemote,
  }) {
    final previous = _serialTail;
    final completer = Completer<void>();
    _serialTail = completer.future;
    return () async {
      await previous.catchError((Object _) {});
      try {
        return await _synchronizeSerialized(
          enabledEntityTypes: enabledEntityTypes,
          readSnapshot: readSnapshot,
          applyRemote: applyRemote,
          persistRemote: persistRemote,
        );
      } finally {
        if (!completer.isCompleted) completer.complete();
      }
    }();
  }

  Future<SyncRunResult> _synchronizeSerialized({
    required Set<String> enabledEntityTypes,
    required SyncSnapshotReader readSnapshot,
    required RemoteSyncApplier applyRemote,
    required Future<void> Function() persistRemote,
  }) async {
    final journal = await _load();
    var pulled = 0;
    var pushed = 0;
    var journalDirty = journal.migratedFromLegacy;

    final deferredToApply =
        journal.deferred.values
            .where((change) => enabledEntityTypes.contains(change.entityType))
            .toList(growable: false)
          ..sort((left, right) => left.sequence.compareTo(right.sequence));
    final replayedDeferred = <RemoteSyncChange>[];
    final staleForeignKeys = <String>[];
    for (final change in deferredToApply) {
      if (isForeignDeviceScopedEntity(
        change.entityType,
        change.entityId,
        transport.deviceId,
      )) {
        staleForeignKeys.add(_remoteKey(change));
        continue;
      }
      try {
        await _mergeRemote(journal, change, applyRemote, const {});
        replayedDeferred.add(change);
        pulled++;
      } on SyncDeferredChangeException {
        // Dependency still absent; keep parked in deferred without blocking.
      }
    }
    for (final key in staleForeignKeys) {
      journal.deferred.remove(key);
      journalDirty = true;
    }
    // Commit the application state before acknowledging replayed events or
    // uploading a local diff. A failed commit must leave the durable journal
    // replayable, including categories whose cursor already advanced.
    if (replayedDeferred.isNotEmpty) {
      await persistRemote();
      for (final change in replayedDeferred) {
        journal.deferred.remove(_remoteKey(change));
      }
      journalDirty = true;
    }

    final initialPullFirst =
        journal.cursor == 0 && journal.baselineHashes.isEmpty;
    if (initialPullFirst) {
      pulled += await _pullPages(
        journal: journal,
        enabledEntityTypes: enabledEntityTypes,
        applyRemote: applyRemote,
        persistRemote: persistRemote,
        nextBaselineHashes: journal.baselineHashes,
        pushedThisRun: const {},
        includeSelfAuthored: true,
      );
    }

    final beforeNetwork = await readSnapshot();
    final enqueued = _enqueueSnapshotDiff(
      journal,
      beforeNetwork,
      enabledEntityTypes,
    );
    if (enqueued || journalDirty) {
      await _save(journal);
      journalDirty = false;
      journal.migratedFromLegacy = false;
    }

    // Track the exact baseline hashes that correspond to what we have pushed
    // and applied so concurrent local edits during network I/O are never
    // swallowed, without duplicating large entity payloads in sync_state.json.
    final nextBaselineHashes = <String, String>{
      for (final entity in beforeNetwork)
        if (enabledEntityTypes.contains(entity.type))
          entity.key: _payloadHash(entity.payload),
    };

    // Preserve timestamps of changes pushed in this run so a subsequent pull
    // page in the same sync cycle cannot overwrite a newer local edit with an
    // older remote change after `journal.pending` is cleared.
    final pushedThisRun = <String, DateTime>{};
    while (true) {
      final batch = _pushBatch(
        journal.pending.where(
          (change) => enabledEntityTypes.contains(change.entityType),
        ),
      );
      if (batch.isEmpty) break;
      final result = await transport.pushChanges(batch);
      if (result.acceptedIds.isEmpty) {
        throw const SyncCoordinatorException('server_accepted_no_changes');
      }
      for (final change in batch) {
        if (result.acceptedIds.contains(change.clientChangeId)) {
          pushedThisRun['${change.entityType}\u0000${change.entityId}'] =
              change.changedAt;
        }
      }
      final before = journal.pending.length;
      journal.pending.removeWhere(
        (change) => result.acceptedIds.contains(change.clientChangeId),
      );
      pushed += before - journal.pending.length;
      await _save(journal);
    }

    if (!initialPullFirst) {
      pulled += await _pullPages(
        journal: journal,
        enabledEntityTypes: enabledEntityTypes,
        applyRemote: applyRemote,
        persistRemote: persistRemote,
        nextBaselineHashes: nextBaselineHashes,
        pushedThisRun: pushedThisRun,
        includeSelfAuthored: false,
      );
    }

    final baselineChanged = _replaceEnabledBaselineHashes(
      journal.baselineHashes,
      enabledEntityTypes,
      nextBaselineHashes,
    );
    final completedAt = _clock().toUtc();
    final firstSync = journal.lastSyncAt == null;
    journal.lastSyncAt = completedAt;
    if (baselineChanged ||
        firstSync ||
        pushed > 0 ||
        pulled > 0 ||
        journalDirty) {
      await _save(journal);
      journal.migratedFromLegacy = false;
    }
    return SyncRunResult(
      completedAt: completedAt,
      pushed: pushed,
      pulled: pulled,
      deferred: journal.deferred.length,
    );
  }

  Future<int> _pullPages({
    required _SyncJournal journal,
    required Set<String> enabledEntityTypes,
    required RemoteSyncApplier applyRemote,
    required Future<void> Function() persistRemote,
    required Map<String, String> nextBaselineHashes,
    required Map<String, DateTime> pushedThisRun,
    required bool includeSelfAuthored,
  }) async {
    var pulled = 0;
    var hasMore = true;
    while (hasMore) {
      final previousCursor = journal.cursor;
      final page = await transport.pullChanges(cursor: journal.cursor);
      var pageApplied = 0;
      var pageDeferred = 0;
      for (final change in page.changes) {
        if (isForeignDeviceScopedEntity(
          change.entityType,
          change.entityId,
          transport.deviceId,
        )) {
          continue;
        }
        if (!includeSelfAuthored && change.deviceId == transport.deviceId) {
          continue;
        }
        if (enabledEntityTypes.contains(change.entityType)) {
          try {
            final applied = await _mergeRemote(
              journal,
              change,
              applyRemote,
              pushedThisRun,
            );
            if (applied) {
              final key = _remoteKey(change);
              if (change.operation == 'delete') {
                nextBaselineHashes.remove(key);
              } else if (change.payload != null) {
                nextBaselineHashes[key] = _payloadHash(change.payload!);
              }
              pageApplied++;
            }
            pulled++;
          } on SyncDeferredChangeException {
            journal.deferred[_remoteKey(change)] = change;
            pageDeferred++;
          }
        } else {
          journal.deferred[_remoteKey(change)] = change;
          pageDeferred++;
        }
      }
      await persistRemote();
      journal.cursor = page.cursor;
      hasMore = page.hasMore;
      if (journal.cursor != previousCursor ||
          pageApplied > 0 ||
          pageDeferred > 0) {
        await _save(journal);
      }
    }
    return pulled;
  }

  Future<DateTime?> lastSyncAt() async => (await _load()).lastSyncAt;

  Future<int> currentCursor() async => (await _load()).cursor;

  // The cloud's JSON request limit is 1 MiB. A widget may now carry up to
  // 512 KiB of imported text, so count-only batching can exceed that limit.
  // Leave room for deviceId and protocol framing; preserve journal order.
  List<SyncChange> _pushBatch(Iterable<SyncChange> pending) {
    const budget = 768 * 1024;
    final batch = <SyncChange>[];
    var bytes = 0;
    for (final change in pending) {
      final size = utf8.encode(jsonEncode(change.toJson())).length + 1;
      if (size > budget) {
        throw const SyncCoordinatorException('sync_change_too_large');
      }
      if (batch.length == 100 || bytes + size > budget) break;
      batch.add(change);
      bytes += size;
    }
    return batch;
  }

  Future<void> resetAccountState() async {
    _journal = _SyncJournal.empty();
    final file = File(paths.syncStateFile);
    if (await file.exists()) await file.delete();
    for (final suffix in const ['.tmp', '.bak']) {
      final sibling = File('${file.path}$suffix');
      if (await sibling.exists()) await sibling.delete();
    }
  }

  bool _enqueueSnapshotDiff(
    _SyncJournal journal,
    List<SyncEntity> snapshot,
    Set<String> enabledTypes,
  ) {
    final current = {
      for (final entity in snapshot)
        if (enabledTypes.contains(entity.type)) entity.key: entity,
    };
    final previous = {
      for (final entry in journal.baselineHashes.entries)
        if (enabledTypes.contains(_entityTypeFromKey(entry.key)))
          entry.key: entry.value,
    };
    final changedAt = _calibratedUtcNow();
    var mutated = false;
    for (final entry in current.entries) {
      final oldHash = previous.remove(entry.key);
      final currentHash = _payloadHash(entry.value.payload);
      if (oldHash != null && oldHash == currentHash) {
        continue;
      }
      mutated = true;
      _compactAndAdd(
        journal,
        SyncChange(
          clientChangeId: _uuidV4(),
          entityType: entry.value.type,
          entityId: entry.value.id,
          operation: 'upsert',
          payload: entry.value.payload,
          changedAt: changedAt,
        ),
      );
    }
    for (final removedKey in previous.keys) {
      final (removedType, removedId) = _splitEntityKey(removedKey);
      // Local history is a bounded ring buffer (max 100 entries). Aging out of
      // the local window must not delete history on other devices.
      if (removedType == 'history' ||
          isForeignDeviceScopedEntity(
            removedType,
            removedId,
            transport.deviceId,
          )) {
        continue;
      }
      mutated = true;
      _compactAndAdd(
        journal,
        SyncChange(
          clientChangeId: _uuidV4(),
          entityType: removedType,
          entityId: removedId,
          operation: 'delete',
          changedAt: changedAt,
        ),
      );
    }
    if (journal.pending.length > _maximumPendingChanges) {
      throw const SyncCoordinatorException('local_sync_journal_full');
    }
    return mutated;
  }

  bool _replaceEnabledBaselineHashes(
    Map<String, String> target,
    Set<String> enabledTypes,
    Map<String, String> next,
  ) {
    var existingCount = 0;
    var differs = false;
    for (final entry in target.entries) {
      if (!enabledTypes.contains(_entityTypeFromKey(entry.key))) continue;
      existingCount++;
      if (next[entry.key] != entry.value) {
        differs = true;
        break;
      }
    }
    if (!differs && existingCount == next.length) {
      return false;
    }
    for (final type in enabledTypes) {
      target.removeWhere((key, _) => _entityTypeFromKey(key) == type);
    }
    target.addAll(next);
    return true;
  }

  void _compactAndAdd(_SyncJournal journal, SyncChange change) {
    journal.pending.removeWhere(
      (existing) =>
          existing.entityType == change.entityType &&
          existing.entityId == change.entityId,
    );
    journal.pending.add(change);
  }

  Future<bool> _mergeRemote(
    _SyncJournal journal,
    RemoteSyncChange remote,
    RemoteSyncApplier applyRemote,
    Map<String, DateTime> pushedThisRun,
  ) async {
    final key = _remoteKey(remote);
    final pushedAt = pushedThisRun[key];
    if (pushedAt != null && pushedAt.isAfter(remote.changedAt)) {
      return false;
    }
    final local = journal.pending
        .where(
          (change) =>
              change.entityType == remote.entityType &&
              change.entityId == remote.entityId,
        )
        .firstOrNull;
    if (local != null && local.changedAt.isAfter(remote.changedAt)) {
      return false;
    }
    await applyRemote(remote);
    if (local != null) journal.pending.remove(local);
    return true;
  }

  Future<_SyncJournal> _load() async {
    final cached = _journal;
    if (cached != null) return cached;
    final file = File(paths.syncStateFile);
    final backup = File('${file.path}.bak');
    if (!await file.exists() && await backup.exists()) {
      await backup.rename(file.path);
    } else if (await file.exists() && await backup.exists()) {
      await backup.delete();
    }
    if (!await file.exists()) return _journal = _SyncJournal.empty();
    try {
      final decoded = jsonDecode(await file.readAsString());
      final root = _map(decoded);
      if (root['schemaVersion'] != schemaVersion) {
        throw const FormatException('unsupported sync journal');
      }
      return _journal = _SyncJournal.fromJson(_map(root['data']));
    } on Object {
      try {
        await file.rename(
          '${file.path}.corrupt-${_clock().toUtc().millisecondsSinceEpoch}',
        );
      } on FileSystemException {
        // Preserve the unreadable file if quarantine is unavailable.
      }
      return _journal = _SyncJournal.empty();
    }
  }

  Future<void> _save(_SyncJournal journal) async {
    await paths.ensureLayout();
    final file = File(paths.syncStateFile);
    final unique = '$pid-${DateTime.now().microsecondsSinceEpoch}';
    final temporary = File('${file.path}.$unique.tmp');
    final backup = File('${file.path}.bak');
    await temporary.writeAsString(
      '${jsonEncode({'schemaVersion': schemaVersion, 'data': journal.toJson()})}\n',
      flush: true,
    );
    var movedOriginal = false;
    try {
      if (await backup.exists()) await backup.delete();
      if (await file.exists()) {
        await file.rename(backup.path);
        movedOriginal = true;
      }
      await temporary.rename(file.path);
      if (await backup.exists()) await backup.delete();
    } on Object {
      if (await temporary.exists()) await temporary.delete();
      if (movedOriginal && !await file.exists() && await backup.exists()) {
        await backup.rename(file.path);
      }
      rethrow;
    }
  }

  String _remoteKey(RemoteSyncChange change) =>
      '${change.entityType}\u0000${change.entityId}';

  String _uuidV4() {
    final random = Random.secure();
    final bytes = List<int>.generate(16, (_) => random.nextInt(256));
    bytes[6] = (bytes[6] & 0x0f) | 0x40;
    bytes[8] = (bytes[8] & 0x3f) | 0x80;
    final hex = bytes
        .map((value) => value.toRadixString(16).padLeft(2, '0'))
        .join();
    return '${hex.substring(0, 8)}-${hex.substring(8, 12)}-'
        '${hex.substring(12, 16)}-${hex.substring(16, 20)}-'
        '${hex.substring(20)}';
  }
}

class SyncCoordinatorException implements Exception {
  const SyncCoordinatorException(this.code);

  final String code;

  @override
  String toString() => code;
}

class _SyncJournal {
  _SyncJournal({
    required this.cursor,
    required this.pending,
    required this.baselineHashes,
    required this.deferred,
    required this.lastSyncAt,
    this.migratedFromLegacy = false,
  });

  factory _SyncJournal.empty() => _SyncJournal(
    cursor: 0,
    pending: [],
    baselineHashes: {},
    deferred: {},
    lastSyncAt: null,
  );

  factory _SyncJournal.fromJson(Map<String, Object?> json) {
    final pending = json['pending'];
    final baselineHashesRaw = json['baselineHashes'];
    final legacyBaseline = json['baseline'];
    final deferred = json['deferred'];
    final lastSyncAt = DateTime.tryParse(json['lastSyncAt']?.toString() ?? '');
    final baselineHashes = <String, String>{};
    var migratedFromLegacy = false;
    if (baselineHashesRaw is Map) {
      for (final entry in baselineHashesRaw.entries) {
        final key = entry.key?.toString();
        final value = entry.value?.toString();
        if (key != null &&
            key.contains('\u0000') &&
            value != null &&
            value.isNotEmpty) {
          baselineHashes[key] = value;
        }
      }
    } else if (legacyBaseline is List) {
      migratedFromLegacy = true;
      for (final value in legacyBaseline) {
        final entity = SyncEntity.fromJson(_map(value));
        baselineHashes[entity.key] = _payloadHash(entity.payload);
      }
    }
    return _SyncJournal(
      cursor: json['cursor'] is num ? (json['cursor']! as num).toInt() : 0,
      pending: pending is List
          ? pending.map((value) => SyncChange.fromJson(_map(value))).toList()
          : [],
      baselineHashes: baselineHashes,
      deferred: deferred is List
          ? {
              for (final value in deferred)
                if (RemoteSyncChange.fromJson(_map(value)) case final change)
                  '${change.entityType}\u0000${change.entityId}': change,
            }
          : {},
      lastSyncAt: lastSyncAt?.toUtc(),
      migratedFromLegacy: migratedFromLegacy,
    );
  }

  int cursor;
  final List<SyncChange> pending;
  final Map<String, String> baselineHashes;
  final Map<String, RemoteSyncChange> deferred;
  DateTime? lastSyncAt;
  bool migratedFromLegacy;

  Map<String, Object?> toJson() => {
    'cursor': cursor,
    'pending': pending.map((change) => change.toJson()).toList(),
    'baselineHashes': baselineHashes,
    'deferred': deferred.values.map(_remoteToJson).toList(),
    'lastSyncAt': lastSyncAt?.toUtc().toIso8601String(),
  };
}

String _entityTypeFromKey(String key) {
  final sep = key.indexOf('\u0000');
  return sep < 0 ? '' : key.substring(0, sep);
}

(String, String) _splitEntityKey(String key) {
  final sep = key.indexOf('\u0000');
  if (sep < 0) return ('', key);
  return (key.substring(0, sep), key.substring(sep + 1));
}

Object? _canonicalizeJson(Object? value) {
  if (value is Map) {
    final keys = value.keys.map((key) => key.toString()).toList()..sort();
    return <String, Object?>{
      for (final key in keys) key: _canonicalizeJson(value[key]),
    };
  }
  if (value is List) {
    return value.map(_canonicalizeJson).toList(growable: false);
  }
  return value;
}

String _payloadHash(Map<String, Object?> payload) => sha256
    .convert(utf8.encode(jsonEncode(_canonicalizeJson(payload))))
    .toString();

Map<String, Object?> _remoteToJson(RemoteSyncChange change) => {
  'sequence': change.sequence,
  'deviceId': change.deviceId,
  'clientChangeId': change.clientChangeId,
  'entityType': change.entityType,
  'entityId': change.entityId,
  'operation': change.operation,
  'payload': change.payload,
  'changedAt': change.changedAt.toUtc().toIso8601String(),
  'receivedAt': change.receivedAt.toUtc().toIso8601String(),
};

Map<String, Object?> _map(Object? value) {
  if (value is! Map) throw const FormatException('expected object');
  return value.cast<String, Object?>();
}

String _string(Map<String, Object?> json, String field) {
  final value = json[field];
  if (value is! String || value.isEmpty) {
    throw const FormatException('expected string');
  }
  return value;
}
