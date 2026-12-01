import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:still_desktop/features/automation_workspace/configuration_draft.dart';
import 'package:still_desktop/models/automation_config.dart';
import 'package:still_desktop/services/automation_configuration_files.dart';
import 'package:still_desktop/services/automation_controller.dart';
import 'package:still_desktop/services/core_bridge.dart';

const _original = '{"schemaVersion":1,"enabled":false,"rules":[]}';
const _edited = '{"schemaVersion":1,"enabled":true,"rules":[]}';

void main() {
  test('suspend drains accepted preview and drops its late result, retaining dirty text', () async {
    final runtime = _Runtime();
    final files = _Files();
    final draft = AutomationConfigurationDraft(
      controller: runtime,
      files: files,
    );
    addTearDown(() {
      draft.dispose();
      runtime.dispose();
    });
    await draft.load();
    draft.edit(_edited);
    runtime.previewGate = Completer<Map<String, Object?>>();
    final preview = draft.previewDraft();
    var drained = false;
    final pause = draft.suspend().then((_) => drained = true);
    await Future<void>.delayed(Duration.zero);
    expect(drained, isFalse);
    expect(draft.canPerform, isFalse);
    expect(draft.textEditable, isFalse);
    draft.edit(_original);
    expect(draft.source, _edited);
    await draft.load();
    await draft.save();
    await draft.restore();
    await draft.importFile(title: 'Import');
    await draft.exportFile(title: 'Export');
    await draft.copy();
    expect(runtime.reads, 1);
    expect(runtime.saves, 0);
    expect(runtime.restores, 0);
    expect(files.imports, 0);
    expect(files.exports, 0);
    runtime.previewGate!.complete({
      'decisions': [
        {'name': 'obsolete'},
      ],
    });
    await preview;
    await pause;
    expect(draft.preview, isNull);
    expect(draft.source, _edited);
    expect(draft.dirty, isTrue);
    draft.resume();
    expect(draft.canPerform, isTrue);
    expect(draft.textEditable, isTrue);
    expect(draft.source, _edited);
    expect(draft.dirty, isTrue);
    draft.edit('$_edited ');
    expect(draft.source, '$_edited ');
    expect(draft.dirty, isTrue);
  });

  test(
    'an accepted import cannot overwrite the draft after maintenance starts',
    () async {
      final runtime = _Runtime();
      final files = _Files()
        ..importGate = Completer<ImportedAutomationSource?>();
      final draft = AutomationConfigurationDraft(
        controller: runtime,
        files: files,
      );
      addTearDown(() {
        draft.dispose();
        runtime.dispose();
      });
      await draft.load();
      draft.edit(_edited);
      final importing = draft.importFile(title: 'Import');
      final pause = draft.suspend();
      files.importGate!.complete(
        const ImportedAutomationSource(
          path: '/import.json',
          text: '{"late":true}',
        ),
      );
      await importing;
      await pause;
      expect(draft.source, _edited);
      expect(draft.baseRevision, 'r1');
      expect(draft.status, isNull);
      draft.resume();
      expect(draft.dirty, isTrue);
    },
  );

  test(
    'dirty text and captured revision survive external changes while suspended',
    () async {
      final runtime = _Runtime();
      final draft = AutomationConfigurationDraft(controller: runtime);
      addTearDown(() {
        draft.dispose();
        runtime.dispose();
      });
      await draft.load();
      draft.edit(_edited);
      await draft.suspend();
      runtime.external(_original, 'r2');
      draft.resume();
      expect(draft.source, _edited);
      expect(draft.baseRevision, 'r1');
      expect(draft.externalChange, isTrue);
      await draft.save();
      expect(draft.dirty, isTrue);
      expect(runtime.savedRevision, 'r1');
      expect(draft.error.toString(), contains('automation_revision_conflict'));
      await draft.load();
      expect(draft.source, _original);
      expect(draft.baseRevision, 'r2');
      expect(draft.externalChange, isFalse);
    },
  );

  test(
    'runtime maintenance cannot be bypassed by a directly used draft',
    () async {
      final runtime = _Runtime();
      final files = _Files();
      final draft = AutomationConfigurationDraft(
        controller: runtime,
        files: files,
      );
      addTearDown(() {
        draft.dispose();
        runtime.dispose();
      });
      await draft.load();
      draft.edit(_edited);
      await runtime.suspend();
      expect(draft.textEditable, isFalse);
      draft.edit(_original);
      expect(draft.source, _edited);
      expect(draft.canPerform, isFalse);
      draft.resume();
      expect(draft.canPerform, isFalse);
      await draft.save();
      await draft.load();
      await draft.previewDraft();
      await draft.restore();
      await draft.importFile(title: 'Import');
      await draft.exportFile(title: 'Export');
      await draft.copy();
      expect(runtime.reads, 1);
      expect(runtime.saves, 0);
      expect(runtime.previews, 0);
      expect(runtime.restores, 0);
      expect(files.imports, 0);
      expect(files.exports, 0);
    },
  );

  test('closing a presentation does not dispose borrowed runtime or publish late I/O', () async {
    final runtime = _Runtime();
    final draft = AutomationConfigurationDraft(controller: runtime);
    addTearDown(runtime.dispose);
    await draft.load();
    draft.edit(_edited);
    runtime.previewGate = Completer<Map<String, Object?>>();
    final preview = draft.previewDraft();
    var notifications = 0;
    draft.addListener(() => notifications++);
    draft.dispose();
    final before = notifications;
    runtime.previewGate!.complete({'decisions': []});
    await preview;
    expect(notifications, before);
    expect(draft.preview, isNull);
    expect(runtime.accepting, isTrue);
    expect(await runtime.reload(schedule: false), isTrue);
  });

  test(
    'maintenance drops an accepted read rather than replacing current text',
    () async {
      final runtime = _Runtime();
      final draft = AutomationConfigurationDraft(controller: runtime);
      addTearDown(() {
        draft.dispose();
        runtime.dispose();
      });
      await draft.load();
      draft.edit(_edited);
      runtime.readGate = Completer<({String text, String revision})>();
      final reloading = draft.load();
      await Future<void>.delayed(Duration.zero);
      final pause = draft.suspend();
      runtime.readGate!.complete((text: _original, revision: 'late'));
      await reloading;
      await pause;
      expect(draft.source, _edited);
      expect(draft.baseRevision, 'r1');
      expect(draft.dirty, isTrue);
    },
  );
}

