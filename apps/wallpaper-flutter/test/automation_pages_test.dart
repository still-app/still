import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:still_desktop/features/automation_workspace/editor_catalog.dart';
import 'package:still_desktop/features/automation_workspace/views/configuration_panel.dart';
import 'package:still_desktop/features/automation_workspace/views/workspace_page.dart';
import 'package:still_desktop/l10n/app_localizations.dart';
import 'package:still_desktop/models/image_processor.dart';
import 'package:still_desktop/models/rotation_rule.dart';
import 'package:still_desktop/widgets/still_glass_switch.dart';

import 'support/automation_workspace_fixture.dart';

const _blur = ImageProcessingChoice(
  pluginId: 'test.fit',
  id: 'blur',
  labels: {'en': 'Blur background'},
  descriptions: {'en': 'Full image on a blurred backdrop'},
);

Future<AutomationWorkspaceFixture> openFixture(
  WidgetTester tester, {
  RotationRuleRecord? defaultRule,
  List<RotationRuleRecord> rules = const [],
}) async {
  final fixture = (await tester.runAsync(
    () => AutomationWorkspaceFixture.create(
      defaultRule: defaultRule,
      rules: rules,
    ),
  ))!;
  addTearDown(() async {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.runAsync(fixture.close);
  });
  tester.view.physicalSize = const Size(1200, 1800);
  tester.view.devicePixelRatio = 1;
  addTearDown(() {
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
  });
  return fixture;
}

