import 'package:flutter/foundation.dart';

@immutable
class PersistedHistoryItem {
  const PersistedHistoryItem({
    required this.id,
    required this.wallpaperId,
    required this.action,
    required this.occurredAt,
    this.displayTarget,
    this.success = true,
    this.error,
    this.title,
    this.assetPath,
    this.sourceUri,
    this.operationId,
    this.displayId,
    this.displayName,
  });

  factory PersistedHistoryItem.fromJson(Map<String, Object?> json) {
    final wallpaperId = json['wallpaperId'];
    final id = json['id'];
    final action = json['action'];
    final occurredAt = json['occurredAt'];
    if (id is! String ||
        id.isEmpty ||
        wallpaperId is! String ||
        wallpaperId.isEmpty ||
        action is! String ||
        action.isEmpty ||
        occurredAt is! String) {
      throw const FormatException('Invalid history item');
    }
    final parsedTime = DateTime.tryParse(occurredAt);
    if (parsedTime == null) {
      throw const FormatException('Invalid history timestamp');
    }
    final target = json['displayTarget'];
    return PersistedHistoryItem(
      id: id,
      wallpaperId: wallpaperId,
      action: action,
      occurredAt: parsedTime.toUtc(),
      displayTarget: target is int ? target : null,
      success: json['success'] != false,
      error: _optionalString(json['error']),
      title: _optionalString(json['title']),
      assetPath: _optionalString(json['assetPath']),
      sourceUri: _optionalString(json['sourceUri']),
      operationId: _optionalString(json['operationId']),
      displayId: _optionalString(json['displayId']),
      displayName: _optionalString(json['displayName']),
    );
  }

  final String wallpaperId;
  final String id;
  final String action;
  final int? displayTarget;
  final DateTime occurredAt;
  final bool success;
  final String? error;
  final String? title;
  final String? assetPath;
  final String? sourceUri;
  final String? operationId;
  final String? displayId;
  final String? displayName;

  Map<String, Object?> toJson() => {
    'id': id,
    'wallpaperId': wallpaperId,
    'action': action,
    'displayTarget': displayTarget,
    'occurredAt': occurredAt.toUtc().toIso8601String(),
    'success': success,
    'error': error,
    'title': title,
    'assetPath': assetPath,
    'sourceUri': sourceUri,
    if (operationId != null) 'operationId': operationId,
    if (displayId != null) 'displayId': displayId,
    if (displayName != null) 'displayName': displayName,
  };
}

@immutable
class PersistedAppState {
  const PersistedAppState({
    this.favoriteIds = const {},
    this.bannedWallpaperIds = const {},
    this.history = const [],
    this.desktopWallpaperIds = const {},
    this.desktopWallpaperIdsByDisplay = const {},
    this.lockScreenWallpaperId,
    this.selectedWallpaperId,
    this.librarySourceFilters,
    this.libraryLandscapeOnly = false,
    this.libraryFitScreenResolution = false,
    this.libraryToneFilter = 'any',
    this.libraryFeedSeed,
    this.librarySeenIds = const [],
    this.libraryHomeScrollOffset = 0,
    this.displayTarget = 1,
    this.displayTargetId,
    this.rotationEnabled = false,
    this.automationManaged = false,
  });

