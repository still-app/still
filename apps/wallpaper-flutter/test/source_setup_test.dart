import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:still_desktop/features/sources_workspace/controller.dart';
import 'package:still_desktop/features/sources_workspace/views/settings_form.dart';
import 'package:still_desktop/features/sources_workspace/views/source_status.dart';
import 'package:still_desktop/l10n/l10n.dart';
import 'package:still_desktop/models/source_instance.dart';
import 'package:still_desktop/models/source_plugin.dart';
import 'package:still_desktop/services/core_bridge.dart';
import 'package:still_desktop/services/source_manager.dart';
import 'package:still_desktop/widgets/source_setup_guide.dart';

SourceSetupGuide guide() => SourceSetupGuide.fromJson({
  'title': {'en': 'Connect provider', 'zh': '连接来源'},
  'steps': [
    {'en': 'Register an application with the provider.', 'zh': '向来源登记应用。'},
    {'en': 'Save credentials, then test the connection.', 'zh': '保存凭据后测试连接。'},
  ],
  'links': [
    {
      'label': {'en': 'Official guide'},
      'url': 'https://example.com/guide',
    },
  ],
  'credential_groups': [
    ['token'],
    ['client_id', 'client_secret'],
  ],
});

Widget app(Widget child) => MaterialApp(
  locale: const Locale('en'),
  localizationsDelegates: AppLocalizations.localizationsDelegates,
  supportedLocales: AppLocalizations.supportedLocales,
  home: Scaffold(body: child),
);

Future<void> _closeWorkspace(
  WidgetTester tester,
  SourcesWorkspaceController workspace,
  ValueNotifier<int> catalog,
) async {
  try {
    await tester.pumpWidget(const SizedBox.shrink());
    await workspace.suspend();
  } finally {
    workspace.dispose();
    catalog.dispose();
  }
}

