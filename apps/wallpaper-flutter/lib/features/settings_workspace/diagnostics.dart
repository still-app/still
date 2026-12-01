import 'dart:io';

import '../../platform/wallpaper_platform.dart';
import '../../services/core_cache_service.dart';

/// Public owner snapshots assembled by the composition, without application state.
final class SettingsDiagnosticsSnapshot {
  const SettingsDiagnosticsSnapshot({
    required this.coreAvailable,
    required this.wallpapers,
    required this.favorites,
    required this.history,
    required this.rules,
    required this.signedIn,
    required this.syncEnabled,
    this.applicationName = 'Still',
    this.applicationVersion = '0.1.0+1',
    this.capabilities,
    this.displays = const [],
    this.libraryWatch,
    this.libraryAvailable,
    this.libraryUnreadable,
    this.libraryLastScanAt,
    this.persistenceError,
    this.platformError,
    this.automationError,
    this.syncError,
  });
  final String applicationName, applicationVersion;
  final bool coreAvailable, signedIn, syncEnabled;
  final int wallpapers, favorites, history, rules;
  final WallpaperPlatformCapabilities? capabilities;
  final List<DisplayDescriptor> displays;
  final String? libraryWatch;
  final int? libraryAvailable, libraryUnreadable;
  final DateTime? libraryLastScanAt;
  final String? persistenceError, platformError, automationError, syncError;

  Map<String, Object?> toJson({
    required String dataMode,
    required CoreCacheUsage cacheUsage,
    required String? cacheError,
    required List<Map<String, Object?>> recentLogs,
  }) => {
    'application': {
      'name': applicationName,
      'version': applicationVersion,
      'dataMode': dataMode,
    },
    'runtime': {
      'operatingSystem': Platform.operatingSystem,
      'operatingSystemVersion': Platform.operatingSystemVersion,
      'locale': Platform.localeName,
      'coreBridgeAvailable': coreAvailable,
    },
    'platform': {
      if (capabilities case final value?) ...{
        'adapter': value.adapter,
        'desktop': value.desktop,
        'lockScreen': value.lockScreen,
        'perDisplay': value.perDisplay,
        'placements': value.placements.map((p) => p.name).toList(),
        'limitation': value.limitation,
      },
      'displays': [
        for (final d in displays)
          {
            'id': d.id,
            'name': d.name,
            'width': d.width,
            'height': d.height,
            'scale': d.scale,
            'primary': d.isPrimary,
          },
      ],
    },
    'data': {
      'wallpapers': wallpapers,
      'favorites': favorites,
      'history': history,
      'rules': rules,
      'cacheBytes': cacheUsage.bytes,
      'cacheFiles': cacheUsage.fileCount,
      'signedIn': signedIn,
      'syncEnabled': syncEnabled,
      'localLibrary': {
        'watch': libraryWatch,
        'available': libraryAvailable,
        'unreadable': libraryUnreadable,
        'lastScanAt': libraryLastScanAt?.toIso8601String(),
      },
    },
    'errors': {
      'persistence': persistenceError,
      'platform': platformError,
      'cache': cacheError,
      'rules': automationError,
      'sync': syncError,
    },
    'recentLogs': recentLogs,
    'privacy': {
      'credentialsIncluded': false,
      'pluginSettingsIncluded': false,
      'wallpaperPathsIncluded': false,
    },
  };
}