  factory PersistedAppState.fromJson(Map<String, Object?> json) {
    final favorites = json['favoriteIds'];
    final banned = json['bannedWallpaperIds'];
    final history = json['history'];
    final desktop = json['desktopWallpaperIds'];
    final stableDesktop = json['desktopWallpaperIdsByDisplay'];
    return PersistedAppState(
      favoriteIds: favorites is List
          ? favorites.whereType<String>().where((id) => id.isNotEmpty).toSet()
          : const {},
      bannedWallpaperIds: banned is List
          ? banned.whereType<String>().where((id) => id.isNotEmpty).toSet()
          : const {},
      history: history is List
          ? history
                .whereType<Map>()
                .map(
                  (item) => PersistedHistoryItem.fromJson(
                    item.cast<String, Object?>(),
                  ),
                )
                .toList(growable: false)
          : const [],
      desktopWallpaperIds: desktop is Map
          ? {
              for (final entry in desktop.entries)
                if (int.tryParse(entry.key.toString()) case final target?
                    when target > 0)
                  if (entry.value case final String id when id.isNotEmpty)
                    target: id,
            }
          : const {},
      desktopWallpaperIdsByDisplay: stableDesktop is Map
          ? {
              for (final entry in stableDesktop.entries)
                if (entry.key case final String displayId
                    when displayId.isNotEmpty)
                  if (entry.value case final String id when id.isNotEmpty)
                    displayId: id,
            }
          : const {},
      lockScreenWallpaperId: _optionalString(json['lockScreenWallpaperId']),
      selectedWallpaperId: _optionalString(json['selectedWallpaperId']),
      librarySourceFilters: switch (json['librarySourceFilters']) {
        final List values =>
          values.whereType<String>().where((id) => id.isNotEmpty).toSet(),
        _ => null,
      },
      libraryLandscapeOnly: json['libraryLandscapeOnly'] == true,
      libraryFitScreenResolution: json['libraryFitScreenResolution'] == true,
      libraryToneFilter: switch (_optionalString(json['libraryToneFilter'])) {
        'dark' => 'dark',
        'light' => 'light',
        _ => 'any',
      },
      libraryFeedSeed: json['libraryFeedSeed'] is int
          ? json['libraryFeedSeed']! as int
          : null,
      librarySeenIds: _normalizeSeenIds(json['librarySeenIds']),
      libraryHomeScrollOffset: _finiteDouble(
        json['libraryHomeScrollOffset'],
        fallback: 0,
      ),
      displayTarget: _positiveOrZeroInt(json['displayTarget'], fallback: 1),
      displayTargetId: _optionalString(json['displayTargetId']),
      rotationEnabled: json['rotationEnabled'] == true,
      automationManaged: json['automationManaged'] == true,
    );
  }

  final Set<String> favoriteIds;
  final Set<String> bannedWallpaperIds;
  final List<PersistedHistoryItem> history;
  final Map<int, String> desktopWallpaperIds;
  final Map<String, String> desktopWallpaperIdsByDisplay;
  final String? lockScreenWallpaperId;
  final String? selectedWallpaperId;

  /// Missing/null preserves legacy all-sources behavior; an empty set selects none.
  final Set<String>? librarySourceFilters;
  final bool libraryLandscapeOnly;
  final bool libraryFitScreenResolution;
  final String libraryToneFilter;
  final int? libraryFeedSeed;
  final List<String> librarySeenIds;
  final double libraryHomeScrollOffset;
  final int displayTarget;
  final String? displayTargetId;
  final bool rotationEnabled;
  final bool automationManaged;

  Map<String, Object?> toJson() => {
    'favoriteIds': favoriteIds.toList()..sort(),
    if (bannedWallpaperIds.isNotEmpty)
      'bannedWallpaperIds': bannedWallpaperIds.toList()..sort(),
    'history': history.map((item) => item.toJson()).toList(),
    'desktopWallpaperIds': {
      for (final entry in desktopWallpaperIds.entries)
        '${entry.key}': entry.value,
    },
    'desktopWallpaperIdsByDisplay': desktopWallpaperIdsByDisplay,
    'lockScreenWallpaperId': lockScreenWallpaperId,
    'selectedWallpaperId': selectedWallpaperId,
    if (librarySourceFilters case final filters?)
      'librarySourceFilters': filters.toList()..sort(),
    if (libraryLandscapeOnly) 'libraryLandscapeOnly': true,
    if (libraryFitScreenResolution) 'libraryFitScreenResolution': true,
    if (libraryToneFilter != 'any') 'libraryToneFilter': libraryToneFilter,
    if (libraryFeedSeed != null) 'libraryFeedSeed': libraryFeedSeed,
    if (librarySeenIds.isNotEmpty) 'librarySeenIds': librarySeenIds,
    if (libraryHomeScrollOffset != 0)
      'libraryHomeScrollOffset': libraryHomeScrollOffset,
    'displayTarget': displayTarget,
    'displayTargetId': displayTargetId,
    if (automationManaged)
      'automationManaged': true
    else
      'rotationEnabled': rotationEnabled,
  };
}

@immutable
class PersistedAppSettings {
  const PersistedAppSettings({
    this.launchAtStartup = false,
    this.wifiOnly = false,
    this.cacheLimitGb = 12,
    this.downloadQuality = 'original',
    this.importLandscapeOnly = true,
    this.importMinResolution = 'matchDisplay',
    this.galleryTileSize = 'comfortable',
    this.rotationIntervalSeconds = 30,
    this.automationManaged = false,
    this.rotationFavoritesOnly = false,
    this.rotationShuffle = false,
    this.displayFits = const {},
    this.displayFitsByDisplay = const {},
    this.displayIdAliases = const {},
    this.locale = 'system',
    this.autoCheckUpdates = true,
    this.syncEnabled = false,
    this.syncCategories = const {},
    this.trayMenu = const TrayMenuPreferences(),
  });

