import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:still_desktop/features/widgets_workspace/controller.dart';
import 'package:still_desktop/features/widgets_workspace/views/widget_content_settings.dart';
import 'package:still_desktop/l10n/l10n.dart';
import 'package:still_desktop/services/core_bridge.dart';
import 'package:still_desktop/services/desktop_widget_surface.dart';
import 'package:still_desktop/services/story_translation_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'new source and inspector messages resolve in all 12 supported locales',
    () {
      for (final locale in const [
        Locale('en'),
        Locale('zh'),
        Locale.fromSubtags(languageCode: 'zh', scriptCode: 'Hant'),
        Locale('ja'),
        Locale('ko'),
        Locale('de'),
        Locale('fr'),
        Locale('es'),
        Locale('pt'),
        Locale('it'),
        Locale('ru'),
        Locale('ar'),
      ]) {
        final l10n = lookupAppLocalizations(locale);
        expect(l10n.widgetTabContent, isNotEmpty);
        expect(l10n.widgetTabAppearance, isNotEmpty);
        expect(l10n.widgetTabPlacement, isNotEmpty);
        expect(l10n.widgetTextEntryCount(7), contains('7'));
        expect(
          l10n.widgetTextFormatGuide(7, 12),
          allOf(contains('7'), contains('12')),
        );
        if (locale.languageCode != 'en')
          expect(l10n.widgetTextAddRemote, isNot('Add subscription'));
      }
    },
  );
  const channel = MethodChannel('com.still.app/window');
  String? selectedPath;
  MethodCall? pickerCall;
  setUp(() {
    selectedPath = null;
    pickerCall = null;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          pickerCall = call;
          return selectedPath;
        });
  });
  tearDown(
    () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null),
  );

  testWidgets(
    'add multiple public subscriptions and edit their format and interval',
    (tester) async {
      final fixture = await _mount(tester);
      await tester.tap(find.byKey(const ValueKey('text-source-add-quotes')));
      await _pump(tester);
      await tester.enterText(
        find.byKey(const ValueKey('text-source-name')),
        'Daily feed',
      );
      await tester.enterText(
        find.byKey(const ValueKey('text-source-url')),
        'https://user:password@example.org/rss',
      );
      await tester.tap(find.byKey(const ValueKey('text-source-save')));
      await _pump(tester);
      expect(fixture.core.commits, 0);
      expect(find.byType(Dialog), findsOneWidget);
      await tester.enterText(
        find.byKey(const ValueKey('text-source-url')),
        'https://example.org/rss',
      );
      await tester.enterText(
        find.byKey(const ValueKey('text-source-seconds')),
        '900',
      );
      await tester.tap(find.byKey(const ValueKey('text-source-save')));
      await _pump(tester);
      expect(find.byType(Dialog), findsNothing);
      final first =
          fixture.controller.instances.single.textSources['quotes']!.single;
      expect(first.refreshSeconds, 900);
      expect(first.url, 'https://example.org/rss');

      await tester.tap(find.byKey(ValueKey('text-source-edit-${first.id}')));
      await _pump(tester);
      await tester.enterText(
        find.byKey(const ValueKey('text-source-name')),
        'My JSON feed',
      );
      await tester.tap(find.byKey(const ValueKey('text-source-format')));
      await _pump(tester);
      await tester.tap(find.text('JSON').last);
      await _pump(tester);
      await tester.enterText(
        find.byKey(const ValueKey('text-source-url')),
        'https://example.org/quotes.json',
      );
      await tester.enterText(
        find.byKey(const ValueKey('text-source-seconds')),
        '7200',
      );
      await tester.tap(find.byKey(const ValueKey('text-source-save')));
      await _pump(tester);
      final edited =
          fixture.controller.instances.single.textSources['quotes']!.single;
      expect(edited.id, first.id);
      expect(edited.format, 'json');
      expect(edited.refreshSeconds, 7200);
      await tester.tap(find.byKey(const ValueKey('text-source-add-quotes')));
      await _pump(tester);
      await tester.enterText(
        find.byKey(const ValueKey('text-source-name')),
        'Second feed',
      );
      await tester.enterText(
        find.byKey(const ValueKey('text-source-url')),
        'https://example.org/second.atom',
      );
      await tester.tap(find.byKey(const ValueKey('text-source-save')));
      await _pump(tester);
      expect(
        fixture.controller.instances.single.textSources['quotes']!.length,
        2,
      );
      expect(
        fixture.controller.instances.single.textSources['quotes']!
            .map((s) => s.id)
            .toSet()
            .length,
        2,
      );
    },
  );

  testWidgets(
    'file picker imports normalized entries, then rename and delete retain no path',
    (tester) async {
      final fixture = await _mount(tester);
      await tester.tap(find.byKey(const ValueKey('text-source-import-quotes')));
      await _pump(tester);
      expect(fixture.core.importArguments, isNull);
      expect(fixture.controller.instances.single.textSources, isEmpty);
      selectedPath = r'C:\private\quotes\my-quotes.json';
      await tester.tap(find.byKey(const ValueKey('text-source-import-quotes')));
      await _pump(tester);
      expect(pickerCall!.method, 'pickFile');
      expect(
        (pickerCall!.arguments as Map)['extensions'],
        containsAll(['txt', 'md', 'json', 'rss', 'atom', 'xml']),
      );
      expect(fixture.core.importArguments!['path'], selectedPath);
      var source =
          fixture.controller.instances.single.textSources['quotes']!.single;
      expect(source.label, 'my-quotes.json');
      expect(source.entries.length, 2);
      expect(jsonEncode(fixture.core.instance), isNot(contains('private')));
      expect(find.text('Entries: 2'), findsOneWidget);
      await tester.tap(find.byKey(ValueKey('text-source-edit-${source.id}')));
      await _pump(tester);
      expect(find.byKey(const ValueKey('text-source-url')), findsNothing);
      await tester.enterText(
        find.byKey(const ValueKey('text-source-name')),
        'My notebook',
      );
      await tester.tap(find.byKey(const ValueKey('text-source-save')));
      await _pump(tester);
      source =
          fixture.controller.instances.single.textSources['quotes']!.single;
      expect(source.label, 'My notebook');
      expect(source.entries.length, 2);
      await tester.tap(find.byKey(ValueKey('text-source-delete-${source.id}')));
      await _pump(tester);
      expect(
        fixture.controller.instances.single.textSources['quotes'],
        isEmpty,
      );
    },
  );

  testWidgets(
    'failed saves retain the form and retry; import and delete errors are real',
    (tester) async {
      final fixture = await _mount(tester);
      await tester.tap(find.byKey(const ValueKey('text-source-add-quotes')));
      await _pump(tester);
      await tester.enterText(
        find.byKey(const ValueKey('text-source-name')),
        'Retry feed',
      );
      await tester.enterText(
        find.byKey(const ValueKey('text-source-url')),
        'https://example.org/rss',
      );
      fixture.core.rejectWrites = true;
      await tester.tap(find.byKey(const ValueKey('text-source-save')));
      await _pump(tester);
      expect(
        find.byKey(const ValueKey('text-source-dialog-error')),
        findsOneWidget,
      );
      expect(find.byType(Dialog), findsOneWidget);
      expect(fixture.controller.instances.single.textSources, isEmpty);
      fixture.core.rejectWrites = false;
      await tester.tap(find.byKey(const ValueKey('text-source-save')));
      await _pump(tester);
      expect(find.byType(Dialog), findsNothing);
      final source =
          fixture.controller.instances.single.textSources['quotes']!.single;
      fixture.core.rejectWrites = true;
      await tester.tap(find.byKey(ValueKey('text-source-delete-${source.id}')));
      await _pump(tester);
      expect(find.byKey(const ValueKey('text-source-error')), findsOneWidget);
      expect(
        fixture.controller.instances.single.textSources['quotes']!.length,
        1,
      );
      fixture.core.rejectWrites = false;
      fixture.core.rejectImport = true;
      selectedPath = r'C:\private\broken.txt';
      await tester.ensureVisible(
        find.byKey(const ValueKey('text-source-import-quotes')),
      );
      await tester.tap(find.byKey(const ValueKey('text-source-import-quotes')));
      await _pump(tester);
      expect(find.textContaining('private'), findsNothing);
      expect(find.textContaining('broken.txt'), findsOneWidget);
      expect(
        fixture.controller.instances.single.textSources['quotes']!.length,
        1,
      );
      fixture.core.rejectImport = false;
      selectedPath = r'C:\private\restored.xml';
      await tester.tap(find.byKey(const ValueKey('text-source-import-quotes')));
      await _pump(tester);
      expect(fixture.core.importArguments!['format'], 'rss');
      expect(
        fixture.controller.instances.single.textSources['quotes']!.length,
        2,
      );
      expect(find.byKey(const ValueKey('text-source-error')), findsNothing);
    },
  );

  testWidgets(
    'stale cached entries and update failure are both visible and refresh recovers',
    (tester) async {
      final core = _TextCore()
        ..seedRemote()
        ..stale = true;
      final fixture = await _mount(tester, core: core);
      expect(find.text('Entries: 3'), findsOneWidget);
      expect(find.textContaining('Showing saved entries'), findsOneWidget);
      expect(find.textContaining('fixture offline'), findsOneWidget);
      core.stale = false;
      await tester.tap(find.widgetWithText(TextButton, 'Refresh'));
      await _pump(tester);
      expect(find.text('Entries: 3'), findsOneWidget);
      expect(find.textContaining('fixture offline'), findsNothing);
      expect(
        fixture.controller.instances.single.textSources['quotes']!.single.label,
        'Saved feed',
      );
    },
  );

  testWidgets(
    'content fields preserve decimals and obscure secrets; inactive slots keep data',
    (tester) async {
      final core = _TextCore()..seedRemote();
      final fixture = await _mount(tester, core: core);
      final numeric = find.byKey(const ValueKey('cfg-quote-one-ratio'));
      await tester.enterText(numeric, '1.25');
      await _pump(tester);
      expect(
        (core.instance['config'] as Map)['ratio'],
        1.25,
        reason:
            'commits=${core.commits}; error=${fixture.controller.error}; busy=${fixture.controller.busy}',
      );
      expect(
        tester
            .widget<TextField>(
              find.descendant(of: numeric, matching: find.byType(TextField)),
            )
            .controller!
            .text,
        '1.25',
      );
      final secret = find.descendant(
        of: find.byKey(const ValueKey('cfg-quote-one-api_key')),
        matching: find.byType(TextField),
      );
      expect(tester.widget<TextField>(secret).obscureText, isTrue);
      await tester.tap(find.byKey(const ValueKey('binding-quote-one-none')));
      await _pump(tester);
      await tester.tap(find.text('Current desktop wallpaper').last);
      await _pump(tester);
      expect(fixture.controller.instances.single.binding, 'current_wallpaper');
      await fixture.controller.editInstance(
        'quote-one',
        (current) => current.copyWith(
          config: {...current.config, 'collection': 'curated'},
        ),
      );
      await _pump(tester);
      expect(
        find.byKey(const ValueKey('text-source-add-quotes')),
        findsNothing,
      );
      expect(
        fixture.controller.instances.single.textSources['quotes'],
        hasLength(1),
      );
      await fixture.controller.editInstance(
        'quote-one',
        (current) =>
            current.copyWith(config: {...current.config, 'collection': 'all'}),
      );
      await _pump(tester);
      expect(
        find.byKey(const ValueKey('text-source-add-quotes')),
        findsOneWidget,
      );
    },
  );

  testWidgets('source dialog remains usable at narrow width and large text', (
    tester,
  ) async {
    await _mount(tester, narrow: true);
    await tester.ensureVisible(
      find.byKey(const ValueKey('text-source-add-quotes')),
    );
    await tester.tap(find.byKey(const ValueKey('text-source-add-quotes')));
    await _pump(tester);
    expect(find.byType(Dialog), findsOneWidget);
    await tester.ensureVisible(
      find.byKey(const ValueKey('text-source-seconds')),
    );
    await tester.enterText(
      find.byKey(const ValueKey('text-source-seconds')),
      '20',
    );
    await tester.ensureVisible(find.byKey(const ValueKey('text-source-save')));
    await tester.tap(find.byKey(const ValueKey('text-source-save')));
    await _pump(tester);
    expect(find.text('Enter a whole number from 60 to 86400.'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.ensureVisible(find.text('Cancel'));
    await tester.tap(find.text('Cancel'));
    await _pump(tester);
  });
}

Future<void> _pump(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 250));
  await tester.pump();
}

