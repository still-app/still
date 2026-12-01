import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:still_desktop/features/plugins_workspace/controller.dart';
import 'package:still_desktop/features/plugins_workspace/entries.dart';
import 'package:still_desktop/features/plugins_workspace/slots.dart';
import 'package:still_desktop/features/plugins_workspace/views/configuration.dart';
import 'package:still_desktop/l10n/l10n.dart';
import 'package:still_desktop/models/plugin_ui.dart';
import 'package:still_desktop/models/story_translation.dart';
import 'package:still_desktop/platform/portable_paths.dart';
import 'package:still_desktop/services/content_policy_controller.dart';
import 'package:still_desktop/services/image_processing_service.dart';
import 'package:still_desktop/services/plugin_ui_service.dart';
import 'package:still_desktop/services/source_manager.dart';
import 'package:still_desktop/services/story_translation_service.dart';
import 'package:still_desktop/widgets/plugin_ui_page.dart';
import 'package:still_desktop/widgets/story_translation_settings.dart';

import 'support/ui_test_core.dart';

const _id = 'community.text-processor';

class _DeclaredCore extends MemoryCoreBridge {
  final calls = <String>[];
  final config = <String, Object?>{
    'execution': 'local_service',
    'endpoint': 'http://127.0.0.1:1234/v1',
    'model': '',
    'tone': 'faithful',
  };
  bool enabled = false;
  int revision = 0;
  Completer<Object?>? probe;
  Map<String, Object?> get entry => {
    'descriptor': {
      'manifest': {'id': _id, 'name': 'Third-party text', 'version': '1.0.0'},
      'text_processor': {
        'operations': ['translate'],
        'transports': ['openai_chat'],
      },
      'config_schema': {
        'fields': [
          {
            'key': 'execution',
            'label': 'Execution',
            'type': 'select',
            'options': [
              {'value': 'local_service', 'label': 'Local'},
              {'value': 'api', 'label': 'API'},
            ],
          },
          {'key': 'endpoint', 'label': 'Endpoint', 'type': 'url'},
          {'key': 'model', 'label': 'Model', 'type': 'text', 'required': true},
          {
            'key': 'api_key',
            'label': 'API credential',
            'type': 'secret_reference',
            'description': 'Use a token from the selected service.',
          },
          {
            'key': 'tone',
            'label': 'Tone declared by this plugin',
            'type': 'text',
          },
        ],
      },
      'ui': {
        'pages': [
          {
            'id': 'setup',
            'title': {'en': 'Setup'},
            'placement': 'settings',
            'body': {
              'type': 'column',
              'children': [
                {'type': 'field', 'key': 'execution'},
                {
                  'type': 'text',
                  'text': {'en': 'Local service instructions'},
                  'visible_when': {
                    'type': 'equals',
                    'field': 'execution',
                    'value': 'local_service',
                  },
                },
                {
                  'type': 'text',
                  'text': {'en': 'API service instructions'},
                  'visible_when': {
                    'type': 'equals',
                    'field': 'execution',
                    'value': 'api',
                  },
                },
                for (final key in ['endpoint', 'model', 'api_key', 'tone'])
                  {'type': 'field', 'key': key},
                {
                  'type': 'button',
                  'label': {'en': 'Save declared settings'},
                  'intent': {'type': 'save'},
                },
              ],
            },
          },
        ],
      },
    },
    'config': Map.of(config),
    'has_secrets': <String>[],
    'interactive': true,
    'enabled': enabled,
    'revision': '$revision',
    'fingerprint': 'third-party-fixture',
  };
  @override
  Future<Object?> request(
    String operation, [
    Map<String, Object?> args = const {},
  ]) async {
    if (operation == 'plugin_ui') {
      final command = args['command'] as String;
      calls.add(command);
      if (command == 'catalog')
        return {
          'plugins': [entry],
        };
      if (command == 'cancel') return {'cancelled': false};
      expect(args['expected_revision'], '$revision');
      if (command == 'save') {
        config
          ..clear()
          ..addAll((args['config'] as Map).cast<String, Object?>());
      } else if (command == 'set_enabled') {
        if (args['enabled'] == true && config['model'] == '') {
          throw StateError('Model is required');
        }
        enabled = args['enabled']! as bool;
      } else {
        throw StateError('unexpected $command');
      }
      revision++;
      return entry;
    }
    if (operation == 'story_translation' && args['command'] == 'probe') {
      calls.add('probe');
      return probe?.future ??
          {
            'models': ['a-real-model', 'another-model'],
          };
    }
    if (operation == 'story_translation' && args['command'] == 'configure') {
      fail('Declared configuration must not save through the legacy form');
    }
    return super.request(operation, args);
  }
}

Finder _textField(String label) => find.byWidgetPredicate(
  (widget) => widget is TextField && widget.decoration?.labelText == label,
);

