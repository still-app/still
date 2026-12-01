import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:still_desktop/services/root_lease_session.dart';

class _Transport {
  String epoch = 'initial';
  int serial = 0;
  final leases = <String, String>{};
  final calls = <String>[];
  Completer<Object?>? slow;
  void Function(String mode)? beforeAcquire;

  Future<Object?> send(String operation, Map<String, Object?> arguments) async {
    calls.add(operation);
    if (operation == 'acquire_root_lease') {
      final mode = arguments['mode']! as String;
      beforeAcquire?.call(mode);
      if (arguments['expected_epoch'] case final String expected
          when expected != epoch) {
        throw StateError('epoch changed');
      }
      final previous = epoch;
      if (mode == 'exclusive') epoch = 'epoch-${++serial}';
      final token = 'token-${++serial}';
      leases[token] = mode;
      return {
        'token': token,
        'mode': mode,
        'epoch': epoch,
        'previous_epoch': previous,
      };
    }
    final token = arguments['lease_token'] as String?;
    if (operation == 'release_root_lease') {
      expect(leases.remove(token), isNotNull);
      return null;
    }
    expect(leases[token], isNotNull);
    if (operation == 'slow') return slow!.future;
    return leases[token];
  }
}

void main() {
  test('profile holds shared capability, drains workers and scopes nested maintenance exclusively', () async {
    final transport = _Transport()..slow = Completer<Object?>();
    final session = RootLeaseSession(transport.send);
    await session.openProfile();
    expect(await session.request('ordinary', {}), 'shared');
    final worker = session.request('slow', {});
    await Future<void>.delayed(Duration.zero);
    var entered = false;
    final maintenance = session.withProfileMaintenance(() async {
      entered = true;
      expect(await session.request('inside', {}), 'exclusive');
      await session.withExclusive(() async {
        expect(await session.request('nested', {}), 'exclusive');
      });
    });
    await expectLater(
      session.request('during-transition', {}),
      throwsStateError,
    );
    expect(entered, false);
    transport.slow!.complete('done');
    await worker;
    await maintenance;
    expect(session.profileReady, true);
    expect(await session.request('after', {}), 'shared');
    expect(transport.leases.values, ['shared']);
    await expectLater(session.withExclusive(() async {}), throwsStateError);
    await session.closeUnusedProfile();
  });

  test(
    'external maintenance in the upgrade gap blocks the stale profile',
    () async {
      final transport = _Transport();
      final session = RootLeaseSession(transport.send);
      await session.openProfile();
      transport.beforeAcquire = (mode) {
        if (mode == 'exclusive') transport.epoch = 'external-restore';
      };
      var ran = false;
      await expectLater(
        session.withProfileMaintenance(() async {
          ran = true;
        }),
        throwsStateError,
      );
      expect(ran, false);
      expect(session.profileBlocked, true);
      await expectLater(
        session.request('would-overwrite-restored-data', {}),
        throwsStateError,
      );
      expect(transport.leases, isEmpty);
    },
  );

  test('action failure safely reacquires shared, but a downgrade race stays blocked', () async {
    final transport = _Transport();
    final session = RootLeaseSession(transport.send);
    await session.openProfile();
    await expectLater(
      session.withProfileMaintenance(() async {
        throw StateError('backup failed');
      }),
      throwsStateError,
    );
    expect(session.profileReady, true);
    transport.beforeAcquire = (mode) {
      if (mode == 'shared') transport.epoch = 'another-restore';
    };
    await expectLater(
      session.withProfileMaintenance(() async {}),
      throwsStateError,
    );
    expect(session.profileBlocked, true);
    await expectLater(
      session.request('write-after-lost-lease', {}),
      throwsStateError,
    );
  });
}
