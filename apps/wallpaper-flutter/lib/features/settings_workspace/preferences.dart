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
      );
  final bool launchAtStartup, wifiOnly;
  final double cacheLimitGb;
  final String downloadQuality, localePreference;
  SettingsPreferences copyWith({
    bool? launchAtStartup,
    bool? wifiOnly,
    double? cacheLimitGb,
    String? downloadQuality,
    String? localePreference,
  }) => SettingsPreferences(
    launchAtStartup: launchAtStartup ?? this.launchAtStartup,
    wifiOnly: wifiOnly ?? this.wifiOnly,
    cacheLimitGb: cacheLimitGb ?? this.cacheLimitGb,
    downloadQuality: downloadQuality ?? this.downloadQuality,
    localePreference: localePreference ?? this.localePreference,
  );
}
