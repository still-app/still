class SyncCancelledException implements Exception {
  const SyncCancelledException([this.message = 'Transfer cancelled']);
  final String message;

  @override
  String toString() => message;
}

class SyncCancelToken {
  bool _cancelled = false;
  final List<void Function()> _listeners = [];

  bool get isCancelled => _cancelled;

  void Function() onCancel(void Function() callback) {
    if (_cancelled) {
      callback();
      return () {};
    }
    _listeners.add(callback);
    return () => _listeners.remove(callback);
  }

  void cancel() {
    if (_cancelled) return;
    _cancelled = true;
    final callbacks = List<void Function()>.of(_listeners);
    _listeners.clear();
    for (final callback in callbacks) {
      callback();
    }
  }

  void throwIfCancelled() {
    if (_cancelled) throw const SyncCancelledException();
  }
}

final _sha256Pattern = RegExp(r'^[0-9a-f]{64}$');

bool isValidSha256Hex(String value) => _sha256Pattern.hasMatch(value);

String? trimOrNull(String? value) {
  final trimmed = value?.trim();
  return trimmed == null || trimmed.isEmpty ? null : trimmed;
}

String requireSyncString(Map<String, Object?> json, String key) {
  final value = json[key];
  if (value is! String || value.isEmpty) {
    throw FormatException('Missing required string: $key');
  }
  return value;
}

String? optionalSyncString(Object? value) => value is String ? value : null;

int requireSyncInt(Map<String, Object?> json, String key) {
  final value = json[key];
  if (value is! num) throw FormatException('Missing required int: $key');
  return value.toInt();
}

int? optionalSyncInt(Object? value) => value is num ? value.toInt() : null;

Map<String, Object?> requireSyncMap(Object? value, String name) {
  if (value is! Map) throw FormatException('Expected object for $name');
  return value.cast<String, Object?>();
}

List<String> parseSyncStringList(Object? value) {
  if (value is! List) return const [];
  return value.whereType<String>().where((v) => v.isNotEmpty).toList();
}
