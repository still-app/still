import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart' show Locale;
import 'package:flutter_test/flutter_test.dart';
import 'package:still_desktop/capabilities/wallpaper_actions.dart';
import 'package:still_desktop/features/wallpaper_session/displays.dart';
import 'package:still_desktop/features/wallpaper_session/preview.dart';
import 'package:still_desktop/models/image_processor.dart';
import 'package:still_desktop/platform/portable_paths.dart';
import 'package:still_desktop/platform/wallpaper_platform.dart';
import 'package:still_desktop/services/automation_controller.dart';
import 'package:still_desktop/services/core_bridge.dart';
import 'package:still_desktop/services/image_processing_service.dart';
import 'package:still_desktop/services/wallpaper_execution_queue.dart';

import 'support/ui_test_platform.dart';
import 'support/wallpaper_presentation_fixture.dart'
    show presentationA, presentationB, naturalChoice, blurChoice, previewPlugin;

const _one = DisplayDescriptor(
  id: 'one',
  name: 'Main',
  width: 2560,
  height: 1440,
  scale: 1.5,
  isPrimary: true,
);
const _two = DisplayDescriptor(
  id: 'two',
  name: 'Other',
  width: 1920,
  height: 1200,
  scale: 2,
  isPrimary: false,
);
const _target = WallpaperTarget(id: 'two', name: 'Other');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'explicit asset and physical pixels render without gallery or persistence',
    () async {
      final f = await _Fixture.create();
      expect(
        await f.preview.render(presentationB, target: _target),
        '/preview.png',
      );
      expect(f.application.materialized, [presentationB.id]);
      expect(
        f.core.renders.single,
        containsPair('input', presentationB.assetPath),
      );
      expect(f.core.renders.single, containsPair('width', 1920));
      expect(f.core.renders.single, containsPair('height', 1200));
      expect(f.core.renders.single, containsPair('preview_max_edge', 1600));
      expect(f.preview.view.busy, isFalse);
      expect(f.core.writes, 0);
      expect(f.platform.calls, isEmpty);
    },
  );

  test('temporary choices never change per-screen defaults', () async {
    final f = await _Fixture.create();
    await f.processing.select(naturalChoice, 'one');
    await f.processing.select(blurChoice, 'two');
    final saved = f.core.preferences;
    final writes = f.core.writes;
    f.displays.select('two');
    expect(f.preview.view.choice!.key, blurChoice.key);
    f.preview.selectChoice(naturalChoice);
    expect(f.preview.view.hasOverride, isTrue);
    expect(f.processing.choiceFor('two')!.key, blurChoice.key);
    await f.preview.render(presentationA, target: _target);
    expect(f.core.renders.last['option'], naturalChoice.id);
    f.displays.select('one');
    expect(f.preview.view.hasOverride, isFalse);
    expect(f.preview.view.choice!.key, naturalChoice.key);
    f.preview.selectChoice(blurChoice);
    expect(f.preview.view.hasOverride, isTrue);
    f.displays.select('two');
    expect(f.preview.view.hasOverride, isFalse);
    expect(f.preview.view.choice!.key, blurChoice.key);
    expect(f.processing.choiceFor('one')!.key, naturalChoice.key);
    expect(f.processing.choiceFor('two')!.key, blurChoice.key);
    f.preview.resetChoice();
    expect(f.preview.view.hasOverride, isFalse);
    expect(f.preview.view.choice!.key, blurChoice.key);
    expect(f.core.preferences, saved);
    expect(f.core.writes, writes);
  });

  test(
    'revision tracks render inputs, not progress or unrelated queue activity',
    () async {
      final f = await _Fixture.create();
      var revision = f.preview.view.configurationRevision;
      final foreign = Completer<void>();
      final preparation = f.processing.enhancements.track(
        'another',
        () => foreign.future,
      );
      expect(f.preview.view.configurationRevision, revision);
      foreign.complete();
      await preparation;
      final queueGate = Completer<void>();
      final queue = f.automation.execution.run(
        WallpaperExecutionKind.manualDesktop,
        (_) => queueGate.future,
      );
      await _until(() => !f.preview.view.canSelect);
      expect(f.preview.view.configurationRevision, revision);
      queueGate.complete();
      await queue;
      f.preview.selectChoice(blurChoice);
      expect(f.preview.view.configurationRevision, greaterThan(revision));
      revision = f.preview.view.configurationRevision;
      f.preview.selectChoice(blurChoice);
      expect(f.preview.view.configurationRevision, revision);
      f.displays.select('two');
      expect(f.preview.view.configurationRevision, greaterThan(revision));
      revision = f.preview.view.configurationRevision;
      f.displays.replace(const [_two, _one]);
      expect(f.preview.view.configurationRevision, revision);
      f.locale.value = const Locale('zh');
      expect(f.preview.view.configurationRevision, revision);
      f.core.configuration['detail_strength'] = .8;
      await f.processing.enhancements.inspect(previewPlugin);
      f.preview.refresh();
      expect(f.preview.view.configurationRevision, greaterThan(revision));
    },
  );

  test(
    'cancel active owned worker preserves foreign plugin preparation',
    () async {
      final f = await _Fixture.create();
      f.core.renderGate = Completer<Object?>();
      final revision = f.preview.view.configurationRevision;
      final rendering = f.preview.render(presentationB, target: _target);
      final failure = expectLater(rendering, throwsStateError);
      await _until(() => f.core.renders.isNotEmpty);
      await _until(() => f.preview.view.progress == .6);
      final foreign = Completer<void>();
      final preparing = f.processing.enhancements.track(
        'another',
        () => foreign.future,
      );
      await f.preview.cancel();
      await failure;
      expect(f.core.cancelled, [previewPlugin]);
      expect(f.processing.enhancements.busy('another'), isTrue);
      expect(f.preview.view.busy, isFalse);
      expect(f.preview.view.configurationRevision, revision);
      foreign.complete();
      await preparing;
    },
  );

  test(
    'cancel queued preview cannot cancel another render of the same plugin',
    () async {
      final f = await _Fixture.create();
      f.core.renderGate = Completer<Object?>();
      final other = f.processing.render(
        '/foreign.png',
        _two,
        choice: naturalChoice,
      );
      await _until(() => f.core.renders.isNotEmpty);
      final ours = f.preview.render(presentationB, target: _target);
      await _until(() => f.application.materialized.isNotEmpty);
      await f.preview.cancel();
      expect(f.core.cancelled, isEmpty);
      expect(f.processing.enhancements.busy(previewPlugin), isTrue);
      f.core.renderGate!.complete({'path': '/foreign-result.png'});
      expect(await other, '/foreign-result.png');
      expect(await ours, isNull);
      expect(f.core.renders, hasLength(1));
    },
  );

  test(
    'worker ownership ends before another same-plugin task can begin',
    () async {
      final f = await _Fixture.create();
      f.core.renderGate = Completer<Object?>();
      final rendering = f.preview.render(presentationB, target: _target);
      await _until(() => f.core.renders.isNotEmpty);
      final foreign = Completer<void>();
      Future<void>? preparation;
      Future<void>? cancellation;
      var transferred = false;
      void onWorkerChange() {
        if (!transferred && !f.processing.enhancements.busy(previewPlugin)) {
          transferred = true;
          preparation = f.processing.enhancements.track(
            previewPlugin,
            () => foreign.future,
          );
          cancellation = f.preview.cancel();
        }
      }

      f.processing.enhancements.addListener(onWorkerChange);
      f.core.renderGate!.complete({'path': '/finished.png'});
      await rendering;
      await cancellation;
      expect(transferred, isTrue);
      expect(f.core.cancelled, isEmpty);
      expect(f.processing.enhancements.busy(previewPlugin), isTrue);
      f.processing.enhancements.removeListener(onWorkerChange);
      foreign.complete();
      await preparation;
    },
  );

  test(
    'suspend closes entry, detaches listeners and drains own materialization',
    () async {
      final f = await _Fixture.create();
      f.application.gate = Completer<String>();
      final ours = f.preview.render(presentationA, target: _target);
      await _until(() => f.application.materialized.isNotEmpty);
      var drained = false;
      final suspending = f.preview.suspend().then((_) => drained = true);
      await Future<void>.delayed(Duration.zero);
      expect(drained, isFalse);
      expect(f.displays.listenerCount, 0);
      expect(f.preview.view.canSelect, isFalse);
      expect(await f.preview.render(presentationB, target: _target), isNull);
      f.application.gate!.complete('/original.png');
      expect(await ours, isNull);
      await suspending;
      expect(f.core.renders, isEmpty);
      f.preview.resume();
      expect(f.displays.listenerCount, 1);
      expect(f.preview.view.canSelect, isTrue);
      f.application.gate = null;
      expect(
        await f.preview.render(presentationB, target: _target),
        '/preview.png',
      );
    },
  );

  test(
    'missing physical target never falls back; unplugged render is discarded',
    () async {
      final f = await _Fixture.create();
      await expectLater(
        f.preview.render(
          presentationB,
          target: const WallpaperTarget(id: 'missing', name: 'Gone'),
        ),
        throwsStateError,
      );
      expect(f.application.materialized, isEmpty);
      f.core.renderGate = Completer<Object?>();
      final ours = f.preview.render(presentationB, target: _target);
      await _until(() => f.core.renders.isNotEmpty);
      f.displays.replace(const [_one]);
      f.core.renderGate!.complete({'path': '/obsolete.png'});
      expect(await ours, isNull);
      expect(f.core.renders.single['width'], 1920);
    },
  );

  test('dispose releases only presentation ownership, borrowed processing stays usable', () async {
    final f = await _Fixture.create();
    f.preview.dispose();
    f.previewDisposed = true;
    expect(f.displays.listenerCount, 0);
    expect(await f.preview.render(presentationB, target: _target), isNull);
    expect(
      await f.processing.render('/another.png', _one, choice: naturalChoice),
      '/preview.png',
    );
  });
}