void main() {
  testWidgets(
    'source details explain a gallery fetch that keeps controls busy',
    (tester) async {
      final manager = SourceManager(
        const UnavailableCoreBridge('offline test'),
      );
      final catalog = ValueNotifier(0);
      final workspace = SourcesWorkspaceController(
        manager: manager,
        catalogChanges: catalog,
        plugins: () => const [],
        reloadCatalog: () async {},
      );
      try {
        manager
          ..busy = true
          ..updatingSource = 'Other source fetching images';
        await tester.pumpWidget(
          app(SourceStatus(controller: workspace, includeBackground: true)),
        );
        expect(find.byType(LinearProgressIndicator), findsOneWidget);
        expect(find.text('Other source fetching images'), findsOneWidget);
        expect(tester.takeException(), isNull);
      } finally {
        await _closeWorkspace(tester, workspace, catalog);
      }
    },
  );

  testWidgets(
    'scoped source card does not display another source background progress',
    (tester) async {
      final manager = SourceManager(
        const UnavailableCoreBridge('offline test'),
      );
      final catalog = ValueNotifier(0);
      final workspace = SourcesWorkspaceController(
        manager: manager,
        catalogChanges: catalog,
        plugins: () => const [],
        reloadCatalog: () async {},
      );
      try {
        manager
          ..busy = true
          ..updatingSource = 'Unsplash 1 · 新内容';
        await tester.pumpWidget(
          app(
            SourceStatus(
              controller: workspace,
              operationContext: 'artstation-1',
            ),
          ),
        );
        expect(find.byType(LinearProgressIndicator), findsNothing);
        expect(find.text('Unsplash 1 · 新内容'), findsNothing);
      } finally {
        await _closeWorkspace(tester, workspace, catalog);
      }
    },
  );

  test('credential alternatives support an application ID/secret without a user token', () {
    final plugin = SourcePlugin(
      id: 'provider',
      name: 'Provider',
      description: '',
      version: '1',
      logoBytes: Uint8List(0),
      setupGuide: guide(),
      settings: const [
        PluginSetting(
          id: 'token',
          label: 'Access token',
          type: PluginSettingType.secret,
          required: true,
          width: PluginSettingWidth.full,
          defaultValue: null,
          choices: [],
        ),
      ],
    );
    const instance = SourceInstance(
      id: 'one',
      pluginId: 'provider',
      name: 'One',
      enabled: true,
      useProxy: false,
      config: {'client_id': 'application'},
      configuredSecrets: {'client_secret'},
      folders: [],
      contents: [],
    );
    expect(instance.missingSettings(plugin), isEmpty);
    expect(
      guide().credentialsReady({'client_id': ''}, {'client_secret'}),
      isFalse,
    );
    expect(guide().credentialsReady({}, {'token'}), isTrue);
  });

  testWidgets(
    'authorization guide fits a narrow source panel and exposes real actions',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(360, 760));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      var settings = 0;
      var tests = 0;
      await tester.pumpWidget(
        app(
          SingleChildScrollView(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: SourceSetupGuidePanel(
                guide: guide(),
                onSettings: () => settings++,
                onTest: () => tests++,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.textContaining('Register an application'), findsOneWidget);
      expect(
        find.text(
          'Complete one authorization method described above, then test the connection.',
        ),
        findsOneWidget,
      );
      await tester.tap(find.text('Source settings'));
      await tester.tap(find.text('Test connection'));
      expect(settings, 1);
      expect(tests, 1);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'content editor restores inherited values and saves only overrides',
    (tester) async {
      const field = PluginSetting(
        id: 'artist',
        label: 'Artist',
        type: PluginSettingType.text,
        required: true,
        width: PluginSettingWidth.full,
        defaultValue: null,
        choices: [],
      );
      final plugin = SourcePlugin(
        id: 'artist',
        name: 'Art',
        description: '',
        version: '1',
        logoBytes: Uint8List(0),
        settings: [field],
        contentSettings: [field],
      );
      const instance = SourceInstance(
        id: 'instance',
        pluginId: 'artist',
        name: 'Artist',
        enabled: true,
        useProxy: false,
        config: {'artist': 'inherited-artist'},
        configuredSecrets: {},
        folders: [],
        contents: [
          SourceContent(
            id: 'content',
            name: 'Portfolio',
            enabled: true,
            config: {'artist': 'old-override'},
          ),
        ],
      );
      final bridge = _EditorBridge(instance);
      final manager = SourceManager(bridge)..instances = [instance];
      final catalog = ValueNotifier(0);
      final workspace = SourcesWorkspaceController(
        manager: manager,
        catalogChanges: catalog,
        plugins: () => [plugin],
        reloadCatalog: () async {},
      );
      try {
        await tester.pumpWidget(
          app(
            Builder(
              builder: (context) => TextButton(
                onPressed: () => showSourceSettings(
                  context,
                  controller: workspace,
                  draft: workspace.contentDraft(
                    instance.id,
                    contentId: 'content',
                  ),
                ),
                child: const Text('Edit'),
              ),
            ),
          ),
        );
        await tester.tap(find.text('Edit'));
        await tester.pumpAndSettle();
        expect(find.text('old-override'), findsOneWidget);
        await tester.tap(find.text('Use source settings'));
        await tester.pumpAndSettle();
        expect(find.text('inherited-artist'), findsOneWidget);
        expect(find.text('old-override'), findsNothing);
        await tester.tap(find.text('Save'));
        await tester.pumpAndSettle();
        expect(bridge.saved?['config'], isEmpty);
      } finally {
        await _closeWorkspace(tester, workspace, catalog);
      }
    },
  );
}

class _EditorBridge implements CoreBridge {
  _EditorBridge(this.instance);
  final SourceInstance instance;
  Map<String, Object?>? saved;
  @override
  bool get available => true;
  @override
  Future<Object?> request(
    String operation, [
    Map<String, Object?> arguments = const {},
  ]) async {
    switch (arguments['command']) {
      case 'save_content':
        saved = Map.of(arguments);
        return 'content';
      case 'list_instances':
        return [
          {
            'instance': {
              ...instance.arguments(),
              'plugin_id': instance.pluginId,
            },
            'contents': [
              for (final content in instance.contents)
                {
                  'id': content.id,
                  'name': content.name,
                  'enabled': content.enabled,
                  'config': saved?['config'] ?? content.config,
                },
            ],
            'configuredSecrets': <String>[],
            'folders': <Object?>[],
          },
        ];
    }
    throw StateError('Unexpected source operation: $operation $arguments');
  }
}
