import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:still_desktop/features/account_workspace/sync_domains.dart';
import 'package:still_desktop/features/automation_workspace/controller.dart';
import 'package:still_desktop/features/automation_workspace/editor_catalog.dart';
import 'package:still_desktop/features/automation_workspace/views/rule_draft.dart';
import 'package:still_desktop/models/rotation_rule.dart';
import 'package:still_desktop/services/automation_configuration_files.dart';
import 'package:still_desktop/services/automation_controller.dart';
import 'package:still_desktop/services/core_bridge.dart';

import 'support/automation_workspace_fixture.dart';

Future<
  ({
    AutomationWorkspaceCore core,
    AutomationWorkspaceController workspace,
    AutomationController runtime,
  })
>
_open({bool enabled = false, AutomationConfigurationFiles? files}) async {
  final root = await Directory.systemTemp.createTemp(
    'still-automation-domain-',
  );
  final core = AutomationWorkspaceCore(File('${root.path}/automation.json'));
  core.replaceExternally({
    'schemaVersion': 1,
    'enabled': enabled,
    'defaultPolicyId': 'default',
    'rules': [
      workspaceRule(id: 'default').toJson(),
      {
        ...workspaceRule().toJson(),
        'pluginPolicy': {'strength': 0.7},
      },
    ],
    'pluginOptions': {
      'custom.policy': {'weight': 3},
    },
  });
  final runtime = AutomationController(
    core: core,
    configurationPath: core.file.path,
    displayIds: () => const ['screen-1'],
    applyAction: (_, _) async {},
  );
  var nextId = 0;
  final workspace = AutomationWorkspaceController(
    runtime: runtime,
    newId: () => 'new-policy-${++nextId}',
    persistState: () {},
    persistSettings: () {},
    files: files,
  );
  addTearDown(() async {
    await workspace.suspend();
    workspace.dispose();
    await root.delete(recursive: true);
  });
  await workspace.initialize();
  return (core: core, workspace: workspace, runtime: runtime);
}

class _HeldImportFiles implements AutomationConfigurationFiles {
  final started = Completer<void>();
  final release = Completer<ImportedAutomationSource?>();

  @override
  Future<ImportedAutomationSource?> importJson({required String title}) {
    started.complete();
    return release.future;
  }

  @override
  Future<String?> exportJson(String source, {required String title}) async =>
      throw StateError('This test only imports');
}

