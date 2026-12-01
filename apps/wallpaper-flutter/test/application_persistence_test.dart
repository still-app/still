import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:still_desktop/application/persistence.dart';
import 'package:still_desktop/application/state_snapshots.dart';
import 'package:still_desktop/models/persisted_app_data.dart';
import 'package:still_desktop/services/app_state_repository.dart';

class _Snapshots implements ApplicationSnapshotReader {
  int revision = 0, stateReads = 0, settingsReads = 0;
  @override
  PersistedAppState captureState() {
    stateReads++;
    return PersistedAppState(selectedWallpaperId: 'image-$revision');
  }

  @override
  PersistedAppSettings captureSettings() {
    settingsReads++;
    return PersistedAppSettings(cacheLimitGb: revision.toDouble());
  }
}

class _Repository implements AppStateRepository {
  final states = <PersistedAppState>[];
  final settings = <PersistedAppSettings>[];
  Completer<void>? heldState;
  Object? stateFailure, settingsFailure;
  int committedStates = 0;
  bool sealed = false;
  @override
  Future<PersistedAppState> loadState() async => const PersistedAppState();
  @override
  Future<PersistedAppSettings> loadSettings() async =>
      const PersistedAppSettings();
  @override
  Future<void> saveState(PersistedAppState state) async {
    if (sealed) throw StateError('The profile is sealed');
    states.add(state);
    await heldState?.future;
    if (stateFailure case final failure?) throw failure;
    committedStates++;
  }

  @override
  Future<void> saveSettings(PersistedAppSettings value) async {
    if (sealed) throw StateError('The profile is sealed');
    settings.add(value);
    if (settingsFailure case final failure?) throw failure;
  }
}

class _Fixture {
  final repository = _Repository();
  final snapshots = _Snapshots();
  final errors = <(String, Object)>[];
  int localChanges = 0, barriers = 0;
  Completer<void>? heldBarrier;
  late final persistence = ApplicationPersistence(
    repository: repository,
    snapshots: snapshots,
    beforeFlush: () async {
      barriers++;
      await heldBarrier?.future;
    },
    onLocalChange: () => localChanges++,
    onError: (event, error) => errors.add((event, error)),
  );

  void ready() {
    persistence.restoredSettings();
    persistence.initialized();
  }
}