class _Runtime extends AutomationController {
  _Runtime()
    : super(
        core: const UnavailableCoreBridge(),
        configurationPath: '/unused/automation.json',
        displayIds: () => [],
        applyAction: (_, _) async {},
      );
  String source = _original, currentRevision = 'r1';
  String? savedRevision;
  int reads = 0, saves = 0, previews = 0, restores = 0;
  Completer<Map<String, Object?>>? previewGate;
  Completer<({String text, String revision})>? readGate;
  @override
  String get revision => currentRevision;
  @override
  AutomationConfig get config => AutomationConfig.fromJson({
    'schemaVersion': 1,
    'enabled': false,
    'rules': [],
  });
  @override
  Future<bool> reload({bool schedule = true}) async => true;
  @override
  Future<({String text, String revision})> readEditingSource() async {
    reads++;
    return readGate?.future ?? (text: source, revision: currentRevision);
  }

  @override
  Future<bool> applyJson(
    String value, {
    required String expectedRevision,
  }) async {
    saves++;
    savedRevision = expectedRevision;
    if (expectedRevision != currentRevision) {
      error = 'automation_revision_conflict';
      notifyListeners();
      return false;
    }
    source = value;
    currentRevision = 'saved';
    notifyListeners();
    return true;
  }

  @override
  Future<Map<String, Object?>> previewJson(
    String source, {
    String event = 'timer',
  }) async {
    previews++;
    return previewGate?.future ?? {'decisions': []};
  }

  @override
  Future<bool> restoreLastValid() async {
    restores++;
    return true;
  }

  void external(String value, String revision) {
    source = value;
    currentRevision = revision;
    notifyListeners();
  }
}

class _Files implements AutomationConfigurationFiles {
  int imports = 0, exports = 0;
  Completer<ImportedAutomationSource?>? importGate;
  @override
  Future<ImportedAutomationSource?> importJson({required String title}) async {
    imports++;
    return importGate?.future;
  }

  @override
  Future<String?> exportJson(String source, {required String title}) async {
    exports++;
    return '/saved.json';
  }
}