void main() {
  late Directory root;
  late _DeclaredCore core;
  late PluginsWorkspaceController owner;
  late PluginUiService ui;
  late StoryTranslationService translation;
  late ImageProcessingService processing;
  late ContentPolicyController policy;
  late PluginsWorkspaceSlots slots;
  late PluginCenterEntry entry;

  Future<void> setup(WidgetTester tester) async {
    await tester.runAsync(() async {
      root = await Directory.systemTemp.createTemp('still-declared-config-');
      core = _DeclaredCore();
      final paths = PortablePaths.discover(root: root.path);
      ui = PluginUiService(core);
      translation = StoryTranslationService(core);
      processing = ImageProcessingService(core, paths);
      policy = ContentPolicyController(core);
      owner = PluginsWorkspaceController(
        bridge: core,
        paths: paths,
        sources: SourceManager(core),
        processing: processing,
        policy: policy,
        translation: translation,
        ui: ui,
        onCatalogChanged: () {},
        onError: (_, __) {},
      );
      await ui.load();
      entry = PluginCenterEntry(
        id: _id,
        name: 'Third-party text',
        version: '1.0.0',
        nativeUi: PluginUiEntry.fromJson(core.entry),
        text: const StoryTranslationPlugin(
          id: _id,
          name: 'Third-party text',
          version: '1.0.0',
          configuration: StoryTranslationConfiguration(),
          enabled: false,
          hasSecret: false,
        ),
      );
      slots = PluginsWorkspaceSlots(
        sourceConfiguration: (_, __) => const SizedBox(),
        setSourceEnabled: (_, __) async {},
        setProcessorEnabled: (_, __) async {},
        refreshEnhancement: (_) async {},
        processingChanges: ui,
      );
    });
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox());
      // This isolated owner starts no background discovery or native jobs.
      // The widget assertions await all fake transport results before disposal.
      expect(ui.busy(_id), isFalse);
      owner.dispose();
      ui.dispose();
      translation.dispose();
      processing.enhancements.dispose();
      policy.dispose();
      await tester.runAsync(() => root.delete(recursive: true));
    });
  }

  Future<void> mount(WidgetTester tester) => tester.pumpWidget(
    MaterialApp(
      locale: const Locale('en'),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: Scaffold(
        body: SingleChildScrollView(
          child: PluginCenterConfiguration(
            controller: owner,
            slots: slots,
            entry: entry,
          ),
        ),
      ),
    ),
  );

  testWidgets(
    'declared capability settings, drafts and real master path win over legacy forms',
    (tester) async {
      await setup(tester);
      await mount(tester);
      expect(find.byType(PluginUiPage), findsOneWidget);
      expect(find.byType(StoryTranslationSettings), findsNothing);
      expect(find.text('Local service instructions'), findsOneWidget);
      final tone = _textField('Tone declared by this plugin');
      await tester.ensureVisible(tone);
      await tester.enterText(tone, 'Keep the original mood');
      await tester.pump();
      await tester.pumpWidget(const SizedBox());
      await mount(tester);
      expect(
        tester.widget<TextField>(tone).controller!.text,
        'Keep the original mood',
      );

      final master = find.byKey(const ValueKey('enable-plugin-$_id'));
      await tester.ensureVisible(master);
      await tester.tap(master);
      await tester.pump();
      await tester.pump();
      expect(core.enabled, isFalse);
      expect(find.textContaining('Model is required'), findsWidgets);
      await tester.ensureVisible(_textField('Model *'));
      await tester.enterText(_textField('Model *'), 'a-real-model');
      await tester.pump();
      await tester.ensureVisible(master);
      await tester.tap(master);
      await tester.pump();
      await tester.pump();
      expect(core.enabled, isTrue);
      expect(ui.entry(_id)!.enabled, isTrue);
      expect(core.config['tone'], 'Keep the original mood');
      expect(core.calls, contains('set_enabled'));
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'declared form retains connection testing and discards stale model results',
    (tester) async {
      await setup(tester);
      await mount(tester);
      final l10n = AppLocalizations.of(
        tester.element(find.byType(PluginUiPage)),
      );
      final check = find.text(l10n.storyTranslationCheckConnection);
      await tester.ensureVisible(check);
      await tester.tap(check);
      await tester.pump();
      await tester.pump();
      expect(core.calls, contains('probe'));
      expect(find.text(l10n.storyTranslationConnectedNotice), findsOneWidget);
      final models = find.byWidgetPredicate(
        (widget) =>
            widget is DropdownButtonFormField<String> &&
            widget.decoration.labelText == l10n.storyTranslationReturnedModels,
      );
      expect(models, findsOneWidget);
      await tester.ensureVisible(models);
      await tester.tap(models);
      await tester.pumpAndSettle();
      await tester.tap(find.text('a-real-model').last);
      await tester.pumpAndSettle();
      expect(ui.draft(_id)['model'], 'a-real-model');

      core.probe = Completer<Object?>();
      await tester.tap(check);
      await tester.pump();
      await tester.pump();
      ui.updateField(_id, 'endpoint', 'https://another.example/v1');
      core.probe!.complete({
        'models': ['stale-model'],
      });
      await tester.pump();
      await tester.pump();
      expect(find.text(l10n.storyTranslationConnectedNotice), findsNothing);
      expect(find.text('stale-model'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );
}