class _Displays extends ChangeNotifier implements WallpaperDisplaySource {
  List<DisplayDescriptor> screens = const [_one, _two];
  String? selected = 'one';
  int listenerCount = 0;
  @override
  void addListener(VoidCallback listener) {
    listenerCount++;
    super.addListener(listener);
  }

  @override
  void removeListener(VoidCallback listener) {
    listenerCount--;
    super.removeListener(listener);
  }

  void select(String id) {
    selected = id;
    notifyListeners();
  }

  void replace(List<DisplayDescriptor> values) {
    screens = values;
    notifyListeners();
  }

  @override
  DisplayDescriptor? displayForTarget(String? id) => id == null
      ? screens.where((d) => d.isPrimary).firstOrNull ?? screens.firstOrNull
      : screens.where((d) => d.id == id).firstOrNull;
  @override
  WallpaperDisplaysView get view => WallpaperDisplaysView(
    displays: screens,
    capabilities: null,
    targetIndex: screens.indexWhere((d) => d.id == selected) + 1,
    targetId: selected,
    rememberedTargetId: selected,
    previewDisplay: displayForTarget(selected),
    availableFits: const [],
  );
}

class _Core implements CoreBridge {
  @override
  bool get available => true;
  final renders = <Map<String, Object?>>[];
  final cancelled = <String>[];
  final configuration = <String, Object?>{
    'execution': 'local',
    'detail_strength': .25,
  };
  Completer<Object?>? renderGate;
  String preferences = jsonEncode({
    'activated': [previewPlugin],
  });
  int writes = 0;
  @override
  Future<Object?> request(
    String operation, [
    Map<String, Object?> args = const {},
  ]) async {
    if (operation == 'get_setting') return preferences;
    if (operation == 'set_setting') {
      writes++;
      preferences = args['value']! as String;
      return null;
    }
    if (operation == 'render_image') {
      renders.add(Map.of(args));
      return renderGate?.future ?? {'path': '/preview.png'};
    }
    if (operation == 'image_enhancement') {
      switch (args['action']) {
        case 'inspect':
          return {
            'config': Map.of(configuration),
            'available_options': ['natural', 'blur'],
          };
        case 'status':
          return {'stage': 'rendering', 'fraction': .6};
        case 'cancel':
          cancelled.add(args['plugin_id']! as String);
          if (renderGate case final gate? when !gate.isCompleted)
            gate.completeError(StateError('cancelled'));
          return null;
      }
    }
    throw StateError('Unexpected request $operation $args');
  }
}