Future<_Fixture> _mount(
  WidgetTester tester, {
  _TextCore? core,
  bool narrow = false,
}) async {
  core ??= _TextCore();
  tester.view.physicalSize = narrow
      ? const Size(390, 844)
      : const Size(1200, 1000);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  final locale = ValueNotifier<Locale?>(const Locale('en'));
  final translation = StoryTranslationService(core);
  var next = 0;
  final controller = WidgetsWorkspaceController(
    bridge: core,
    surface: _NoSurface(),
    locale: locale,
    selectedAsset: () => null,
    currentDesktopAsset: () => null,
    translation: translation,
    newId: () => 'source_${++next}',
  );
  addTearDown(locale.dispose);
  addTearDown(translation.dispose);
  addTearDown(controller.dispose);
  await controller.initialize();
  await tester.pumpWidget(
    MaterialApp(
      locale: const Locale('en'),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: MediaQuery(
        data: MediaQueryData(
          size: narrow ? const Size(390, 844) : const Size(1200, 1000),
          textScaler: TextScaler.linear(narrow ? 2 : 1),
        ),
        child: Scaffold(
          body: SingleChildScrollView(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: ListenableBuilder(
                listenable: controller,
                builder: (context, _) => WidgetContentSettings(
                  controller: controller,
                  instance: controller.instances.single,
                  plugin: controller.plugins.single,
                ),
              ),
            ),
          ),
        ),
      ),
    ),
  );
  await _pump(tester);
  return _Fixture(core, controller);
}

