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
    this.localePreference = 'system',
    this.autoCheckUpdates = true,
  });
  factory SettingsPreferences.fromPersisted(PersistedAppSettings value) =>
      SettingsPreferences(
        launchAtStartup: value.launchAtStartup,
        wifiOnly: value.wifiOnly,
        cacheLimitGb: value.cacheLimitGb,
        downloadQuality: value.downloadQuality,
        localePreference: supportedLocalePreferences.contains(value.locale)
            ? value.locale
            : 'system',
        autoCheckUpdates: value.autoCheckUpdates,
      );
  final bool launchAtStartup, wifiOnly, autoCheckUpdates;
  final double cacheLimitGb;
  final String downloadQuality, localePreference;
  SettingsPreferences copyWith({
    bool? launchAtStartup,
    bool? wifiOnly,
    double? cacheLimitGb,
    String? downloadQuality,
    String? localePreference,
    bool? autoCheckUpdates,
  }) => SettingsPreferences(
    launchAtStartup: launchAtStartup ?? this.launchAtStartup,
    wifiOnly: wifiOnly ?? this.wifiOnly,
    cacheLimitGb: cacheLimitGb ?? this.cacheLimitGb,
    downloadQuality: downloadQuality ?? this.downloadQuality,
    localePreference: localePreference ?? this.localePreference,
    autoCheckUpdates: autoCheckUpdates ?? this.autoCheckUpdates,
  );
}
