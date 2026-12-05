import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart' show Locale;

import '../../capabilities/image_preview.dart';
import '../../capabilities/wallpaper_actions.dart';
import '../../l10n/l10n.dart';
import '../../models/image_processor.dart';
import '../../models/wallpaper_asset.dart';
import '../../services/automation_controller.dart';
import '../../services/image_processing_service.dart';
import '../../services/wallpaper_application_service.dart';
import '../../services/wallpaper_execution_queue.dart';
import 'displays.dart';

/// Owns temporary adaptation and bounded renders for an explicit picture and
/// physical screen. Persistent per-screen defaults belong to processing.select,
/// never to selecting or cancelling a preview.
final class WallpaperSessionPreview extends ChangeNotifier
    implements ImagePreviewCapability {
  WallpaperSessionPreview({
    required this.application,
    required this.processing,
    required this.automation,
    required this.displays,
    required this.locale,
  }) {
    _attach();
    _synchronize();
  }

  final WallpaperApplicationService application;
  final ImageProcessingService processing;
  final AutomationController automation;
  final WallpaperDisplaySource displays;
  final ValueListenable<Locale?> locale;
  final Set<_PreviewRender> _renders = {};
  ImageProcessingChoice? _temporaryChoice;
  WallpaperTarget? _choiceTarget;
  String? _inputs;
  int _revision = 0;
  bool _accepting = true, _disposed = false, _listening = false;

  ImageProcessingChoice? get _choice =>
      _temporaryChoice ??
      processing.choiceFor(displays.view.previewDisplay?.id);

  void _attach() {
    if (_listening || _disposed) return;
    processing.enhancements.addListener(refresh);
    displays.addListener(refresh);
    automation.addListener(refresh);
    locale.addListener(refresh);
    _listening = true;
  }

  void _detach() {
    if (!_listening) return;
    processing.enhancements.removeListener(refresh);
    displays.removeListener(refresh);
    automation.removeListener(refresh);
    locale.removeListener(refresh);
    _listening = false;
  }

  /// Called after processor installation/default changes. No application or
  /// gallery state is consulted, and progress alone cannot change the revision.
  void refresh() {
    if (_disposed) return;
    _synchronize();
    notifyListeners();
  }

  void _synchronize() {
    final target = WallpaperTarget(id: displays.view.targetId, name: '');
    if (_choiceTarget != null && _choiceTarget != target) {
      _temporaryChoice = null;
    }
    _choiceTarget = target;
    if (_temporaryChoice != null &&
        !processing.options.any((o) => o.key == _temporaryChoice!.key)) {
      _temporaryChoice = null;
    }
    final display = displays.view.previewDisplay;
    final inputs = jsonEncode(
      _canonical({
        'options': processing.options.map((o) => o.key).toList(),
        'plugins': [
          for (final p in processing.plugins) [p.id, p.version],
        ],
        'choice': _choice?.key,
        'override': _temporaryChoice != null,
        'display': [display?.id, display?.width, display?.height],
        'configurations': processing.enhancements.configurations,
      }),
    );
    if (inputs != _inputs) {
      _inputs = inputs;
      _revision++;
    }
  }

  @override
  ImagePreviewView get view {
    _synchronize();
    final display = displays.view.previewDisplay;
    final active = _renders.where((r) => r.workerOwned).firstOrNull;
    final status = active == null
        ? null
        : processing.enhancements.progress[active.choice.pluginId];
    final fraction = status?['fraction'];
    final language =
        locale.value?.toLanguageTag() ??
        resolveAppLanguageTag(Platform.localeName);
    final canSelect =
        _accepting &&
        !_disposed &&
        !const {
          WallpaperExecutionKind.manualDesktop,
          WallpaperExecutionKind.undoDesktop,
        }.contains(automation.execution.running);
    final aspect =
        display != null &&
            display.width != null &&
            display.height != null &&
            display.width! > 0 &&
            display.height! > 0
        ? display.width! / display.height!
        : null;
    return ImagePreviewView(
      options: processing.options,
      choice: _choice,
      hasOverride: _temporaryChoice != null,
      target: display == null
          ? null
          : WallpaperTarget(id: display.id, name: display.name),
      displayAspectRatio: aspect,
      configurationRevision: _revision,
      canSelect: canSelect,
      canSaveDefault: display != null && canSelect,
      busy: _renders.isNotEmpty,
      taskLabel: _choice?.label(language),
      progress: fraction is num ? fraction.toDouble().clamp(0.0, 1.0) : null,
      canCancel: _renders.any((r) => !r.cancelled),
    );
  }

  @override
  void selectChoice(ImageProcessingChoice choice) {
    if (!view.canSelect) return;
    final available = processing.options
        .where((o) => o.key == choice.key)
        .firstOrNull;
    if (available == null) return;
    _temporaryChoice = available;
    refresh();
  }

  @override
  void resetChoice() {
    if (_disposed) return;
    _temporaryChoice = null;
    refresh();
  }

  @override
  Future<void> saveAsDefault(ImageProcessingChoice choice) async {
    final screen = displays.view;
    final display = screen.previewDisplay;
    if (display == null || !view.canSaveDefault) return;
    if (screen.targetId case final targetId?) {
      await processing.selectForDisplays(choice, [
        targetId,
      ], updateGlobal: screen.displays.length <= 1);
    } else {
      await processing.selectForDisplays(choice, [
        for (final d in screen.displays) d.id,
      ], updateGlobal: true);
    }
    _temporaryChoice = null;
    refresh();
  }

  @override
  Future<String?> render(
    WallpaperAsset asset, {
    required WallpaperTarget target,
    ImageProcessingChoice? choice,
  }) async {
    if (!_accepting || _disposed) return null;
    final display = displays.displayForTarget(target.id);
    if (display == null) {
      throw StateError('The target screen is no longer available');
    }
    final selected =
        choice ?? _temporaryChoice ?? processing.choiceFor(display.id);
    if (selected == null) return null;
    if (!processing.options.any((o) => o.key == selected.key)) {
      throw StateError('The selected image processor is unavailable');
    }
    _synchronize();
    final job = _PreviewRender(selected, _revision);
    _renders.add(job);
    scheduleMicrotask(() {
      if (!_disposed) refresh();
    });
    bool cancelled() {
      final current = displays.displayForTarget(display.id);
      return job.cancelled ||
          !_accepting ||
          _disposed ||
          job.revision != _revision ||
          current == null ||
          current.width != display.width ||
          current.height != display.height;
    }

    try {
      String? fastPreviewInput;
      if (selected.id != 'original' &&
          !selected.usesEnhancement &&
          asset.width * asset.height > 2000000) {
        final thumb = asset.thumbnailPath;
        if (thumb != null && thumb.isNotEmpty && thumb != asset.assetPath) {
          final thumbFile = File(thumb);
          if (thumbFile.isAbsolute && await thumbFile.exists()) {
            fastPreviewInput = thumbFile.path;
          }
        }
      }
      final input = fastPreviewInput ?? await application.materialize(asset);
      if (cancelled()) return null;
      return await processing.render(
        input,
        display,
        choice: selected,
        preview: true,
        isCancelled: cancelled,
        onStarted: () {
          job.workerOwned = true;
          refresh();
          return () => job.workerOwned = false;
        },
      );
    } finally {
      job.workerOwned = false;
      _renders.remove(job);
      job.done.complete();
      refresh();
    }
  }

  /// Drops only this session's queued requests and cancels only workers whose
  /// lifetime was claimed by onStarted; another plugin's preparation survives.
  @override
  Future<void> cancel() async {
    final jobs = _renders.toList();
    for (final job in jobs) {
      job.cancelled = true;
    }
    final owned = jobs
        .where((r) => r.workerOwned)
        .map((r) => r.choice.pluginId)
        .toSet();
    refresh();
    await Future.wait(owned.map(processing.enhancements.cancel));
  }

  Future<void> suspend() async {
    _accepting = false;
    _detach();
    await cancel();
    await Future.wait(_renders.map((r) => r.done.future).toList());
  }

  void resume() {
    if (_disposed) return;
    _accepting = true;
    _attach();
    refresh();
  }

  @override
  void dispose() {
    _accepting = false;
    _disposed = true;
    _detach();
    unawaited(cancel().catchError((Object _) {}));
    super.dispose();
  }
}

class _PreviewRender {
  _PreviewRender(this.choice, this.revision);
  final ImageProcessingChoice choice;
  final int revision;
  final done = Completer<void>();
  bool workerOwned = false, cancelled = false;
}

Object? _canonical(Object? value) => switch (value) {
  final Map map => {
    for (final key in map.keys.cast<String>().toList()..sort())
      key: _canonical(map[key]),
  },
  final List list => list.map(_canonical).toList(),
  _ => value,
};
