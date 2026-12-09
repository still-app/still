import 'package:flutter_test/flutter_test.dart';
import 'package:still_desktop/services/core_bridge.dart';
import 'package:still_desktop/services/wallpaper_execution_queue.dart';
import 'package:still_desktop/services/wallpaper_transaction_coordinator.dart';
import 'package:still_desktop/services/wallpaper_transaction_store.dart';

// A scripted transport, not a SQLite implementation. Storage/FFI tests own
// atomicity; these replies isolate orchestration order and native side effects.
class _Reply {
  const _Reply(this.command, this.value);
  final String command;
  final Object? value;
}

class _Bridge implements CoreBridge {
  _Bridge(this.replies);
  final List<_Reply> replies;
  final calls = <Map<String, Object?>>[];
  @override
  bool get available => true;

  @override
  Future<Object?> request(
    String operation, [
    Map<String, Object?> arguments = const {},
  ]) async {
    expect(operation, 'wallpaper_transactions');
    calls.add(arguments);
    expect(
      replies,
      isNotEmpty,
      reason: 'Unexpected persistence call: $arguments',
    );
    final reply = replies.removeAt(0);
    expect(arguments['command'], reply.command);
    if (reply.value is Exception || reply.value is Error) throw reply.value!;
    return reply.value;
  }

  List<String> get commands =>
      calls.map((call) => call['command']! as String).toList();
}

const _id = '32fb355e-b1bb-488c-93fb-8b7d58bd7113';
Map<String, Object?> _intent() => {
  'operation_id': _id,
  'kind': 'desktop',
  'driver_identity': 'authorized-package:configuration-revision',
  'targets': [
    {
      'display_id': 'DP-1',
      'image_path': '/final rendered wallpaper.png',
      'placement': 'fill',
    },
  ],
};
Map<String, Object?> _record(String state, {String? reason}) => {
  'intent': _intent(),
  'state': state,
  'created_at': '2030-01-01T00:00:00Z',
  'updated_at': '2030-01-01T00:00:01Z',
  'result': ['native_applied', 'committed'].contains(state)
      ? {'applied_at': '2030-01-01T00:00:01Z'}
      : null,
  'history_event_ids': <String>[],
  'reason': reason,
  'recovered': false,
};

WallpaperTransactionCoordinator _coordinator(_Bridge bridge) =>
    WallpaperTransactionCoordinator(
      store: WallpaperTransactionStore(bridge: bridge),
      onChanged: () {},
    );

WallpaperRecoveryObservation _observation({
  String driver = 'authorized-package:configuration-revision',
  String kind = 'unavailable',
}) => WallpaperRecoveryObservation(
  driverIdentity: driver,
  observation: {
    'kind': kind,
    'observed_at': '2030-01-01T00:01:00Z',
    'images': {'DP-1': '/final rendered wallpaper.png'},
  },
);

