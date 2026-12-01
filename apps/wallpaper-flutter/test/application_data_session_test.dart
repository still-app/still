import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:still_desktop/services/application_data_session.dart';
import 'package:still_desktop/services/core_bridge.dart';

class _Bridge implements CoreBridge, ProfileLeaseBridge {
  @override
  bool get available => true;
  @override
  bool profileLeaseReady = true;
  @override
  bool get profileLeaseBlocked => !profileLeaseReady;
  bool loseLease = false;
  @override
  void blockProfileUntilRestart() => profileLeaseReady = false;
  @override
  Future<void> sealProfile() async => profileLeaseReady = false;
  @override
  Future<void> openProfileLease() async {
    profileLeaseReady = true;
  }

  @override
  Future<Object?> request(
    String operation, [
    Map<String, Object?> arguments = const {},
  ]) async => null;
  @override
  Future<T> withProfileMaintenance<T>(Future<T> Function() action) async {
    if (loseLease) {
      profileLeaseReady = false;
      throw StateError('epoch changed');
    }
    return action();
  }
}

void main() {
  test(
    'shutdown waits for maintenance, drains once and never resumes writers',
    () async {
      final bridge = _Bridge();
      final maintenance = Completer<void>();
      final events = <String>[];
      final session = ApplicationDataSession(
        bridge: bridge,
        handoff: (closed) async => events.add('gate:$closed'),
        participants: [
          DataSessionParticipant(
            suspend: () async => events.add('stop'),
            resume: () => events.add('resume'),
          ),
        ],
        flush: () async => events.add('flush'),
        onChanged: () {},
      );
      final backup = session.maintain(() => maintenance.future);
      final quit = session.shutdown();
      expect(identical(quit, session.shutdown()), true);
      await expectLater(session.maintain(() async {}), throwsStateError);
      maintenance.complete();
      await backup;
      await quit;
      expect(events, [
        'gate:true',
        'stop',
        'flush',
        'resume',
        'gate:false',
        'gate:true',
        'stop',
        'flush',
      ]);
      expect(session.phase, DataSessionPhase.closed);
      expect(session.paused, true);
      expect(bridge.profileLeaseBlocked, true);
    },
  );

  test(
    'quit after restore never flushes old memory into the new profile',
    () async {
      var flushes = 0;
      final session = ApplicationDataSession(
        bridge: _Bridge(),
        handoff: (_) async {},
        onChanged: () {},
        participants: [
          DataSessionParticipant(suspend: () async {}, resume: () {}),
        ],
        flush: () async {
          flushes++;
        },
      );
      await session.maintain(() async {}, restartAfterSuccess: true);
      await session.shutdown();
      expect(flushes, 1);
      expect(session.phase, DataSessionPhase.closed);
    },
  );

  test(
    'one failing participant cannot prevent the other writers from draining',
    () async {
      var laterStops = 0;
      var flushed = false;
      final session = ApplicationDataSession(
        bridge: _Bridge(),
        handoff: (_) async {},
        onChanged: () {},
        participants: [
          DataSessionParticipant(
            suspend: () async {
              throw StateError('writer failed');
            },
            resume: () {},
          ),
          DataSessionParticipant(
            suspend: () async {
              laterStops++;
            },
            resume: () {},
          ),
        ],
        flush: () async {
          flushed = true;
        },
      );
      await expectLater(session.shutdown(), throwsStateError);
      expect(laterStops, 2);
      expect(flushed, false);
      expect(session.restartRequired, true);
    },
  );

  test(
    'a failed shutdown save leaves the application open and can be retried',
    () async {
      var fail = true;
      final bridge = _Bridge();
      final session = ApplicationDataSession(
        bridge: bridge,
        handoff: (_) async {},
        onChanged: () {},
        participants: [
          DataSessionParticipant(suspend: () async {}, resume: () {}),
        ],
        flush: () async {
          if (fail) throw StateError('disk full');
        },
      );
      await expectLater(session.shutdown(), throwsStateError);
      expect(session.phase, DataSessionPhase.running);
      expect(bridge.profileLeaseReady, true);
      fail = false;
      await session.shutdown();
      expect(session.phase, DataSessionPhase.closed);
    },
  );
  test('accepted imports finish before writers pause and recovery opens ingress last', () async {
    final bridge = _Bridge();
    final accepted = Completer<void>();
    final events = <String>[];
    final session = ApplicationDataSession(
      bridge: bridge,
      handoff: (closed) async {
        events.add(closed ? 'close ingress' : 'open ingress');
        if (closed) await accepted.future;
      },
      participants: [
        DataSessionParticipant(
          suspend: () async {
            events.add('stop writers');
          },
          resume: () {
            events.add('resume writers');
          },
        ),
      ],
      flush: () async {
        events.add('flush');
      },
      onChanged: () {},
    );
    final backup = session.maintain(() async {
      events.add('backup');
      return 42;
    });
    expect(session.phase, DataSessionPhase.closingIngress);
    expect(
      session.paused,
      false,
      reason: 'Previously accepted handlers must still finish',
    );
    expect(events, ['close ingress']);
    accepted.complete();
    expect(await backup, 42);
    expect(events, [
      'close ingress',
      'stop writers',
      'flush',
      'backup',
      'resume writers',
      'open ingress',
    ]);
    expect(session.phase, DataSessionPhase.running);
  });

  test('successful restore keeps old services paused until restart', () async {
    final bridge = _Bridge();
    final events = <String>[];
    final session = ApplicationDataSession(
      bridge: bridge,
      handoff: (closed) async {
        events.add('gate:$closed');
      },
      participants: [
        DataSessionParticipant(
          suspend: () async {},
          resume: () {
            events.add('resume');
          },
        ),
      ],
      flush: () async {},
      onChanged: () {},
    );
    await session.maintain(() async {}, restartAfterSuccess: true);
    expect(session.restartRequired, true);
    expect(bridge.profileLeaseBlocked, true);
    expect(events, ['gate:true']);
    await expectLater(session.maintain(() async {}), throwsStateError);
  });

  test(
    'backup failure resumes safely, foreign maintenance prevents stale resume',
    () async {
      final bridge = _Bridge();
      var resumes = 0;
      final session = ApplicationDataSession(
        bridge: bridge,
        handoff: (_) async {},
        participants: [
          DataSessionParticipant(
            suspend: () async {},
            resume: () {
              resumes++;
            },
          ),
        ],
        flush: () async {},
        onChanged: () {},
      );
      await expectLater(
        session.maintain(() async {
          throw StateError('disk full');
        }),
        throwsStateError,
      );
      expect(session.paused, false);
      expect(resumes, 1);
      bridge.loseLease = true;
      await expectLater(session.maintain(() async {}), throwsStateError);
      expect(session.restartRequired, true);
      expect(resumes, 1);
    },
  );
}
