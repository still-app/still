import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:still_desktop/models/image_processor.dart';
import 'package:still_desktop/platform/portable_paths.dart';
import 'package:still_desktop/platform/wallpaper_platform.dart';
import 'package:still_desktop/services/core_bridge.dart';
import 'package:still_desktop/services/image_processing_service.dart';

class _PreferencesBridge implements CoreBridge {
  String? stored;
  bool reject = false;
  @override
  bool get available => true;
  @override
  Future<Object?> request(
    String operation, [
    Map<String, Object?> arguments = const {},
  ]) async {
    if (operation == 'get_setting') return stored;
    if (operation == 'set_setting') {
      if (reject) throw StateError('Storage unavailable');
      stored = arguments['value']! as String;
      return null;
    }
    throw StateError('Unexpected operation');
  }
}

class _RenderingBridge extends _PreferencesBridge {
  final firstStarted = Completer<void>();
  final finishFirst = Completer<void>();
  final renders = <Map<String, Object?>>[];

  @override
  Future<Object?> request(
    String operation, [
    Map<String, Object?> arguments = const {},
  ]) async {
    if (operation != 'render_image') return super.request(operation, arguments);
    renders.add(Map.of(arguments));
    if (renders.length == 1) {
      firstStarted.complete();
      await finishFirst.future;
    }
    return {'path': '${arguments['input']}.rendered'};
  }
}

void main() {
  test('wallpaper settings skip queued previews and retain the full target geometry', () async {
    final directory = await Directory.systemTemp.createTemp(
      'still-preview-priority-',
    );
    addTearDown(() => directory.delete(recursive: true));
    final bridge = _RenderingBridge();
    final service = ImageProcessingService(
      bridge,
      PortablePaths.discover(root: directory.path),
    );
    const choice = ImageProcessingChoice(
      pluginId: 'org.example.image',
      id: 'original',
      labels: {},
      descriptions: {},
    );
    const display = DisplayDescriptor(
      id: 'screen',
      name: '4K',
      width: 3840,
      height: 2160,
      scale: 2,
      isPrimary: true,
    );
    final activePreview = service.render(
      'first',
      display,
      choice: choice,
      preview: true,
    );
    await bridge.firstStarted.future;
    final oldPreview = service.render(
      'stale',
      display,
      choice: choice,
      preview: true,
    );
    final setting = service.render('wallpaper', display, choice: choice);
    bridge.finishFirst.complete();
    expect(await activePreview, 'first.rendered');
    expect(await oldPreview, isNull);
    expect(await setting, 'wallpaper.rendered');
    expect(bridge.renders.map((value) => value['input']), [
      'first',
      'wallpaper',
    ]);
    expect(bridge.renders.first['width'], 3840);
    expect(bridge.renders.first['height'], 2160);
    expect(bridge.renders.first['preview_max_edge'], 1600);
    expect(bridge.renders.last.containsKey('preview_max_edge'), isFalse);
  });

  test('plugin-defined choices persist per physical screen, ALL replaces overrides, and failed saves roll back', () async {
    final directory = await Directory.systemTemp.createTemp(
      'still-image-processing-',
    );
    addTearDown(() => directory.delete(recursive: true));
    final paths = PortablePaths.discover(root: directory.path);
    final bridge = _PreferencesBridge();
    const first = ImageProcessingChoice(
      pluginId: 'org.example.processor.custom',
      id: 'custom-one',
      labels: {'en': 'Custom one'},
      descriptions: {},
    );
    const second = ImageProcessingChoice(
      pluginId: 'org.example.processor.custom',
      id: 'custom-two',
      labels: {'zh': '自定义效果'},
      descriptions: {},
    );
    const plugin = ImageProcessorPlugin(
      id: 'org.example.processor.custom',
      name: 'Third-party processor',
      version: '1.0.0',
      options: [first, second],
    );
    final service = ImageProcessingService(bridge, paths);
    await service.load([plugin]);
    await service.select(second, 'physical-screen-B');
    expect(service.choiceFor('physical-screen-A')!.key, first.key);
    expect(service.choiceFor('physical-screen-B')!.key, second.key);
    await service.select(first, '0');
    await service.select(second, '1');
    await service.migrateDisplayIds({
      '0': 'physical-screen-B',
      '1': 'physical-screen-A',
    });
    expect(service.choiceFor('physical-screen-B')!.key, second.key);
    expect(service.choiceFor('physical-screen-A')!.key, second.key);
    expect((jsonDecode(bridge.stored!) as Map)['selection'], {
      'physical-screen-B': second.key,
      'physical-screen-A': second.key,
    });
    final reopened = ImageProcessingService(bridge, paths);
    await reopened.load([plugin]);
    expect(reopened.choiceFor('physical-screen-B')!.key, second.key);
    await reopened.select(first, null);
    expect((jsonDecode(bridge.stored!) as Map)['selection'], {'*': first.key});
    bridge.reject = true;
    await expectLater(reopened.select(second, null), throwsStateError);
    expect(reopened.choiceFor('physical-screen-B')!.key, first.key);
    bridge.reject = false;
    await reopened.setEnabled(plugin.id, false);
    expect(reopened.options, isEmpty);
    final disabled = ImageProcessingService(bridge, paths);
    await disabled.load([plugin]);
    expect(disabled.options, isEmpty);
    await disabled.setEnabled(plugin.id, true);
    expect(disabled.options, hasLength(2));
    await Future.wait([
      disabled.select(second, null),
      disabled.select(first, null),
    ]);
    expect((jsonDecode(bridge.stored!) as Map)['selection'], {'*': first.key});
  });
}
