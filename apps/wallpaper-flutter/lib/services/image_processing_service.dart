import 'dart:convert';

import '../models/image_processor.dart';
import '../platform/portable_paths.dart';
import '../platform/wallpaper_platform.dart';
import 'core_bridge.dart';
import 'image_enhancement_service.dart';

/// Called after this render owns its worker; release runs before ownership ends.
typedef ImageRenderStarted = void Function()? Function();

class ImageProcessingService {
  ImageProcessingService(this.bridge, this.paths)
    : enhancements = ImageEnhancementService(bridge);
  final ImageEnhancementService enhancements;
  final CoreBridge bridge;
  final PortablePaths paths;
  List<ImageProcessorPlugin> plugins = const [];
  final Set<String> _disabled = {};
  final Set<String> _activated = {};
  final Set<String> _stopping = {};
  final Map<String, String> _selection = {};
  Future<void>? _writes;
  Future<void>? _renders;
  int _previewGeneration = 0;
  bool _accepting = true;
  void Function()? onPreferencesChanged;

  Map<String, String> get selectionSnapshot => Map.unmodifiable(_selection);

  /// Invalidates queued previews; active pixel work finishes safely. Model
  /// workers are cancelled through their owning task service.
  void cancelPendingPreviews() => _previewGeneration++;

  Future<void> suspend() async {
    _accepting = false;
    _previewGeneration++;
    await enhancements.suspend();
    if (_writes case final pending?) await pending;
    if (_renders case final pending?) await pending;
  }

  void resume() {
    _accepting = true;
    enhancements.resume();
  }

  List<ImageProcessingChoice> get options => [
    for (final plugin in plugins.where((p) => isEnabled(p.id)))
      ...plugin.options.where(
        (option) =>
            plugin.enhancement == null ||
            (enhancements.availableOptions[plugin.id]?.contains(option.id) ??
                false),
      ),
  ];
  bool isEnabled(String id) =>
      !_disabled.contains(id) &&
      !_stopping.contains(id) &&
      (plugins.where((p) => p.id == id).firstOrNull?.enhancement == null ||
          _activated.contains(id));
  ImageProcessingChoice? choiceFor(String? displayId) {
    final key = _selection[displayId] ?? _selection['*'];
    return options.where((option) => option.key == key).firstOrNull ??
        options.firstOrNull;
  }

  Future<void> load(List<ImageProcessorPlugin> installed) async {
    if (_writes case final pending?) await pending;
    plugins = installed;
    for (final plugin in installed.where(
      (plugin) => plugin.enhancement != null,
    )) {
      await enhancements.inspect(plugin.id);
    }
    if (!bridge.available || installed.isEmpty) return;
    final stored = await bridge.request('get_setting', {
      'key': 'image_processing.preferences',
    });
    if (stored is! String || stored.isEmpty) return;
    final data = jsonDecode(stored) as Map;
    _activated
      ..clear()
      ..addAll((data['activated'] as List? ?? const []).cast<String>());
    _disabled
      ..clear()
      ..addAll((data['disabled'] as List? ?? const []).cast<String>());
    _selection
      ..clear()
      ..addAll((data['selection'] as Map? ?? const {}).cast<String, String>());
  }

  Future<void> _commit(void Function() change) {
    if (!_accepting)
      return Future.error(
        StateError('Image processing is paused for data maintenance'),
      );
    final previous = _writes;
    final operation = () async {
      if (previous != null) await previous;
      final disabled = Set<String>.of(_disabled);
      final selection = Map<String, String>.of(_selection);
      final activated = Set<String>.of(_activated);
      change();
      try {
        await _save();
      } catch (_) {
        _disabled
          ..clear()
          ..addAll(disabled);
        _selection
          ..clear()
          ..addAll(selection);
        _activated
          ..clear()
          ..addAll(activated);
        rethrow;
      }
    }();
    final tracked = operation.catchError((Object _) {});
    _writes = tracked;
    tracked.whenComplete(() {
      if (identical(_writes, tracked)) _writes = null;
    });
    return operation;
  }

  Future<void> select(ImageProcessingChoice choice, String? displayId) async {
    await _commit(() {
      if (!options.any((option) => option.key == choice.key)) return;
      if (displayId == null) _selection.clear();
      _selection[displayId ?? '*'] = choice.key;
    });
    onPreferencesChanged?.call();
  }

  Future<void> selectForDisplays(
    ImageProcessingChoice choice,
    Iterable<String> displayIds, {
    bool updateGlobal = false,
  }) async {
    await _commit(() {
      if (!options.any((option) => option.key == choice.key)) return;
      for (final id in displayIds) {
        if (id.isNotEmpty) _selection[id] = choice.key;
      }
      if (updateGlobal) _selection['*'] = choice.key;
    });
    onPreferencesChanged?.call();
  }

