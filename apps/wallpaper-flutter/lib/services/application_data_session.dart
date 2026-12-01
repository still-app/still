import 'dart:async';

import 'core_bridge.dart';

enum DataSessionPhase {
  running,
  closingIngress,
  quiescing,
  maintenance,
  resuming,
  restartRequired,
  closed,
}

/// Suspension is idempotent and includes waiting for the service's own writers.
final class DataSessionParticipant {
  const DataSessionParticipant({required this.suspend, required this.resume});
  final Future<void> Function() suspend;
  final FutureOr<void> Function() resume;
}

/// Owns maintenance and shutdown as one application lifecycle. Services own
/// their queues; callers never release leases or restart individual writers.
final class ApplicationDataSession {
  ApplicationDataSession({
    required this.bridge,
    required this.handoff,
    required this.participants,
    required this.flush,
    required this.onChanged,
  });
  final CoreBridge bridge;
  final Future<void> Function(bool closed) handoff;
  final List<DataSessionParticipant> participants;
  final Future<void> Function() flush;
  final void Function() onChanged;
  DataSessionPhase _phase = DataSessionPhase.running;
  Future<void> _pending = Future.value();
  Future<void>? _shutdown;
  bool _closingRequested = false;

  DataSessionPhase get phase => _phase;
  bool get paused =>
      _phase != DataSessionPhase.running &&
      _phase != DataSessionPhase.closingIngress &&
      _phase != DataSessionPhase.resuming;
  bool get restartRequired => _phase == DataSessionPhase.restartRequired;
  ProfileLeaseBridge? get _profile =>
      bridge is ProfileLeaseBridge ? bridge as ProfileLeaseBridge : null;
  void _move(DataSessionPhase value) {
    _phase = value;
    onChanged();
  }

  Future<T> maintain<T>(
    Future<T> Function() action, {
    bool restartAfterSuccess = false,
  }) {
    if (_phase != DataSessionPhase.running || _closingRequested) {
      return Future.error(
        StateError('A data operation is active or the session is closing'),
      );
    }
    final result = _maintain(action, restartAfterSuccess);
    _pending = result.then<void>((_) {}, onError: (Object _, StackTrace __) {});
    return result;
  }

  Future<T> _maintain<T>(
    Future<T> Function() action,
    bool restartAfterSuccess,
  ) async {
    try {
      await _quiesce();
      _move(DataSessionPhase.maintenance);
      final adapter = _profile;
      final result = adapter == null
          ? await action()
          : await adapter.withProfileMaintenance(action);
      if (restartAfterSuccess) {
        _requireRestart();
      } else {
        await _resume();
      }
      return result;
    } catch (error, stack) {
      await _recover();
      Error.throwWithStackTrace(error, stack);
    }
  }

  Future<void> _quiesce() async {
    // Accepted imports may still write while the native ingress drains.
    _move(DataSessionPhase.closingIngress);
    await handoff(true);
    _move(DataSessionPhase.quiescing);
    await _stopParticipants();
    await flush();
  }

  Future<void> _stopParticipants() async {
    Object? failure;
    StackTrace? trace;
    for (final participant in participants) {
      try {
        await participant.suspend();
      } catch (error, stack) {
        failure ??= error;
        trace ??= stack;
      }
    }
    if (failure != null) Error.throwWithStackTrace(failure, trace!);
  }

  Future<void> _recover() async {
    if (restartRequired || _phase == DataSessionPhase.closed) return;
    try {
      _move(DataSessionPhase.quiescing);
      await _stopParticipants();
      if (_profile?.profileLeaseBlocked ?? false) {
        _requireRestart();
      } else {
        await _resume();
      }
    } catch (_) {
      _requireRestart();
    }
  }

  Future<void> _resume() async {
    // A shared lease has already been reacquired and its epoch verified.
    _move(DataSessionPhase.resuming);
    try {
      for (final participant in participants.reversed) {
        await participant.resume();
      }
      await handoff(false);
      _move(DataSessionPhase.running);
    } catch (error, stack) {
      _move(DataSessionPhase.quiescing);
      try {
        await _stopParticipants();
      } finally {
        _requireRestart();
      }
      Error.throwWithStackTrace(error, stack);
    }
  }

  /// The native owner destroys the engine only after this acknowledgement.
  /// Keep the shared lease until engine exit, covering every final Dart write.
  Future<void> shutdown() {
    if (_shutdown case final pending?) return pending;
    _closingRequested = true;
    final result = _finishShutdown();
    _shutdown = result;
    unawaited(
      result.then<void>(
        (_) {},
        onError: (Object _, StackTrace __) {
          _shutdown = null;
          _closingRequested = false;
        },
      ),
    );
    return result;
  }

  Future<void> _finishShutdown() async {
    await _pending;
    if (_phase == DataSessionPhase.closed) return;
    if (restartRequired) {
      // Old memory must never be flushed over restored or foreign data.
      await _stopParticipants();
      await _profile?.sealProfile();
      _move(DataSessionPhase.closed);
      return;
    }
    try {
      await _quiesce();
      await _profile?.sealProfile();
      _move(DataSessionPhase.closed);
    } catch (error, stack) {
      await _recover();
      Error.throwWithStackTrace(error, stack);
    }
  }

  void _requireRestart() {
    _profile?.blockProfileUntilRestart();
    _move(DataSessionPhase.restartRequired);
  }
}
