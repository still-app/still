import 'package:flutter/foundation.dart';

/// Migration inputs and the fallback used when the native core is unavailable.
/// They never drive a second scheduler or override an existing policy document.
@immutable
class LegacyRotationPreferences {
  const LegacyRotationPreferences({
    this.enabled = false,
    this.interval = const Duration(seconds: 30),
    this.favoritesOnly = false,
    this.shuffle = false,
    this.favoriteWeight = 1,
  });
  final bool enabled, favoritesOnly, shuffle;
  final Duration interval;
  final int favoriteWeight;

  LegacyRotationPreferences copyWith({
    bool? enabled,
    Duration? interval,
    bool? favoritesOnly,
    bool? shuffle,
    int? favoriteWeight,
  }) => LegacyRotationPreferences(
    enabled: enabled ?? this.enabled,
    interval: interval ?? this.interval,
    favoritesOnly: favoritesOnly ?? this.favoritesOnly,
    shuffle: shuffle ?? this.shuffle,
    favoriteWeight: favoriteWeight ?? this.favoriteWeight,
  );

  Map<String, Object?> get migration => {
    'enabled': enabled,
    'intervalSeconds': interval.inSeconds,
    'favoritesOnly': favoritesOnly,
    'shuffle': shuffle,
    if (favoriteWeight > 1) 'favoriteWeight': favoriteWeight,
  };
}