  factory PersistedAppSettings.fromJson(Map<String, Object?> json) {
    final fits = json['displayFits'];
    final stableFits = json['displayFitsByDisplay'];
    final categories = json['syncCategories'];
    return PersistedAppSettings(
      launchAtStartup: json['launchAtStartup'] == true,
      automationManaged: json['automationManaged'] == true,
      wifiOnly: json['wifiOnly'] == true,
      cacheLimitGb: _boundedDouble(
        json['cacheLimitGb'],
        fallback: 12,
        minimum: 1,
        maximum: 512,
      ),
      downloadQuality: _normalizeDownloadQuality(json['downloadQuality']),
      importLandscapeOnly: json['importLandscapeOnly'] != false,
      importMinResolution: _normalizeImportMinResolution(
        json['importMinResolution'],
      ),
      galleryTileSize: _normalizeGalleryTileSize(json['galleryTileSize']),
      rotationIntervalSeconds: _boundedInt(
        json['rotationIntervalSeconds'],
        fallback: 30,
        minimum: 5,
        maximum: 86400,
      ),
      rotationFavoritesOnly: json['rotationFavoritesOnly'] == true,
      rotationShuffle: json['rotationShuffle'] == true,
      displayFits: fits is Map
          ? {
              for (final entry in fits.entries)
                if (int.tryParse(entry.key.toString()) case final display?
                    when display > 0)
                  if (entry.value case final String fit when fit.isNotEmpty)
                    display: fit,
            }
          : const {},
      displayFitsByDisplay: stableFits is Map
          ? {
              for (final entry in stableFits.entries)
                if (entry.key case final String displayId
                    when displayId.isNotEmpty)
                  if (entry.value case final String fit when fit.isNotEmpty)
                    displayId: fit,
            }
          : const {},
      displayIdAliases: json['displayIdAliases'] is Map
          ? {
              for (final entry in (json['displayIdAliases'] as Map).entries)
                if (entry.key is String &&
                    entry.value is String &&
                    (entry.key as String).isNotEmpty &&
                    (entry.value as String).isNotEmpty)
                  entry.key as String: entry.value as String,
            }
          : const {},
      locale: _optionalString(json['locale']) ?? 'system',
      autoCheckUpdates: json['autoCheckUpdates'] != false,
      syncEnabled: json['syncEnabled'] == true,
      syncCategories: categories is Map
          ? {
              for (final entry in categories.entries)
                if (entry.value is bool)
                  entry.key.toString(): entry.value as bool,
            }
          : const {},
      trayMenu: TrayMenuPreferences.fromJson(json['trayMenu']),
    );
  }

  final bool launchAtStartup;
  final bool wifiOnly;
  final double cacheLimitGb;
  final String downloadQuality;
  final bool importLandscapeOnly;
  final String importMinResolution;
  final String galleryTileSize;
  final int rotationIntervalSeconds;
  final bool automationManaged;
  final bool rotationFavoritesOnly;
  final bool rotationShuffle;
  final Map<int, String> displayFits;
  final Map<String, String> displayFitsByDisplay;
  final Map<String, String> displayIdAliases;
  final String locale;
  final bool autoCheckUpdates;
  final bool syncEnabled;
  final Map<String, bool> syncCategories;
  final TrayMenuPreferences trayMenu;

  Map<String, Object?> toJson() => {
    'launchAtStartup': launchAtStartup,
    'wifiOnly': wifiOnly,
    'cacheLimitGb': cacheLimitGb,
    'downloadQuality': downloadQuality,
    if (!importLandscapeOnly) 'importLandscapeOnly': false,
    if (importMinResolution != 'matchDisplay')
      'importMinResolution': importMinResolution,
    if (galleryTileSize != 'comfortable') 'galleryTileSize': galleryTileSize,
    if (automationManaged)
      'automationManaged': true
    else ...{
      'rotationIntervalSeconds': rotationIntervalSeconds,
      'rotationFavoritesOnly': rotationFavoritesOnly,
      'rotationShuffle': rotationShuffle,
    },
    'displayFits': {
      for (final entry in displayFits.entries) '${entry.key}': entry.value,
    },
    'displayFitsByDisplay': displayFitsByDisplay,
    'displayIdAliases': displayIdAliases,
    'locale': locale,
    'autoCheckUpdates': autoCheckUpdates,
    'syncEnabled': syncEnabled,
    'syncCategories': syncCategories,
    if (!trayMenu.isDefault) 'trayMenu': trayMenu.toJson(),
  };
}

