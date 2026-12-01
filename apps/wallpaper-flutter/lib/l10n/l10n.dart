import 'package:flutter/widgets.dart';

import 'app_localizations.dart';

export 'app_localizations.dart';

const supportedLocalePreferences = <String>{
  'system',
  'en',
  'zh',
  'zh_Hant',
  'ja',
  'ko',
  'de',
  'fr',
  'es',
  'pt',
  'it',
  'ru',
  'ar',
};

Locale? localeFromPreference(String preference) => switch (preference) {
  'en' => const Locale('en'),
  'zh' => const Locale('zh'),
  'zh_Hant' => const Locale.fromSubtags(languageCode: 'zh', scriptCode: 'Hant'),
  'ja' => const Locale('ja'),
  'ko' => const Locale('ko'),
  'de' => const Locale('de'),
  'fr' => const Locale('fr'),
  'es' => const Locale('es'),
  'pt' => const Locale('pt'),
  'it' => const Locale('it'),
  'ru' => const Locale('ru'),
  'ar' => const Locale('ar'),
  _ => null,
};

Locale resolveSupportedLocale(String? raw) {
  if (raw == null || raw.trim().isEmpty) return const Locale('en');
  final parts = raw.trim().split(RegExp(r'[-_]'));
  final language = parts.first.toLowerCase();
  if (language == 'zh') {
    final lower = parts.skip(1).map((p) => p.toLowerCase()).toSet();
    if (lower.contains('hant') ||
        lower.contains('tw') ||
        lower.contains('hk') ||
        lower.contains('mo')) {
      return const Locale.fromSubtags(languageCode: 'zh', scriptCode: 'Hant');
    }
    return const Locale('zh');
  }
  return switch (language) {
    'en' ||
    'ja' ||
    'ko' ||
    'de' ||
    'fr' ||
    'es' ||
    'pt' ||
    'it' ||
    'ru' ||
    'ar' => Locale(language),
    _ => const Locale('en'),
  };
}

String resolveAppLanguageTag(String? raw) =>
    resolveSupportedLocale(raw).toLanguageTag();

extension AppLocalizationsContext on BuildContext {
  AppLocalizations get l10n =>
      Localizations.of<AppLocalizations>(this, AppLocalizations) ??
      lookupAppLocalizations(
        resolveSupportedLocale(
          Localizations.maybeLocaleOf(this)?.toLanguageTag(),
        ),
      );
}