class _Fixture {
  const _Fixture(this.core, this.controller);
  final _TextCore core;
  final WidgetsWorkspaceController controller;
}

class _TextCore implements CoreBridge {
  final instance = <String, Object?>{
    'id': 'quote-one',
    'plugin_id': 'thirdparty.text-widget',
    'name': 'Text',
    'enabled': true,
    'binding': 'none',
    'surface': 'in_app',
    'config': {
      'collection': 'all',
      'ratio': 1.5,
      'api_key': 'credential-reference',
    },
    'text_sources': <String, Object?>{},
  };
  int commits = 0;
  bool rejectWrites = false, rejectImport = false, stale = false;
  Map<String, Object?>? importArguments;
  void seedRemote() {
    instance['text_sources'] = {
      'quotes': [
        {
          'type': 'remote',
          'id': 'seed',
          'label': 'Saved feed',
          'url': 'https://example.org/rss',
          'format': 'rss',
          'refresh_seconds': 3600,
        },
      ],
    };
  }

  @override
  bool get available => true;
  @override
  Future<Object?> request(
    String operation, [
    Map<String, Object?> arguments = const {},
  ]) async {
    if (operation != 'widgets') return null;
    switch (arguments['command']) {
      case 'list':
        return {
          'plugins': [
            {
              'enabled': true,
              'enabled_configured': true,
              'descriptor': {
                'manifest': {
                  'id': 'thirdparty.text-widget',
                  'name': 'Text widget',
                  'version': '1.0.0',
                },
                'config_schema': {
                  'fields': [
                    {
                      'key': 'collection',
                      'label': 'Collection',
                      'type': 'select',
                      'options': [
                        {'value': 'all', 'label': 'All'},
                        {'value': 'curated', 'label': 'Curated'},
                      ],
                    },
                    {
                      'key': 'ratio',
                      'label': 'Ratio',
                      'type': 'number',
                      'default': 1.5,
                    },
                    {
                      'key': 'api_key',
                      'label': 'Credential',
                      'type': 'secret_reference',
                    },
                  ],
                },
                'widget': {
                  'supported_bindings': ['none', 'current_wallpaper'],
                  'supported_surfaces': ['in_app'],
                  'text_inputs': [
                    {
                      'key': 'quotes',
                      'label': {'en': 'Text sources'},
                      'formats': ['rss', 'atom', 'json', 'text'],
                      'allow_remote': true,
                      'allow_import': true,
                      'max_bytes': 262144,
                      'max_entries': 256,
                      'active_when': {
                        'config_key': 'collection',
                        'values': ['all'],
                      },
                    },
                  ],
                },
              },
            },
          ],
        };
      case 'list_instances':
        return {
          'revision': 'r$commits',
          'instances': [instance],
        };
      case 'upsert_instance':
        if (rejectWrites) throw StateError('fixture write refused');
        if (arguments['expected_revision'] != 'r$commits') {
          throw StateError('fixture revision mismatch');
        }
        final next = jsonDecode(
          jsonEncode(arguments['instance']),
        ) as Map<String, Object?>;
        instance
          ..clear()
          ..addAll(next);
        commits++;
        return {'revision': 'r$commits', 'instance': instance};
      case 'render_instance':
        return {
          'content_hash': 'r$commits-$stale',
          'input_statuses': [
            for (final sources in (instance['text_sources'] as Map).values)
              for (final source in sources as List)
                {
                  'id': (source as Map)['id'],
                  'label': source['label'],
                  'count': 3,
                  'stale': stale,
                  if (stale) 'error': 'fixture offline',
                },
          ],
          'result': {
            'blocks': [
              {'type': 'quote', 'text': 'A real test quote'},
            ],
          },
        };
      case 'import_text':
        importArguments = {...arguments};
        if (rejectImport) throw StateError('Cannot read ${arguments['path']}');
        return {
          'entries': [
            {'text': 'First thought', 'author': 'A. Author'},
            {'text': 'Second thought'},
          ],
        };
    }
    throw StateError('Unexpected widget operation ${arguments['command']}');
  }
}

class _NoSurface implements DesktopWidgetSurface {
  @override
  Future<DesktopSurfaceCapabilities> capabilities() async =>
      const DesktopSurfaceCapabilities.unavailable();
  @override
  Future<void> clearAll() async {}
  @override
  Future<void> removeWidget(String id) async {}
  @override
  Future<void> syncWidgets(List<Map<String, Object?>> widgets) async {}
  @override
  void setHandlers({
    DesktopWidgetMoveHandler? onWidgetMoved,
    DesktopMonitorsChangedHandler? onMonitorsChanged,
  }) {}
}
