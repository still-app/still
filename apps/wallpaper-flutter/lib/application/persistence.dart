import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../services/app_state_repository.dart';
import 'state_snapshots.dart';

/// Coordinates debounce and drain around the repository's existing writer.
/// Domains own the values; the repository owns atomic file replacement.
final class ApplicationPersistence extends ChangeNotifier {
  ApplicationPersistence({
    required this.repository,
    required this.snapshots,
    required this.beforeFlush,
    required this.onLocalChange,
    this.onRoutineLocalChange,
    required this.onError,
  });
  final AppStateRepository repository;
  final ApplicationSnapshotReader snapshots;
  final Future<void> Function() beforeFlush;
  final VoidCallback onLocalChange;
  final VoidCallback? onRoutineLocalChange;
  final void Function(String event, Object error) onError;
  final Set<Future<void>> _pending = {};
  Timer? _stateTimer, _settingsTimer;
  bool _stateReady = false,
      _settingsReady = false,
      _accepting = true,
      _disposed = false;
  String? _error;
  String? get error => _error;

  void restoredSettings() => _settingsReady = true;
  void initialized() => _stateReady = true;
  void recordRestoreError(Object error) => _failed('restore_failed', error);

  void scheduleState() {
    if (!_accepting || _disposed || !_stateReady) return;
    _stateTimer?.cancel();
    _stateTimer = Timer(
      const Duration(milliseconds: 250),
      () => unawaited(_save(false)),
    );
    onLocalChange();
  }

  /// Debounces routine background rotation state (history + last binding)
  /// without forcing immediate cloud sync on every 30-second tick.
  void scheduleRoutineState() {
    if (!_accepting || _disposed || !_stateReady) return;
    _stateTimer?.cancel();
    _stateTimer = Timer(
      const Duration(milliseconds: 500),
      () => unawaited(_save(false)),
    );
    (onRoutineLocalChange ?? onLocalChange).call();
  }

  /// Debounces local-only UI state (scroll position, browse seed, seen history)
  /// without marking replicated account domains dirty.
  void scheduleLocalState() {
    if (!_accepting || _disposed || !_stateReady) return;
    _stateTimer?.cancel();
    _stateTimer = Timer(
      const Duration(milliseconds: 500),
      () => unawaited(_save(false)),
    );
  }

  void scheduleSettings() {
    if (!_accepting || _disposed || !_settingsReady) return;
    _settingsTimer?.cancel();
    _settingsTimer = Timer(
      const Duration(milliseconds: 250),
      () => unawaited(_save(true)),
    );
    onLocalChange();
  }

  Future<void> _save(bool settings) {
    if (!_accepting || _disposed) return Future.value();
    final operation = () async {
      try {
        if (settings) {
          await repository.saveSettings(snapshots.captureSettings());
        } else {
          await repository.saveState(snapshots.captureState());
        }
        _error = null;
      } catch (error) {
        _failed(settings ? 'settings_save_failed' : 'state_save_failed', error);
      }
    }();
    return _track(operation);
  }

  Future<void> _track(Future<void> operation) {
    // Keep a settled drain future: direct callers still receive the original
    // failure while lifecycle suspension drains without rethrowing it twice.
    final settled = operation.then<void>(
      (_) {},
      onError: (Object _, StackTrace __) {},
    );
    _pending.add(settled);
    unawaited(settled.whenComplete(() => _pending.remove(settled)));
    return operation;
  }

  /// Internal commit barrier, also used by replication before advancing cursor.
  /// It remains usable after public debounce admission has been closed.
  Future<void> flush() {
    if (_disposed) return Future.error(StateError('Persistence is disposed'));
    _cancelTimers();
    final prior = _pending.toList();
    return _track(() async {
      await Future.wait(prior);
      await beforeFlush();
      await repository.saveState(snapshots.captureState());
      await repository.saveSettings(snapshots.captureSettings());
      _error = null;
    }());
  }

  void _cancelTimers() {
    _stateTimer?.cancel();
    _settingsTimer?.cancel();
  }

  Future<void> suspend() async {
    _accepting = false;
    _cancelTimers();
    await Future.wait(_pending.toList());
  }

  void resume() {
    if (_disposed) return;
    _accepting = true;
  }

  void _failed(String event, Object error) {
    _error = error is FileSystemException
        ? 'portable_data_unwritable:${error.message}'
        : 'local_data_save_failed:$error';
    onError(event, error);
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _accepting = false;
    _cancelTimers();
    super.dispose();
  }
}
