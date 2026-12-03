import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:still_desktop/features/sources_workspace/controller.dart';
import 'package:still_desktop/features/sources_workspace/views/plugin_source_configuration.dart';
import 'package:still_desktop/features/sources_workspace/views/settings_form.dart';
import 'package:still_desktop/features/sources_workspace/views/workspace_page.dart';
import 'package:still_desktop/l10n/l10n.dart';
import 'package:still_desktop/models/source_plugin.dart';
import 'package:still_desktop/services/core_bridge.dart';
import 'package:still_desktop/services/source_manager.dart';

const _text = PluginSetting(
  id: 'artist',
  label: 'Artist',
  type: PluginSettingType.text,
  required: false,
  width: PluginSettingWidth.full,
  defaultValue: '',
  choices: [],
);
const _secret = PluginSetting(
  id: 'token',
  label: 'Token',
  type: PluginSettingType.secret,
  required: false,
  width: PluginSettingWidth.full,
  defaultValue: null,
  choices: [],
);

class _Bridge implements CoreBridge {
  @override
  bool get available => true;
  bool failSave = false, pluginEnabled = true, deferImages = false;
  Completer<void>? heldPreview;
  final imageCalls = <String, int>{};
  final calls = <Map<String, Object?>>[];
  final instanceIds = ['one', 'two'];
  Map<String, Object?> instance = {
    'id': 'one',
    'plugin_id': 'provider',
    'name': 'First',
    'enabled': true,
    'use_proxy': false,
    'config': <String, Object?>{'artist': 'Original', 'opaque': 7},
  };
  List<Map<String, Object?>> contents = [
    {
      'id': 'content',
      'name': 'Collection',
      'enabled': false,
      'config': <String, Object?>{'artist': 'Override', 'future': 9},
    },
  ];
  @override
  Future<Object?> request(
    String operation, [
    Map<String, Object?> arguments = const {},
  ]) async {
    calls.add(Map.of(arguments));
    switch (arguments['command']) {
      case 'list_instances':
        return [
          for (final id in instanceIds)
            {
              'instance': {...instance, 'id': id},
              'pluginEnabled': pluginEnabled,
              'configuredSecrets': ['token'],
              'folders': <Object?>[],
              'contents': contents,
            },
        ];
      case 'save_instance':
        if (failSave) throw StateError('Save failed');
        instance = {
          ...instance,
          for (final key in ['name', 'enabled', 'use_proxy', 'config'])
            key: arguments[key],
        };
        return null;
      case 'save_content':
        contents = [
          {
            ...contents.first,
            for (final key in ['name', 'enabled', 'config'])
              key: arguments[key],
          },
        ];
        return null;
      case 'set_plugin_enabled':
        pluginEnabled = arguments['enabled']! as bool;
        return null;
      case 'diagnostic_preview':
        await heldPreview?.future;
        return {
          'preview_token': 'diagnostic-${arguments['instance_id']}',
          'next_cursor': null,
          'items': [
            {'id': 'image', 'title': 'Preview'},
          ],
        };
      case 'diagnostic_preview_image':
        final id = arguments['instance_id']! as String;
        imageCalls.update(id, (n) => n + 1, ifAbsent: () => 1);
        if (deferImages)
          throw const CoreBridgeRequestException('source_deferred:1000');
        return {'path': '/cached/image.jpg'};
    }
    throw StateError('Unexpected ${arguments['command']}');
  }
}

class _Fixture {
  final bridge = _Bridge();
  final catalog = ValueNotifier(0);
  bool catalogAvailable = true;
  late final manager = SourceManager(bridge);
  late final workspace = SourcesWorkspaceController(
    manager: manager,
    catalogChanges: catalog,
    plugins: () => catalogAvailable
        ? [
            SourcePlugin(
              id: 'provider',
              name: 'Provider',
              description: '',
              version: '1',
              logoBytes: Uint8List(0),
              settings: const [_text, _secret],
              contentSettings: const [_text],
              enabled: bridge.pluginEnabled,
            ),
          ]
        : const [],
    reloadCatalog: () async {
      await manager.load();
      catalog.value++;
    },
  );
  Future<void> start() async {
    workspace;
    await manager.load();
  }

  Future<void> close() async {
    await workspace.suspend();
    workspace.dispose();
    catalog.dispose();
  }
}

Widget _app(Widget child) => MaterialApp(
  locale: const Locale('en'),
  localizationsDelegates: AppLocalizations.localizationsDelegates,
  supportedLocales: AppLocalizations.supportedLocales,
  home: Scaffold(body: SingleChildScrollView(child: child)),
);

