import 'dart:async';

enum WallpaperExecutionKind {
  automatic,
  rotationStep,
  manualDesktop,
  manualLockScreen,
  remoteSync,
  undoDesktop,
  undoLockScreen,
  platformChange,
  displayProbe,
}

class WallpaperExecutionCancelled implements Exception {
  const WallpaperExecutionCancelled();
}

/// State changed while recovering a completed operation; discard its old plan.
class WallpaperExecutionReplan implements Exception {
  const WallpaperExecutionReplan();
}

/// Serializes every desktop/lock-screen mutation. Invalidating automatic work
/// also invalidates already queued plans; a new manual intent always runs last.
class WallpaperExecutionQueue {
  WallpaperExecutionQueue({required this.onChanged});
  final void Function() onChanged;
  Future<void> _tail = Future.value();
  int _automaticGeneration = 0;
  bool _closed = false;
  bool _accepting = true;
  WallpaperExecutionKind? _running;
  WallpaperExecutionKind? get running => _running;
  Future<void> get idle => _tail;

  void invalidateAutomatic() => _automaticGeneration++;

  void suspend() {
    _accepting = false;
    invalidateAutomatic();
  }

  void resume() {
    if (!_closed) _accepting = true;
  }

  void dispose() {
    _closed = true;
    suspend();
  }

  Future<T?> run<T>(
    WallpaperExecutionKind kind,
    Future<T> Function(WallpaperExecutionLease lease) action,
  ) {
    if (_closed || !_accepting) return Future.value();
    if (kind != WallpaperExecutionKind.automatic &&
        kind != WallpaperExecutionKind.displayProbe) {
      invalidateAutomatic();
    }
    final generation = _automaticGeneration;
    final result = _tail.then<T?>((_) async {
      final lease = WallpaperExecutionLease._(this, kind, generation);
      try {
        lease.checkpoint();
      } on WallpaperExecutionCancelled {
        return null;
      }
      _running = kind;
      onChanged();
      try {
        return await action(lease);
      } on WallpaperExecutionCancelled {
        return null;
      } finally {
        _running = null;
        if (!_closed) onChanged();
      }
    });
    _tail = result.then<void>((_) {}, onError: (Object _, StackTrace __) {});
    return result;
  }
}

class WallpaperExecutionLease {
  WallpaperExecutionLease._(this._queue, this.kind, this._generation);
  final WallpaperExecutionQueue _queue;
  final WallpaperExecutionKind kind;
  final int _generation;
  bool _committed = false;

  void checkpoint() {
    if (_queue._closed ||
        (!_committed &&
            kind == WallpaperExecutionKind.automatic &&
            _generation != _queue._automaticGeneration)) {
      throw const WallpaperExecutionCancelled();
    }
  }

  /// The native change succeeded. Commit its history/bindings even if another
  /// intent arrives while persistence completes; that intent is serialized next.
  void commit() {
    checkpoint();
    _committed = true;
  }

  /// Once a native mutation starts, finish and account for this transaction.
  /// A queued manual intent follows it; cancellation still drops later actions.
  void beginNativeMutation() {
    checkpoint();
    _committed = true;
  }

  void beginTransaction() {
    _committed = false;
    checkpoint();
  }
}
