import 'dart:async';
import 'dart:io';

import '../../services/local_library_repository.dart';
import 'view_state.dart';

/// Owns only watch connections and their coalesced refresh requests. Scanning
/// and mutation stay in the workspace's accepted-operation queue.
class LibraryWatchCoordinator {
  LibraryWatchCoordinator({
    required this.store,
    required this.refresh,
    required this.onChanged,
  });
  final LocalLibraryStore store;
  final Future<void> Function() refresh;
  final void Function() onChanged;
  StreamSubscription<FileSystemEvent>? _subscription;
  Timer? _debounce, _retry;
  Future<void> _refreshing = Future.value();
  bool _running = false, _disposed = false;
  bool _deferEvents = false, _deferredEvent = false;
  int _generation = 0;
  LibraryWatchHealth health = LibraryWatchHealth.starting;
  String? error;

  void start({bool reconcile = true, bool deferEvents = false}) {
    if (_disposed || _subscription != null) return;
    _running = true;
    _deferEvents = deferEvents;
    _deferredEvent = false;
    _retry?.cancel();
    final generation = ++_generation;
    try {
      _subscription = store.watch().listen(
        (_) {
          if (!_running || generation != _generation) return;
          if (_deferEvents) {
            _deferredEvent = true;
            return;
          }
          _debounce?.cancel();
          _debounce = Timer(const Duration(milliseconds: 180), _requestRefresh);
        },
        onError: (Object failure) => _terminated(generation, failure),
        onDone: () {
          if (store is RecoverableLocalLibraryWatch)
            _terminated(generation, null);
        },
        cancelOnError: true,
      );
      health = LibraryWatchHealth.watching;
      error = null;
      onChanged();
      if (reconcile && store is LocalLibraryWatchRevalidation) {
        // Subscribe before scanning so the scan-to-watch handoff has no gap.
        unawaited(_requestRefresh());
      }
    } catch (failure) {
      _terminated(generation, failure);
    }
  }

  void flushDeferredEvents() {
    _deferEvents = false;
    if (!_deferredEvent || !_running || _disposed) {
      _deferredEvent = false;
      return;
    }
    _deferredEvent = false;
    _debounce?.cancel();
    unawaited(_requestRefresh());
  }

  Future<void> _requestRefresh() {
    if (!_running || _disposed) return Future.value();
    return _refreshing = refresh().catchError((Object failure) {
      if (_disposed) return;
      error = failure.toString();
      onChanged();
    });
  }

  void _terminated(int generation, Object? failure) {
    if (!_running || _disposed || generation != _generation) return;
    final subscription = _subscription;
    _subscription = null;
    unawaited(subscription?.cancel());
    health = LibraryWatchHealth.recovering;
    if (failure != null) error = failure.toString();
    _retry?.cancel();
    _retry = Timer(const Duration(seconds: 2), () async {
      await _requestRefresh();
      if (_running && generation == _generation) start();
    });
    onChanged();
  }

  Future<void> suspend() async {
    _running = false;
    _deferEvents = false;
    _deferredEvent = false;
    _generation++;
    _debounce?.cancel();
    _retry?.cancel();
    final subscription = _subscription;
    _subscription = null;
    await subscription?.cancel();
    await _refreshing;
    health = LibraryWatchHealth.suspended;
    if (!_disposed) onChanged();
  }

  void dispose() {
    _disposed = true;
    _running = false;
    _deferEvents = false;
    _deferredEvent = false;
    _generation++;
    _debounce?.cancel();
    _retry?.cancel();
    unawaited(_subscription?.cancel());
    _subscription = null;
  }
}
