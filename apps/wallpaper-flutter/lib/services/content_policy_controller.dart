import 'dart:collection';
import 'dart:convert';

import 'package:flutter/foundation.dart';

import '../models/content_policy.dart';
import 'core_bridge.dart';

/// Owns ordering of buffered gallery IDs, never source fetching or wallpaper
/// rotation. The caller supplies its basic mixed order and maps returned IDs
/// back to its existing assets. No image/file copies are made here.
class ContentPolicyController extends ChangeNotifier {
  ContentPolicyController(this.bridge);
  final CoreBridge bridge;
  List<ContentPolicyPlugin> plugins = const [];

  /// Old packages keep their descriptor controls. Packages declaring native UI
  /// render those controls through the shared contribution renderer instead.
  Set<String> declaredUiPluginIds = const {};
  String? activePluginId;
  String? error;
  bool busy = false;
  final Map<String, Map<String, Object?>> _configs = {};
  final Map<String, ContentPolicyCandidate> _buffer = {};
  final Set<String> _emitted = {};
  final LinkedHashSet<String> _seenHistory = LinkedHashSet<String>();
  final List<String> _visible = [];
  Set<String>? _catalog;
  Map<String, ContentPolicyCandidate> _assignments = {};
  Object? _continuation;
  String? _fallbackLastSource;
  Future<void> _operations = Future.value();
  int _generation = 0;
  bool _accepting = true;
  bool _disposed = false;
  bool _loaded = false;

  List<String> get visibleIds => List.unmodifiable(_visible);
  bool get hasBuffered => _buffer.isNotEmpty;
  int get generation => _generation;
  bool isEnabled(String id) => activePluginId == id;
  bool hasSeen(String id) => _seenHistory.contains(id);

  int? seenRank(String id) {
    var index = 0;
    for (final seen in _seenHistory) {
      if (seen == id) return index;
      index++;
    }
    return null;
  }

  Map<String, int> exportSeenRanks() {
    if (_seenHistory.isEmpty) return const {};
    final ranks = <String, int>{};
    var index = 0;
    for (final id in _seenHistory) {
      ranks[id] = index++;
    }
    return ranks;
  }

  void ensureEmittedThrough(
    Iterable<String> orderedIds,
    String targetId, {
    int tailBuffer = 24,
  }) {
    if (_disposed || _visible.contains(targetId)) return;
    final list = orderedIds.toList(growable: false);
    final targetIndex = list.indexOf(targetId);
    if (targetIndex < 0) return;
    final end = (targetIndex + tailBuffer).clamp(0, list.length);
    var changed = false;
    for (var i = 0; i < end; i++) {
      final id = list[i];
      if (_emitted.add(id)) {
        _buffer.remove(id);
        _visible.add(id);
        _recordSeen(id);
        changed = true;
      } else if (!_visible.contains(id)) {
        _buffer.remove(id);
        _visible.add(id);
        _recordSeen(id);
        changed = true;
      }
    }
    if (changed) {
      _continuation = null;
      _notify();
    }
  }

  void restoreSeenHistory(Iterable<String> ids) {
    for (final raw in ids) {
      final id = raw.trim();
      if (id.isNotEmpty) _recordSeen(id);
    }
  }

  List<String> exportSeenHistory({int maxEntries = 500}) {
    if (_seenHistory.length <= maxEntries) {
      return List.unmodifiable(_seenHistory);
    }
    return List.unmodifiable(
      _seenHistory.skip(_seenHistory.length - maxEntries),
    );
  }

  void markEmitted(Iterable<String> ids) {
    var changed = false;
    for (final id in ids) {
      if (_buffer.remove(id) != null) changed = true;
      if (_emitted.add(id)) changed = true;
      _recordSeen(id);
    }
    if (changed) _notify();
  }

  void _recordSeen(String id) {
    _seenHistory.remove(id);
    _seenHistory.add(id);
    while (_seenHistory.length > 500) {
      _seenHistory.remove(_seenHistory.first);
    }
  }

  Map<String, Object?> configFor(String id) =>
      Map.unmodifiable(_configs[id] ?? const {});
  void _notify() {
    if (!_disposed) notifyListeners();
  }

  Future<T> _queue<T>(Future<T> Function() action) {
    final task = _operations.then((_) => action());
    _operations = task.then<void>(
      (_) {},
      onError: (Object _, StackTrace __) {},
    );
    return task;
  }