  Future<void> applyRemoteSelection(Map<String, String> selection) async {
    final sanitized = <String, String>{
      for (final entry in selection.entries)
        if (entry.key.trim().isNotEmpty && entry.value.trim().isNotEmpty)
          entry.key.trim(): entry.value.trim(),
    };
    if (bridge.available) {
      await _commit(() {
        _selection
          ..clear()
          ..addAll(sanitized);
      });
    } else {
      _selection
        ..clear()
        ..addAll(sanitized);
    }
  }

  Future<void> setEnabled(String id, bool enabled) async {
    final enhanced =
        plugins.where((p) => p.id == id).firstOrNull?.enhancement != null;
    if (enhanced && enabled) {
      final status = await enhancements.request(id, 'inspect') as Map;
      final config = status['config'] as Map;
      final result = await enhancements.perform(
        id,
        config['execution'] == 'api' ? 'api_probe' : 'probe',
      ) as Map;
      if (config['execution'] == 'api' &&
          result['selected_upscaler_available'] != true) {
        throw StateError('The selected neural API upscaler is unavailable');
      }
    }
    _stopping.add(id);
    try {
      if (!enabled && enhanced) await enhancements.cancel(id);
      await _commit(() {
        if (enabled) {
          _disabled.remove(id);
          _activated.add(id);
        } else {
          _disabled.add(id);
        }
      });
      onPreferencesChanged?.call();
    } finally {
      _stopping.remove(id);
    }
  }

  Future<void> migrateDisplayIds(Map<String, String> aliases) async {
    await _writes;
    if (!aliases.keys.any(_selection.containsKey)) return;
    await _commit(() {
      for (final entry in aliases.entries) {
        final previous = _selection.remove(entry.key);
        if (previous != null)
          _selection.putIfAbsent(entry.value, () => previous);
      }
    });
  }

  Future<void> _save() => bridge.request('set_setting', {
    'key': 'image_processing.preferences',
    'value': jsonEncode({
      'disabled': _disabled.toList(),
      'activated': _activated.toList(),
      'selection': _selection,
    }),
  });

  Future<String?> render(
    String input,
    DisplayDescriptor display, {
    ImageProcessingChoice? choice,
    bool preview = false,
    bool Function()? isCancelled,
    ImageRenderStarted? onStarted,
  }) {
    if (!_accepting) {
      return preview
          ? Future.value()
          : Future.error(
              StateError('Image processing is paused for data maintenance'),
            );
    }
    final selected = choice ?? choiceFor(display.id);
    if (selected == null) return Future.value();
    // A setting operation takes precedence over previews which have not yet
    // started. The current native render finishes safely before we continue.
    if (!preview) _previewGeneration++;
    final generation = preview ? ++_previewGeneration : null;
    final previous = _renders;
    final operation = () async {
      if (previous != null) await previous;
      // Only the latest queued preview needs full-resolution pixel work.
      if (isCancelled?.call() == true ||
          (preview && generation != _previewGeneration))
        return null;
      if (!isEnabled(selected.pluginId)) {
        if (preview) return null;
        throw StateError('The selected image processor is disabled');
      }
      if (display.width == null || display.height == null)
        throw StateError('Screen dimensions are unavailable');
      Future<Object?> execute() async {
        if (isCancelled?.call() == true) return null;
        final release = onStarted?.call();
        try {
          final request = bridge.request('render_image', {
            'plugin_id': selected.pluginId,
            'option': selected.id,
            'input': input,
            'width': display.width,
            'height': display.height,
            // The host scales the full-size composition plan, so original-size and
            // screen-dependent plugin choices keep their real target geometry.
            if (preview) 'preview_max_edge': 720,
          });
          return preview
              ? await request.timeout(const Duration(seconds: 15))
              : await request;
        } finally {
          release?.call();
        }
      }

      final enhanced =
          plugins
              .where((p) => p.id == selected.pluginId)
              .firstOrNull
              ?.enhancement !=
          null;
      final result = (enhanced
          ? await enhancements.track(selected.pluginId, execute)
          : await execute());
      if (isCancelled?.call() == true) return null;
      final response = result as Map;
      if (!_accepting || !isEnabled(selected.pluginId)) {
        if (preview) return null;
        throw StateError(
          'Image processing stopped before its result could be applied',
        );
      }
      return response['path']! as String;
    }();
    final tracked = operation.then<void>(
      (_) {},
      onError: (Object _, StackTrace _) {},
    );
    _renders = tracked;
    tracked.whenComplete(() {
      if (identical(_renders, tracked)) _renders = null;
    });
    return operation;
  }
}
