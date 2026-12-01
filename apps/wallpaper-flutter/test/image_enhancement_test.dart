import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:still_desktop/l10n/app_localizations.dart';
import 'package:still_desktop/models/image_processor.dart';
import 'package:still_desktop/platform/portable_paths.dart';
import 'package:still_desktop/platform/wallpaper_platform.dart';
import 'package:still_desktop/services/core_bridge.dart';
import 'package:still_desktop/services/image_processing_service.dart';
import 'package:still_desktop/widgets/pages/image_enhancement_settings.dart';

const plugin = ImageProcessorPlugin(
  id: 'test.enhance',
  name: 'Enhance',
  version: '1.0.0',
  enhancement: {
    'modes': {'restore': 'upscale', 'expand': 'outpaint'},
    'models': [
      {
        'id': 'photo',
        'label': {'en': 'Photographs'},
      },
    ],
  },
  options: [
    ImageProcessingChoice(
      pluginId: 'test.enhance',
      id: 'restore',
      labels: {'en': 'Restore'},
      descriptions: {},
    ),
    ImageProcessingChoice(
      pluginId: 'test.enhance',
      id: 'expand',
      labels: {'en': 'Expand'},
      descriptions: {},
    ),
  ],
);

class Bridge implements CoreBridge {
  String? stored;
  Map config = {'execution': 'download', 'model': 'photo'};
  final calls = <String>[];
  bool probed = false;
  Completer<void>? rendering;
  Map get deviceProbe => {
    'compatible': true,
    'selection': 'explicit',
    'device_binding': {
      'runtime_id': 2,
      'device': {
        'fingerprint': config['vulkan_fingerprint'],
        'name': 'Second GPU',
      },
    },
    'devices': [
      {'fingerprint': 'a' * 64, 'name': 'First GPU'},
      {'fingerprint': 'b' * 64, 'name': 'Second GPU'},
    ],
  };
  @override
  bool get available => true;
  @override
  Future<Object?> request(
    String operation, [
    Map<String, Object?> args = const {},
  ]) async {
    if (operation == 'get_setting') return stored;
    if (operation == 'set_setting') {
      stored = args['value'] as String;
      return null;
    }
    if (operation == 'render_image') {
      calls.add('render');
      rendering = Completer<void>();
      await rendering!.future;
      throw StateError('Image enhancement cancelled');
    }
    final action = args['action'] as String;
    calls.add(action);
    switch (action) {
      case 'inspect':
        return {
          'config': config,
          'prepared': false,
          'local_supported': true,
          'models': <Object?>[],
          'imported': <String>[],
          if (probed) 'probe': deviceProbe,
          'available_options': <String>[
            if (probed) 'restore',
            if (probed &&
                config['execution'] == 'api' &&
                config['outpaint'] == true)
              'expand',
          ],
        };
      case 'configure':
        config = args['config'] as Map;
        probed = false;
        return null;
      case 'probe':
        probed = true;
        return deviceProbe;
      case 'devices':
        return {'tested': false, 'devices': deviceProbe['devices']};
      case 'api_probe':
        probed = true;
        return {
          'selected_upscaler_available': true,
          'outpaint_available': true,
          'upscalers': ['R-ESRGAN 4x+', 'SwinIR_4x'],
          'inpaint_models': ['sd_xl_inpaint.safetensors'],
        };
      case 'prepare':
        return null;
      case 'cancel':
        if (rendering?.isCompleted == false) rendering!.complete();
        return null;
      case 'status':
        return {'stage': 'inference'};
    }
    throw StateError('Unexpected action: $action');
  }
}

class _BuiltinBridge extends Bridge {
  _BuiltinBridge() {
    config = {'execution': 'builtin', 'model': 'builtin-auto'};
  }
  @override
  Future<Object?> request(
    String operation, [
    Map<String, Object?> args = const {},
  ]) async {
    if (operation == 'image_enhancement' && args['action'] == 'inspect') {
      calls.add('inspect');
      return {
        'config': config,
        'builtin_ready': true,
        'prepared': true,
        'local_supported': true,
        'models': <Object?>[],
        'imported': <String>[],
        'available_options': const ['restore'],
      };
    }
    return super.request(operation, args);
  }
}

