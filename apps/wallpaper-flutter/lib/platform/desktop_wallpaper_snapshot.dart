import 'dart:convert';

/// A short-lived memento bound to the authorized driver that captured it.
class DesktopWallpaperSnapshot {
  DesktopWallpaperSnapshot.images(Map<String, String> images)
    : _images = Map.unmodifiable(images),
      _native = null,
      driverIdentity = null;

  DesktopWallpaperSnapshot.native(
    Map<String, Object?> state, {
    required this.driverIdentity,
  }) : _native = jsonDecode(jsonEncode(state)) as Map<String, Object?>,
       _images = null {
    final value = _native!;
    if (value['schemaVersion'] != 1 ||
        value['adapter'] is! String ||
        !const ['all', 'per_display'].contains(value['scope']) ||
        !const ['exact', 'image_only'].contains(value['restoration']) ||
        value['sharedOptions'] is! Map ||
        value['displays'] is! List) {
      throw const FormatException('Invalid native desktop snapshot');
    }
    final ids = <String>{};
    for (final display in value['displays'] as List) {
      if (display is! Map ||
          display['id'] is! String ||
          (display['id'] as String).isEmpty ||
          !ids.add(display['id'] as String) ||
          display['imagePath'] is! String ||
          display['options'] is! Map) {
        throw const FormatException('Invalid native snapshot display');
      }
    }
    if (ids.isEmpty) throw const FormatException('Empty native snapshot scope');
  }

  final Map<String, String>? _images;
  final Map<String, Object?>? _native;
  final String? driverIdentity;

  bool get exact => _native?['restoration'] == 'exact';
  bool get global => _native?['scope'] == 'all';
  Map<String, String> get images =>
      _images ??
      Map.unmodifiable({
        for (final display in _native!['displays'] as List)
          if ((display['imagePath'] as String).isNotEmpty)
            display['id'] as String: display['imagePath'] as String,
      });
  bool get isEmpty => _native == null && _images!.isEmpty;

  Map<String, Object?> toNativeJson() =>
      jsonDecode(jsonEncode(_native!)) as Map<String, Object?>;

  DesktopWallpaperSnapshot forTargets(Iterable<String?> targets) {
    final ids = targets.toSet();
    if (ids.contains(null) || global) return this;
    if (_native case final value?) {
      return DesktopWallpaperSnapshot.native({
        ...value,
        'displays': [
          for (final display in value['displays'] as List)
            if (ids.contains(display['id'])) display,
        ],
      }, driverIdentity: driverIdentity);
    }
    return DesktopWallpaperSnapshot.images({
      for (final id in ids.whereType<String>())
        if (images[id] ?? images['all'] case final path?) id: path,
    });
  }

  bool covers(Iterable<String> targets) {
    if (exact && global) return true;
    final ids = exact
        ? {
            for (final display in _native!['displays'] as List)
              display['id'] as String,
          }
        : images.keys.toSet();
    return ids.contains('all') ||
        (targets.isNotEmpty && targets.every(ids.contains));
  }

  bool matches(DesktopWallpaperSnapshot other) =>
      driverIdentity == other.driverIdentity &&
      jsonEncode(_canonical(_native ?? images)) ==
          jsonEncode(_canonical(other._native ?? other.images));

  static Object? _canonical(Object? value) {
    if (value is Map) {
      final keys = value.keys.cast<String>().toList()..sort();
      return {for (final key in keys) key: _canonical(value[key])};
    }
    if (value is List) {
      final items = value.map(_canonical).toList();
      if (items.every((item) => item is Map && item['id'] is String)) {
        items.sort(
          (a, b) => ((a as Map)['id'] as String).compareTo(
            (b as Map)['id'] as String,
          ),
        );
      }
      return items;
    }
    return value;
  }
}

/// Optional capability; existing image-only adapters remain compatible.
abstract interface class DesktopStatePlatform {
  Future<DesktopWallpaperSnapshot?> captureDesktopState();
  Future<void> restoreDesktopState(DesktopWallpaperSnapshot snapshot);
}
