import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../models/wallpaper_asset.dart';

/// Privacy-preserving, 100% local wallpaper taste profile stored inside
/// `<StillData>/taste_profile.json`. Learns organically from Favorites (+3),
/// manual Desktop applies (+2), Unfavorites (-2), and Hides (-4) across source,
/// aspect orientation, luminance tone, and Unicode/CJK title tokens.
class LocalTasteProfile extends ChangeNotifier {
  LocalTasteProfile({required this.storagePath});

  static final _wordPattern = RegExp(r'[\p{L}\p{N}]+', unicode: true);
  static final _cjkPattern = RegExp(
    r'[\u4e00-\u9fff\u3040-\u30ff\uac00-\ud7af]+',
  );
  static const _stopWords = {
    'the',
    'and',
    'for',
    'with',
    'from',
    'photo',
    'wallpaper',
  };

  final String storagePath;
  bool _enabled = true;
  int _signalCount = 0;
  final Map<String, double> _sources = {};
  final Map<String, double> _orientations = {};
  final Map<String, double> _tones = {};
  final Map<String, double> _keywords = {};
  Timer? _persistTimer;
  Future<void> _writeTail = Future.value();
  bool _dirty = false;
  bool _disposed = false;
  bool _accepting = true;

  bool get enabled => _enabled;
  int get signalCount => _signalCount;
  bool get ready => _enabled && _signalCount >= 3;

  Future<void> load() async {
    try {
      if (storagePath.isEmpty) return;
      final file = File(storagePath);
      if (!file.existsSync()) return;
      final decoded = jsonDecode(file.readAsStringSync());
      if (decoded is! Map) return;
      _enabled = decoded['enabled'] != false;
      _signalCount = (decoded['signals'] as num?)?.toInt() ?? 0;
      _loadMap(_sources, decoded['sources']);
      _loadMap(_orientations, decoded['orientations']);
      _loadMap(_tones, decoded['tones']);
      _loadMap(_keywords, decoded['keywords']);
      if (!_disposed) notifyListeners();
    } catch (_) {
      // Corrupt or absent profile simply starts fresh.
    }
  }

  void _loadMap(Map<String, double> target, Object? raw) {
    target.clear();
    if (raw is! Map) return;
    for (final entry in raw.entries) {
      final value = entry.value;
      if (entry.key is String && value is num && value.isFinite) {
        target[entry.key as String] = value.toDouble().clamp(-20.0, 20.0);
      }
    }
  }

  void setEnabled(bool value) {
    if (!_accepting || _disposed || _enabled == value) return;
    _enabled = value;
    _schedulePersist();
    if (!_disposed) notifyListeners();
  }

  void reset() {
    if (!_accepting || _disposed) return;
    _signalCount = 0;
    _sources.clear();
    _orientations.clear();
    _tones.clear();
    _keywords.clear();
    _schedulePersist();
    if (!_disposed) notifyListeners();
  }

  void recordFavorite(WallpaperAsset asset, bool favorite) =>
      _record(asset, favorite ? 3.0 : -2.0);

  void recordDesktopApply(WallpaperAsset asset) => _record(asset, 2.0);

  void recordHide(WallpaperAsset asset) => _record(asset, -4.0);

  void revertHide(WallpaperAsset asset) {
    if (!_accepting || _disposed || !_enabled) return;
    if (_signalCount > 0) _signalCount--;
    _applyWeights(asset, 4.0);
    _schedulePersist();
    if (!_disposed) notifyListeners();
  }

  void _record(WallpaperAsset asset, double weight) {
    if (!_accepting || _disposed || !_enabled) return;
    _signalCount++;
    _applyWeights(asset, weight);
    _pruneKeywords();
    _schedulePersist();
    if (!_disposed) notifyListeners();
  }

  void _applyWeights(WallpaperAsset asset, double weight) {
    _bump(_sources, asset.source.name, weight);
    _bump(_orientations, _orientationKey(asset), weight * 0.8);
    if (_toneKey(asset) case final tone?) {
      _bump(_tones, tone, weight * 0.9);
    }
    for (final word in _tokens(asset.title)) {
      _bump(_keywords, word, weight * 0.5);
    }
  }

  void _bump(Map<String, double> map, String key, double delta) {
    final next = ((map[key] ?? 0.0) + delta).clamp(-20.0, 20.0);
    if (next.abs() < 0.001) {
      map.remove(key);
    } else {
      map[key] = next;
    }
  }

  void _pruneKeywords() {
    if (_keywords.length <= 80) return;
    final sorted = _keywords.entries.toList()
      ..sort((a, b) => b.value.abs().compareTo(a.value.abs()));
    _keywords
      ..clear()
      ..addEntries(sorted.take(60));
  }

  /// Returns a bounded affinity score in `[-1.0, 1.0]` for ranking unseen feed
  /// candidates without ever moving already-displayed tiles.
  double score(WallpaperAsset asset) {
    if (!ready) return 0.0;
    var total = 0.0;
    total += (_sources[asset.source.name] ?? 0.0) * 0.35;
    total += (_orientations[_orientationKey(asset)] ?? 0.0) * 0.25;
    if (_toneKey(asset) case final tone?) {
      total += (_tones[tone] ?? 0.0) * 0.25;
    }
    final words = _tokens(asset.title);
    if (words.isNotEmpty) {
      var kw = 0.0;
      for (final word in words) {
        kw += _keywords[word] ?? 0.0;
      }
      total += (kw / words.length) * 0.25;
    }
    return (total / 12.0).clamp(-1.0, 1.0);
  }

