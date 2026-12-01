import 'dart:async';
import 'dart:math';

import 'package:flutter/foundation.dart';

import '../models/story_translation.dart';
import 'core_bridge.dart';
import 'plugin_form_drafts.dart';

/// One selected story, one visible result. Selection/configuration generations
/// isolate late responses; the original remains usable throughout every task.
class StoryTranslationService extends ChangeNotifier {
  StoryTranslationService(
    this.bridge, {
    this.selectionDelay = const Duration(milliseconds: 350),
  });
  final CoreBridge bridge;
  final formDrafts = PluginFormDrafts();
  final Duration selectionDelay;
  List<StoryTranslationPlugin> plugins = const [];
  String? activePluginId;
  String original = '';
  String targetLanguage = 'en';
  String? sourceLanguage;
  StoryTranslation? result;
  String? error;
  bool busy = false;
  bool showOriginal = false;
  bool _accepting = true;
  bool _disposed = false;
  int _generation = 0;
  int _configurationEdits = 0;
  Timer? _delay;
  final Map<String, Future<void>> _tasks = {};
  Future<void> _configurationWrites = Future.value();
  static final _random = Random.secure();

  bool get enabled => activePluginId != null;
  bool get hasTranslation => result != null;
  String get displayText =>
      !showOriginal && result != null ? result!.translated : original;
  StoryTranslationPlugin? get activePlugin =>
      plugins.where((plugin) => plugin.id == activePluginId).firstOrNull;
  void _notify() {
    if (!_disposed) notifyListeners();
  }

  Future<Object?> _request(
    String command, [
    Map<String, Object?> arguments = const {},
  ]) => bridge.request('story_translation', {'command': command, ...arguments});
  String _requestId() => List.generate(
    16,
    (_) => _random.nextInt(256).toRadixString(16).padLeft(2, '0'),
  ).join();

  Future<void> load() async {
    if (_disposed) return;
    if (!bridge.available) {
      plugins = const [];
      activePluginId = null;
      _invalidate();
      _notify();
      return;
    }
    final response = await _request('list') as Map;
    if (_disposed) return;
    final prior = activePluginId;
    final priorIdentity = activePlugin?.configurationIdentity;
    plugins = List.unmodifiable(
      (response['plugins'] as List).map(
        (entry) => StoryTranslationPlugin.fromJson(entry as Map),
      ),
    );
    final active = response['active_plugin_id'] as String?;
    activePluginId = plugins.any((plugin) => plugin.id == active)
        ? active
        : null;
    final changed =
        prior != activePluginId ||
        priorIdentity != activePlugin?.configurationIdentity;
    if (changed) {
      _invalidate();
      unawaited(_cancelTasks());
    }
    if (active != null && activePluginId == null) {
      error = 'The enabled story translation plugin is not installed';
    }
    _notify();
    if (changed) _schedule();
  }

  void setStory({
    required String text,
    required String targetLanguage,
    String? sourceLanguage,
  }) {
    if (_disposed) return;
    if (text == original &&
        targetLanguage == this.targetLanguage &&
        sourceLanguage == this.sourceLanguage) {
      return;
    }
    _invalidate();
    original = text;
    this.targetLanguage = targetLanguage;
    this.sourceLanguage = sourceLanguage;
    showOriginal = false;
    _notify();
    unawaited(_cancelTasks());
    _schedule();
  }

  void clearError() {
    error = null;
    _notify();
  }

  void setShowOriginal(bool value) {
    if (_disposed) return;
    showOriginal = value;
    _notify();
  }

  void _invalidate() {
    _generation++;
    _delay?.cancel();
    _delay = null;
    result = null;
    error = null;
    busy = false;
  }

  void _schedule() {
    if (_disposed ||
        !_accepting ||
        _configurationEdits > 0 ||
        !enabled ||
        original.trim().isEmpty) {
      return;
    }
    _delay?.cancel();
    busy = true;
    _notify();
    final generation = _generation;
    _delay = Timer(selectionDelay, () {
      _delay = null;
      if (generation == _generation) unawaited(translateCurrent());
    });
  }

