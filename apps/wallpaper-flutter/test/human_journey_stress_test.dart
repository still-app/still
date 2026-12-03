import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:still_desktop/l10n/l10n.dart';
import 'package:still_desktop/models/plugin_catalog_entry.dart';

import 'support/human_journey_stress_runner.dart';

void main() {
  testWidgets(
    'human journey stress test (zh/en): navigation pages render cleanly across dark/light and HiDPI without RenderFlex overflow',
    (tester) async {
      await runHumanJourneyScenarios(tester, const [
        ('zh', Size(1280, 720), 1.0, Brightness.light),
        ('zh', Size(800, 600), 1.0, Brightness.dark),
        ('en', Size(1440, 900), 1.5, Brightness.dark),
      ]);
      expect(
        AppLocalizations.supportedLocales.length,
        greaterThanOrEqualTo(12),
      );
    },
  );

  test('remote plugin catalog entries missing icons/i18n inherit bundled metadata cleanly', () {
    const dummyHash =
        '0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef';
    const files = {
      'plugin.toml': dummyHash,
      'plugin.wasm': dummyHash,
      'logo.png': dummyHash,
      'README.md': dummyHash,
    };
    const remoteLegacy = PluginCatalogEntry(
      id: 'org.wallpaper.source.bing',
      name: 'Bing',
      version: '0.1.2',
      kind: 'source',
      files: files,
      channel: 'https://raw.githubusercontent.com/example/catalog.json',
    );
    const localBundled = PluginCatalogEntry(
      id: 'org.wallpaper.source.bing',
      name: 'Bing',
      version: '0.1.1',
      kind: 'source',
      files: files,
      description: 'Daily Bing photography',
      nameI18n: {'zh': '必应每日壁纸', 'en': 'Bing Daily'},
      descriptionI18n: {'zh': '获取必应每日精选摄影。'},
      logoDataUrl: 'data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==',
    );
    final merged = remoteLegacy.withFallbackPresentation(localBundled);
    expect(merged.channel, remoteLegacy.channel);
    expect(merged.version, '0.1.2');
    expect(merged.localizedName('zh'), '必应每日壁纸');
    expect(merged.localizedDescription('zh'), '获取必应每日精选摄影。');
    expect(merged.logoDataUrl, localBundled.logoDataUrl);
    expect(merged.logoBytes, isNotNull);
  });
}