@immutable
final class TrayMenuPreferences {
  const TrayMenuPreferences({
    this.showCurrentWallpaper = true,
    this.showPlayback = true,
    this.showNextWallpaper = true,
    this.showFavorite = true,
    this.showOpenSource = true,
    this.showWidgets = true,
    this.showPlugins = true,
    this.showQuickNavigation = false,
    this.itemOrder = defaultOrder,
    this.showStatusBar = true,
    this.showStatusBarPlayback = true,
    this.showStatusBarWallpaper = true,
    this.showStatusBarLibrary = true,
    this.showStatusBarSync = true,
    this.showStatusBarWidgets = true,
  });

  static const List<String> defaultOrder = [
    'currentWallpaper',
    'nextWallpaper',
    'playback',
    'favorite',
    'openSource',
    'widgets',
    'plugins',
    'quickNavigation',
  ];

  factory TrayMenuPreferences.fromJson(Object? raw) {
    if (raw is! Map) return const TrayMenuPreferences();
    final map = raw;
    final rawOrder = map['itemOrder'];
    final order = <String>[
      if (rawOrder is List)
        for (final entry in rawOrder)
          if (entry is String && defaultOrder.contains(entry)) entry,
    ];
    for (final key in defaultOrder) {
      if (!order.contains(key)) {
        if (key == 'openSource') {
          final favIdx = order.indexOf('favorite');
          if (favIdx >= 0) {
            order.insert(favIdx + 1, key);
            continue;
          }
        }
        order.add(key);
      }
    }
    return TrayMenuPreferences(
      showCurrentWallpaper: map['showCurrentWallpaper'] != false,
      showPlayback: map['showPlayback'] != false,
      showNextWallpaper: map['showNextWallpaper'] != false,
      showFavorite: map['showFavorite'] != false,
      showOpenSource: map['showOpenSource'] != false,
      showWidgets: map['showWidgets'] != false,
      showPlugins: map['showPlugins'] != false,
      showQuickNavigation: map['showQuickNavigation'] == true,
      itemOrder: List.unmodifiable(order),
      showStatusBar: map['showStatusBar'] != false,
      showStatusBarPlayback: map['showStatusBarPlayback'] != false,
      showStatusBarWallpaper: map['showStatusBarWallpaper'] != false,
      showStatusBarLibrary: map['showStatusBarLibrary'] != false,
      showStatusBarSync: map['showStatusBarSync'] != false,
      showStatusBarWidgets: map['showStatusBarWidgets'] != false,
    );
  }

  final bool showCurrentWallpaper;
  final bool showPlayback;
  final bool showNextWallpaper;
  final bool showFavorite;
  final bool showOpenSource;
  final bool showWidgets;
  final bool showPlugins;
  final bool showQuickNavigation;
  final List<String> itemOrder;
  final bool showStatusBar;
  final bool showStatusBarPlayback;
  final bool showStatusBarWallpaper;
  final bool showStatusBarLibrary;
  final bool showStatusBarSync;
  final bool showStatusBarWidgets;

  bool get isDefault => this == const TrayMenuPreferences();

  TrayMenuPreferences copyWith({
    bool? showCurrentWallpaper,
    bool? showPlayback,
    bool? showNextWallpaper,
    bool? showFavorite,
    bool? showOpenSource,
    bool? showWidgets,
    bool? showPlugins,
    bool? showQuickNavigation,
    List<String>? itemOrder,
    bool? showStatusBar,
    bool? showStatusBarPlayback,
    bool? showStatusBarWallpaper,
    bool? showStatusBarLibrary,
    bool? showStatusBarSync,
    bool? showStatusBarWidgets,
  }) => TrayMenuPreferences(
    showCurrentWallpaper: showCurrentWallpaper ?? this.showCurrentWallpaper,
    showPlayback: showPlayback ?? this.showPlayback,
    showNextWallpaper: showNextWallpaper ?? this.showNextWallpaper,
    showFavorite: showFavorite ?? this.showFavorite,
    showOpenSource: showOpenSource ?? this.showOpenSource,
    showWidgets: showWidgets ?? this.showWidgets,
    showPlugins: showPlugins ?? this.showPlugins,
    showQuickNavigation: showQuickNavigation ?? this.showQuickNavigation,
    itemOrder: itemOrder ?? this.itemOrder,
    showStatusBar: showStatusBar ?? this.showStatusBar,
    showStatusBarPlayback: showStatusBarPlayback ?? this.showStatusBarPlayback,
    showStatusBarWallpaper:
        showStatusBarWallpaper ?? this.showStatusBarWallpaper,
    showStatusBarLibrary: showStatusBarLibrary ?? this.showStatusBarLibrary,
    showStatusBarSync: showStatusBarSync ?? this.showStatusBarSync,
    showStatusBarWidgets: showStatusBarWidgets ?? this.showStatusBarWidgets,
  );

