import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:still_desktop/features/library_workspace/presentation/slots.dart';
import 'package:still_desktop/features/library_workspace/views/wallpaper_detail_card.dart';
import 'package:still_desktop/features/story_translation/story_body.dart';
import 'package:still_desktop/l10n/app_localizations.dart';
import 'package:still_desktop/models/wallpaper_asset.dart';
import 'package:still_desktop/models/wallpaper_story.dart';
import 'package:still_desktop/services/story_translation_service.dart';

import 'support/library_presentation_fixture.dart';
import 'support/ui_test_core.dart';

class Translator extends MemoryCoreBridge {
  bool failNext = false;
  final translated = <String>[];
  @override
  bool get available => true;
  @override
  Future<Object?> request(
    String operation, [
    Map<String, Object?> args = const {},
  ]) async {
    if (operation != 'story_translation') return super.request(operation, args);
    if (args['command'] == 'list')
      return {
        'active_plugin_id': 'community.translator',
        'plugins': [
          {
            'descriptor': {
              'manifest': {
                'id': 'community.translator',
                'name': 'Example translator',
                'version': '1.0.0',
              },
            },
            'config': {
              'execution': 'local_service',
              'endpoint': 'http://127.0.0.1:1234/v1',
              'model': 'example',
            },
            'enabled': true,
            'has_secret': false,
          },
        ],
      };
    if (args['command'] == 'cancel') return null;
    translated.add(args['text'] as String);
    if (failNext) {
      failNext = false;
      throw StateError('Translation fixture failure');
    }
    return {
      'original': args['text'],
      'translated': '译文：${args['text']}',
      'target_language': args['target_language'],
      'plugin_id': 'community.translator',
      'execution': 'local_service',
      'cache_hit': false,
    };
  }
}

WallpaperAsset photo(String id, String prose) => WallpaperAsset(
  id: id,
  title: id,
  assetPath: id == 'second'
      ? 'test/fixtures/images/alpine-stillness.png'
      : 'test/fixtures/images/iceland-coast.png',
  sourceUri: 'https://example.com/$id',
  source: const WallpaperSource('community.source', 'Example'),
  sourceDetail: '',
  width: 1920,
  height: 1080,
  fileSize: '',
  author: '',
  license: '',
  palette: const [],
  description: '$prose (© Photographer)',
);

Future<
  ({
    LibraryPresentationFixture library,
    StoryTranslationService translation,
    Translator bridge,
  })
>
mountStory(WidgetTester tester, {Translator? backend}) async {
  final bridge = backend ?? Translator();
  final library = (await tester.runAsync(
    () => LibraryPresentationFixture.create(
      core: bridge,
      assets: [
        photo('first', 'A coastal chapel'),
        photo('second', 'A quiet mountain'),
      ],
    ),
  ))!;
  final translation = StoryTranslationService(bridge);
  await translation.load();
  // Composition binds selection and language; the body only renders the service.
  void bindStory() {
    final asset = library.controller.view.selected;
    translation.setStory(
      text: asset == null ? '' : WallpaperStory.fromAsset(asset).body,
      targetLanguage: 'zh',
    );
  }

  library.controller.addListener(bindStory);
  addTearDown(() {
    library.controller.removeListener(bindStory);
    translation.dispose();
  });
  library.controller.select('first');
  await tester.pumpWidget(
    MaterialApp(
      locale: const Locale('zh'),
      localizationsDelegates: const [
        AppLocalizations.delegate,
        ...GlobalMaterialLocalizations.delegates,
      ],
      supportedLocales: AppLocalizations.supportedLocales,
      home: Scaffold(
        body: SizedBox(
          height: 500,
          child: WallpaperDetailCard(
            controller: library.controller,
            actions: library.actions,
            preview: library.preview,
            slots: LibraryPresentationSlots(
              storyBody: (context, asset, original) => StoryTranslationBody(
                service: translation,
                asset: asset,
                originalFallback: original,
              ),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pump();
  return (library: library, translation: translation, bridge: bridge);
}

void main() {
  testWidgets(
    'selected story translates through the dock slot and retains source credits',
    (tester) async {
      final fixture = await mountStory(tester);
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pumpAndSettle();
      expect(fixture.translation.error, isNull);
      expect(fixture.bridge.translated, ['A coastal chapel']);
      expect(find.text('译文：A coastal chapel'), findsOneWidget);
      expect(find.text('© Photographer'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('story-toggle-original')));
      await tester.pump();
      expect(find.text('A coastal chapel'), findsOneWidget);
      fixture.library.controller.select('second');
      await tester.pump();
      expect(find.text('译文：A coastal chapel'), findsNothing);
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pumpAndSettle();
      expect(find.text('译文：A quiet mountain'), findsOneWidget);
      expect(fixture.bridge.translated, [
        'A coastal chapel',
        'A quiet mountain',
      ]);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'translation progress, fallback and retry remain in the contribution',
    (tester) async {
      final fixture = await mountStory(
        tester,
        backend: Translator()..failNext = true,
      );
      expect(find.text('正在翻译…'), findsOneWidget);
      expect(find.text('A coastal chapel'), findsOneWidget);
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pumpAndSettle();
      expect(fixture.translation.error, isNotNull);
      expect(
        find.byKey(const ValueKey('story-translation-retry')),
        findsOneWidget,
      );
      expect(find.text('A coastal chapel'), findsOneWidget);
      expect(find.text('© Photographer'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('story-translation-retry')));
      await tester.pumpAndSettle();
      expect(find.text('译文：A coastal chapel'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('story-translation-retry')),
        findsNothing,
      );
    },
  );

  testWidgets(
    'disabled or mismatched body falls back without scheduling work',
    (tester) async {
      final backend = Translator();
      final translation = StoryTranslationService(backend);
      addTearDown(translation.dispose);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: StoryTranslationBody(
              service: translation,
              asset: photo('first', 'A coastal chapel'),
              originalFallback: const Text('The original fallback'),
            ),
          ),
        ),
      );
      expect(find.text('The original fallback'), findsOneWidget);
      translation.activePluginId = 'any.text.processor';
      translation.original = 'An unrelated selected story';
      translation.notifyListeners();
      await tester.pump();
      expect(find.text('The original fallback'), findsOneWidget);
      await tester.pump(const Duration(milliseconds: 500));
      expect(backend.translated, isEmpty);
    },
  );
}