void main() {
  test(
    'failed durable prepare prevents all native work and compensation',
    () async {
      final disk = StateError('injected prepare failure');
      final bridge = _Bridge([_Reply('prepare', disk)]);
      final coordinator = _coordinator(bridge);
      var native = 0, compensation = 0;
      await expectLater(
        coordinator.execute<void>(
          intent: _intent(),
          mutate: (scope) async {
            native++;
            scope.beginNativeMutation();
          },
          compensate: (_) async {
            compensation++;
            return WallpaperTransactionCompensation.verifiedRestored;
          },
        ),
        throwsA(same(disk)),
      );
      expect(native, 0);
      expect(compensation, 0);
      expect(coordinator.hasPending, false);
      expect(bridge.commands, ['prepare']);
    },
  );

  for (final failingPhase in ['mark_native_applied', 'commit']) {
    test(
      'native success with $failingPhase failure only retries durable accounting',
      () async {
        final disk = StateError('injected $failingPhase failure');
        final bridge = _Bridge([
          _Reply('prepare', _record('prepared')),
          _Reply(
            'mark_native_applied',
            failingPhase == 'mark_native_applied'
                ? disk
                : _record('native_applied'),
          ),
          if (failingPhase == 'commit') _Reply('commit', disk),
          _Reply('list_pending', [
            _record(failingPhase == 'commit' ? 'native_applied' : 'prepared'),
          ]),
          _Reply('mark_native_applied', _record('native_applied')),
          _Reply('commit', _record('committed')),
        ]);
        final coordinator = _coordinator(bridge);
        var native = 0, compensation = 0;
        final outcome = await coordinator.execute<int>(
          intent: _intent(),
          mutate: (scope) async {
            scope.beginNativeMutation();
            native++;
            return 42;
          },
          compensate: (_) async {
            compensation++;
            return WallpaperTransactionCompensation.verifiedRestored;
          },
        );
        expect(outcome.value, 42);
        expect(outcome.accountingError, same(disk));
        expect(outcome.historyPending, true);
        expect(coordinator.hasPending, true);
        expect(native, 1);
        expect(compensation, 0);
        final settled = await coordinator.recover(
          () async => throw StateError(
            'In-process native ACK must not require a new observation',
          ),
        );
        expect(settled, 1);
        expect(native, 1);
        expect(compensation, 0);
        expect(coordinator.hasPending, false);
        expect(coordinator.error, null);
        final acknowledgements = bridge.calls
            .where((call) => call['command'] == 'mark_native_applied')
            .toList();
        expect(acknowledgements, hasLength(2));
        expect(
          acknowledgements.first['result'],
          acknowledgements.last['result'],
          reason: 'The original ACK time and snapshot must survive an accounting retry',
        );
        expect(bridge.commands, isNot(contains('record_failure')));
        expect(bridge.replies, isEmpty);
      },
    );
  }

  test('restart with a prepared image-only match auto-resolves as applied and commits without blocking', () async {
    final bridge = _Bridge([
      _Reply('list_pending', [_record('prepared')]),
      _Reply(
        'reconcile',
        _record('in_doubt', reason: 'native_outcome_not_exactly_observable'),
      ),
      _Reply('resolve', _record('native_applied')),
      _Reply('commit', _record('committed')),
    ]);
    final coordinator = _coordinator(bridge);
    expect(
      await coordinator.recover(() async => _observation(kind: 'image_only')),
      1,
    );
    expect(coordinator.hasPending, false);
    expect(bridge.commands, ['list_pending', 'reconcile', 'resolve', 'commit']);
    final observation = bridge.calls[1]['observation']! as Map;
    expect(observation['kind'], 'image_only');
    expect(
      (observation['images']! as Map)['DP-1'],
      '/final rendered wallpaper.png',
    );
    expect(bridge.calls[2]['resolution'], 'confirmed_applied');
    expect(bridge.replies, isEmpty);
  });

  test('restart with a durable acknowledgement rechecks its binding then only commits history', () async {
    final bridge = _Bridge([
      _Reply('list_pending', [_record('native_applied')]),
      _Reply('reconcile', _record('native_applied')),
      _Reply('commit', _record('committed')),
    ]);
    final coordinator = _coordinator(bridge);
    var observations = 0;
    final count = await coordinator.recover(() async {
      observations++;
      return _observation();
    });
    expect(count, 1);
    expect(observations, 1);
    expect(coordinator.hasPending, false);
    expect(bridge.commands, ['list_pending', 'reconcile', 'commit']);
    expect(bridge.replies, isEmpty);
  });

  test('restored native acknowledgement with changed driver or configuration auto-abandons without replay', () async {
    final bridge = _Bridge([
      _Reply('list_pending', [_record('native_applied')]),
      _Reply(
        'reconcile',
        _record('in_doubt', reason: 'driver_or_configuration_changed'),
      ),
      _Reply('resolve', _record('abandoned')),
    ]);
    final coordinator = _coordinator(bridge);
    expect(
      await coordinator.recover(
        () async => _observation(driver: 'new-driver:new-configuration'),
      ),
      0,
    );
    expect(bridge.calls[1]['driver_identity'], 'new-driver:new-configuration');
    expect(bridge.calls[2]['resolution'], 'abandoned');
    expect(coordinator.hasPending, false);
    expect(bridge.commands, ['list_pending', 'reconcile', 'resolve']);
    expect(bridge.replies, isEmpty);
  });

  test('pre-existing in_doubt transaction resolves automatically from desktop observation', () async {
    final bridge = _Bridge([
      _Reply('list_pending', [_record('in_doubt')]),
      _Reply('resolve', _record('native_applied')),
      _Reply('commit', _record('committed')),
    ]);
    final coordinator = _coordinator(bridge);
    expect(
      await coordinator.recover(() async => _observation(kind: 'image_only')),
      1,
    );
    expect(bridge.calls[1]['resolution'], 'confirmed_applied');
    expect(coordinator.hasPending, false);
    expect(bridge.replies, isEmpty);
  });

  test('cancellation before the native boundary abandons without recording a failed attempt', () async {
    final bridge = _Bridge([
      _Reply('prepare', _record('prepared')),
      _Reply('abort_prepared', _record('abandoned')),
    ]);
    final coordinator = _coordinator(bridge);
    var compensation = 0;
    await expectLater(
      coordinator.execute<void>(
        intent: _intent(),
        mutate: (_) async => throw const WallpaperExecutionCancelled(),
        compensate: (_) async {
          compensation++;
          return WallpaperTransactionCompensation.verifiedRestored;
        },
      ),
      throwsA(isA<WallpaperExecutionCancelled>()),
    );
    expect(compensation, 0);
    expect(coordinator.hasPending, false);
    expect(bridge.commands, ['prepare', 'abort_prepared']);
  });

  for (final evidence in WallpaperTransactionCompensation.values) {
    test(
      'native failure records actual compensation ${evidence.wireName}',
      () async {
        final nativeFailure = StateError('fixture native failure');
        final bridge = _Bridge([
          _Reply('prepare', _record('prepared')),
          _Reply(
            'record_failure',
            _record(
              evidence == WallpaperTransactionCompensation.unverified
                  ? 'in_doubt'
                  : 'failed',
            ),
          ),
        ]);
        final coordinator = _coordinator(bridge);
        var compensation = 0;
        await expectLater(
          coordinator.execute<void>(
            intent: _intent(),
            mutate: (scope) async {
              scope.beginNativeMutation();
              throw nativeFailure;
            },
            compensate: (failure) async {
              expect(failure, same(nativeFailure));
              compensation++;
              return evidence;
            },
          ),
          throwsA(same(nativeFailure)),
        );
        expect(compensation, 1);
        expect(
          (bridge.calls.last['failure']! as Map)['compensation'],
          evidence.wireName,
        );
        expect(
          coordinator.hasPending,
          evidence == WallpaperTransactionCompensation.unverified,
        );
        expect(bridge.commands, ['prepare', 'record_failure']);
        expect(bridge.replies, isEmpty);
      },
    );
  }

  test('failed compensation stays unverified and preserves the original native error', () async {
    final nativeFailure = StateError('native failed');
    final bridge = _Bridge([
      _Reply('prepare', _record('prepared')),
      _Reply('record_failure', _record('in_doubt')),
    ]);
    final coordinator = _coordinator(bridge);
    await expectLater(
      coordinator.execute<void>(
        intent: _intent(),
        mutate: (scope) async {
          scope.beginNativeMutation();
          throw nativeFailure;
        },
        compensate: (_) async => throw StateError('rollback failed'),
      ),
      throwsA(same(nativeFailure)),
    );
    expect(
      (bridge.calls.last['failure']! as Map)['compensation'],
      'unverified',
    );
    expect(coordinator.hasPending, true);
  });

  test('a returned completed intent never calls its setter again', () async {
    final bridge = _Bridge([_Reply('prepare', _record('committed'))]);
    final coordinator = _coordinator(bridge);
    var native = 0;
    await expectLater(
      coordinator.execute<void>(
        intent: _intent(),
        mutate: (scope) async {
          native++;
          scope.beginNativeMutation();
        },
      ),
      throwsStateError,
    );
    expect(native, 0);
    expect(coordinator.hasPending, false);
    expect(bridge.commands, ['prepare']);
  });

  test(
    'unavailable observation with matching driver leaves in_doubt pending',
    () async {
      final bridge = _Bridge([
        _Reply('list_pending', [_record('in_doubt')]),
      ]);
      final coordinator = _coordinator(bridge);
      final settled = await coordinator.recover(
        () async => const WallpaperRecoveryObservation(
          driverIdentity: 'authorized-package:configuration-revision',
          observation: {
            'kind': 'unavailable',
            'observed_at': '2030-01-01T00:01:00Z',
          },
        ),
      );
      expect(settled, 0);
      expect(coordinator.hasPending, true);
      expect(bridge.commands, ['list_pending']);
    },
  );

  test('in_doubt lock_screen confirms applied when lock_screen_image matches target', () async {
    final lockIntent = {
      'operation_id': _id,
      'kind': 'lock_screen',
      'driver_identity': 'authorized-package:configuration-revision',
      'targets': [
        {'image_path': '/wallpapers/lock.jpg', 'placement': 'fill'},
      ],
    };
    final lockRecord = {..._record('in_doubt'), 'intent': lockIntent};
    final bridge = _Bridge([
      _Reply('list_pending', [lockRecord]),
      _Reply('resolve', {..._record('native_applied'), 'intent': lockIntent}),
      _Reply('commit', {..._record('committed'), 'intent': lockIntent}),
    ]);
    final coordinator = _coordinator(bridge);
    final settled = await coordinator.recover(
      () async => const WallpaperRecoveryObservation(
        driverIdentity: 'authorized-package:configuration-revision',
        observation: {
          'kind': 'unavailable',
          'observed_at': '2030-01-01T00:01:00Z',
          'lock_screen_image': '/wallpapers/lock.jpg',
        },
      ),
    );
    expect(settled, 1);
    expect(bridge.calls[1]['resolution'], 'confirmed_applied');
    expect(coordinator.hasPending, false);
  });
}
