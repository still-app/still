import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:still_desktop/services/core_bridge.dart';
import 'package:still_desktop/services/wallpaper_transaction_store.dart';

class _Bridge implements CoreBridge {
  @override
  bool available = true;
  final calls = <Map<String, Object?>>[];
  Object? response;
  Object? failure;

  @override
  Future<Object?> request(
    String operation, [
    Map<String, Object?> arguments = const {},
  ]) async {
    expect(operation, 'wallpaper_transactions');
    calls.add(arguments);
    if (failure case final error?) throw error;
    return response;
  }
}

const _id = 'fd267758-3105-45f1-9b7b-bf4197785671';
Map<String, Object?> _intent() => {
  'operation_id': _id,
  'kind': 'desktop',
  'driver_identity': 'authorized-hash:config-hash',
  'targets': [
    {
      'display_id': 'DP-1',
      'image_path': '/prepared 中文 image.png',
      'placement': 'fill',
      'asset_id': '4a621811-5904-43e7-a4dd-cbdd3ca15566',
    },
    {
      'display_id': 'DP-2',
      'image_path': '/prepared second.png',
      'placement': 'fit',
      'asset_id': '27ae5337-783f-4a53-91a8-205064e86c20',
    },
  ],
};
Map<String, Object?> _record({String state = 'prepared'}) => {
  'intent': _intent(),
  'state': state,
  'created_at': '2030-01-01T00:00:00Z',
  'updated_at': '2030-01-01T00:00:01Z',
  'result': ['native_applied', 'committed'].contains(state)
      ? {'applied_at': '2030-01-01T00:00:01Z', 'after_state': null}
      : null,
  'history_event_ids': ['e1fa044f-43ea-5117-b0d2-3f445b0030ac'],
  'reason': null,
  'recovered': false,
};

void main() {
  test('history is a bounded typed read model and clearing does not issue wallpaper commands', () async {
    final bridge = _Bridge()
      ..response = {
        'history': [
          {
            'id': 'e1fa044f-43ea-5117-b0d2-3f445b0030ac',
            'operation_id': _id,
            'kind': 'undo_lock_screen',
            'asset_id': '4a621811-5904-43e7-a4dd-cbdd3ca15566',
            'display_id': null,
            'rule_id': null,
            'applied_at': '2030-01-01T00:00:00Z',
            'succeeded': true,
            'error_code': null,
          },
        ],
      };
    final store = WallpaperTransactionStore(bridge: bridge);
    final events = await store.history(limit: 20);
    expect(bridge.calls.single, {'command': 'history', 'limit': 20});
    expect(events.single.operationId, _id);
    expect(events.single.kind, 'undo_lock_screen');
    expect(events.single.appliedAt, DateTime.utc(2030));
    expect(events.clear, throwsUnsupportedError);
    await expectLater(store.history(limit: 101), throwsRangeError);
    expect(bridge.calls, hasLength(1));
    bridge.response = null;
    await store.clearHistory();
    expect(bridge.calls.last, {'command': 'clear_history'});
  });

  test('operation IDs are fresh RFC4122 version 4 identities', () {
    final values = List.generate(
      256,
      (_) => WallpaperTransactionStore.newOperationId(),
    );
    expect(values.toSet().length, values.length);
    for (final value in values) {
      expect(
        value,
        matches(
          RegExp(
            r'^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$',
          ),
        ),
      );
    }
  });

  test(
    'prepare freezes per-target intent across an asynchronous transport',
    () async {
      final bridge = _Bridge();
      final pending = Completer<Object?>();
      bridge.response = pending.future;
      final store = WallpaperTransactionStore(bridge: bridge);
      final intent = _intent();
      final work = store.prepare(intent);
      ((intent['targets']! as List).first as Map)['image_path'] =
          '/changed.png';
      expect(
        (((bridge.calls.single['intent']! as Map)['targets']! as List).first
            as Map)['image_path'],
        '/prepared 中文 image.png',
      );
      pending.complete(_record());
      final record = await work;
      expect(record.operationId, _id);
      expect(record.pending, true);
      expect(record.state, WallpaperTransactionState.prepared);
      expect(
        () => (record.intent['targets']! as List).clear(),
        throwsUnsupportedError,
      );
    },
  );

  test(
    'acknowledgement and commit use the same ID and preserve UTC time',
    () async {
      final bridge = _Bridge()..response = _record(state: 'native_applied');
      final store = WallpaperTransactionStore(bridge: bridge);
      await store.markNativeApplied(
        _id,
        appliedAt: DateTime.parse('2030-01-01T08:00:00+08:00'),
      );
      expect(bridge.calls.single['operation_id'], _id);
      expect(
        (bridge.calls.single['result']! as Map)['applied_at'],
        '2030-01-01T00:00:00.000Z',
      );
      bridge.response = _record(state: 'committed');
      final record = await store.commit(_id);
      expect(bridge.calls.last, {'command': 'commit', 'operation_id': _id});
      expect(record.pending, false);
      expect(
        record.historyEventIds.single,
        'e1fa044f-43ea-5117-b0d2-3f445b0030ac',
      );
    },
  );

  test(
    'persistence failures propagate without retries or pretending success',
    () async {
      final bridge = _Bridge()..failure = StateError('injected disk failure');
      final store = WallpaperTransactionStore(bridge: bridge);
      await expectLater(store.prepare(_intent()), throwsStateError);
      expect(bridge.calls.length, 1);
      bridge.available = false;
      await expectLater(
        store.commit(_id),
        throwsA(isA<CoreBridgeUnavailableException>()),
      );
      expect(bridge.calls.length, 1);
    },
  );

  test('pending/get validate returned state and explicit resolution retains intent ID', () async {
    final bridge = _Bridge()..response = [_record(state: 'in_doubt')];
    final store = WallpaperTransactionStore(bridge: bridge);
    expect(
      (await store.listPending()).single.state,
      WallpaperTransactionState.inDoubt,
    );
    bridge.response = null;
    expect(await store.get(_id), null);
    bridge.response = _record(state: 'invented');
    await expectLater(store.get(_id), throwsFormatException);
    bridge.response = _record(state: 'abandoned');
    final abandoned = await store.resolve(
      _id,
      resolution: WallpaperTransactionResolution.abandoned,
    );
    expect(abandoned.pending, false);
    expect(bridge.calls.last, {
      'command': 'resolve',
      'operation_id': _id,
      'resolution': 'abandoned',
      'applied_at': null,
    });
  });

  test('native failure and pre-native cancellation remain distinct wire operations', () async {
    final bridge = _Bridge()..response = _record(state: 'failed');
    final store = WallpaperTransactionStore(bridge: bridge);
    final failed = await store.recordFailure(
      _id,
      failedAt: DateTime.utc(2030),
      errorCode: 'native_set_failed',
      compensation: WallpaperTransactionCompensation.verifiedRestored,
      diagnostic: {
        'native': 'fixture rejected',
        'rollback': 'exactly verified',
      },
    );
    expect(failed.pending, false);
    expect(failed.state, WallpaperTransactionState.failed);
    expect(bridge.calls.single['command'], 'record_failure');
    expect(
      (bridge.calls.single['failure']! as Map)['compensation'],
      'verified_restored',
    );
    bridge.response = _record(state: 'abandoned');
    await store.abortPrepared(_id, reason: 'cancelled before native');
    expect(bridge.calls.last, {
      'command': 'abort_prepared',
      'operation_id': _id,
      'reason': 'cancelled before native',
    });
  });
}
