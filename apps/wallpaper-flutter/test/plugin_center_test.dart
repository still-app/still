import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:still_desktop/features/plugins_workspace/entries.dart';
import 'package:still_desktop/features/plugins_workspace/views/plugin_card.dart';
import 'package:still_desktop/models/content_policy.dart';
import 'package:still_desktop/models/image_processor.dart';
import 'package:still_desktop/models/plugin_catalog_entry.dart';
import 'package:still_desktop/models/plugin_ui.dart';
import 'package:still_desktop/models/source_plugin.dart';
import 'package:still_desktop/models/story_translation.dart';
import 'package:still_desktop/services/core_bridge.dart';
import 'package:still_desktop/services/plugin_ui_service.dart';
import 'package:still_desktop/widgets/plugin_ui_page.dart';

import 'plugin_ui_service_test.dart' as fixture;

class _ActionBridge implements CoreBridge {
  int revision = 0;
  Map<String, Object?> config = {'extra': false, 'note': 'saved'};
  final calls = <String>[];
  Completer<Object?>? action;
  @override
  bool get available => true;
  Map<String, Object?> get state =>
      fixture.uiEntry(enabled: true, revision: revision, config: config);
  @override
  Future<Object?> request(
    String operation, [
    Map<String, Object?> arguments = const {},
  ]) {
    final command = arguments['command'] as String;
    calls.add(command);
    if (command == 'catalog')
      return Future.value({
        'plugins': [state],
        'issues': <Object?>[],
      });
    if (command == 'save') {
      config = (arguments['config'] as Map).cast<String, Object?>();
      revision++;
      return Future.value(state);
    }
    if (command == 'invoke') {
      action = Completer<Object?>();
      return action!.future;
    }
    if (command == 'cancel') return Future.value({'cancelled': true});
    throw StateError('Unexpected command: $command');
  }
}