Future<void> openPage(
  WidgetTester tester,
  AutomationWorkspaceFixture fixture,
) async {
  final workspace = fixture.state.automationWorkspace;
  final catalog = ValueNotifier(
    RuleEditorCatalog(
      displays: const [],
      sourceNames: const {},
      processingChoices: const [_blur],
      processorNames: const {'test.fit': 'Image Fit'},
      placements: const {'fill', 'fit', 'stretch', 'center', 'tile'},
    ),
  );
  addTearDown(catalog.dispose);
  Widget configurationPanel(BuildContext context) =>
      AutomationConfigurationPanel(draft: workspace.configurationDraft);
  await tester.pumpWidget(
    MaterialApp(
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      locale: const Locale('en'),
      home: Scaffold(
        body: AutomationWorkspacePage(
          controller: workspace,
          catalog: catalog,
          configurationPanel: configurationPanel,
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

Future<void> press(WidgetTester tester, Finder target) async {
  await tester.ensureVisible(target);
  // Native configuration reads and the canonical file watcher use real async
  // work. Dispatch the command in that zone and drain its actual owner before
  // advancing the widget clock; pumpAndSettle alone does not await native I/O.
  await tester.runAsync(() async {
    await tester.tap(target);
    final controller = tester
        .widget<AutomationWorkspacePage>(find.byType(AutomationWorkspacePage))
        .controller;
    await controller.runtime.idle;
  });
  await tester.pumpAndSettle();
}

Future<void> selectAdaptation(WidgetTester tester, String label) async {
  await press(tester, find.byKey(const ValueKey('rule-image-adaptation')));
  await press(tester, find.text(label).last);
}

void main() {
  testWidgets(
    'wake-only default shows its actual trigger until an interval is added',
    (tester) async {
      final fixture = await openFixture(
        tester,
        defaultRule: workspaceRule().copyWith(
          triggers: const [RotationRuleTrigger(RotationTriggerKind.wake)],
        ),
      );
      await openPage(tester, fixture);
      final workspace = fixture.state.automationWorkspace;
      expect(workspace.view.interval.inSeconds, greaterThan(0));
      expect(
        find.byKey(const ValueKey('custom-rotation-interval')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey('rotation-interval-status')),
        findsNothing,
      );
      await press(tester, find.byKey(const ValueKey('edit-rule-policy-1')));
      expect(find.byKey(const ValueKey('rule-trigger-value')), findsNothing);
      await press(tester, find.byKey(const ValueKey('add-rule-trigger')));
      await press(tester, find.byKey(const ValueKey('rule-trigger-1')));
      await press(tester, find.text('Fixed interval'));
      await press(tester, find.byKey(const ValueKey('save-rotation-rule')));
      expect(workspace.view.defaultPolicy!.triggers, const [
        RotationRuleTrigger(RotationTriggerKind.wake),
        RotationRuleTrigger(RotationTriggerKind.interval, 1800),
      ]);
      expect(
        find.byKey(const ValueKey('custom-rotation-interval')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('rotation-interval-status')),
        findsOneWidget,
      );
    },
  );

  testWidgets(
    'default policy details and quick interval share one visible policy',
    (tester) async {
      final fixture = await openFixture(tester, defaultRule: workspaceRule());
      final workspace = fixture.state.automationWorkspace;
      await openPage(tester, fixture);
      expect(
        find.byKey(const ValueKey('automation-policy-list')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('default-policy-policy-1')),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('rotation-toggle')), findsOneWidget);
      expect(find.byType(AutomationConfigurationPanel), findsOneWidget);
      await press(tester, find.byKey(const ValueKey('edit-rule-policy-1')));
      expect(find.byKey(const ValueKey('rotation-toggle')), findsOneWidget);
      await tester.enterText(
        find.byKey(const ValueKey('rule-name')),
        'Everyday wallpapers',
      );
      await tester.enterText(
        find.byKey(const ValueKey('rule-trigger-value')),
        '120',
      );
      await press(tester, find.byKey(const ValueKey('save-rotation-rule')));
      expect(workspace.view.defaultPolicy!.name, 'Everyday wallpapers');
      expect(workspace.view.interval.inSeconds, 120);
      expect(workspace.view.rules, isEmpty);
      expect(
        find.byKey(const ValueKey('default-policy-policy-1')),
        findsOneWidget,
      );
      await press(
        tester,
        find.byWidgetPredicate((widget) => widget is DropdownButtonFormField),
      );
      await press(tester, find.text('Seconds'));
      await tester.enterText(
        find.byKey(const ValueKey('custom-rotation-interval')),
        '45',
      );
      await press(tester, find.byKey(const ValueKey('apply-custom-rotation')));
      await press(tester, find.byKey(const ValueKey('edit-rule-policy-1')));
      expect(
        tester
            .widget<TextFormField>(
              find.byKey(const ValueKey('rule-trigger-value')),
            )
            .controller!
            .text,
        '45',
      );
      expect(workspace.runtime.config!.defaultPolicyId, 'policy-1');
      expect(workspace.runtime.config!.policies, hasLength(1));
    },
  );

  testWidgets(
    'invalid custom intervals show an error without updating the policy',
    (tester) async {
      final fixture = await openFixture(tester, defaultRule: workspaceRule());
      await openPage(tester, fixture);
      await tester.enterText(
        find.byKey(const ValueKey('custom-rotation-interval')),
        '0',
      );
      await press(tester, find.byKey(const ValueKey('apply-custom-rotation')));
      expect(fixture.core.saves, isEmpty);
      expect(fixture.state.automationWorkspace.view.interval.inSeconds, 60);
      expect(
        find.text('Use an interval of at least 5 seconds.'),
        findsOneWidget,
      );
    },
  );

  testWidgets(
    'rotation separates the master switch and complex default policy',
    (tester) async {
      final fixture = await openFixture(tester, defaultRule: workspaceRule());
      final workspace = fixture.state.automationWorkspace;
      await openPage(tester, fixture);
      expect(
        tester
            .widget<AutomationConfigurationPanel>(
              find.byType(AutomationConfigurationPanel),
            )
            .draft,
        same(workspace.configurationDraft),
      );
      final favorites = tester.widget<StillGlassSwitchListTile>(
        find.byKey(const ValueKey('rotation-favorites-only')),
      );
      expect(favorites.onChanged, isNull);
      expect(find.textContaining('Multiple candidate sources'), findsOneWidget);
      expect(find.textContaining('System wake'), findsOneWidget);
      await press(tester, find.byKey(const ValueKey('basic-rotation-toggle')));
      expect(workspace.view.defaultPolicy!.enabled, isFalse);
      expect(workspace.view.enabled, isFalse);
      await press(tester, find.byKey(const ValueKey('rotation-toggle')));
      expect(workspace.view.enabled, isTrue);
      expect(workspace.view.defaultPolicy!.enabled, isFalse);
    },
  );

  testWidgets('missing default policy has an explicit creation action', (
    tester,
  ) async {
    final fixture = await openFixture(tester);
    await openPage(tester, fixture);
    expect(
      find.text('This configuration has no default rotation policy.'),
      findsOneWidget,
    );
    expect(
      tester
          .widget<FilledButton>(find.byKey(const ValueKey('rotate-now-button')))
          .onPressed,
      isNull,
    );
    await press(tester, find.byKey(const ValueKey('create-default-rotation')));
    expect(fixture.state.automationWorkspace.view.defaultPolicy, isNotNull);
    expect(fixture.core.rules, isEmpty);
  });

  testWidgets('new rules follow display defaults', (tester) async {
    final fixture = await openFixture(tester);
    await openPage(tester, fixture);
    expect(
      tester
          .widget<AutomationConfigurationPanel>(
            find.byType(AutomationConfigurationPanel),
          )
          .draft,
      same(fixture.state.automationWorkspace.configurationDraft),
    );
    await press(tester, find.byKey(const ValueKey('new-rotation-rule')));
    await tester.enterText(
      find.byKey(const ValueKey('rule-name')),
      'New policy',
    );
    expect(find.byKey(const ValueKey('rule-native-placement')), findsNothing);
    await press(tester, find.byKey(const ValueKey('save-rotation-rule')));
    final saved = fixture.state.automationWorkspace.view.rules.single;
    expect(saved.adaptation, {'type': 'display_default'});
    expect(saved.triggers, const [
      RotationRuleTrigger(RotationTriggerKind.interval, 1800),
    ]);
    expect(saved.sources, const [
      RotationRuleSource(RotationCandidateKind.localLibrary),
    ]);
  });

  testWidgets(
    'existing native rule keeps placement and composite fields on save',
    (tester) async {
      final original = workspaceRule();
      final fixture = await openFixture(tester, rules: [original]);
      await openPage(tester, fixture);
      await press(tester, find.byKey(const ValueKey('edit-rule-policy-1')));
      expect(
        find.byKey(const ValueKey('rule-native-placement')),
        findsOneWidget,
      );
      await press(tester, find.byKey(const ValueKey('save-rotation-rule')));
      final saved = fixture.state.automationWorkspace.view.rules.single;
      expect(saved.adaptation, isNull);
      expect(saved.placement, 'center');
      expect(saved.triggers, original.triggers);
      expect(saved.sources, original.sources);
    },
  );

  testWidgets('rule processor selection saves plugin and option identifiers', (
    tester,
  ) async {
    final fixture = await openFixture(tester);
    await openPage(tester, fixture);
    await press(tester, find.byKey(const ValueKey('new-rotation-rule')));
    await tester.enterText(find.byKey(const ValueKey('rule-name')), 'Enhanced');
    await selectAdaptation(tester, 'Blur background · Image Fit');
    await press(tester, find.byKey(const ValueKey('save-rotation-rule')));
    expect(fixture.state.automationWorkspace.view.rules.single.adaptation, {
      'type': 'processor',
      'plugin_id': 'test.fit',
      'option_id': 'blur',
    });
  });

  testWidgets('missing processor survives until the user selects native', (
    tester,
  ) async {
    const adaptation = {
      'type': 'processor',
      'plugin_id': 'missing',
      'option_id': 'upscale',
    };
    final fixture = await openFixture(
      tester,
      rules: [workspaceRule(adaptation: adaptation)],
    );
    await openPage(tester, fixture);
    await press(tester, find.byKey(const ValueKey('edit-rule-policy-1')));
    expect(
      find.textContaining('The configured processing plugin is unavailable.'),
      findsWidgets,
    );
    await press(tester, find.byKey(const ValueKey('save-rotation-rule')));
    expect(
      fixture.state.automationWorkspace.view.rules.single.adaptation,
      adaptation,
    );
    await press(tester, find.byKey(const ValueKey('edit-rule-policy-1')));
    await selectAdaptation(tester, 'System wallpaper placement');
    expect(find.byKey(const ValueKey('rule-native-placement')), findsOneWidget);
    await press(tester, find.byKey(const ValueKey('save-rotation-rule')));
    expect(
      fixture.state.automationWorkspace.view.rules.single.adaptation,
      isNull,
    );
  });

  testWidgets(
    'policy details retain the shared configuration draft and failed-save revision',
    (tester) async {
      final fixture = await openFixture(tester, defaultRule: workspaceRule());
      final draft = fixture.state.automationWorkspace.configurationDraft;
      await openPage(tester, fixture);
      await tester.runAsync(draft.load);
      await press(
        tester,
        find.byKey(const ValueKey('automation-configuration-expand')),
      );
      final revision = draft.baseRevision;
      final text = '${draft.source}\n ';
      await tester.enterText(
        find.byKey(const ValueKey('automation-json-editor')),
        text,
      );
      expect(draft.dirty, isTrue);
      await press(tester, find.byKey(const ValueKey('edit-rule-policy-1')));
      expect(find.byType(AutomationConfigurationPanel), findsNothing);
      expect(find.byKey(const ValueKey('rotation-toggle')), findsOneWidget);
      await press(tester, find.byKey(const ValueKey('back-to-rules')));
      expect(
        tester
            .widget<TextField>(
              find.byKey(const ValueKey('automation-json-editor')),
            )
            .controller!
            .text,
        text,
      );
      expect(draft.baseRevision, revision);
      fixture.core.saveError = StateError('native configuration is read-only');
      await press(tester, find.byKey(const ValueKey('automation-save')));
      expect(draft.error, isNotNull);
      expect(draft.dirty, isTrue);
      await press(tester, find.byKey(const ValueKey('edit-rule-policy-1')));
      expect(find.byType(AutomationConfigurationPanel), findsNothing);
      expect(find.byKey(const ValueKey('rotation-toggle')), findsOneWidget);
      await press(tester, find.byKey(const ValueKey('back-to-rules')));
      expect(
        tester
            .widget<TextField>(
              find.byKey(const ValueKey('automation-json-editor')),
            )
            .controller!
            .text,
        text,
      );
      expect(draft.baseRevision, revision);
      expect(fixture.core.saves, isEmpty);
    },
  );
}