class _Materializer extends FakeWallpaperApplicationService {
  _Materializer({required super.paths, required super.platform});
  final materialized = <String>[];
  Completer<String>? gate;
  @override
  Future<String> materialize(asset) async {
    materialized.add(asset.id);
    return gate?.future ?? asset.assetPath;
  }
}

class _Fixture {
  _Fixture(
    this.root,
    this.core,
    this.processing,
    this.application,
    this.automation,
    this.displays,
    this.locale,
    this.preview,
    this.platform,
  );
  final Directory root;
  final _Core core;
  final ImageProcessingService processing;
  final _Materializer application;
  final AutomationController automation;
  final _Displays displays;
  final ValueNotifier<Locale?> locale;
  final WallpaperSessionPreview preview;
  final RecordingNativePlatform platform;
  bool previewDisposed = false;
  static Future<_Fixture> create() async {
    final root = await Directory.systemTemp.createTemp('still-preview-owner-');
    final paths = PortablePaths.discover(root: root.path);
    final core = _Core();
    final processing = ImageProcessingService(core, paths);
    await processing.load(const [
      ImageProcessorPlugin(
        id: previewPlugin,
        name: 'Test',
        version: '1',
        options: [naturalChoice, blurChoice],
        enhancement: {'kind': 'local'},
      ),
    ]);
    final platform = RecordingNativePlatform();
    final application = _Materializer(paths: paths, platform: platform);
    final automation = AutomationController(
      core: core,
      configurationPath: '${root.path}/unused.json',
      displayIds: () => ['one', 'two'],
      applyAction: (_, _) async {},
    );
    final displays = _Displays();
    final locale = ValueNotifier<Locale?>(const Locale('en'));
    final preview = WallpaperSessionPreview(
      application: application,
      processing: processing,
      automation: automation,
      displays: displays,
      locale: locale,
    );
    final f = _Fixture(
      root,
      core,
      processing,
      application,
      automation,
      displays,
      locale,
      preview,
      platform,
    );
    addTearDown(() async {
      if (f.core.renderGate case final gate? when !gate.isCompleted)
        gate.complete({'path': '/cleanup.png'});
      if (f.application.gate case final gate? when !gate.isCompleted)
        gate.complete('/cleanup.png');
      if (!f.previewDisposed) {
        await preview.suspend();
        preview.dispose();
      }
      await processing.suspend();
      processing.enhancements.dispose();
      automation.dispose();
      displays.dispose();
      locale.dispose();
      await root.delete(recursive: true);
    });
    return f;
  }
}

Future<void> _until(bool Function() condition) async {
  final watch = Stopwatch()..start();
  while (!condition() && watch.elapsed < const Duration(seconds: 3)) {
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
  expect(condition(), isTrue);
}