void main() {
  test('unchanged library source preferences retain local extensions and portable boundaries', () async {
    final fixture = await _open();
    final config = fixture.runtime.config!.toJson();
    final original = ((config['rules'] as List).first as Map)
        .cast<String, Object?>();
    original['sources'] = [
      {
        'type': 'local_library',
        'poolExtension': {'keep': true},
      },
    ];
    (config['rules'] as List)[0] = original;
    fixture.core.replaceExternally(config);
    await fixture.workspace.refreshRules();
    final record = fixture.workspace.view.defaultPolicy!.copyWith(
      candidateKind: RotationCandidateKind.localLibrary,
    );
    expect(record.toLocalJson()['sources'], original['sources']);
    expect(record.toJson()['sources'], [
      {'type': 'local_library'},
    ]);
    expect(await fixture.workspace.setFavoritesOnly(false), isTrue);
    expect(
      (fixture.core.automationConfig!['rules'] as List).first['sources'],
      original['sources'],
    );
    await fixture.workspace.applySharedPreferences(favoritesOnly: false);
    expect(
      (fixture.core.automationConfig!['rules'] as List).first['sources'],
      original['sources'],
    );
    expect(fixture.workspace.view.favoritesOnly, isFalse);
  });

  test('default details and quick controls edit one policy without losing raw data', () async {
    final fixture = await _open();
    final config = fixture.runtime.config!.toJson();
    final policies = config['rules']! as List;
    final original = (policies.first as Map).cast<String, Object?>();
    original['pluginPolicy'] = {'keep': 'default extension'};
    original['triggers'] = [
      {'type': 'interval_seconds', 'value': 60, 'timingExtension': true},
      {'type': 'on_wake', 'wakeExtension': 3},
    ];
    original['sources'] = [
      {'type': 'local_library', 'poolExtension': 'keep'},
      {'type': 'favorites', 'favoriteExtension': true},
    ];
    policies[0] = original;
    fixture.core.replaceExternally(config);
    await fixture.workspace.refreshRules();
    final baseline = fixture.workspace.view.defaultPolicy!;
    final draft = RuleEditorDraft(baseline);
    addTearDown(draft.dispose);
    draft.name.text = 'Everyday photographs';
    draft.triggers.first.controller.text = '90';
    draft.sources.add(
      const RotationRuleSource(
        RotationCandidateKind.sourceInstance,
        'another-source',
      ),
    );
    final candidate = draft.candidate(
      RuleEditorCatalog(
        displays: [],
        sourceNames: {},
        processingChoices: [],
        processorNames: {},
        placements: {'center'},
      ),
    );
    expect(
      await fixture.workspace.saveRule(candidate, baseline: baseline),
      isTrue,
    );
    expect(fixture.runtime.config!.defaultPolicyId, baseline.id);
    expect(fixture.workspace.view.defaultPolicy!.name, 'Everyday photographs');
    expect(fixture.workspace.view.rules, hasLength(1));
    expect(fixture.workspace.view.interval.inSeconds, 90);
    expect(candidate.toJson()['triggers'], [
      {'type': 'interval_seconds', 'value': 90},
      {'type': 'on_wake'},
    ]);
    expect(candidate.toJson()['sources'], [
      {'type': 'local_library'},
      {'type': 'favorites'},
      {'type': 'subscription', 'value': 'another-source'},
    ]);
    expect(
      await fixture.workspace.setInterval(const Duration(seconds: 45)),
      isTrue,
    );
    final saved = (fixture.core.automationConfig!['rules'] as List)
        .cast<Map>()
        .singleWhere((rule) => rule['id'] == baseline.id);
    expect(saved['name'], 'Everyday photographs');
    expect(saved['pluginPolicy'], {'keep': 'default extension'});
    expect(saved['sources'], [
      {'type': 'local_library', 'poolExtension': 'keep'},
      {'type': 'favorites', 'favoriteExtension': true},
      {'type': 'subscription', 'value': 'another-source'},
    ]);
    expect(saved['triggers'], [
      {'type': 'interval_seconds', 'value': 45, 'timingExtension': true},
      {'type': 'on_wake', 'wakeExtension': 3},
    ]);
    expect(fixture.core.automationConfig!['defaultPolicyId'], baseline.id);
    expect((fixture.core.automationConfig!['rules'] as List), hasLength(2));
  });

  test('default detail conflicts preserve the external policy and default identity', () async {
    final fixture = await _open();
    final baseline = fixture.workspace.view.defaultPolicy!;
    final config = fixture.runtime.config!.toJson();
    final policies = config['rules']! as List;
    policies[0] = {...(policies[0] as Map), 'name': 'External default'};
    fixture.core.replaceExternally(config);
    expect(
      await fixture.workspace.saveRule(
        baseline.copyWith(name: 'My default draft'),
        baseline: baseline,
      ),
      isFalse,
    );
    expect(fixture.core.automationConfig!['defaultPolicyId'], baseline.id);
    expect(
      (fixture.core.automationConfig!['rules'] as List).first['name'],
      'External default',
    );
    expect(fixture.core.saves, isEmpty);
    expect(
      fixture.workspace.view.error,
      contains('automation_rule_changed_externally'),
    );
  });

  test('editing an interval rejects a simultaneous external nested extension change', () async {
    final fixture = await _open();
    final config = fixture.runtime.config!.toJson();
    final policies = config['rules']! as List;
    final original = (policies.first as Map).cast<String, Object?>();
    original['triggers'] = [
      {'type': 'interval_seconds', 'value': 60, 'pluginTiming': 'initial'},
      {'type': 'on_wake', 'pluginWake': true},
    ];
    policies[0] = original;
    fixture.core.replaceExternally(config);
    await fixture.workspace.refreshRules();
    final baseline = fixture.workspace.view.defaultPolicy!;
    final edited = baseline.copyWith(
      triggers: [
        baseline.triggers.first.copyWith(value: 90),
        ...baseline.triggers.skip(1),
      ],
    );
    (original['triggers'] as List).first['pluginTiming'] = 'external';
    fixture.core.replaceExternally(config);
    expect(
      await fixture.workspace.saveRule(edited, baseline: baseline),
      isFalse,
    );
    expect(fixture.core.saves, isEmpty);
    final saved = (fixture.core.automationConfig!['rules'] as List).first;
    expect(saved['triggers'], [
      {'type': 'interval_seconds', 'value': 60, 'pluginTiming': 'external'},
      {'type': 'on_wake', 'pluginWake': true},
    ]);
    expect(
      fixture.workspace.view.error,
      contains('automation_rule_changed_externally:triggers'),
    );
  });

  test('maintenance closes the enabled runtime while the file picker is still held', () async {
    final files = _HeldImportFiles();
    final fixture = await _open(enabled: true, files: files);
    final draft = fixture.workspace.configurationDraft;
    await draft.load();
    final original = draft.source;
    final importing = draft.importFile(title: 'Import configuration');
    await files.started.future;
    addTearDown(() {
      if (!files.release.isCompleted) files.release.complete(null);
    });
    var suspended = false;
    final suspension = fixture.workspace.suspend().then(
      (_) => suspended = true,
    );
    expect(fixture.workspace.view.accepting, isFalse);
    expect(fixture.runtime.accepting, isFalse);
    expect(fixture.runtime.available, isFalse);
    expect(draft.accepting, isFalse);
    await fixture.runtime.event('timer');
    await Future<void>.delayed(Duration.zero);
    expect(suspended, isFalse);
    expect(fixture.core.plans, isEmpty);
    files.release.complete(
      const ImportedAutomationSource(
        path: '/picked/automation.json',
        text: '{"schemaVersion":1}',
      ),
    );
    await importing;
    await suspension;
    expect(
      draft.source,
      original,
      reason: 'A late import cannot replace the suspended draft',
    );
    expect(fixture.core.saves, isEmpty);
  });

  test('new rule priority follows the actual maximum when all explicit priorities are negative', () async {
    final fixture = await _open();
    final config = fixture.runtime.config!.toJson();
    final rules = config['rules']! as List;
    rules[1] = {...(rules[1] as Map).cast<String, Object?>(), 'priority': -10};
    rules.add(workspaceRule(id: 'lower').copyWith(priority: -20).toJson());
    fixture.core.replaceExternally(config);
    expect(await fixture.workspace.refreshRules(), isTrue);
    expect(fixture.workspace.newRule().priority, -9);
    expect(fixture.core.saves, isEmpty);
  });

  test('unavailable core retains legacy preferences without starting a fallback scheduler', () async {
    var savedState = 0, savedSettings = 0;
    final runtime = AutomationController(
      core: const UnavailableCoreBridge(),
      configurationPath: '/unused/automation.json',
      displayIds: () => const [],
      applyAction: (_, _) async =>
          fail('No fallback wallpaper execution is allowed'),
    );
    final workspace = AutomationWorkspaceController(
      runtime: runtime,
      newId: () => 'unused',
      persistState: () => savedState++,
      persistSettings: () => savedSettings++,
    );
    addTearDown(() async {
      await workspace.suspend();
      workspace.dispose();
    });
    workspace.restoreLegacy(
      enabled: true,
      interval: const Duration(seconds: 45),
      favoritesOnly: true,
      shuffle: false,
    );
    expect(savedState, 0);
    expect(savedSettings, 0);
    await workspace.initialize();
    expect(workspace.view.available, isFalse);
    expect(workspace.view.enabled, isTrue);
    expect(workspace.view.interval.inSeconds, 45);
    expect(workspace.view.favoritesOnly, isTrue);
    expect(workspace.view.shuffle, isFalse);
    await workspace.applySharedPreferences(
      intervalSeconds: 90000,
      shuffle: true,
    );
    expect(workspace.legacy.interval.inSeconds, 45);
    expect(workspace.legacy.shuffle, isTrue);
    expect(savedSettings, 1);
    workspace.noteManualPause();
    expect(workspace.view.enabled, isFalse);
    expect(savedState, 1);
    expect(runtime.config, isNull);
    expect(runtime.execution.running, isNull);
  });

  test(
    'basic interval edits preserve unknown nested trigger and policy data',
    () async {
      final fixture = await _open();
      final config = fixture.runtime.config!.toJson();
      final rules = config['rules']! as List;
      final policy = (rules.first as Map).cast<String, Object?>();
      policy['triggers'] = [
        {'type': 'interval_seconds', 'value': 60, 'pluginTiming': 'keep'},
        {
          'type': 'on_wake',
          'pluginWake': {'delay': 2},
        },
      ];
      policy['pluginPolicy'] = {'mode': 'custom'};
      rules[0] = policy;
      fixture.core.replaceExternally(config);

      expect(
        await fixture.workspace.setInterval(const Duration(seconds: 45)),
        isTrue,
      );
      final saved =
          (fixture.core.automationConfig!['rules'] as List).first as Map;
      expect(saved['triggers'], [
        {'type': 'interval_seconds', 'value': 45, 'pluginTiming': 'keep'},
        {
          'type': 'on_wake',
          'pluginWake': {'delay': 2},
        },
      ]);
      expect(saved['sources'], policy['sources']);
      expect(saved['pluginPolicy'], {'mode': 'custom'});
      expect(
        fixture.core.automationConfig!['pluginOptions'],
        config['pluginOptions'],
      );
    },
  );

  test('pause is accepted while an automatic plan is still running', () async {
    final fixture = await _open(enabled: true);
    final started = Completer<void>();
    final release = Completer<Object?>();
    fixture.core.onPlan = (_) {
      if (!started.isCompleted) started.complete();
      return release.future;
    };
    addTearDown(() {
      if (!release.isCompleted)
        release.complete({'actions': <Object?>[], 'nextCheckSeconds': 3600});
    });
    final automatic = fixture.runtime.event('timer');
    await started.future;
    expect(fixture.workspace.view.applying, isTrue);
    expect(fixture.workspace.view.busy, isFalse);
    expect(await fixture.workspace.setEnabled(false), isTrue);
    expect(fixture.workspace.view.enabled, isFalse);
    expect(fixture.core.automationConfig!['enabled'], isFalse);
    release.complete({'actions': <Object?>[], 'nextCheckSeconds': 3600});
    await automatic;
    expect(fixture.workspace.view.applying, isFalse);
  });

  test('changed-field conflicts reject stale rule drafts without replacing the external value', () async {
    final fixture = await _open();
    final baseline = fixture.workspace.view.rules.single;
    final config = fixture.runtime.config!.toJson();
    final rules = config['rules']! as List;
    rules[1] = {
      ...(rules[1] as Map).cast<String, Object?>(),
      'name': 'External name',
    };
    fixture.core.replaceExternally(config);

    expect(
      await fixture.workspace.saveRule(
        baseline.copyWith(name: 'Draft name'),
        baseline: baseline,
      ),
      isFalse,
    );
    expect(
      (fixture.core.automationConfig!['rules'] as List)[1]['name'],
      'External name',
    );
    expect(fixture.workspace.view.error, isNotNull);
    expect(fixture.core.saves, isEmpty);
  });

  test(
    'rule edits merge untouched external fields and preserve plugin data',
    () async {
      final fixture = await _open();
      final baseline = fixture.workspace.view.rules.single;
      final config = fixture.runtime.config!.toJson();
      final rules = config['rules']! as List;
      rules[1] = {
        ...(rules[1] as Map).cast<String, Object?>(),
        'priority': 19,
        'triggers': [
          {'type': 'on_wake', 'pluginWake': true},
        ],
      };
      fixture.core.replaceExternally(config);

      expect(
        await fixture.workspace.saveRule(
          baseline.copyWith(name: 'Draft name'),
          baseline: baseline,
        ),
        isTrue,
      );
      final saved = (fixture.core.automationConfig!['rules'] as List)[1] as Map;
      expect(saved['name'], 'Draft name');
      expect(saved['priority'], 19);
      expect(saved['triggers'], [
        {'type': 'on_wake', 'pluginWake': true},
      ]);
      expect(saved['pluginPolicy'], {'strength': 0.7});
    },
  );

  test(
    'remote rule and shared preference save failures propagate to sync',
    () async {
      final fixture = await _open();
      fixture.core.saveError = StateError('native configuration is read-only');
      await expectLater(
        fixture.workspace.applyRemoteRule(
          id: 'remote',
          deleted: false,
          payload: workspaceRule(id: 'remote').toJson(),
        ),
        throwsStateError,
      );
      await expectLater(
        fixture.workspace.applySharedPreferences(intervalSeconds: 45),
        throwsStateError,
      );
      expect(fixture.workspace.view.rules.map((rule) => rule.id), ['policy-1']);
      expect(fixture.workspace.view.interval.inSeconds, 60);
      expect(fixture.core.saves, isEmpty);
    },
  );

  test(
    'maintenance closes ingress and drains an accepted configuration save',
    () async {
      final fixture = await _open();
      final started = Completer<void>();
      final release = Completer<void>();
      fixture.core.beforeSave = () {
        if (!started.isCompleted) started.complete();
        return release.future;
      };
      addTearDown(() {
        if (!release.isCompleted) release.complete();
      });
      final save = fixture.workspace.setInterval(const Duration(seconds: 45));
      await started.future;
      var suspended = false;
      final suspend = fixture.workspace.suspend().then((_) => suspended = true);
      await Future<void>.delayed(Duration.zero);
      expect(fixture.workspace.view.accepting, isFalse);
      expect(suspended, isFalse);
      expect(await fixture.workspace.setShuffle(false), isFalse);
      release.complete();
      expect(await save, isTrue);
      await suspend;
      expect(fixture.core.saves, hasLength(1));
      await fixture.workspace.resume();
      expect(fixture.workspace.view.accepting, isTrue);
      expect(fixture.workspace.view.interval.inSeconds, 45);
    },
  );

  test('rotation_rule sync strips display targets, placement, and adaptation and keeps them display-local on apply', () async {
    final fixture = await _open();
    final localRule = workspaceRule(id: 'policy-1').copyWith(
      targetDisplayIds: const ['local-screen-1'],
      placement: 'fit',
      adaptation: const {
        'type': 'processor',
        'plugin_id': 'p',
        'option_id': 'o',
      },
    );
    expect(encodePortableRotationRulePayload(localRule), {
      for (final entry in localRule.toJson().entries)
        if (entry.key != 'target_display_ids' &&
            entry.key != 'placement' &&
            entry.key != 'adaptation')
          entry.key: entry.value,
    });

    // Remote new rule cannot inject remote target_display_ids, placement, or processor adaptation.
    await fixture.workspace.applyRemoteRule(
      id: 'remote-new',
      deleted: false,
      payload: {
        ...workspaceRule(id: 'remote-new').toJson(),
        'target_display_ids': ['other-pc-screen'],
        'placement': 'center',
        'adaptation': {
          'type': 'processor',
          'plugin_id': 'org.other.proc',
          'option_id': 'opt',
        },
      },
    );
    final added = fixture.runtime.config!.policies.singleWhere(
      (p) => p.rule.id == 'remote-new',
    );
    expect(added.rule.targetDisplayIds, isEmpty);
    expect(added.rule.placement, 'fill');
    expect(added.rule.adaptation, {'type': 'display_default'});

    // Existing local rule preserves its local display targets, placement, and native adaptation.
    await fixture.workspace.saveRule(
      fixture.workspace.view.rules
          .singleWhere((r) => r.id == 'policy-1')
          .copyWith(
            targetDisplayIds: const ['local-display-a'],
            placement: 'stretch',
            nativePlacement: true,
          ),
    );
    await fixture.workspace.applyRemoteRule(
      id: 'policy-1',
      deleted: false,
      payload: {
        ...workspaceRule(id: 'policy-1', name: 'Renamed Remote').toJson(),
        'target_display_ids': ['other-pc-screen'],
        'placement': 'tile',
        'adaptation': {'type': 'display_default'},
      },
    );
    final updated = fixture.runtime.config!.policies.singleWhere(
      (p) => p.rule.id == 'policy-1',
    );
    expect(updated.rule.name, 'Renamed Remote');
    expect(updated.rule.targetDisplayIds, ['local-display-a']);
    expect(updated.rule.placement, 'stretch');
    expect(updated.rule.adaptation, isNull);

    // Per-device cloud overrides restore rule targeting/placement/adaptation
    // regardless of whether they arrive before or after rotation_rule.
    await fixture.workspace.applyRemoteDeviceRuleOverrides({
      'hydrate-before': {
        'target_display_ids': ['local-mon-2'],
        'placement': 'fit',
        'adaptation': {
          'type': 'processor',
          'plugin_id': 'img',
          'option_id': 'cover',
        },
      },
      'policy-1': {
        'target_display_ids': ['local-mon-1'],
        'placement': 'center',
        'adaptation': {'type': 'display_default'},
      },
    });
    final updatedAfterOverride = fixture.runtime.config!.policies.singleWhere(
      (p) => p.rule.id == 'policy-1',
    );
    expect(updatedAfterOverride.rule.targetDisplayIds, ['local-mon-1']);
    expect(updatedAfterOverride.rule.placement, 'center');
    expect(updatedAfterOverride.rule.adaptation, {'type': 'display_default'});

    await fixture.workspace.applyRemoteRule(
      id: 'hydrate-before',
      deleted: false,
      payload: workspaceRule(id: 'hydrate-before').toJson(),
    );
    final hydratedBefore = fixture.runtime.config!.policies.singleWhere(
      (p) => p.rule.id == 'hydrate-before',
    );
    expect(hydratedBefore.rule.targetDisplayIds, ['local-mon-2']);
    expect(hydratedBefore.rule.placement, 'fit');
    expect(hydratedBefore.rule.adaptation, {
      'type': 'processor',
      'plugin_id': 'img',
      'option_id': 'cover',
    });
  });
}
