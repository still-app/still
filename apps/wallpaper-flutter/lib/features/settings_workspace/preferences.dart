import 'package:flutter/foundation.dart';

import '../../l10n/l10n.dart';
import '../../models/persisted_app_data.dart';

@immutable
final class SettingsPreferences {
  const SettingsPreferences({
    this.launchAtStartup = false,
    this.wifiOnly = false,
    this.cacheLimitGb = 12,
    this.downloadQuality = 'original',
    this.importLandscapeOnly = true,
    this.importMinResolution = 'matchDisplay',
    this.galleryTileSize = 'comfortable',
    this.localePreference = 'system',
    this.autoCheckUpdates = true,
    this.trayMenu = const TrayMenuPreferences(),
  });
  factory SettingsPreferences.fromPersisted(PersistedAppSettings value) =>
      SettingsPreferences(
        launchAtStartup: value.launchAtStartup,
        wifiOnly: value.wifiOnly,
        cacheLimitGb: value.cacheLimitGb,
        downloadQuality: value.downloadQuality,
        importLandscapeOnly: value.importLandscapeOnly,
        importMinResolution: value.importMinResolution,
        galleryTileSize: value.galleryTileSize,
        localePreference: supportedLocalePreferences.contains(value.locale)
            ? value.locale
            : 'system',
        autoCheckUpdates: value.autoCheckUpdates,
        trayMenu: value.trayMenu,
      );
  final bool launchAtStartup, wifiOnly, importLandscapeOnly, autoCheckUpdates;
  final double cacheLimitGb;
  final String downloadQuality,
      importMinResolution,
      galleryTileSize,
      localePreference;
  final TrayMenuPreferences trayMenu;
  SettingsPreferences copyWith({
    bool? launchAtStartup,
    bool? wifiOnly,
    double? cacheLimitGb,
    String? downloadQuality,
    bool? importLandscapeOnly,
    String? importMinResolution,
    String? galleryTileSize,
    String? localePreference,
    bool? autoCheckUpdates,
    TrayMenuPreferences? trayMenu,
  }) => SettingsPreferences(
    launchAtStartup: launchAtStartup ?? this.launchAtStartup,
    wifiOnly: wifiOnly ?? this.wifiOnly,
    cacheLimitGb: cacheLimitGb ?? this.cacheLimitGb,
    downloadQuality: downloadQuality ?? this.downloadQuality,
    importLandscapeOnly: importLandscapeOnly ?? this.importLandscapeOnly,
    importMinResolution: importMinResolution ?? this.importMinResolution,
    galleryTileSize: galleryTileSize ?? this.galleryTileSize,
    localePreference: localePreference ?? this.localePreference,
    autoCheckUpdates: autoCheckUpdates ?? this.autoCheckUpdates,
    trayMenu: trayMenu ?? this.trayMenu,
  );
}