void main() {
  testWidgets(
    'settings can persist before the application state is initialized',
    (tester) async {
      final f = _Fixture();
      addTearDown(f.persistence.dispose);
      f.persistence.scheduleSettings();
      f.persistence.scheduleState();
      f.persistence.restoredSettings();
      f.snapshots.revision = 3;
      f.persistence.scheduleSettings();
      f.persistence.scheduleState();
      await tester.pump(const Duration(milliseconds: 250));
      expect(f.repository.states, isEmpty);
      expect(f.repository.settings.single.cacheLimitGb, 3);
      expect(f.snapshots.stateReads, 0);
      expect(f.localChanges, 1);

      f.persistence.initialized();
      f.persistence.scheduleState();
      await tester.pump(const Duration(milliseconds: 250));
      expect(f.repository.states.single.selectedWallpaperId, 'image-3');
    },
  );

  testWidgets(
    'state and settings debounce independently into the same repository',
    (tester) async {
      final f = _Fixture()..ready();
      addTearDown(f.persistence.dispose);
      f.persistence.scheduleState();
      f.persistence.scheduleSettings();
      await tester.pump(const Duration(milliseconds: 200));
      f.persistence.scheduleState();
      f.persistence.scheduleSettings();
      f.snapshots.revision = 7;
      await tester.pump(const Duration(milliseconds: 249));
      expect(f.repository.states, isEmpty);
      expect(f.repository.settings, isEmpty);
      await tester.pump(const Duration(milliseconds: 1));
      expect(f.repository.states.single.selectedWallpaperId, 'image-7');
      expect(f.repository.settings.single.cacheLimitGb, 7);
      expect(f.snapshots.stateReads, 1);
      expect(f.snapshots.settingsReads, 1);
      expect(f.localChanges, 4);
    },
  );

  testWidgets(
    'suspend closes scheduling and drains a save already in progress',
    (tester) async {
      final f = _Fixture()..ready();
      addTearDown(f.persistence.dispose);
      final release = f.repository.heldState = Completer();
      f.persistence.scheduleState();
      await tester.pump(const Duration(milliseconds: 250));
      expect(f.repository.states, hasLength(1));
      var drained = false;
      final stopped = f.persistence.suspend().then((_) => drained = true);
      try {
        f.persistence.scheduleState();
        f.persistence.scheduleSettings();
        await tester.pump(const Duration(seconds: 1));
        expect(drained, isFalse);
        expect(f.repository.settings, isEmpty);
        expect(f.localChanges, 1);
      } finally {
        release.complete();
        await stopped;
      }
      expect(f.repository.committedStates, 1);
      f.persistence.scheduleState();
      await tester.pump(const Duration(milliseconds: 250));
      expect(f.repository.states, hasLength(1));
      f.persistence.resume();
      f.persistence.scheduleState();
      await tester.pump(const Duration(milliseconds: 250));
      expect(f.repository.states, hasLength(2));
    },
  );

  testWidgets(
    'flush remains an internal barrier after suspend and captures latest values',
    (tester) async {
      final f = _Fixture()..ready();
      addTearDown(f.persistence.dispose);
      f.persistence.scheduleState();
      f.persistence.scheduleSettings();
      await f.persistence.suspend();
      final release = f.heldBarrier = Completer();
      final saving = f.persistence.flush();
      await tester.pump();
      expect(f.barriers, 1);
      expect(f.repository.states, isEmpty);
      f.snapshots.revision = 9;
      release.complete();
      await saving;
      await tester.pump(const Duration(seconds: 1));
      expect(f.repository.states.single.selectedWallpaperId, 'image-9');
      expect(f.repository.settings.single.cacheLimitGb, 9);
    },
  );

  testWidgets(
    'flush waits for an earlier write before capturing its latest snapshot',
    (tester) async {
      final f = _Fixture()..ready();
      addTearDown(f.persistence.dispose);
      final release = f.repository.heldState = Completer();
      f.persistence.scheduleState();
      await tester.pump(const Duration(milliseconds: 250));
      final saving = f.persistence.flush();
      try {
        await tester.pump();
        expect(f.barriers, 0);
        expect(f.repository.states.single.selectedWallpaperId, 'image-0');
        f.snapshots.revision = 12;
      } finally {
        release.complete();
        await saving;
      }
      expect(f.barriers, 1);
      expect(f.repository.states.last.selectedWallpaperId, 'image-12');
      expect(f.repository.settings.single.cacheLimitGb, 12);
    },
  );

  testWidgets('suspend also drains a previously accepted flush barrier', (
    tester,
  ) async {
    final f = _Fixture()..ready();
    addTearDown(f.persistence.dispose);
    final release = f.heldBarrier = Completer();
    final saving = f.persistence.flush();
    await tester.pump();
    var drained = false;
    final stopped = f.persistence.suspend().then((_) => drained = true);
    try {
      await tester.pump();
      expect(
        drained,
        isFalse,
        reason: 'Maintenance must not seal or replace a root while its flush can still write.',
      );
    } finally {
      release.complete();
      await saving;
      await stopped;
    }
    expect(f.repository.committedStates, 1);
  });

  test(
    'flush propagates either repository failure to its synchronization caller',
    () async {
      final f = _Fixture()..ready();
      addTearDown(f.persistence.dispose);
      final stateError = StateError('state write failed');
      f.repository.stateFailure = stateError;
      await expectLater(f.persistence.flush(), throwsA(same(stateError)));
      expect(f.repository.settings, isEmpty);
      f.repository.stateFailure = null;
      final settingsError = StateError('settings write failed');
      f.repository.settingsFailure = settingsError;
      await expectLater(f.persistence.flush(), throwsA(same(settingsError)));
      expect(f.repository.committedStates, 1);
      await f.persistence.suspend();
    },
  );

  testWidgets('a debounce failure is reported without escaping its timer', (
    tester,
  ) async {
    final f = _Fixture()..ready();
    addTearDown(f.persistence.dispose);
    const failure = FileSystemException('read-only profile');
    f.repository.stateFailure = failure;
    f.persistence.scheduleState();
    await tester.pump(const Duration(milliseconds: 250));
    expect(f.errors.single, ('state_save_failed', failure));
    expect(f.persistence.error, 'portable_data_unwritable:read-only profile');
    expect(tester.takeException(), isNull);
  });

  testWidgets('dispose cancels debounces before the root is sealed', (
    tester,
  ) async {
    final f = _Fixture()..ready();
    f.persistence.scheduleState();
    f.persistence.scheduleSettings();
    f.persistence.dispose();
    f.repository.sealed = true;
    f.persistence.resume();
    f.persistence.scheduleState();
    f.persistence.scheduleSettings();
    await expectLater(f.persistence.flush(), throwsStateError);
    await tester.pump(const Duration(seconds: 1));
    expect(f.repository.states, isEmpty);
    expect(f.repository.settings, isEmpty);
    expect(f.errors, isEmpty);
    expect(tester.takeException(), isNull);
  });
}