  List<String> summaryLabels({required bool zh}) {
    final labels = <String>[];
    final topOrientation = _topPositive(_orientations);
    if (topOrientation != null) {
      labels.add(switch (topOrientation) {
        'ultrawide' => zh ? '超宽屏偏好' : 'Ultrawide',
        'landscape' => zh ? '横屏偏好' : 'Landscape',
        'portrait' => zh ? '竖屏偏好' : 'Portrait',
        _ => topOrientation,
      });
    }
    final topTone = _topPositive(_tones);
    if (topTone != null) {
      labels.add(switch (topTone) {
        'dark' => zh ? '深色调' : 'Dark tones',
        'light' => zh ? '浅色调' : 'Light tones',
        _ => zh ? '柔和色调' : 'Balanced tones',
      });
    }
    final topSource = _topPositive(_sources);
    if (topSource != null) {
      final short = topSource.split('.').last;
      labels.add(short == 'local' ? (zh ? '本地图片' : 'Local') : short);
    }
    return labels;
  }

  String? _topPositive(Map<String, double> map) {
    String? bestKey;
    var bestVal = 1.5;
    for (final entry in map.entries) {
      if (entry.value > bestVal) {
        bestVal = entry.value;
        bestKey = entry.key;
      }
    }
    return bestKey;
  }

  static String _orientationKey(WallpaperAsset asset) {
    if (asset.width <= 0 || asset.height <= 0) return 'landscape';
    final ratio = asset.width / asset.height;
    if (ratio >= 2.0) return 'ultrawide';
    if (ratio >= 1.1) return 'landscape';
    return 'portrait';
  }

  static String? _toneKey(WallpaperAsset asset) {
    if (asset.palette.isEmpty) return null;
    final avg =
        asset.palette.map((c) => c.computeLuminance()).reduce((a, b) => a + b) /
        asset.palette.length;
    if (avg < 0.36) return 'dark';
    if (avg > 0.62) return 'light';
    return 'balanced';
  }

  static List<String> _tokens(String title) {
    final result = <String>[];
    final seen = <String>{};
    for (final match in _wordPattern.allMatches(title.toLowerCase())) {
      final word = match.group(0)!;
      if (_cjkPattern.hasMatch(word)) {
        final runes = word.runes.toList(growable: false);
        if (runes.length <= 2) {
          if (seen.add(word)) result.add(word);
        } else {
          for (var i = 0; i < runes.length - 1 && result.length < 8; i++) {
            final bigram = String.fromCharCodes([runes[i], runes[i + 1]]);
            if (seen.add(bigram)) result.add(bigram);
          }
        }
      } else if (word.length >= 2 && !_stopWords.contains(word)) {
        if (seen.add(word)) result.add(word);
      }
      if (result.length >= 8) break;
    }
    return result;
  }

  Map<String, Object?> toJson() => {
    'enabled': _enabled,
    'signals': _signalCount,
    'sources': Map<String, double>.from(_sources),
    'orientations': Map<String, double>.from(_orientations),
    'tones': Map<String, double>.from(_tones),
    'keywords': Map<String, double>.from(_keywords),
  };

  void applyRemoteJson(Map<String, Object?> payload) {
    if (_disposed) return;
    _enabled = payload['enabled'] != false;
    final rawSignals = payload['signals'];
    _signalCount = rawSignals is num ? rawSignals.toInt().clamp(0, 1000000) : 0;
    _loadMap(_sources, payload['sources']);
    _loadMap(_orientations, payload['orientations']);
    _loadMap(_tones, payload['tones']);
    _loadMap(_keywords, payload['keywords']);
    _pruneKeywords();
    _schedulePersist();
    if (!_disposed) notifyListeners();
  }

  void _schedulePersist() {
    if (storagePath.isEmpty || _disposed) return;
    _dirty = true;
    _persistTimer?.cancel();
    _persistTimer = Timer(const Duration(milliseconds: 250), () {
      unawaited(flush());
    });
  }

  Future<void> flush() {
    _persistTimer?.cancel();
    _persistTimer = null;
    if (!_dirty || storagePath.isEmpty) return _writeTail;
    _dirty = false;
    final payload = jsonEncode(toJson());
    return _writeTail = _writeTail.then((_) async {
      try {
        final file = File(storagePath);
        await file.parent.create(recursive: true);
        final temp = File('$storagePath.tmp');
        await temp.writeAsString(payload, flush: true);
        await temp.rename(file.path);
      } catch (_) {
        // Non-fatal in read-only or in-memory test environments.
      }
    });
  }

  Future<void> suspend() async {
    _accepting = false;
    await flush();
  }

  void resume() {
    if (!_disposed) _accepting = true;
  }

  @override
  void dispose() {
    // Persistence belongs to the owner's awaited suspend/flush boundary.
    // Releasing a notifier must not start new I/O after that boundary closes.
    _disposed = true;
    _accepting = false;
    _persistTimer?.cancel();
    _persistTimer = null;
    _dirty = false;
    super.dispose();
  }
}