void main() {
  test('installed capabilities and subscribed catalogs share one deduplicated searchable identity', () {
    final entries = collectPluginCenterEntries(
      sources: [
        SourcePlugin(
          id: 'community.source',
          name: 'A source',
          description: 'Mountain photographs',
          version: '1.0.0',
          logoBytes: Uint8List(0),
          settings: const [],
          localFolders: false,
        ),
      ],
      processors: const [
        ImageProcessorPlugin(
          id: 'community.processor',
          name: 'B image adapter',
          version: '1.0.0',
          options: [],
        ),
      ],
      policies: const [
        ContentPolicyPlugin(
          id: 'community.policy',
          name: 'C policy',
          description: 'Gallery balance',
          version: '1.0.0',
          scopes: ['gallery'],
          controls: [],
        ),
      ],
      texts: const [
        StoryTranslationPlugin(
          id: 'community.text',
          name: 'D text capability',
          version: '1.0.0',
          configuration: StoryTranslationConfiguration(),
          enabled: false,
          hasSecret: false,
        ),
      ],
      nativeUi: [
        PluginUiEntry.fromJson(fixture.uiEntry(pluginId: 'community.utility')),
      ],
      catalog: const [
        PluginCatalogEntry(
          id: 'community.source',
          name: 'Source update',
          version: '1.1.0',
          kind: 'source',
          files: {},
        ),
        PluginCatalogEntry(
          id: 'community.available',
          name: 'F downloadable',
          version: '1.0.0',
          kind: 'utility',
          files: {},
          channel: 'https://example.test/catalog.json',
        ),
      ],
    );
    expect(entries.length, 6);
    expect(entries.where((p) => p.installed).length, 5);
    final source = entries.singleWhere((p) => p.id == 'community.source');
    expect(source.name, 'A source');
    expect(source.version, '1.0.0');
    expect(source.catalog!.version, '1.1.0');
    expect(
      entries.where((p) => p.matches('mountain')).single.id,
      'community.source',
    );
    expect(
      entries.where((p) => p.matches('downloadable')).single.installed,
      false,
    );
    expect(
      entries.where((p) => p.matches('community.text')).single.installed,
      true,
    );
  });
  test(
    'core plugins stay hidden and optional enhancements remain equal cards',
    () {
      final pngBytes = File('../../plugins/image-fit/logo.png')
          .readAsBytesSync();
      final logoUrl = 'data:image/png;base64,${base64Encode(pngBytes)}';
      final validHash = 'a' * 64;
      final catalogWidget = PluginCatalogEntry.fromJson({
        'id': 'org.wallpaper.widget.widget-quote',
        'version': '0.1.0',
        'name': 'Daily Quote Widget',
        'description': 'Curated quotes on your desktop.',
        'name_i18n': {'en': 'Daily Quote Widget', 'zh': '每日箴言小组件'},
        'description_i18n': {
          'en': 'Curated quotes on your desktop.',
          'zh': '在桌面呈现精选语录。',
        },
        'kind': 'widget',
        'builtin': false,
        'logo_data_url': logoUrl,
        'files': {
          'plugin.toml': validHash,
          'plugin.wasm': validHash,
          'logo.png': validHash,
          'README.md': validHash,
        },
      }, channel: 'https://example.test/catalog.json');
      final builtinCatalog = PluginCatalogEntry.fromJson({
        'id': 'org.wallpaper.source.local-folders',
        'version': '0.1.1',
        'name': 'Local folders',
        'description': 'Local folder wallpapers.',
        'name_i18n': {'en': 'Local Folders', 'zh': '本地文件夹'},
        'description_i18n': {
          'en': 'Local folder wallpapers.',
          'zh': '索引本地图片目录。',
        },
        'kind': 'source',
        'builtin': true,
        'logo_data_url': logoUrl,
        'files': {
          'plugin.toml': validHash,
          'plugin.wasm': validHash,
          'logo.png': validHash,
          'README.md': validHash,
        },
      });
      const builtinProcessor = ImageProcessorPlugin(
        id: 'org.wallpaper.processor.image-fit',
        name: 'Still Image Fit',
        version: '0.1.3',
        builtin: true,
        options: [],
      );
      const superResProcessor = ImageProcessorPlugin(
        id: 'org.wallpaper.processor.super-resolution',
        name: 'Still Super Resolution',
        version: '0.2.0',
        builtin: false,
        options: [],
      );
      expect(catalogWidget.kind, 'widget');
      expect(catalogWidget.localizedName('zh'), '每日箴言小组件');
      expect(catalogWidget.localizedName('zh-CN'), '每日箴言小组件');
      expect(catalogWidget.localizedName('fr'), 'Daily Quote Widget');
      expect(catalogWidget.localizedDescription('zh'), '在桌面呈现精选语录。');
      expect(catalogWidget.logoBytes, isNotNull);

      final visible = collectPluginCenterEntries(
        processors: [builtinProcessor, superResProcessor],
        catalog: [catalogWidget, builtinCatalog],
      );
      expect(visible.length, 2);
      expect(visible.where((e) => e.builtin), isEmpty);
      expect(
        visible.singleWhere((e) => e.id == superResProcessor.id).canUninstall,
        isTrue,
      );
      expect(
        visible.where((e) => e.builtin).every((e) => !e.canUninstall),
        isTrue,
      );
      final quote = visible.singleWhere(
        (e) => e.id == 'org.wallpaper.widget.widget-quote',
      );
      expect(quote.installed, isFalse);
      expect(quote.logo, isNotNull);
      expect(quote.description, 'Curated quotes on your desktop.');
      expect(quote.localizedName('zh'), '每日箴言小组件');
      expect(quote.localizedDescription('zh'), '在桌面呈现精选语录。');
      expect(quote.matches('箴言'), isTrue);
      expect(quote.matches('curated'), isTrue);

      final withBuiltin = collectPluginCenterEntries(
        processors: [builtinProcessor, superResProcessor],
        catalog: [catalogWidget, builtinCatalog],
        includeBuiltin: true,
      );
      expect(withBuiltin.length, 4);
      expect(withBuiltin.where((e) => e.builtin).length, 2);
    },
  );
  testWidgets(
    'a sticky-note square plugin card displays pre-install icon, localized text, and triggers open callback',
    (tester) async {
      tester.view.physicalSize = const Size(360, 1000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      var opened = false;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Center(
              child: SizedBox.square(
                dimension: 220,
                child: StatefulBuilder(
                  builder: (context, setLocal) => PluginCenterCard(
                    id: 'community.plugin',
                    name: 'A long plugin title on a small screen',
                    description:
                        'Short editorial description for the sticky note card.',
                    version: '1.0.0',
                    categoryLabel: 'Source',
                    statusLabel: 'Installed',
                    installed: true,
                    selected: opened,
                    onOpen: () => setLocal(() => opened = true),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      final card = find.byKey(const ValueKey('plugin-card-community.plugin'));
      final size = tester.getSize(card);
      expect(size.width, closeTo(size.height, 0.1));
      expect(
        find.text('A long plugin title on a small screen'),
        findsOneWidget,
      );
      expect(
        find.text('Short editorial description for the sticky note card.'),
        findsOneWidget,
      );
      await tester.tap(
        find.byKey(const ValueKey('open-plugin-community.plugin')),
      );
      await tester.pumpAndSettle();
      expect(opened, isTrue);
      tester.view.physicalSize = const Size(720, 2000);
      tester.view.devicePixelRatio = 2;
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    },
  );
  testWidgets(
    'disabled native capability can edit configuration inside its plugin card',
    (tester) async {
      final bridge = fixture.UiBridge();
      final service = PluginUiService(bridge);
      addTearDown(service.dispose);
      await service.load();
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: PluginUiPage(
                service: service,
                pluginId: 'community.utility',
                pageId: 'settings',
                embedded: true,
                configuration: true,
                showTitle: false,
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      expect(service.entry('community.utility')!.enabled, false);
      expect(find.byType(TextField), findsWidgets);
      expect(find.text('Enable plugin'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );
  testWidgets(
    'hidden retained configuration closes its action view without discarding the draft',
    (tester) async {
      final bridge = _ActionBridge();
      final service = PluginUiService(bridge);
      addTearDown(service.dispose);
      await service.load();
      var visible = true;
      late StateSetter update;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: StatefulBuilder(
                builder: (context, setLocal) {
                  update = setLocal;
                  return Visibility(
                    visible: visible,
                    maintainState: true,
                    child: PluginUiPage(
                      service: service,
                      pluginId: 'community.utility',
                      pageId: 'settings',
                      embedded: true,
                      configuration: true,
                      showTitle: false,
                    ),
                  );
                },
              ),
            ),
          ),
        ),
      );
      service.updateField('community.utility', 'note', 'keep draft');
      await tester.pump();
      final invoking = service.invoke('community.utility', 'make');
      await tester.pump();
      expect(
        bridge.action,
        isNotNull,
        reason: '${bridge.calls}; ${service.errors}; ${service.messages}',
      );
      update(() => visible = false);
      await tester.pump();
      await tester.pump();
      expect(bridge.calls, contains('cancel'));
      expect(service.draft('community.utility')['note'], 'keep draft');
      bridge.action!.complete(bridge.state);
      await invoking;
      await tester.pump(const Duration(milliseconds: 80));
      update(() => visible = true);
      await tester.pump();
      expect(find.byType(TextField), findsWidgets);
      expect(tester.takeException(), isNull);
    },
  );
}
