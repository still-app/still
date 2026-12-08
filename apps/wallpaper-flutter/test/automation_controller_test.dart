import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:still_desktop/models/core_rule_action.dart';
import 'package:still_desktop/services/automation_controller.dart';
import 'package:still_desktop/services/core_bridge.dart';
import 'package:still_desktop/services/wallpaper_execution_queue.dart';

Map<String, Object?> _clone(Map<String, Object?> value) =>
    (jsonDecode(jsonEncode(value)) as Map).cast<String, Object?>();

Map<String, Object?> _config({bool enabled = true}) => {
  'schemaVersion': 1,
  'enabled': enabled,
  'defaultPolicyId': 'default-policy',
  'rules': [
    {
      'id': 'default-policy',
      'name': 'Default rotation',
      'enabled': true,
      'priority': -2147483648,
      'target_display_ids': <String>[],
      'triggers': [
        {'type': 'interval_seconds', 'value': 30},
        {'type': 'on_wake'},
      ],
      'sources': [
        {'type': 'local_library'},
      ],
      'selection_mode': 'sequential',
      'avoid_recent_count': 1,
      'placement': 'fill',
      'updated_at': '2026-11-23T00:00:00.000Z',
      'deleted_at': null,
      'adaptation': {'type': 'display_default'},
      'pluginPolicy': {'strength': 0.7},
    },
  ],
  'pluginOptions': {
    'example.policy': {'weight': 3},
  },
};

Map<String, Object?> _plan([List<Map<String, Object?>> actions = const []]) => {
  'actions': actions,
  'nextCheckSeconds': 86400,
  'decisions': <Object?>[],
};

Map<String, Object?> _action(String id) => {
  'ruleId': 'default-policy',
  'assetId': id,
  'title': id,
  'imagePath': '/unused/$id.png',
  'sourcePageUrl': null,
  'displayIds': ['screen-1'],
  'placement': 'fill',
  'adaptation': {'type': 'display_default'},
};

class _Call {
  _Call(this.operation, this.arguments);
  final String operation;
  final Map<String, Object?> arguments;
}

/// A persistence/protocol double: plans are supplied explicitly so these tests
/// exercise controller ordering without duplicating Rust's selection algorithm.
class _FakeCore implements CoreBridge {
  _FakeCore(Map<String, Object?> initial) : config = _clone(initial);
  Map<String, Object?> config;
  String revision = 'revision-1';
  int _version = 1;
  Object? readError;
  Future<void> Function()? beforeNextRead, beforeNextSave, beforeNextRestore;
  Map<String, Object?>? restoredConfig;
  bool conflictOnNextSave = false;
  Future<Object?> Function(Map<String, Object?> arguments)? onPlan, onPreview;
  final calls = <_Call>[];

  @override
  bool get available => true;
  Iterable<_Call> operation(String name) =>
      calls.where((call) => call.operation == name);
  Map<String, Object?> get document => {
    'config': _clone(config),
    'revision': revision,
  };

  void replaceExternally(Map<String, Object?> replacement) {
    config = _clone(replacement);
    revision = 'revision-${++_version}';
  }

  @override
  Future<Object?> request(
    String operation, [
    Map<String, Object?> arguments = const {},
  ]) async {
    calls.add(_Call(operation, _clone(arguments)));
    switch (operation) {
      case 'get_automation':
        final beforeRead = beforeNextRead;
        beforeNextRead = null;
        await beforeRead?.call();
        if (readError case final error?) throw error;
        return document;
      case 'save_automation':
        final beforeSave = beforeNextSave;
        beforeNextSave = null;
        await beforeSave?.call();
        if (conflictOnNextSave) {
          conflictOnNextSave = false;
          replaceExternally({...config, 'externalChange': 'preserve me'});
        }
        if (arguments['expected_revision'] != revision) {
          throw StateError('Configuration changed since it was opened');
        }
        config = _clone((arguments['config'] as Map).cast<String, Object?>());
        revision = 'revision-${++_version}';
        return document;
      case 'restore_automation':
        final beforeRestore = beforeNextRestore;
        beforeNextRestore = null;
        await beforeRestore?.call();
        if (restoredConfig case final restored?) config = _clone(restored);
        revision = 'revision-${++_version}';
        return document;
      case 'plan_rules':
        return onPlan?.call(arguments) ?? _plan();
      case 'preview_automation':
        return onPreview?.call(arguments) ?? _plan();
      default:
        throw UnsupportedError(operation);
    }
  }
}

