import 'dart:async';

import 'sync_primitives.dart';

/// Owns the full lifetime of admitted sync work, including queued work and
/// network requests. Closing ingress cancels every admission and waits for all
/// continuations to settle before a data-maintenance lease may be acquired.
class SyncTaskScope {
  bool _accepting = false;
  Future<void> _tail = Future.value();
  final Set<Future<void>> _pending = {};
  final Set<SyncCancelToken> _tokens = {};

  void open() => _accepting = true;

  Future<T> run<T>(
    Future<T> Function(SyncCancelToken token) action, {
    bool serial = false,
  }) {
    if (!_accepting) return Future.error(const SyncCancelledException());
    final token = SyncCancelToken();
    _tokens.add(token);
    Future<T> invoke() async {
      token.throwIfCancelled();
      return action(token);
    }

    final result = serial ? _tail.then((_) => invoke()) : Future.sync(invoke);
    final settled = result.then<void>(
      (_) {},
      onError: (Object _, StackTrace __) {},
    );
    _pending.add(settled);
    if (serial) _tail = settled;
    unawaited(
      settled.then((_) {
        _tokens.remove(token);
        _pending.remove(settled);
      }),
    );
    return result;
  }

  void cancelCurrent() {
    for (final token in _tokens.toList()) {
      token.cancel();
    }
  }

  Future<void> closeAndDrain() async {
    _accepting = false;
    cancelCurrent();
    await Future.wait(_pending.toList());
  }
}
