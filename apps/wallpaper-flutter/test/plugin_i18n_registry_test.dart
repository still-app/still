import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:still_desktop/models/plugin_catalog_entry.dart';
import 'package:still_desktop/services/installed_plugin_inventory.dart';
import 'package:still_desktop/services/plugin_i18n_registry.dart';

void main() {
  test('PluginI18nRegistry integrates installed plugin i18n bundles across 12 locales + community locales with zh-Hant fallback', () {
    final png = File('../../plugins/image-fit/logo.png').readAsBytesSync();
    final descriptor = <String, Object?>{
      'manifest': {
        'id': 'org.wallpaper.source.bing',
        'name': 'Bing',
        'version': '0.1.2',
        'description': 'English fallback',
        'name_i18n': {'en': 'Bing', 'zh': '必应每日壁纸'},
        'description_i18n': {'en': 'English fallback', 'zh': '中文说明'},
      },
      'logo_data_url': 'data:image/png;base64,${base64Encode(png)}',
      'capabilities': {'list': true},
      'config_schema': {'version': 1, 'fields': <Object?>[]},
      'config_ui_schema': {'card': <Object?>[]},
      'i18n': {
        'en': {
          'name': 'Bing',
          'description': 'Daily curated photography.',
          'fields': {
            'quality': {
              'label': 'Quality',
              'description': 'Image resolution',
              'options': {'uhd': 'UHD (Ultra HD)'},
            },
          },
          'strings': {'status': 'Ready'},
        },
        'zh': {
          'name': '必应每日壁纸',
          'description': '获取必应每日精选摄影。',
          'fields': {
            'quality': {
              'label': '画质',
              'description': '图片分辨率',
              'options': {'uhd': 'UHD 超清'},
            },
          },
          'strings': {'status': '就绪'},
        },
        'zh-Hant': {
          'name': 'Bing 每日桌布',
          'description': '取得 Bing 每日精選攝影。',
          'fields': {
            'quality': {
              'label': '畫質',
              'options': {'uhd': 'UHD 超高畫質'},
            },
          },
        },
        'ja': {'name': 'Bing', 'description': 'Bing の毎日厳選フォト。'},
        'ko': {'name': 'Bing', 'description': 'Bing 오늘의 추천 사진.'},
        'de': {
          'name': 'Bing',
          'description': 'Täglich kuratierte Bing-Fotografien.',
        },
        'fr': {
          'name': 'Bing',
          'description': 'Photographies quotidiennes Bing.',
        },
        'es': {'name': 'Bing', 'description': 'Fotografía diaria de Bing.'},
        'pt': {'name': 'Bing', 'description': 'Fotografia diária do Bing.'},
        'it': {'name': 'Bing', 'description': 'Fotografie giornaliere Bing.'},
        'ru': {'name': 'Bing', 'description': 'Ежедневные фотографии Bing.'},
        'ar': {'name': 'Bing', 'description': 'صور فوتوغرافية يومية من Bing.'},
        'nl': {
          'name': 'Bing Dagelijks',
          'description': 'Dagelijkse Bing-foto.',
        },
      },
    };

    final inventory = InstalledPluginInventory();
    inventory.adopt([descriptor], const []);
    final registry = inventory.i18n;
    const id = 'org.wallpaper.source.bing';

    expect(registry.hasPlugin(id), isTrue);
    expect(registry.localesFor(id).length, 13);

    // zh-TW / zh-HK / zh_Hant normalize cleanly to zh-Hant before zh -> en.
    expect(registry.pluginName(id, 'zh-TW', 'Bing'), 'Bing 每日桌布');
    expect(registry.pluginName(id, 'zh_HK', 'Bing'), 'Bing 每日桌布');
    expect(registry.pluginName(id, 'zh_Hant', 'Bing'), 'Bing 每日桌布');
    expect(registry.pluginName(id, 'zh-CN', 'Bing'), '必应每日壁纸');
    expect(registry.pluginName(id, 'nl-NL', 'Bing'), 'Bing Dagelijks');
    expect(
      registry.pluginDescription(id, 'ar-SA', 'fallback'),
      'صور فوتوغرافية يومية من Bing.',
    );
    expect(
      registry.pluginDescription(id, 'ja-JP', 'fallback'),
      'Bing の毎日厳選フォト。',
    );

    // Field label, description, option label, and strings with progressive fallback.
    expect(registry.fieldLabel(id, 'quality', 'zh-TW', 'Quality'), '畫質');
    expect(
      registry.fieldDescription(id, 'quality', 'zh-TW', 'fallback'),
      '图片分辨率',
    );
    expect(
      registry.optionLabel(id, 'quality', 'uhd', 'zh-HK', 'uhd'),
      'UHD 超高畫質',
    );
    expect(registry.string(id, 'status', 'zh-CN', 'ok'), '就绪');
    expect(registry.string(id, 'status', 'de', 'ok'), 'Ready');
    expect(registry.string(id, 'missing', 'de', 'fallback'), 'fallback');

    // Catalog entry fallback matches the same BCP-47 behavior.
    expect(
      resolveLocalizedPluginText(
        const {'en': 'Local Folders', 'zh': '本地文件夹', 'zh-hant': '本機資料夾'},
        'zh-TW',
        'Local folders',
      ),
      '本機資料夾',
    );
    expect(
      resolveLocalizedPluginText(
        const {'en': 'Local Folders', 'zh': '本地文件夹', 'zh-hant': '本機資料夾'},
        'zh-CN',
        'Local folders',
      ),
      '本地文件夹',
    );
    expect(
      const PluginI18nRegistry.empty().pluginName(id, 'zh', 'Bing'),
      'Bing',
    );
  });
}