  Map<String, Object?> toJson() => {
    'showCurrentWallpaper': showCurrentWallpaper,
    'showPlayback': showPlayback,
    'showNextWallpaper': showNextWallpaper,
    'showFavorite': showFavorite,
    'showOpenSource': showOpenSource,
    'showWidgets': showWidgets,
    'showPlugins': showPlugins,
    'showQuickNavigation': showQuickNavigation,
    'itemOrder': itemOrder,
    'showStatusBar': showStatusBar,
    'showStatusBarPlayback': showStatusBarPlayback,
    'showStatusBarWallpaper': showStatusBarWallpaper,
    'showStatusBarLibrary': showStatusBarLibrary,
    'showStatusBarSync': showStatusBarSync,
    'showStatusBarWidgets': showStatusBarWidgets,
  };

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    if (other is! TrayMenuPreferences) return false;
    if (showCurrentWallpaper != other.showCurrentWallpaper ||
        showPlayback != other.showPlayback ||
        showNextWallpaper != other.showNextWallpaper ||
        showFavorite != other.showFavorite ||
        showOpenSource != other.showOpenSource ||
        showWidgets != other.showWidgets ||
        showPlugins != other.showPlugins ||
        showQuickNavigation != other.showQuickNavigation ||
        showStatusBar != other.showStatusBar ||
        showStatusBarPlayback != other.showStatusBarPlayback ||
        showStatusBarWallpaper != other.showStatusBarWallpaper ||
        showStatusBarLibrary != other.showStatusBarLibrary ||
        showStatusBarSync != other.showStatusBarSync ||
        showStatusBarWidgets != other.showStatusBarWidgets ||
        itemOrder.length != other.itemOrder.length) {
      return false;
    }
    for (var i = 0; i < itemOrder.length; i++) {
      if (itemOrder[i] != other.itemOrder[i]) return false;
    }
    return true;
  }

  @override
  int get hashCode => Object.hashAll([
    showCurrentWallpaper,
    showPlayback,
    showNextWallpaper,
    showFavorite,
    showOpenSource,
    showWidgets,
    showPlugins,
    showQuickNavigation,
    ...itemOrder,
    showStatusBar,
    showStatusBarPlayback,
    showStatusBarWallpaper,
    showStatusBarLibrary,
    showStatusBarSync,
    showStatusBarWidgets,
  ]);
}

String? _optionalString(Object? value) {
  if (value is! String || value.isEmpty) return null;
  return value;
}

int _positiveOrZeroInt(Object? value, {required int fallback}) {
  return value is int && value >= 0 ? value : fallback;
}

int _boundedInt(
  Object? value, {
  required int fallback,
  required int minimum,
  required int maximum,
}) {
  if (value is! int) return fallback;
  return value.clamp(minimum, maximum);
}

double _boundedDouble(
  Object? value, {
  required double fallback,
  required double minimum,
  required double maximum,
}) {
  if (value is! num) return fallback;
  return value.toDouble().clamp(minimum, maximum);
}

String _normalizeDownloadQuality(Object? value) {
  return switch (_optionalString(value)) {
    'original' || '原图优先' => 'original',
    'balanced' || '平衡' => 'balanced',
    'spaceSaver' || '节省空间' => 'spaceSaver',
    _ => 'original',
  };
}

String _normalizeImportMinResolution(Object? value) {
  return switch (_optionalString(value)) {
    'matchDisplay' || 'fhd' || 'qhd' || 'uhd' || 'any' => value! as String,
    _ => 'matchDisplay',
  };
}

String _normalizeGalleryTileSize(Object? value) {
  return switch (_optionalString(value)) {
    'compact' => 'compact',
    'large' => 'large',
    _ => 'comfortable',
  };
}

List<String> _normalizeSeenIds(Object? value) {
  if (value is! List) return const [];
  final seen = <String>{};
  for (final item in value) {
    if (item is String && item.isNotEmpty) {
      seen.add(item);
    }
  }
  final list = seen.toList(growable: false);
  if (list.length <= 500) return List.unmodifiable(list);
  return List.unmodifiable(list.sublist(list.length - 500));
}

double _finiteDouble(Object? value, {required double fallback}) {
  if (value is! num) return fallback;
  final next = value.toDouble();
  return next.isFinite ? next : fallback;
}
