import 'package:collection/collection.dart';

/// Session-only edits for capability forms that do not yet use declarative UI.
/// Only changed fields are kept, so fresh saved values remain authoritative.
/// Credentials stay in memory and are never part of persisted configuration.
final class PluginFormDrafts {
  final Map<String, Map<String, Object?>> _edits = {};
  static const _equal = DeepCollectionEquality();

  Map<String, Object?> restore(String id, Map<String, Object?> saved) => {
    ...saved,
    ...?_edits[id],
  };

  void remember(
    String id, {
    required Map<String, Object?> baseline,
    required Map<String, Object?> values,
  }) {
    final changed = <String, Object?>{
      for (final field in values.entries)
        if (!_equal.equals(baseline[field.key], field.value))
          field.key: field.value,
    };
    if (changed.isEmpty) {
      _edits.remove(id);
    } else {
      _edits[id] = changed;
    }
  }

  /// Do not erase newer edits if a form was reopened while saving.
  void committed(String id, Map<String, Object?> submitted) {
    final edits = _edits[id];
    edits?.removeWhere((key, value) => _equal.equals(value, submitted[key]));
    if (edits?.isEmpty == true) _edits.remove(id);
  }

  void clear() => _edits.clear();
}