  Future<void> _load() async {
    if (_disposed) return;
    if (!bridge.available) {
      plugins = const [];
      declaredUiPluginIds = const {};
      activePluginId = null;
      _loaded = true;
      return;
    }
    final value =
        await bridge.request('content_policy', {'command': 'list'}) as Map;
    if (_disposed) return;
    final entries = value['plugins'] as List;
    final previousConfiguration = jsonEncode(_configs);
    final previousActive = activePluginId;
    declaredUiPluginIds = Set.unmodifiable({
      for (final entry in entries.cast<Map>())
        if ((entry['descriptor'] as Map)['ui'] != null)
          (((entry['descriptor'] as Map)['manifest'] as Map)['id'] as String),
    });
    plugins = List.unmodifiable(
      entries.map((item) => ContentPolicyPlugin.fromJson(item as Map)),
    );
    _configs.clear();
    for (final entry in entries.cast<Map>()) {
      final id =
          ((entry['descriptor'] as Map)['manifest'] as Map)['id'] as String;
      _configs[id] = (entry['config'] as Map).cast<String, Object?>();
    }
    final active = value['active_plugin_id'] as String?;
    activePluginId = plugins.any((plugin) => plugin.id == active)
        ? active
        : null;
    if (previousActive != activePluginId ||
        previousConfiguration != jsonEncode(_configs)) {
      _continuation = null;
    }
    error = active != null && activePluginId == null
        ? 'Enabled gallery policy is not installed'
        : null;
    _loaded = true;
    _notify();
  }

  Future<void> load() => _queue(_load);

  /// Reconcile a complete current catalog without reordering displayed items.
  /// Removed/reassigned candidates invalidate pending plans; additions retain
  /// continuation credits and can join the next appended batch.
  void reconcileCandidates(List<ContentPolicyCandidate> candidates) {
    if (_disposed) return;
    final current = {for (final item in candidates) item.id: item};
    final ids = current.keys.toSet();
    final removed =
        _buffer.keys.any((id) => !ids.contains(id)) ||
        _emitted.any((id) => !ids.contains(id));
    final reassigned = current.entries.any((entry) {
      final previous = _assignments[entry.key];
      return previous != null &&
          (previous.sourceInstanceId != entry.value.sourceInstanceId ||
              !listEquals(previous.memberships, entry.value.memberships));
    });
    final changed = _catalog == null || !setEquals(_catalog, ids) || reassigned;
    if (removed || reassigned) {
      _generation++;
      _continuation = null;
    }
    _catalog = ids;
    _assignments = current;
    _buffer.removeWhere((id, _) => !ids.contains(id));
    _visible.removeWhere((id) => !ids.contains(id));
    _emitted.removeWhere((id) => !ids.contains(id));
    for (final item in current.values) {
      if (!_emitted.contains(item.id)) _buffer[item.id] = item;
    }
    if (changed) _notify();
  }

  Future<void> configure(
    String id, {
    bool? enabled,
    Map<String, Object?>? config,
  }) {
    if (!_accepting || _disposed)
      return Future.error(
        StateError('Gallery policy is unavailable during maintenance'),
      );
    _generation++;
    final capturedConfig = config == null
        ? null
        : (jsonDecode(jsonEncode(config)) as Map).cast<String, Object?>();
    return _queue(
      () => _configure(id, enabled: enabled, config: capturedConfig),
    );
  }

  Future<void> setSourceWeight(
    String id,
    String controlKey,
    String sourceId,
    int weight,
  ) {
    if (!_accepting || _disposed)
      return Future.error(
        StateError('Gallery policy is unavailable during maintenance'),
      );
    _generation++;
    return _queue(() {
      final config = Map<String, Object?>.from(_configs[id] ?? const {});
      final weights = (config[controlKey] as Map? ?? const {})
          .cast<String, Object?>();
      config[controlKey] = {...weights, sourceId: weight};
      return _configure(id, config: config);
    });
  }

  Future<void> _configure(
    String id, {
    bool? enabled,
    Map<String, Object?>? config,
  }) async {
    if (!_accepting || _disposed)
      throw StateError('Gallery policy is unavailable during maintenance');
    busy = true;
    _notify();
    try {
      await bridge.request('content_policy', {
        'command': 'configure',
        'plugin_id': id,
        'enabled': enabled,
        if (config != null) 'config': config,
      });
      _continuation = null;
      await _load();
    } catch (failure) {
      error = failure.toString();
      _notify();
      rethrow;
    } finally {
      busy = false;
      _notify();
    }
  }