  /// Immediate retry; selection changes normally use the short debounce above.
  Future<void> translateCurrent() async {
    if (_disposed ||
        !_accepting ||
        _configurationEdits > 0 ||
        !enabled ||
        original.trim().isEmpty) {
      return;
    }
    _delay?.cancel();
    _delay = null;
    final generation = ++_generation;
    final plugin = activePluginId!;
    final text = original;
    final source = sourceLanguage;
    final target = targetLanguage;
    busy = true;
    error = null;
    _notify();
    try {
      await _cancelTasks();
      if (!_current(generation)) return;
      final response = await _tracked('translate', {
        'plugin_id': plugin,
        'text': text,
        'source_language': source,
        'target_language': target,
      }) as Map;
      if (!_current(generation)) return;
      final translated = StoryTranslation.fromJson(response);
      // Defend against an accidental response/selection association failure.
      if (translated.original != text ||
          translated.targetLanguage != target ||
          translated.pluginId != plugin) {
        throw StateError('Translation response belongs to another story');
      }
      result = translated;
    } catch (failure) {
      if (_current(generation)) error = failure.toString();
    } finally {
      if (_current(generation)) {
        busy = false;
        _notify();
      }
    }
  }

  bool _current(int generation) =>
      !_disposed && _accepting && generation == _generation;

  Future<Object?> _tracked(
    String command,
    Map<String, Object?> arguments,
  ) async {
    if (_disposed || !_accepting) {
      throw StateError('Story translation is paused');
    }
    final id = _requestId();
    final done = Completer<void>();
    _tasks[id] = done.future;
    try {
      return await _request(command, {...arguments, 'request_id': id});
    } finally {
      _tasks.remove(id);
      done.complete();
    }
  }

  Future<void> _cancelTasks() async {
    final pending = Map<String, Future<void>>.of(_tasks);
    await Future.wait(
      pending.entries.map((entry) async {
        var finished = false;
        unawaited(entry.value.then((_) => finished = true));
        // A request may still be entering its worker isolate: retry cancellation
        // until native registration or completion, and always drain the task.
        while (!finished) {
          try {
            await _request('cancel', {'request_id': entry.key});
          } catch (_) {
            // Native transport failure is reported by the owning request. A
            // maintenance boundary must still wait for its completion.
          }
          await Future.any([
            entry.value,
            Future<void>.delayed(const Duration(milliseconds: 80)),
          ]);
        }
      }),
    );
  }

  Future<void> cancel() async {
    _invalidate();
    _notify();
    await _cancelTasks();
  }

  Future<void> configure(
    String pluginId, {
    bool? enabled,
    StoryTranslationConfiguration? configuration,
    String? secret,
  }) {
    if (_disposed || !_accepting) {
      return Future.error(StateError('Story translation is paused'));
    }
    _invalidate();
    _notify();
    _configurationEdits++;
    final operation = _configurationWrites
        .then((_) async {
          if (_disposed || !_accepting) {
            throw StateError('Story translation is paused');
          }
          await _cancelTasks();
          await _request('configure', {
            'plugin_id': pluginId,
            if (enabled != null) 'enabled': enabled,
            if (configuration != null) 'config': configuration.toJson(),
            if (secret != null) 'secret': secret,
          });
          await load();
        })
        .whenComplete(() {
          _configurationEdits--;
          if (_configurationEdits == 0) _schedule();
        });
    _configurationWrites = operation.then<void>(
      (_) {},
      onError: (Object _, StackTrace _) {},
    );
    return operation;
  }

  Future<Map> probe(String pluginId) async =>
      await _tracked('probe', {'plugin_id': pluginId}) as Map;

  Future<void> suspend() async {
    _accepting = false;
    _invalidate();
    _notify();
    await _cancelTasks();
    await _configurationWrites;
  }

  void resume() {
    if (_disposed) return;
    _accepting = true;
    _schedule();
  }

  @override
  void dispose() {
    _disposed = true;
    formDrafts.clear();
    unawaited(suspend());
    super.dispose();
  }
}