void main() {
  ImageProcessingService create(Bridge bridge) => ImageProcessingService(
    bridge,
    PortablePaths.discover(root: 'C:/test-unused'),
  );
  testWidgets(
    'GPU discovery does not infer and advanced selection is saved before its explicit test',
    (tester) async {
      final bridge = Bridge();
      final service = create(bridge);
      addTearDown(service.enhancements.dispose);
      await service.load([plugin]);
      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('en'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: SingleChildScrollView(
              child: ImageEnhancementSettings(
                processing: service,
                lifecycle: service.enhancements,
                accepting: () => true,
                onChanged: (_) async {},
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(bridge.calls, isNot(contains('devices')));
      expect(bridge.calls, isNot(contains('probe')));
      await tester.ensureVisible(
        find.byKey(const ValueKey('enhancement-device-advanced')),
      );
      await tester.tap(
        find.byKey(const ValueKey('enhancement-device-advanced')),
      );
      await tester.pumpAndSettle();
      await tester.ensureVisible(
        find.byKey(const ValueKey('enhancement-device-discover')),
      );
      await tester.tap(
        find.byKey(const ValueKey('enhancement-device-discover')),
      );
      await tester.pumpAndSettle();
      expect(bridge.calls.where((action) => action == 'devices'), hasLength(1));
      expect(bridge.calls, isNot(contains('probe')));
      expect(bridge.calls, isNot(contains('prepare')));
      final dropdown = find.byWidgetPredicate(
        (widget) =>
            widget is DropdownButtonFormField<String> &&
            widget.key == const ValueKey(('enhancement-device-choice', '')),
      );
      await tester.ensureVisible(dropdown);
      await tester.tap(dropdown);
      await tester.pumpAndSettle();
      await tester.tap(find.textContaining('Second GPU').last);
      await tester.pumpAndSettle();
      final save = find.widgetWithText(FilledButton, 'Save configuration');
      await tester.ensureVisible(save);
      await tester.tap(save);
      await tester.pumpAndSettle();
      expect(bridge.config['vulkan_fingerprint'], 'b' * 64);
      expect(bridge.config['vulkan_device'], isNull);
      expect(bridge.calls, isNot(contains('probe')));
      final probe = find.widgetWithText(
        OutlinedButton,
        'Test selected backend',
      );
      await tester.ensureVisible(probe);
      await tester.tap(probe);
      await tester.pumpAndSettle();
      expect(bridge.calls.where((action) => action == 'probe'), hasLength(1));
      expect(
        find.textContaining('Verified inference device: Second GPU'),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    },
  );
  testWidgets('enhancement setup fits a narrow window with larger text', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(520, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final service = create(Bridge());
    addTearDown(service.enhancements.dispose);
    await service.load([plugin]);
    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('en'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: const TextScaler.linear(2)),
          child: child!,
        ),
        home: Scaffold(
          body: SingleChildScrollView(
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: ImageEnhancementSettings(
                processing: service,
                lifecycle: service.enhancements,
                accepting: () => true,
                onChanged: (_) async {},
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });
  test('install is passive, activation tests the chosen path, and API-only modes follow configuration', () async {
    final bridge = Bridge();
    final service = create(bridge);
    await service.load([plugin]);
    expect(service.options, isEmpty);
    expect(bridge.calls, ['inspect']);
    await service.setEnabled(plugin.id, true);
    expect(bridge.calls, contains('probe'));
    expect(service.options.map((v) => v.id), ['restore']);
    expect((jsonDecode(bridge.stored!) as Map)['activated'], [plugin.id]);
    bridge.config = {'execution': 'api', 'outpaint': true};
    await service.enhancements.inspect(plugin.id);
    await service.setEnabled(plugin.id, true);
    expect(bridge.calls, contains('api_probe'));
    expect(service.options.map((v) => v.id), ['restore', 'expand']);
    service.enhancements.dispose();
  });

  test('a ready builtin algorithm remains opt-in and exposes supported modes', () async {
    // Simulate a native bridge returning builtin_ready: true on first inspect.
    final builtinBridge = _BuiltinBridge();
    final service = create(builtinBridge);
    await service.load([plugin]);
    expect(service.isEnabled(plugin.id), isFalse);
    expect(service.options, isEmpty);
    await service.setEnabled(plugin.id, true);
    expect(service.isEnabled(plugin.id), isTrue);
    expect(service.options.map((v) => v.id), ['restore']);
    await service.setEnabled(plugin.id, false);
    expect(service.isEnabled(plugin.id), isFalse);
    expect(service.options, isEmpty);
    expect(builtinBridge.calls, contains('probe'));
    service.enhancements.dispose();
  });

  test('disable cancels active work, drains it, and prevents queued work from executing', () async {
    final bridge = Bridge();
    final service = create(bridge);
    await service.load([plugin]);
    await service.setEnabled(plugin.id, true);
    const display = DisplayDescriptor(
      id: 'physical',
      name: 'Native',
      width: 3840,
      height: 2160,
      scale: 2,
      isPrimary: true,
    );
    final first = service.render(
      'original.png',
      display,
      choice: plugin.options.first,
    );
    final firstFailure = expectLater(first, throwsStateError);
    while (bridge.rendering == null) {
      await Future<void>.delayed(Duration.zero);
    }
    final queued = service.render(
      'second.png',
      display,
      choice: plugin.options.first,
      preview: true,
    );
    await service.setEnabled(plugin.id, false);
    await firstFailure;
    expect(await queued, isNull);
    expect(bridge.calls.where((v) => v == 'render').length, 1);
    expect(service.enhancements.busy(plugin.id), isFalse);
    expect(service.options, isEmpty);
    service.enhancements.dispose();
  });

  testWidgets(
    'closing enhancement configuration keeps API draft without saving it',
    (tester) async {
      tester.view.physicalSize = const Size(700, 1800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final bridge = Bridge();
      final service = create(bridge);
      addTearDown(service.enhancements.dispose);
      await service.load([plugin]);
      Widget panel() => MaterialApp(
        locale: const Locale('en'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: SingleChildScrollView(
            child: ImageEnhancementSettings(
              processing: service,
              lifecycle: service.enhancements,
              accepting: () => true,
              onChanged: (_) async {},
            ),
          ),
        ),
      );
      await tester.pumpWidget(panel());
      await tester.pumpAndSettle();
      await tester.tap(find.text('API service'));
      await tester.pumpAndSettle();
      final field = find.widgetWithText(TextField, 'AUTOMATIC1111 API address');
      await tester.enterText(field, 'http://localhost:9876');
      await tester.pumpWidget(const SizedBox());
      await tester.pumpWidget(panel());
      await tester.pumpAndSettle();
      expect(
        tester.widget<TextField>(field).controller!.text,
        'http://localhost:9876',
      );
      expect(bridge.config['execution'], 'download');
      expect(bridge.calls, isNot(contains('configure')));
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'preparation panel keeps local and API fields separate and fits a narrow window',
    (tester) async {
      tester.view.physicalSize = const Size(520, 1600);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final bridge = Bridge();
      final service = create(bridge);
      await service.load([plugin]);
      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('en'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: SingleChildScrollView(
              child: ImageEnhancementSettings(
                processing: service,
                lifecycle: service.enhancements,
                accepting: () => true,
                onChanged: (id) async {
                  await service.enhancements.inspect(id);
                },
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Download runtime and models'), findsOneWidget);
      expect(find.text('AUTOMATIC1111 API address'), findsNothing);
      expect(bridge.calls, everyElement('inspect'));
      await tester.tap(find.text('API service'));
      await tester.pumpAndSettle();
      expect(find.text('AUTOMATIC1111 API address'), findsOneWidget);
      expect(find.text('Download runtime and models'), findsNothing);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      service.enhancements.dispose();
    },
  );

  test('ImageProcessingChoice resolves BCP-47 fallback chains cleanly', () {
    const choice = ImageProcessingChoice(
      pluginId: 'org.wallpaper.processor.image-fit',
      id: 'blur',
      labels: {'en': 'Blurred', 'zh': '虚化背景', 'zh-Hant': '模糊背景', 'ja': 'ぼかし背景'},
      descriptions: {'en': 'Keep clear', 'zh': '清晰前景', 'zh-Hant': '清晰前景繁'},
    );
    expect(choice.label('zh-CN'), '虚化背景');
    expect(choice.label('zh-Hans'), '虚化背景');
    expect(choice.label('zh-TW'), '模糊背景');
    expect(choice.label('zh-Hant'), '模糊背景');
    expect(choice.label('ja-JP'), 'ぼかし背景');
    expect(choice.label('fr-FR'), 'Blurred');
    expect(choice.description('zh-HK'), '清晰前景繁');
  });

  test('prepare action refreshes inspect state automatically', () async {
    final bridge = Bridge();
    final service = create(bridge);
    addTearDown(service.enhancements.dispose);
    await service.load([plugin]);
    bridge.calls.clear();
    await service.enhancements.perform(plugin.id, 'prepare');
    expect(bridge.calls, ['prepare', 'inspect']);
  });

  testWidgets(
    'builtin mode shows accelerator selector, hardware strip, and auto-saves dirty edits before probe',
    (tester) async {
      tester.view.physicalSize = const Size(640, 1400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final bridge = _BuiltinHardwareBridge();
      final service = create(bridge);
      addTearDown(service.enhancements.dispose);
      await service.load([plugin]);
      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('en'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: SingleChildScrollView(
              child: ImageEnhancementSettings(
                processing: service,
                lifecycle: service.enhancements,
                accepting: () => true,
                onChanged: (_) async {},
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('enhancement-accelerator-selector')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('enhancement-hardware-strip')),
        findsOneWidget,
      );
      expect(find.textContaining('Intel AI Boost NPU'), findsOneWidget);
      // Select NPU and click Probe directly without clicking Save first.
      await tester.tap(find.byKey(const ValueKey('enhancement-accel-npu')));
      await tester.pumpAndSettle();
      final probe = find.widgetWithText(
        OutlinedButton,
        'Test selected backend',
      );
      await tester.ensureVisible(probe);
      await tester.tap(probe);
      await tester.pumpAndSettle();
      expect(bridge.config['accelerator'], 'npu');
      expect(bridge.calls, containsAllInOrder(['configure', 'probe']));
      expect(tester.takeException(), isNull);
    },
  );
}

class _BuiltinHardwareBridge extends _BuiltinBridge {
  @override
  Future<Object?> request(
    String operation, [
    Map<String, Object?> args = const {},
  ]) async {
    if (operation == 'image_enhancement' && args['action'] == 'inspect') {
      calls.add('inspect');
      return {
        'config': config,
        'builtin_ready': true,
        'prepared': true,
        'local_supported': true,
        'models': <Object?>[],
        'imported': <String>[],
        'available_options': const ['restore'],
        'active_backend': 'cpu_spatial',
        'active_accelerator': 'cpu',
        'device_name': 'Intel Core Ultra 7',
        'hardware': {
          'cpu': {'brand': 'Intel Core Ultra 7', 'logical_cores': 16},
          'gpus': [
            {'name': 'Intel Arc Graphics'},
          ],
          'npus': [
            {'name': 'Intel AI Boost NPU'},
          ],
          'tpus': <Object?>[],
        },
        'runtimes': <Object?>[],
      };
    }
    return super.request(operation, args);
  }
}