  /// Configuration changes affect future appends. Existing IDs are never
  /// reordered or re-emitted. Explicit new searches/filters call resetFeed.
  Future<List<String>> appendCandidates(
    List<ContentPolicyCandidate> candidates, {
    int limit = 80,
  }) {
    if (!(1 <= limit && limit <= 256))
      return Future.error(
        ArgumentError.value(limit, 'limit', 'Must be 1..256'),
      );
    final generation = _generation;
    return _queue(() async {
      if (!_accepting || _disposed || generation != _generation)
        return const <String>[];
      if (!_loaded) {
        try {
          await _load();
        } catch (failure) {
          error = failure.toString();
          _loaded = true;
        }
        if (!_accepting || _disposed || generation != _generation)
          return const <String>[];
      }
      for (final item in candidates) {
        if (!_emitted.contains(item.id) &&
            (_catalog?.contains(item.id) ?? true))
          _buffer.putIfAbsent(item.id, () => item);
      }
      if (_buffer.isEmpty) return const <String>[];
      final available = _candidateWindow(4096);
      List<String> ids;
      Object? continuation;
      String? orderError;
      final orderedWithPolicy = activePluginId != null && bridge.available;
      var usedFallback = !orderedWithPolicy;
      if (activePluginId == null || !bridge.available) {
        ids = available.take(limit).map((item) => item.id).toList();
      } else {
        try {
          final result = await bridge.request('content_policy', {
            'command': 'order',
            'candidates': available.map((item) => item.toJson()).toList(),
            'limit': limit,
            'state': _continuation,
          }) as Map;
          ids = (result['ordered_ids'] as List).cast<String>();
          final allowed = available.map((item) => item.id).toSet();
          if (ids.length != available.length.clamp(0, limit) ||
              ids.toSet().length != ids.length ||
              !ids.every(allowed.contains))
            throw const FormatException('Invalid gallery policy result');
          continuation = result['state'];
        } catch (failure) {
          usedFallback = true;
          orderError = failure.toString();
          ids = available.take(limit).map((item) => item.id).toList();
        }
      }
      if (!_accepting || _disposed || generation != _generation)
        return const <String>[];
      if (orderedWithPolicy) error = orderError;
      _continuation = continuation;
      if (usedFallback && ids.isNotEmpty) {
        _fallbackLastSource = _buffer[ids.last]!.primarySource ?? '';
      }
      for (final id in ids) {
        _buffer.remove(id);
        _emitted.add(id);
        _visible.add(id);
        _recordSeen(id);
      }
      _notify();
      return List.unmodifiable(ids);
    });
  }

  List<ContentPolicyCandidate> _candidateWindow(int limit) {
    final groups = <String, List<ContentPolicyCandidate>>{};
    for (final item in _buffer.values) {
      (groups[item.primarySource ?? ''] ??= []).add(item);
    }
    if (_seenHistory.isNotEmpty) {
      for (final group in groups.values) {
        final unseen = <ContentPolicyCandidate>[];
        final seen = <ContentPolicyCandidate>[];
        for (final item in group) {
          if (_seenHistory.contains(item.id)) {
            seen.add(item);
          } else {
            unseen.add(item);
          }
        }
        if (unseen.isNotEmpty && seen.isNotEmpty) {
          group
            ..clear()
            ..addAll(unseen)
            ..addAll(seen);
        }
      }
    }
    final keys = groups.keys.toList();
    if (keys.isEmpty) return const [];
    final previous = _fallbackLastSource == null
        ? -1
        : keys.indexOf(_fallbackLastSource!);
    final start = previous < 0 ? 0 : (previous + 1) % keys.length;
    final result = <ContentPolicyCandidate>[];
    for (var row = 0; result.length < limit; row++) {
      var added = false;
      for (var offset = 0; offset < keys.length; offset++) {
        final group = groups[keys[(start + offset) % keys.length]]!;
        if (row >= group.length) continue;
        result.add(group[row]);
        added = true;
        if (result.length == limit) break;
      }
      if (!added) break;
    }
    return result;
  }

  void resetFeed() {
    _generation++;
    _buffer.clear();
    _emitted.clear();
    _visible.clear();
    _continuation = null;
    _catalog = null;
    _assignments = {};
    _fallbackLastSource = null;
    _notify();
  }

  Future<void> suspend() async {
    _accepting = false;
    _generation++;
    await _operations;
  }

  void resume() {
    if (!_disposed) _accepting = true;
  }

  @override
  void dispose() {
    _disposed = true;
    _accepting = false;
    _generation++;
    super.dispose();
  }
}
