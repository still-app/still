import 'dart:async';

import 'package:flutter/foundation.dart';

import 'core_bridge.dart';
import 'plugin_form_drafts.dart';

/// UI-independent task lifetime, shared by preparation, previews and wallpaper
/// application. Native workers are owned and reaped by the host.
class ImageEnhancementService extends ChangeNotifier {
  ImageEnhancementService(this.bridge);
  final CoreBridge bridge;
  final formDrafts = PluginFormDrafts();
  final Map<String, Future<void>> _active = {};
  final Map<String, Map> progress = {};
  final Map<String, String> errors = {};
  final Map<String, Map> configurations = {};
  final Map<String, Map> inspections = {};
  final Map<String, List<String>> availableOptions = {};
  final Map<String, bool> builtinReady = {};
  bool _accepting = true;
  bool _disposed = false;

  bool busy(String id) => _active.containsKey(id);
  Future<Map> inspect(String id) async {
    final value = await request(id, 'inspect') as Map;
    inspections[id] = value;
    configurations[id] = value['config'] as Map;
    builtinReady[id] = value['builtin_ready'] == true;
    if (value['available_options'] is List) {
      availableOptions[id] = (value['available_options'] as List)
          .cast<String>();
    }
    return value;
  }

  Future<Object?> request(
    String id,
    String action, [
    Map<String, Object?> args = const {},
  ]) => bridge.request('image_enhancement', {
    'plugin_id': id,
    'action': action,
    ...args,
  });

  Future<T> track<T>(String id, Future<T> Function() action) async {
    if (!_accepting) throw StateError('Image enhancement is paused');
    if (busy(id)) throw StateError('An enhancement task is already running');
    final done = Completer<void>();
    _active[id] = done.future;
    errors.remove(id);
    progress[id] = {'stage': 'preparing'};
    _notify();
    var polling = false;
    final timer = Timer.periodic(const Duration(milliseconds: 350), (_) async {
      if (polling) return;
      polling = true;
      try {
        final status = await request(id, 'status');
        if (status is Map && busy(id)) {
          progress[id] = status;
          _notify();
        }
      } catch (_) {
        // The operation itself reports transport errors.
      } finally {
        polling = false;
      }
    });
    try {
      return await action();
    } catch (error) {
      errors[id] = error.toString();
      rethrow;
    } finally {
      timer.cancel();
      progress.remove(id);
      _active.remove(id);
      done.complete();
      _notify();
    }
  }

  Future<Object?> perform(
    String id,
    String action, [
    Map<String, Object?> args = const {},
  ]) async {
    final result = await track(id, () => request(id, action, args));
    if ([
      'configure',
      'prepare',
      'probe',
      'api_probe',
      'import',
    ].contains(action)) {
      await inspect(id);
      _notify();
    }
    return result;
  }

  Future<void> cancel(String id) async {
    final active = _active[id];
    if (active == null) return;
    // Keep asking until the native job is registered or the request finishes;
    // this covers cancellation immediately after starting a worker isolate.
    var finished = false;
    unawaited(active.then((_) => finished = true));
    while (!finished) {
      await request(id, 'cancel');
      await Future.any([
        active,
        Future<void>.delayed(const Duration(milliseconds: 100)),
      ]);
    }
  }

  Future<void> suspend() async {
    _accepting = false;
    await Future.wait(_active.keys.toList().map(cancel));
  }

  void resume() => _accepting = true;
  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    formDrafts.clear();
    unawaited(suspend().catchError((Object _) {}));
    super.dispose();
  }
}
