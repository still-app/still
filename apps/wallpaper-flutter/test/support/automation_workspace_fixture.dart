import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:still_desktop/models/rotation_rule.dart';
import 'package:still_desktop/platform/portable_paths.dart';
import 'package:still_desktop/services/core_bridge.dart';
import 'package:still_desktop/state/still_app_state.dart';

import 'ui_test_core.dart';
import 'ui_test_persistence.dart';
import 'ui_test_platform.dart';

RotationRuleRecord workspaceRule({
  String id = 'policy-1',
  String name = 'Morning',
  Map<String, Object?>? adaptation,
}) => RotationRuleRecord(
  id: id,
  name: name,
  enabled: true,
  priority: 2,
  targetDisplayIds: const [],
  triggerKind: RotationTriggerKind.interval,
  triggerValue: 60,
  candidateKind: RotationCandidateKind.localLibrary,
  triggers: const [
    RotationRuleTrigger(RotationTriggerKind.interval, 60),
    RotationRuleTrigger(RotationTriggerKind.wake),
  ],
  sources: const [
    RotationRuleSource(RotationCandidateKind.localLibrary),
    RotationRuleSource(RotationCandidateKind.favorites),
  ],
  selectionMode: RotationSelectionMode.random,
  avoidRecentCount: 10,
  placement: 'center',
  updatedAt: DateTime.utc(2026),
  adaptation: adaptation,
);

Map<String, Object?> _copy(Map<String, Object?> value) =>
    (jsonDecode(jsonEncode(value)) as Map).cast<String, Object?>();

/// Uses the shared native protocol fixture, with a real canonical document so
/// draft text and the captured revision refer to the same bytes.
class AutomationWorkspaceCore extends MemoryCoreBridge {
  AutomationWorkspaceCore(this.file);

  final File file;
  Object? saveError;
  Future<void> Function()? beforeSave;
  Future<Object?> Function(Map<String, Object?>)? onPlan, onPreview;
  final saves = <Map<String, Object?>>[];
  final plans = <Map<String, Object?>>[];

  String get revision => sha256.convert(file.readAsBytesSync()).toString();

  void replaceExternally(Map<String, Object?> config) {
    automationConfig = _copy(config);
    automationRevision++;
    _writeDocument();
  }

  void _writeDocument() {
    final text = jsonEncode(automationConfig);
    file.parent.createSync(recursive: true);
    if (!file.existsSync() || file.readAsStringSync() != text) {
      file.writeAsStringSync(text);
    }
  }

  @override
  Future<Object?> request(
    String operation, [
    Map<String, Object?> arguments = const {},
  ]) async {
    if (operation == 'plan_rules') {
      plans.add(_copy(arguments));
      if (onPlan case final callback?) return callback(arguments);
    }
    if (operation == 'preview_automation' && onPreview != null) {
      return onPreview!(arguments);
    }
    if (operation == 'save_automation') {
      await beforeSave?.call();
      if (saveError case final failure?) throw failure;
      if (arguments['expected_revision'] != revision) {
        throw const CoreBridgeRequestException('automation_revision_conflict');
      }
      saves.add(_copy(arguments));
      await super.request(operation, {
        ...arguments,
        'expected_revision': '$automationRevision',
      });
    } else if (operation == 'get_automation') {
      await super.request(operation, arguments);
    } else {
      return super.request(operation, arguments);
    }
    _writeDocument();
    return {'config': _copy(automationConfig!), 'revision': revision};
  }
}

class AutomationWorkspaceFixture {
  AutomationWorkspaceFixture._(this.root, this.core, this.state);

  final Directory root;
  final AutomationWorkspaceCore core;
  final StillAppState state;
  bool _closed = false;

  static Future<AutomationWorkspaceFixture> create({
    RotationRuleRecord? defaultRule,
    List<RotationRuleRecord> rules = const [],
  }) async {
    final root = await Directory.systemTemp.createTemp(
      'still-automation-owner-',
    );
    final paths = PortablePaths.discover(root: root.path);
    final core = AutomationWorkspaceCore(File(paths.automationFile));
    core.replaceExternally({
      'schemaVersion': 1,
      'enabled': false,
      'defaultPolicyId': defaultRule?.id,
      'rules': [
        if (defaultRule != null) defaultRule.toJson(),
        ...rules.map((rule) => rule.toJson()),
      ],
      'pluginOptions': {
        'custom.policy': {'weight': 3},
      },
    });
    final state = StillAppState(
      wallpaperService: FakeWallpaperApplicationService(
        paths: paths,
        platform: const FakeWallpaperPlatform(),
      ),
      coreBridge: core,
      localLibraryRepository: const EmptyLocalLibraryStore(),
      stateRepository: MemoryAppStateRepository(),
      coreCacheStore: RecordingCoreCacheStore(),
      portableDataStore: RecordingPortableDataStore(),
      logSink: const MemoryLogSink(),
      startupService: MemoryStartupService(),
    );
    final fixture = AutomationWorkspaceFixture._(root, core, state);
    addTearDown(fixture.close);
    await state.initialize();
    return fixture;
  }

  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    try {
      await state.prepareToQuit();
    } finally {
      state.dispose();
      await root.delete(recursive: true);
    }
  }
}