class _Harness {
  _Harness(this.directory, this.core);
  final Directory directory;
  final _FakeCore core;
  final controllers = <AutomationController>[];
  String get path =>
      '${directory.path}${Platform.pathSeparator}automation.json';

  static Future<_Harness> create({bool enabled = true}) async {
    final harness = _Harness(
      await Directory.systemTemp.createTemp('still-automation-test-'),
      _FakeCore(_config(enabled: enabled)),
    );
    addTearDown(() async {
      for (final controller in harness.controllers) {
        await controller.suspend();
        controller.dispose();
      }
      await harness.directory.delete(recursive: true);
    });
    return harness;
  }

  Future<AutomationController> open({
    Future<void> Function(CoreRuleAction, WallpaperExecutionLease)? apply,
  }) async {
    final controller = AutomationController(
      core: core,
      configurationPath: path,
      displayIds: () => ['screen-1', 'screen-2'],
      applyAction: apply ?? (_, _) async {},
    );
    controllers.add(controller);
    await controller.initialize(const {'intervalSeconds': 30});
    return controller;
  }
}

void main() {
  test('basic edits read the latest revision and preserve external advanced settings', () async {
    final harness = await _Harness.create(enabled: false);
    final controller = await harness.open();
    final external = _clone(harness.core.config);
    external['futureFeature'] = {'preset': 'landscape'};
    (external['rules'] as List).first['triggers'].add({
      'type': 'daily_time',
      'value': '09:15',
    });
    harness.core.replaceExternally(external);
    final externalRevision = harness.core.revision;

    expect(
      await controller.update((config) {
        final policy = config.defaultPolicy!;
        return config.upsert(
          policy.withRule(policy.rule.copyWith(name: 'Edited')),
        );
      }, schedule: false),
      isTrue,
    );
    final saved = harness.core.operation('save_automation').single.arguments;
    expect(saved['expected_revision'], externalRevision);
    expect(controller.revision, harness.core.revision);
    expect(harness.core.config['futureFeature'], external['futureFeature']);
    expect(harness.core.config['pluginOptions'], external['pluginOptions']);
    final policy = controller.config!.defaultPolicy!;
    expect(policy.rule.name, 'Edited');
    expect(policy.rule.triggers, hasLength(3));
    expect(policy.toJson()['pluginPolicy'], {'strength': 0.7});
    expect(policy.usesDisplayDefault, isTrue);
  });

  test('invalid external configuration stops automation but permits manual wallpaper actions', () async {
    final harness = await _Harness.create();
    final controller = await harness.open();
    harness.core.readError = const FormatException('Broken automation.json');
    expect(await controller.reload(), isFalse);
    expect(controller.available, isFalse);
    expect(controller.enabled, isFalse);
    await controller.event('timer');
    var manualCalls = 0;
    final result = await controller.manual(
      WallpaperExecutionKind.manualDesktop,
      (lease) async {
        lease.checkpoint();
        manualCalls++;
        lease.commit();
        return 'manually applied';
      },
    );
    expect(result, 'manually applied');
    expect(manualCalls, 1);
    expect(controller.enabled, isFalse);
    expect(controller.error, contains('Broken automation.json'));
    expect(harness.core.operation('plan_rules'), isEmpty);
    expect(harness.core.operation('save_automation'), isEmpty);
  });

  test('manual intent cancels an in-flight plan and queued lifecycle work before either applies', () async {
    final harness = await _Harness.create();
    final entered = Completer<void>(), release = Completer<Object?>();
    harness.core.onPlan = (_) {
      entered.complete();
      return release.future;
    };
    final applied = <String>[];
    final controller = await harness.open(
      apply: (action, lease) async {
        applied.add(action.assetId);
        lease.commit();
      },
    );
    final timer = controller.event('timer', scheduleNext: false);
    await entered.future;
    final queuedWake = controller.event('wake', scheduleNext: false);
    final manual = controller.manual(WallpaperExecutionKind.manualDesktop, (
      lease,
    ) async {
      applied.add('manual');
      lease.commit();
    });
    release.complete(_plan([_action('stale-automatic')]));
    await Future.wait([timer, queuedWake, manual]);
    expect(applied, ['manual']);
    expect(harness.core.operation('plan_rules'), hasLength(1));
    expect(controller.enabled, isFalse);
    expect(harness.core.config['enabled'], isFalse);
  });

  test('committed automatic persistence finishes before manual work and remaining actions are cancelled', () async {
    final harness = await _Harness.create();
    harness.core.onPlan = (_) async =>
        _plan([_action('first'), _action('stale-second')]);
    final committed = Completer<void>(), releasePersistence = Completer<void>();
    final order = <String>[];
    final controller = await harness.open(
      apply: (action, lease) async {
        order.add(action.assetId);
        lease.commit();
        committed.complete();
        await releasePersistence.future;
        lease.checkpoint();
        order.add('history-persisted');
      },
    );
    final automatic = controller.event('timer', scheduleNext: false);
    await committed.future;
    final manual = controller.manual(WallpaperExecutionKind.manualDesktop, (
      lease,
    ) async {
      order.add('manual');
      lease.commit();
    });
    releasePersistence.complete();
    await Future.wait([automatic, manual]);
    expect(order, ['first', 'history-persisted', 'manual']);
  });

  test(
    'preview passes the unsaved draft to core without saving or applying it',
    () async {
      final harness = await _Harness.create(enabled: false);
      var applications = 0;
      final controller = await harness.open(
        apply: (_, _) async => applications++,
      );
      final before = _clone(harness.core.config),
          revision = controller.revision;
      final draft = {
        ...before,
        'enabled': true,
        'draftOnly': {'value': 4},
      };
      harness.core.onPreview = (_) async => _plan([_action('preview-image')]);
      final preview = await controller.previewJson(
        jsonEncode(draft),
        event: 'wake',
      );
      expect((preview['actions'] as List).single['assetId'], 'preview-image');
      final call = harness.core
          .operation('preview_automation')
          .single
          .arguments;
      expect(call['config'], draft);
      expect(call['event'], 'wake');
      expect(call['display_ids'], ['screen-1', 'screen-2']);
      expect(DateTime.tryParse(call['now']! as String), isNotNull);
      expect(harness.core.operation('save_automation'), isEmpty);
      expect(harness.core.operation('plan_rules'), isEmpty);
      expect(harness.core.config, before);
      expect(controller.config!.toJson(), before);
      expect(controller.revision, revision);
      expect(applications, 0);
      await expectLater(
        controller.previewJson('{invalid'),
        throwsFormatException,
      );
      expect(harness.core.operation('preview_automation'), hasLength(1));
    },
  );

  test('editor saves use the captured revision and preserve external data on conflict', () async {
    final harness = await _Harness.create(enabled: false);
    final controller = await harness.open();
    final captured = controller.revision!;
    final draft = {...controller.config!.toJson(), 'draftOnly': true};
    harness.core.replaceExternally({
      ...harness.core.config,
      'externalOnly': true,
    });
    final externalRevision = harness.core.revision;
    expect(
      await controller.applyJson(jsonEncode(draft), expectedRevision: captured),
      isFalse,
    );
    expect(
      harness.core
          .operation('save_automation')
          .single
          .arguments['expected_revision'],
      captured,
    );
    expect(harness.core.revision, externalRevision);
    expect(harness.core.config['externalOnly'], isTrue);
    expect(harness.core.config.containsKey('draftOnly'), isFalse);
    expect(controller.error, contains('changed since it was opened'));
    expect(await controller.reload(schedule: false), isTrue);
    expect(controller.revision, externalRevision);
  });

  test(
    'a concurrent external write also rejects a basic read-modify-save',
    () async {
      final harness = await _Harness.create(enabled: false);
      final controller = await harness.open();
      harness.core.conflictOnNextSave = true;
      expect(
        await controller.update(
          (config) => config.copyWith(enabled: true),
          schedule: false,
        ),
        isFalse,
      );
      expect(harness.core.config['enabled'], isFalse);
      expect(harness.core.config['externalChange'], 'preserve me');
      expect(controller.enabled, isFalse);
      expect(controller.error, contains('changed since it was opened'));
    },
  );

  test(
    'editor reads the actual broken UTF-8 source and its content revision',
    () async {
      final harness = await _Harness.create(enabled: false);
      final controller = await harness.open();
      const source = '{"故事":"未保存的损坏配置",';
      final bytes = utf8.encode(source);
      await File(harness.path).writeAsBytes(bytes);
      final editing = await controller.readEditingSource();
      expect(editing.text, source);
      expect(editing.revision, sha256.convert(bytes).toString());
      expect(editing.revision, isNot(controller.revision));
      await File(harness.path).writeAsBytes(List.filled(1024 * 1024 + 1, 32));
      await expectLater(controller.readEditingSource(), throwsFormatException);
    },
  );

  test(
    'resume grace is saved in UTC and survives a fresh controller',
    () async {
      final harness = await _Harness.create(enabled: false);
      final controller = await harness.open();
      final grace = DateTime.now().add(const Duration(minutes: 30));
      expect(await controller.setEnabled(true, resumeAfter: grace), isTrue);
      expect(controller.config!.resumeAfter, grace.toUtc());
      expect(
        harness.core.config['resumeAfter'],
        grace.toUtc().toIso8601String(),
      );
      await controller.suspend();
      final reopened = await harness.open();
      expect(reopened.enabled, isTrue);
      expect(reopened.config!.resumeAfter, grace.toUtc());
      expect(
        reopened.config!.toJson()['pluginOptions'],
        _config()['pluginOptions'],
      );
    },
  );

  test('explicit playback clears resume grace and uses a forced manual policy plan', () async {
    final harness = await _Harness.create(enabled: false);
    harness.core.config['resumeAfter'] = DateTime.now()
        .add(const Duration(days: 1))
        .toUtc()
        .toIso8601String();
    final applied = <String>[];
    harness.core.onPlan = (arguments) async => arguments['event'] == 'manual'
        ? _plan([_action('explicit-next')])
        : _plan();
    final controller = await harness.open(
      apply: (action, lease) async {
        applied.add(action.assetId);
        lease.commit();
      },
    );
    expect(await controller.setEnabled(true, startImmediately: true), isTrue);
    expect(controller.config!.resumeAfter, isNull);
    expect(harness.core.config['resumeAfter'], isNull);
    expect(applied, ['explicit-next']);
    final forced = harness.core
        .operation('plan_rules')
        .where((call) => call.arguments['event'] == 'manual')
        .single;
    expect(forced.arguments['force_rule_id'], 'default-policy');
    expect(controller.enabled, isTrue);
  });

  test(
    'one manual rotation step works while paused without resuming automation',
    () async {
      final harness = await _Harness.create(enabled: false);
      harness.core.onPlan = (_) async => _plan([_action('one-step')]);
      final applied = <String>[];
      final controller = await harness.open(
        apply: (action, lease) async {
          applied.add(action.assetId);
          lease.commit();
        },
      );
      await controller.rotateNow();
      expect(applied, ['one-step']);
      expect(harness.core.operation('save_automation'), isEmpty);
      expect(harness.core.config['enabled'], isFalse);
      expect(controller.enabled, isFalse);
      expect(
        harness.core.operation('plan_rules').single.arguments['event'],
        'manual',
      );
      expect(
        harness.core.operation('plan_rules').single.arguments['force_rule_id'],
        'default-policy',
      );
    },
  );

  test('master intents increment once while basic edits and unchanged reloads do not', () async {
    final harness = await _Harness.create(enabled: false);
    final controller = await harness.open();
    expect(controller.intentGeneration, 0);
    expect(
      await controller.update((config) => config.copyWith(), schedule: false),
      isTrue,
    );
    expect(controller.intentGeneration, 0);
    final pause = controller.setEnabled(false);
    expect(controller.intentGeneration, 1);
    expect(await pause, isTrue);
    expect(controller.intentGeneration, 1);
    await controller.reload(schedule: false);
    expect(controller.intentGeneration, 1);
    final expected = controller.intentGeneration + 1;
    final manual = controller.manual(
      WallpaperExecutionKind.manualDesktop,
      (_) async {},
    );
    expect(controller.intentGeneration, expected);
    await manual;
    expect(controller.intentGeneration, expected);
    expect(
      await controller.update(
        (config) => config.copyWith(enabled: true),
        schedule: false,
      ),
      isTrue,
    );
    expect(controller.intentGeneration, expected + 1);
  });

  test('JSON apply, restore and actual external reload invalidate older restoration intents', () async {
    final harness = await _Harness.create(enabled: false);
    final controller = await harness.open();
    final apply = controller.applyJson(
      jsonEncode(harness.core.config),
      expectedRevision: controller.revision!,
    );
    expect(controller.intentGeneration, 1);
    expect(await apply, isTrue);
    await controller.reload(schedule: false);
    expect(controller.intentGeneration, 1);
    final restore = controller.restoreLastValid();
    expect(controller.intentGeneration, 2);
    expect(await restore, isTrue);
    harness.core.replaceExternally({
      ...harness.core.config,
      'newPolicyMetadata': true,
    });
    expect(await controller.reload(schedule: false), isTrue);
    expect(controller.intentGeneration, 3);
    expect(await controller.reload(schedule: false), isTrue);
    expect(controller.intentGeneration, 3);
  });

  test(
    'a successful guarded restoration claims one intent and persists its grace',
    () async {
      final harness = await _Harness.create(enabled: false);
      final controller = await harness.open();
      final grace = DateTime.now().add(const Duration(minutes: 5));
      expect(
        await controller.setEnabled(
          true,
          resumeAfter: grace,
          ifIntentGeneration: 0,
        ),
        isTrue,
      );
      expect(controller.intentGeneration, 1);
      expect(controller.enabled, isTrue);
      expect(controller.config!.resumeAfter, grace.toUtc());
      await controller.reload(schedule: false);
      expect(controller.intentGeneration, 1);
      controller.error = 'Existing unrelated notice';
      final calls = harness.core.calls.length;
      expect(await controller.setEnabled(true, ifIntentGeneration: 0), isFalse);
      expect(harness.core.calls, hasLength(calls));
      expect(controller.intentGeneration, 1);
      expect(controller.error, 'Existing unrelated notice');
    },
  );

  test('a later pause wins while the guarded restoration is awaiting its configuration read', () async {
    final harness = await _Harness.create(enabled: false);
    final controller = await harness.open();
    final entered = Completer<void>(), release = Completer<void>();
    harness.core.beforeNextRead = () async {
      entered.complete();
      await release.future;
    };
    final restore = controller.setEnabled(
      true,
      ifIntentGeneration: controller.intentGeneration,
    );
    await entered.future;
    final pause = controller.setEnabled(false);
    expect(controller.intentGeneration, 1);
    release.complete();
    expect(await restore, isFalse);
    expect(await pause, isTrue);
    expect(controller.intentGeneration, 1);
    expect(controller.enabled, isFalse);
    expect(harness.core.config['enabled'], isFalse);
    expect(harness.core.operation('save_automation'), hasLength(1));
    expect(controller.error, isNull);
  });

  test('the generation guard is checked after earlier queued configuration work finishes', () async {
    final harness = await _Harness.create(enabled: false);
    final controller = await harness.open();
    final entered = Completer<void>(), release = Completer<void>();
    harness.core.beforeNextRead = () async {
      entered.complete();
      await release.future;
    };
    final basic = controller.update(
      (config) => config.copyWith(),
      schedule: false,
    );
    await entered.future;
    final restore = controller.setEnabled(true, ifIntentGeneration: 0);
    final pause = controller.setEnabled(false);
    release.complete();
    expect(await basic, isTrue);
    expect(await restore, isFalse);
    expect(await pause, isTrue);
    expect(controller.enabled, isFalse);
    expect(harness.core.operation('save_automation'), hasLength(2));
    expect(controller.error, isNull);
  });

  test('an external edit observed before the watcher runs also invalidates guarded restoration', () async {
    final harness = await _Harness.create(enabled: false);
    final controller = await harness.open();
    harness.core.replaceExternally({
      ...harness.core.config,
      'externalPauseReason': 'user',
    });
    expect(await controller.setEnabled(true, ifIntentGeneration: 0), isFalse);
    expect(harness.core.operation('save_automation'), isEmpty);
    expect(controller.intentGeneration, 1);
    expect(controller.config!.toJson()['externalPauseReason'], 'user');
    expect(controller.enabled, isFalse);
    expect(controller.error, isNull);
  });

  test('an older restoration cannot clear a later in-memory pause even if that pause fails to save', () async {
    final harness = await _Harness.create(enabled: false);
    final controller = await harness.open();
    final entered = Completer<void>(), release = Completer<void>();
    harness.core.beforeNextSave = () async {
      entered.complete();
      await release.future;
    };
    final restore = controller.setEnabled(true, ifIntentGeneration: 0);
    await entered.future;
    expect(controller.intentGeneration, 1);
    final pause = controller.setEnabled(false);
    expect(controller.intentGeneration, 2);
    harness.core.readError = StateError('Pause persistence unavailable');
    release.complete();
    expect(await restore, isTrue);
    expect(await pause, isFalse);
    expect(harness.core.config['enabled'], isTrue);
    expect(controller.enabled, isFalse);
    expect(controller.error, contains('Pause persistence unavailable'));
    expect(harness.core.operation('plan_rules'), isEmpty);
  });

  test('recovered history discards the remaining stale actions and replans without an error', () async {
    final harness = await _Harness.create();
    final replanned = Completer<void>();
    var plans = 0;
    harness.core.onPlan = (_) async {
      if (++plans == 1)
        return _plan([_action('recover-history'), _action('stale-next')]);
      replanned.complete();
      return _plan();
    };
    final attempted = <String>[];
    final controller = await harness.open(
      apply: (action, _) async {
        attempted.add(action.assetId);
        throw const WallpaperExecutionReplan();
      },
    );
    await controller.event('timer', scheduleNext: false);
    await replanned.future.timeout(const Duration(seconds: 2));
    await controller.idle;
    expect(attempted, ['recover-history']);
    expect(plans, 2);
    expect(controller.error, isNull);
  });

  test('a later explicit play discards the older guarded restoration and its grace', () async {
    final harness = await _Harness.create(enabled: false);
    final controller = await harness.open();
    final entered = Completer<void>(), release = Completer<void>();
    harness.core.beforeNextRead = () async {
      entered.complete();
      await release.future;
    };
    final restore = controller.setEnabled(
      true,
      resumeAfter: DateTime.now().add(const Duration(hours: 1)),
      ifIntentGeneration: 0,
    );
    await entered.future;
    final play = controller.setEnabled(true);
    release.complete();
    expect(await restore, isFalse);
    expect(await play, isTrue);
    expect(controller.intentGeneration, 1);
    expect(controller.enabled, isTrue);
    expect(controller.config!.resumeAfter, isNull);
    expect(harness.core.operation('save_automation'), hasLength(1));
  });

  test('explicit play still starts after adopting an external edit before its save', () async {
    final harness = await _Harness.create(enabled: false);
    final applied = <String>[];
    harness.core.onPlan = (arguments) async => arguments['event'] == 'manual'
        ? _plan([_action('explicit-play')])
        : _plan();
    final controller = await harness.open(
      apply: (action, lease) async {
        applied.add(action.assetId);
        lease.commit();
      },
    );
    harness.core.replaceExternally({
      ...harness.core.config,
      'externalMetadata': true,
    });
    expect(await controller.setEnabled(true, startImmediately: true), isTrue);
    expect(applied, ['explicit-play']);
    expect(controller.enabled, isTrue);
    expect(controller.config!.toJson()['externalMetadata'], isTrue);
  });

  for (final operation in ['applyJson', 'restoreLastValid']) {
    test(
      'an older $operation cannot clear a later pause after a successful save',
      () async {
        final harness = await _Harness.create(enabled: false);
        final controller = await harness.open();
        final entered = Completer<void>(), release = Completer<void>();
        Future<void> block() async {
          entered.complete();
          await release.future;
        }

        if (operation == 'applyJson') {
          harness.core.beforeNextSave = block;
        } else {
          harness.core.beforeNextRestore = block;
          harness.core.restoredConfig = _config();
        }
        final older = operation == 'applyJson'
            ? controller.applyJson(
                jsonEncode(_config()),
                expectedRevision: controller.revision!,
              )
            : controller.restoreLastValid();
        await entered.future;
        final pause = controller.setEnabled(false);
        harness.core.readError = StateError('Pause persistence unavailable');
        release.complete();
        expect(await older, isTrue);
        expect(await pause, isFalse);
        expect(harness.core.config['enabled'], isTrue);
        expect(controller.enabled, isFalse);
        expect(controller.intentGeneration, 2);
        expect(controller.error, contains('Pause persistence unavailable'));
        expect(harness.core.operation('plan_rules'), isEmpty);
      },
    );
  }

  test('maintenance rejects mutation and manual work until resumed', () async {
    final harness = await _Harness.create(enabled: false);
    final controller = await harness.open();
    await controller.suspend();
    expect(controller.available, isFalse);
    expect(await controller.setEnabled(true), isFalse);
    expect(
      await controller.applyJson(
        jsonEncode(_config()),
        expectedRevision: controller.revision!,
      ),
      isFalse,
    );
    var manualCalls = 0;
    await controller.manual(
      WallpaperExecutionKind.manualDesktop,
      (_) async => manualCalls++,
    );
    expect(manualCalls, 0);
    expect(harness.core.operation('save_automation'), isEmpty);
    await controller.resume();
    expect(controller.available, isTrue);
    await controller.manual(
      WallpaperExecutionKind.manualDesktop,
      (_) async => manualCalls++,
      pauseAutomation: false,
    );
    expect(manualCalls, 1);
  });

  test(
    'rotateNow forwards planned core actions directly through plan_rules',
    () async {
      final core = _FakeCore(_config());
      core.onPlan = (_) async => _plan([_action('planned-by-core')]);
      final applied = <String>[];
      final controller = AutomationController(
        core: core,
        configurationPath: 'automation.json',
        displayIds: () => ['screen-1'],
        applyAction: (action, lease) async {
          applied.add(action.assetId);
          lease.commit();
        },
      );
      addTearDown(() async {
        await controller.suspend();
        controller.dispose();
      });
      await controller.initialize(const {'intervalSeconds': 30});

      await controller.rotateNow();
      expect(applied, ['planned-by-core']);
      expect(core.operation('plan_rules'), hasLength(1));
    },
  );

  test(
    'cancelled automatic timer tick re-arms timer while automation remains enabled',
    () async {
      final harness = await _Harness.create(enabled: true);
      final planning = Completer<void>();
      final releasePlan = Completer<void>();
      final applied = Completer<String>();
      var planCount = 0;
      harness.core.onPlan = (_) async {
        planCount++;
        if (planCount == 1) {
          planning.complete();
          await releasePlan.future;
          return _plan([_action('stale')]);
        }
        return _plan([_action('recovered-after-cancel')]);
      };
      final controller = await harness.open(
        apply: (action, lease) async {
          if (!applied.isCompleted) applied.complete(action.assetId);
          lease.commit();
        },
      );

      final firstTick = controller.event('timer');
      await planning.future;

      // Read-only displayProbe must not cancel an in-flight automatic tick,
      // whereas a non-pausing platformChange supersedes it.
      final probe = controller.execution.run(
        WallpaperExecutionKind.displayProbe,
        (lease) async => lease.checkpoint(),
      );
      final nonPausingPlatform = controller.manual(
        WallpaperExecutionKind.platformChange,
        (_) async {},
        pauseAutomation: false,
      );
      releasePlan.complete();
      await Future.wait([firstTick, probe, nonPausingPlatform]);

      expect(controller.enabled, isTrue);
      expect(
        await applied.future.timeout(const Duration(seconds: 3)),
        'recovered-after-cancel',
      );
      expect(planCount, greaterThanOrEqualTo(2));
    },
  );

  test(
    'duplicate timer event while pending schedules follow-up after superseded tick unwinds',
    () async {
      final harness = await _Harness.create(enabled: true);
      final planning = Completer<void>();
      final releasePlan = Completer<void>();
      final applied = Completer<String>();
      var planCount = 0;
      harness.core.onPlan = (_) async {
        planCount++;
        if (planCount == 1) {
          planning.complete();
          await releasePlan.future;
          return _plan([_action('stale')]);
        }
        return _plan([_action('follow-up-timer')]);
      };
      final controller = await harness.open(
        apply: (action, lease) async {
          if (!applied.isCompleted) applied.complete(action.assetId);
          lease.commit();
        },
      );

      final firstTick = controller.event('timer');
      await planning.future;
      controller.execution.invalidateAutomatic();
      final duplicateTick = controller.event('timer');
      releasePlan.complete();
      await Future.wait([firstTick, duplicateTick]);

      expect(
        await applied.future.timeout(const Duration(seconds: 2)),
        'follow-up-timer',
      );
      expect(planCount, 2);
    },
  );
}
