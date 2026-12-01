import 'dart:async';
import 'dart:io';

/// Coalesces directory events and reconnects watches after interruption.
/// Linux needs one inotify watch per directory; other desktops watch recursively.
class DirectoryMonitor {
  DirectoryMonitor({
    required this.onChanged,
    required this.onError,
    this.accept,
  });
  final Future<void> Function(Set<String>) onChanged;
  final void Function(Object) onError;
  final bool Function(FileSystemEvent)? accept;
  final Map<String, StreamSubscription<FileSystemEvent>> _subscriptions = {};
  final Map<String, String> _owners = {};
  final Set<String> _dirty = {};
  Set<String> _roots = {};
  Timer? _debounce;
  Timer? _retry;
  Future<void> _tail = Future<void>.value();
  bool _disposed = false;

  Future<void> update(Set<String> roots) {
    _roots = Set.of(roots);
    final next = _tail.then((_) => _reconcile());
    _tail = next.catchError(onError);
    return _tail;
  }

  Future<void> _reconcile() async {
    if (_disposed) return;
    final wanted = <String, String>{};
    var missing = false;
    for (final root in _roots) {
      try {
        final directory = Directory(root);
        if (!await directory.exists()) {
          missing = true;
          continue;
        }
        wanted[root] = root;
        if (Platform.isLinux) {
          await for (final child in directory.list(
            recursive: true,
            followLinks: false,
          )) {
            if (child is Directory) wanted[child.path] = root;
          }
        }
      } on FileSystemException catch (error) {
        missing = true;
        onError(error);
      }
    }
    if (_disposed) return;
    for (final path
        in _subscriptions.keys
            .where((path) => !wanted.containsKey(path))
            .toList()) {
      final subscription = _subscriptions.remove(path)!;
      _owners.remove(path);
      await subscription.cancel();
    }
    for (final entry in wanted.entries) {
      if (_subscriptions.containsKey(entry.key)) continue;
      try {
        _owners[entry.key] = entry.value;
        _subscriptions[entry.key] = Directory(entry.key)
            .watch(recursive: !Platform.isLinux)
            .listen(
              (event) {
                if (accept?.call(event) ?? true) _changed(entry.value);
              },
              onError: (Object error) {
                onError(error);
                _disconnected(entry.key);
              },
              onDone: () => _disconnected(entry.key),
              cancelOnError: true,
            );
        _changed(entry.value);
      } on FileSystemException catch (error) {
        missing = true;
        onError(error);
      }
    }
    if (missing) _scheduleRetry();
  }

  void _disconnected(String path) {
    final root = _owners.remove(path);
    final subscription = _subscriptions.remove(path);
    unawaited(subscription?.cancel());
    if (root != null) _changed(root);
    _scheduleRetry();
  }

  void _scheduleRetry() {
    if (_disposed || _retry?.isActive == true) return;
    _retry = Timer(const Duration(seconds: 2), () => unawaited(update(_roots)));
  }

  void _changed(String root) {
    if (_disposed) return;
    _dirty.add(root);
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 300), () {
      final changed = Set<String>.of(_dirty)..retainAll(_roots);
      _dirty.clear();
      _tail = _tail
          .then((_) async {
            if (_disposed || changed.isEmpty) return;
            await _reconcile();
            if (!_disposed) await onChanged(changed);
          })
          .catchError(onError);
    });
  }

  void dispose() {
    _disposed = true;
    _debounce?.cancel();
    _retry?.cancel();
    for (final subscription in _subscriptions.values) {
      unawaited(subscription.cancel());
    }
    _subscriptions.clear();
    _owners.clear();
  }
}
