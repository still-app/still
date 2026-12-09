import 'dart:async';

typedef RootLeaseTransport = Future<Object?> Function(
  String operation,
  Map<String, Object?> arguments,
);

/// Holds the GUI's shared lease across both native calls and Dart file writes.
/// Only the state coordinator may suspend it, after draining its file writers.
final class RootLeaseSession {
  RootLeaseSession(this._send);

  final RootLeaseTransport _send;
  final Object _scopeKey = Object();
  final Set<Future<Object?>> _requests = {};
  _Lease? _profile;
  bool _opened = false;
  bool _transitioning = false;
  bool _restartRequired = false;

  bool get profileReady =>
      _profile != null && !_transitioning && !_restartRequired;
  bool get profileBlocked => _opened && !profileReady;
  _Lease? get _scope => Zone.current[_scopeKey] as _Lease?;

  Future<Object?> request(String operation, Map<String, Object?> arguments) {
    if (_restartRequired)
      return Future.error(StateError('Restart before accessing restored data'));
    final scope = _scope;
    if (scope == null && (_transitioning || profileBlocked)) {
      return Future.error(
        StateError(
          'The data session is paused for maintenance; restart if its lease was lost',
        ),
      );
    }
    final token = scope?.token ?? _profile?.token;
    final future = Future<Object?>.sync(
      () => _send(operation, {
        if (token != null) 'lease_token': token,
        ...arguments,
      }),
    );
    _requests.add(future);
    return future.whenComplete(() => _requests.remove(future));
  }

  void blockUntilRestart() => _restartRequired = true;

  Future<void> seal() async {
    _restartRequired = true;
    await _drainRequests();
  }

  Future<void> _drainRequests() => Future.wait(
    _requests.toList().map(
      (future) =>
          future.then<void>((_) {}, onError: (Object _, StackTrace __) {}),
    ),
  );

  Future<void> openProfile() async {
    if (_transitioning) throw StateError('The data session is changing leases');
    if (_opened) {
      if (profileReady) return;
      throw StateError(
        'The data session cannot be reopened without restarting',
      );
    }
    _transitioning = true;
    try {
      _profile = await _acquire('shared');
      _opened = true;
    } finally {
      _transitioning = false;
    }
  }

  /// Bootstrap only: no business service may have been constructed yet.
  Future<void> closeUnusedProfile() async {
    if (_requests.isNotEmpty || _transitioning) {
      throw StateError('Cannot close a data session with active requests');
    }
    final lease = _profile;
    _profile = null;
    if (lease != null) await _release(lease);
  }

  String? takeProfileLeaseToken() {
    if (_requests.isNotEmpty || _transitioning) {
      throw StateError('Cannot close a data session with active requests');
    }
    final lease = _profile;
    _profile = null;
    return lease?.token;
  }

  Future<T> withExclusive<T>(Future<T> Function() action) async {
    if (_scope?.mode == 'exclusive') return action();
    if (_opened) {
      throw StateError(
        'Pause and drain the data session before entering maintenance',
      );
    }
    final lease = await _acquire('exclusive');
    try {
      return await runZoned(action, zoneValues: {_scopeKey: lease});
    } finally {
      await _release(lease);
    }
  }

  Future<T> withProfileMaintenance<T>(Future<T> Function() action) async {
    if (_scope?.mode == 'exclusive') return action();
    if (!_opened) return withExclusive(action);
    final previous = _profile;
    if (previous == null || _transitioning) {
      throw StateError(
        'The data session is unavailable; restart before continuing',
      );
    }
    _transitioning = true;
    // No new unscoped request can start after the transition flag is set.
    await _drainRequests();
    _profile = null;
    var expected = previous.epoch;
    _Lease? exclusive;
    var actionSucceeded = false;
    try {
      await _release(previous);
      exclusive = await _acquire('exclusive', expectedEpoch: expected);
      expected = exclusive.epoch;
      final result = await runZoned(action, zoneValues: {_scopeKey: exclusive});
      actionSucceeded = true;
      return result;
    } finally {
      try {
        if (exclusive != null) await _release(exclusive);
        // Detect another process restoring data in either handoff gap. Old
        // in-memory services must never resume over that newer data.
        _profile = await _acquire('shared', expectedEpoch: expected);
      } catch (_) {
        if (actionSucceeded) rethrow;
      } finally {
        _transitioning = false;
      }
    }
  }

  Future<_Lease> _acquire(String mode, {String? expectedEpoch}) async {
    final response = await _send('acquire_root_lease', {
      'mode': mode,
      if (expectedEpoch != null) 'expected_epoch': expectedEpoch,
    });
    if (response is! Map ||
        response['token'] is! String ||
        response['epoch'] is! String ||
        response['mode'] != mode) {
      throw StateError('The core returned an invalid root lease');
    }
    return _Lease(
      response['token'] as String,
      mode,
      response['epoch'] as String,
    );
  }

  Future<void> _release(_Lease lease) async {
    await _send('release_root_lease', {'lease_token': lease.token});
  }
}

final class _Lease {
  const _Lease(this.token, this.mode, this.epoch);
  final String token;
  final String mode;
  final String epoch;
}