void main() {
  testWidgets(
    'card unmount and dialog share a draft without credential readback',
    (tester) async {
      final f = _Fixture();
      await f.start();

      final draft = f.workspace.instanceDraft('one');
      await tester.pumpWidget(
        _app(
          SourcePluginConfiguration(
            controller: f.workspace,
            pluginId: 'provider',
          ),
        ),
      );
      await tester.enterText(
        find.widgetWithText(TextFormField, 'Artist'),
        'Draft artist',
      );
      await tester.enterText(
        find.widgetWithText(TextFormField, 'Token'),
        'private-pending',
      );
      await tester.pumpWidget(_app(const SizedBox()));
      await tester.pumpWidget(
        _app(
          SourceSettingsForm(
            controller: f.workspace,
            draft: f.workspace.instanceDraft('one'),
          ),
        ),
      );
      expect(identical(draft, f.workspace.instanceDraft('one')), isTrue);
      expect(find.text('Draft artist'), findsOneWidget);
      final fields = tester.widgetList<TextFormField>(
        find.byType(TextFormField),
      );
      expect(fields.any((w) => w.initialValue == 'private-pending'), isFalse);
      expect(draft.pendingSecretKeys, {'token'});
      expect(find.textContaining('Credential change kept'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
      await f.close();
    },
  );

  test('save failure keeps edits and secrets; acknowledged save merges untouched opaque fields', () async {
    final f = _Fixture();
    await f.start();
    addTearDown(f.close);
    final draft = f.workspace.instanceDraft('one')
      ..setValue(_text, 'Changed')
      ..setValue(_secret, 'new-private');
    f.bridge.failSave = true;
    await expectLater(f.workspace.saveDraft(draft), throwsStateError);
    expect(draft.dirty, isTrue);
    expect(draft.pendingSecretKeys, {'token'});
    f.bridge.failSave = false;
    await f.workspace.saveDraft(draft);
    expect(draft.dirty, isFalse);
    expect(draft.pendingSecretKeys, isEmpty);
    expect(f.bridge.instance['config'], {'artist': 'Changed', 'opaque': 7});
    expect(
      f.bridge.calls
          .where((c) => c['command'] == 'save_instance')
          .last['secret_values'],
      {'token': 'new-private'},
    );
  });

  test(
    'unavailable catalog retains drafts and credentials across maintenance',
    () async {
      final f = _Fixture();
      await f.start();
      addTearDown(f.close);
      final draft = f.workspace.instanceDraft('one')
        ..setValue(_text, 'Pending artist')
        ..setValue(_secret, 'private-pending');
      final content = f.workspace.contentDraft('one', contentId: 'content')
        ..setName('Pending collection');

      f.catalogAvailable = false;
      f.catalog.value++;
      expect(f.workspace.instanceDraft('one'), same(draft));
      expect(draft.accepting, isFalse);
      expect(content.accepting, isFalse);
      draft.setValue(_text, 'Ignored while unavailable');
      expect(draft.value('artist'), 'Pending artist');
      expect(draft.pendingSecretKeys, {'token'});
      await expectLater(f.workspace.saveDraft(draft), throwsStateError);
      expect(
        f.bridge.calls.where((c) => c['command'] == 'save_instance'),
        isEmpty,
      );

      await f.workspace.suspend();
      f.workspace.resume();
      expect(draft.accepting, isFalse);
      expect(content.accepting, isFalse);
      f.bridge.instance = {
        ...f.bridge.instance,
        'config': {'artist': 'Original', 'opaque': 11},
      };
      await f.manager.load();
      await f.workspace.suspend();
      f.catalogAvailable = true;
      f.catalog.value++;
      expect(draft.accepting, isFalse);
      f.workspace.resume();

      expect(f.workspace.instanceDraft('one'), same(draft));
      expect(
        f.workspace.contentDraft('one', contentId: 'content'),
        same(content),
      );
      expect(draft.accepting, isTrue);
      expect(content.accepting, isTrue);
      expect(content.name, 'Pending collection');
      expect(draft.pendingSecretKeys, {'token'});
      await f.workspace.saveDraft(draft);
      expect(f.bridge.instance['config'], {
        'artist': 'Pending artist',
        'opaque': 11,
      });
      expect(
        f.bridge.calls.lastWhere(
          (c) => c['command'] == 'save_instance',
        )['secret_values'],
        {'token': 'private-pending'},
      );
      expect(draft.dirty, isFalse);
      expect(draft.pendingSecretKeys, isEmpty);
    },
  );

  test(
    'actual instance removal releases retained credentials and draft identity',
    () async {
      final f = _Fixture();
      await f.start();
      addTearDown(f.close);
      final draft = f.workspace.instanceDraft('one')
        ..setValue(_text, 'Pending artist')
        ..setValue(_secret, 'private-pending');
      f.catalogAvailable = false;
      f.catalog.value++;
      f.bridge.instanceIds.remove('one');
      await f.manager.load();
      expect(() => f.workspace.instanceDraft('one'), throwsStateError);
      expect(draft.pendingSecretKeys, isEmpty);

      f.catalogAvailable = true;
      f.bridge.instanceIds.add('one');
      await f.manager.load();
      f.catalog.value++;
      final replacement = f.workspace.instanceDraft('one');
      expect(replacement, isNot(same(draft)));
      expect(replacement.value('artist'), 'Original');
      expect(replacement.pendingSecretKeys, isEmpty);
    },
  );

  test('observed external changes merge untouched fields and reject same-field overwrite', () async {
    final f = _Fixture();
    await f.start();
    addTearDown(f.close);
    final draft = f.workspace.instanceDraft('one')
      ..setValue(_text, 'My change');
    f.bridge.instance = {
      ...f.bridge.instance,
      'config': {'artist': 'Original', 'opaque': 11},
    };
    await f.manager.load();
    await f.workspace.saveDraft(draft);
    expect(f.bridge.instance['config'], {'artist': 'My change', 'opaque': 11});
    draft.setValue(_text, 'Pending');
    f.bridge.instance = {
      ...f.bridge.instance,
      'config': {'artist': 'External', 'opaque': 11},
    };
    await f.manager.load();
    final count = f.bridge.calls
        .where((c) => c['command'] == 'save_instance')
        .length;
    await expectLater(f.workspace.saveDraft(draft), throwsStateError);
    expect(
      f.bridge.calls.where((c) => c['command'] == 'save_instance').length,
      count,
    );
    expect(draft.value('artist'), 'Pending');
    draft.discard();
    expect(draft.value('artist'), 'External');
  });

  test('content inheritance removes known overrides and preserves opaque content data', () async {
    final f = _Fixture();
    await f.start();
    addTearDown(f.close);
    final draft = f.workspace.contentDraft('one', contentId: 'content')
      ..inheritSettings();
    await f.workspace.saveDraft(draft);
    expect(f.bridge.contents.single['config'], {'future': 9});
    expect(f.bridge.contents.single['enabled'], isFalse);
  });

  test('master activation preserves child choices and permits explicit diagnostic checks', () async {
    final f = _Fixture();
    await f.start();
    addTearDown(f.close);
    final draft = f.workspace.instanceDraft('one')..setName('Still pending');
    await f.workspace.setPluginEnabled('provider', false);
    expect(f.workspace.instances.first.pluginEnabled, isFalse);
    expect(f.workspace.instances.first.enabled, isTrue);
    expect(f.workspace.instances.first.contents.first.enabled, isFalse);
    await f.workspace.preview('one', 'content', testConnection: true);
    f.catalog.value++;
    expect(f.workspace.previews.page('one'), isNotNull);
    expect(draft.name, 'Still pending');
    expect(f.bridge.calls.any((c) => c['command'] == 'import'), isFalse);
  });

  test('maintenance drains accepted diagnostics, rejects late results and retains draft', () async {
    final f = _Fixture();
    await f.start();
    addTearDown(f.close);
    final draft = f.workspace.instanceDraft('one')..setName('Pending');
    f.bridge.heldPreview = Completer();
    final loading = f.workspace.preview('one', 'content');
    await Future<void>.delayed(Duration.zero);
    final stopped = f.workspace.suspend();
    draft.setName('Lost');
    expect(draft.name, 'Pending');
    expect(() => f.workspace.saveDraft(draft), throwsStateError);
    f.bridge.heldPreview!.complete();
    await Future.wait([loading, stopped]);
    expect(f.workspace.previews.page('one'), isNull);
    f.workspace.resume();
    expect(draft.name, 'Pending');
    expect(draft.accepting, isTrue);
  });

  testWidgets(
    'retiring one preview does not retry another source before its cooldown',
    (tester) async {
      final f = _Fixture();
      await f.start();

      await f.workspace.preview('one', 'content');
      await f.workspace.preview('two', 'content');
      f.bridge.deferImages = true;
      final one = f.workspace.previews.image(
        'one',
        f.workspace.previews.page('one')!,
        'image',
      );
      final two = f.workspace.previews.image(
        'two',
        f.workspace.previews.page('two')!,
        'image',
      );
      await tester.pump();
      expect(f.bridge.imageCalls, {'one': 1, 'two': 1});
      f.workspace.previews.clear('one');
      await tester.pump();
      expect(await one, isNull);
      expect(f.bridge.imageCalls['two'], 1);
      f.bridge.deferImages = false;
      await tester.pump(const Duration(seconds: 1));
      expect(await two, '/cached/image.jpg');
      expect(f.bridge.imageCalls['two'], 2);
      await f.close();
    },
  );

  testWidgets(
    'SourcesWorkspacePage shows loading indicator instead of empty state while bootstrapping',
    (tester) async {
      var booting = true;
      final catalog = ValueNotifier(0);
      final bridge = _Bridge()..instanceIds.clear();
      final manager = SourceManager(bridge);
      final controller = SourcesWorkspaceController(
        manager: manager,
        catalogChanges: catalog,
        plugins: () => const [],
        reloadCatalog: () async {},
        isBootstrapping: () => booting,
      );

      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(body: SourcesWorkspacePage(controller: controller)),
        ),
      );

      expect(find.byType(CircularProgressIndicator), findsOneWidget);
      expect(find.byIcon(Icons.public_outlined), findsNothing);

      booting = false;
      controller.notifyBootstrapChanged();
      await tester.pump();

      expect(find.byType(CircularProgressIndicator), findsNothing);
      expect(find.byIcon(Icons.public_outlined), findsOneWidget);

      await tester.pumpWidget(const SizedBox.shrink());
      await controller.suspend();
      controller.dispose();
      catalog.dispose();
    },
  );
}
