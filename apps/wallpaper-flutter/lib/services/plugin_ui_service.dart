import 'dart:async';
import 'dart:math';

import 'package:collection/collection.dart';
import 'package:flutter/foundation.dart';

import '../models/plugin_ui.dart';
import '../models/source_plugin.dart';
import 'core_bridge.dart';
import 'external_link.dart';

/// An individual mounted view owns its action lifetime. Closing one region must
/// not cancel work still displayed by another view of the same plugin.
class PluginUiPageSession {
  PluginUiPageSession._(this._release);
  VoidCallback? _release;
  void close() {
    final release = _release;
    _release = null;
    release?.call();
  }
}

/// A single lifecycle for all declared pages: drafts, routes and actions share
/// the same generation. No page owns a background worker or private scheduler.
class PluginUiService extends ChangeNotifier {
  PluginUiService(
    this.bridge, {
    Future<bool> Function(String)? openLink,
    Future<void> Function(String)? onConfigurationCommitted,
  }) : _openLink = openLink ?? ExternalLink.open,
       _onConfigurationCommitted = onConfigurationCommitted;
  final CoreBridge bridge;
  final Future<bool> Function(String) _openLink;
  final Future<void> Function(String)? _onConfigurationCommitted;
  int _catalogGeneration = 0;
  List<PluginUiEntry> entries = const [];
  final Map<String, Map<String, Object?>> _drafts = {};
  final Map<String, Map<String, String>> _secrets = {};
  final Map<String, int> _generations = {};
  final Map<String, String> errors = {}, messages = {};
  final Map<String, Future<void>> _writes = {};
  final Map<String, ({String plugin, Future<void> done})> _jobs = {};
  final Set<String> _busy = {};
  final Set<String> _conflicts = {};
  final Map<Object, ({String key, String plugin, bool embedded})>
  _mountedPages = {};
  String? activeRouteKey;
  bool _accepting = true, _disposed = false;
  static final _random = Random.secure();
  PluginUiEntry? entry(String id) =>
      entries.where((entry) => entry.id == id).firstOrNull;
  bool busy(String id) => _busy.contains(id);
  bool hasConflict(String id) => _conflicts.contains(id);
  List<PluginUiRoute> get settingsEntries =>
      _routes('settings', enabledOnly: false);
  List<PluginUiRoute> get navigationEntries => _routes('navigation');
  List<PluginUiRoute> get tabEntries => _routes('tab');
  List<PluginUiRoute> regionEntries(String region) {
    final contributions =
        [
          for (final entry in entries.where(
            (entry) => entry.enabled && entry.interactive,
          ))
            for (final page in entry.pages.where(
              (page) => page.placement == 'region' && page.region == region,
            ))
              (entry: entry, page: page),
        ]..sort((a, b) {
          final order = a.page.order.compareTo(b.page.order);
          if (order != 0) return order;
          final plugin = a.entry.id.compareTo(b.entry.id);
          return plugin != 0 ? plugin : a.page.id.compareTo(b.page.id);
        });
    return [
      for (final contribution in contributions)
        PluginUiRoute(
          pluginId: contribution.entry.id,
          pageId: contribution.page.id,
          title: contribution.page.title,
          icon: contribution.page.icon,
          placement: 'region',
        ),
    ];
  }

  List<PluginUiRoute> _routes(String placement, {bool enabledOnly = true}) => [
    for (final entry in entries.where(
      (entry) => !enabledOnly || (entry.enabled && entry.interactive),
    ))
      for (final page in entry.pages.where(
        (page) => page.placement == placement,
      ))
        PluginUiRoute(
          pluginId: entry.id,
          pageId: page.id,
          title: page.title,
          icon: page.icon,
          placement: placement,
        ),
  ];
  bool containsRoute(String key) => [
    ...settingsEntries,
    ...navigationEntries,
    ...tabEntries,
  ].any((route) => route.key == key);
  void _notify() {
    if (!_disposed) notifyListeners();
  }

  int _generation(String id) => _generations[id] ?? 0;
  int _invalidate(String id) {
    final generation = _generation(id) + 1;
    _generations[id] = generation;
    messages.remove(id);
    errors.remove(id);
    return generation;
  }

  Future<Object?> _request(
    String command, [
    Map<String, Object?> values = const {},
  ]) => bridge.request('plugin_ui', {'command': command, ...values});
  PluginUiPageSession openPage(
    String pluginId,
    String pageId, {
    bool embedded = false,
  }) {
    final key = 'plugin:$pluginId:$pageId';
    final token = Object();
    _mountedPages[token] = (key: key, plugin: pluginId, embedded: embedded);
    if (!embedded) activeRouteKey = key;
    return PluginUiPageSession._(() => _closePage(token));
  }

  void _closePage(Object token) {
    final page = _mountedPages.remove(token);
    if (page == null || _disposed) return;
    if (activeRouteKey == page.key &&
        !_mountedPages.values.any(
          (other) => !other.embedded && other.key == page.key,
        )) {
      activeRouteKey = null;
    }
    if (!_mountedPages.values.any((other) => other.plugin == page.plugin))
      unawaited(cancel(page.plugin));
  }

  Future<void> load() async {
    if (_disposed) return;
    final generation = ++_catalogGeneration;
    if (!bridge.available) {
      entries = const [];
      activeRouteKey = null;
      _notify();
      return;
    }
    final response = await _request('catalog') as Map;
    if (_disposed || generation != _catalogGeneration) return;
    final next = (response['plugins'] as List)
        .map((value) => PluginUiEntry.fromJson(value as Map))
        .toList();
    for (final previous in entries) {
      final current = next
          .where((entry) => entry.id == previous.id)
          .firstOrNull;
      if (current == null ||
          current.identity != previous.identity ||
          !current.enabled && previous.enabled) {
        _invalidate(previous.id);
        await _cancelJobs(previous.id);
        _secrets.remove(previous.id);
      }
      if (current != null && current.identity != previous.identity) {
        _drafts[previous.id] = Map.of(current.config);
        _conflicts.remove(previous.id);
      } else if (current != null && current.revision != previous.revision) {
        if (_drafts.containsKey(previous.id) && dirty(previous.id)) {
          _conflicts.add(previous.id);
          errors[previous.id] = 'Configuration changed externally; reload saved values before editing';
        } else {
          _drafts[previous.id] = Map.of(current.config);
        }
      }
      if (current == null) {
        _conflicts.remove(previous.id);
        _drafts.remove(previous.id);
        errors.remove(previous.id);
        messages.remove(previous.id);
      }
    }
    entries = List.unmodifiable(next);
    for (final entry in entries) {
      _drafts.putIfAbsent(entry.id, () => Map.of(entry.config));
    }
    if (activeRouteKey != null && !containsRoute(activeRouteKey!))
      activeRouteKey = null;
    _notify();
  }

  Map<String, Object?> draft(String id) =>
      Map.unmodifiable(_drafts[id] ?? entry(id)?.config ?? const {});
  Map<String, Object?> effectiveConfig(String id) {
    final values = Map<String, Object?>.of(draft(id));
    final current = entry(id);
    if (current != null) {
      for (final field in current.fields.values.where(
        (field) => field.type == PluginSettingType.secret,
      )) {
        final pending = _secrets[id];
        values[field.id] = pending?.containsKey(field.id) == true
            ? (pending![field.id]!.isEmpty ? null : 'present')
            : (current.hasSecrets.contains(field.id) ? 'present' : null);
      }
    }
    return values;
  }

  bool hasPendingSecretChange(String id, String key) =>
      _secrets[id]?.containsKey(key) ?? false;
  String pendingSecret(String id, String key) => _secrets[id]?[key] ?? '';
  bool hasSecret(String id, String key) => effectiveConfig(id)[key] != null;
  bool dirty(String id) =>
      !const DeepCollectionEquality().equals(_drafts[id], entry(id)?.config) ||
      _secrets[id]?.isNotEmpty == true;
  void updateField(String id, String key, Object? value) {
    if (_disposed || !_accepting || entry(id)?.interactive != true) return;
    final field = entry(id)?.fields[key];
    if (field == null) return;
    if (field.type == PluginSettingType.secret) {
      (_secrets[id] ??= {})[key] = value as String? ?? '';
    } else {
      (_drafts[id] ??= Map.of(entry(id)!.config))[key] = value;
    }
    _invalidate(id);
    unawaited(_cancelJobs(id));
    _notify();
  }

  void _adopt(String id, Map response, {required bool preserveDraft}) {
    _catalogGeneration++;
    final old = entry(id);
    if (old == null) return;
    final updated = PluginUiEntry.fromJson({
      ...response,
      'descriptor': old.descriptor,
    });
    entries = List.unmodifiable([
      for (final entry in entries) entry.id == id ? updated : entry,
    ]);
    if (!preserveDraft) _drafts[id] = Map.of(updated.config);
    if (activeRouteKey != null && !containsRoute(activeRouteKey!))
      activeRouteKey = null;
    _notify();
  }

  Future<T> _queue<T>(String id, Future<T> Function() action) {
    if (_disposed || !_accepting)
      return Future.error(StateError('Plugin UI is paused'));
    final next = (_writes[id] ?? Future<void>.value()).then((_) async {
      if (_disposed || !_accepting) throw StateError('Plugin UI is paused');
      _busy.add(id);
      _notify();
      try {
        return await action();
      } finally {
        _busy.remove(id);
        _notify();
      }
    });
    _writes[id] = next.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return next;
  }

  Future<void> _saveNow(
    String id,
    int generation,
    Map<String, Object?> config,
    Map<String, String> secrets,
  ) async {
    if (_conflicts.contains(id))
      throw StateError(
        'Configuration changed; reload saved values before saving',
      );
    final current = entry(id);
    if (current == null || !current.interactive)
      throw StateError('This plugin capability has no interactive UI binding');
    final response = await _request('save', {
      'plugin_id': id,
      'config': config,
      'secrets': secrets,
      'expected_revision': current.revision,
    }) as Map;
    if (_disposed) return;
    _adopt(id, response, preserveDraft: _generation(id) != generation);
    for (final value in secrets.entries) {
      if (_secrets[id]?[value.key] == value.value)
        _secrets[id]?.remove(value.key);
    }
    await _afterCommit(id);
  }

  Future<void> _afterCommit(String id) async {
    if (_disposed || _onConfigurationCommitted == null) return;
    try {
      await _onConfigurationCommitted(id);
    } catch (error) {
      // The commit succeeded. A view refresh failure cannot turn it into a
      // failed save or trigger a second mutation.
      if (!_disposed)
        errors[id] = 'Configuration saved; refresh failed: $error';
    }
  }

  Future<void> save(String id) {
    final generation = _invalidate(id);
    unawaited(_cancelJobs(id));
    final config = Map<String, Object?>.of(draft(id));
    final secrets = Map<String, String>.of(_secrets[id] ?? const {});
    return _queue(id, () async {
      try {
        await _cancelJobs(id);
        await _saveNow(id, generation, config, secrets);
        if (_generation(id) == generation) messages[id] = 'Configuration saved';
      } catch (error) {
        if (error.toString().contains('configuration changed') ||
            error.toString().contains('Configuration changed'))
          _conflicts.add(id);
        if (_generation(id) == generation) errors[id] = error.toString();
        rethrow;
      } finally {
        _notify();
      }
    });
  }

  Future<void> setEnabled(String id, bool enabled) {
    final generation = _invalidate(id);
    unawaited(_cancelJobs(id));
    final config = Map<String, Object?>.of(draft(id));
    final secrets = Map<String, String>.of(_secrets[id] ?? const {});
    return _queue(id, () async {
      try {
        await _cancelJobs(id);
        if (enabled && _generation(id) != generation) return;
        if (enabled && dirty(id)) {
          await _saveNow(id, generation, config, secrets);
        }
        final current = entry(id);
        if (current == null || !current.interactive)
          throw StateError(
            'This plugin capability has no interactive UI binding',
          );
        final response = await _request('set_enabled', {
          'plugin_id': id,
          'enabled': enabled,
          'expected_revision': current.revision,
        }) as Map;
        if (!_disposed)
          _adopt(
            id,
            response,
            preserveDraft: !enabled || _generation(id) != generation,
          );
        await _afterCommit(id);
      } catch (error) {
        if (error.toString().contains('configuration changed') ||
            error.toString().contains('Configuration changed'))
          _conflicts.add(id);
        if (_generation(id) == generation) errors[id] = error.toString();
        rethrow;
      } finally {
        _notify();
      }
    });
  }

  Future<void> invoke(String id, String actionId) {
    final generation = _invalidate(id);
    unawaited(_cancelJobs(id));
    final config = Map<String, Object?>.of(draft(id));
    final secrets = Map<String, String>.of(_secrets[id] ?? const {});
    return _queue(id, () async {
      try {
        await _cancelJobs(id);
        if (_generation(id) != generation) return;
        await _saveNow(id, generation, config, secrets);
        if (_generation(id) != generation) return;
        final current = entry(id)!;
        final requestId = List.generate(
          16,
          (_) => _random.nextInt(256).toRadixString(16).padLeft(2, '0'),
        ).join();
        final done = Completer<void>();
        _jobs[requestId] = (plugin: id, done: done.future);
        try {
          final response = await _request('invoke', {
            'plugin_id': id,
            'action_id': actionId,
            'request_id': requestId,
            'expected_revision': current.revision,
          }) as Map;
          if (_disposed) return;
          _adopt(id, response, preserveDraft: _generation(id) != generation);
          await _afterCommit(id);
          if (_generation(id) == generation)
            messages[id] = response['message'] as String? ?? 'Action completed';
        } finally {
          _jobs.remove(requestId);
          done.complete();
        }
      } catch (error) {
        if (error.toString().contains('configuration changed') ||
            error.toString().contains('Configuration changed'))
          _conflicts.add(id);
        if (_generation(id) == generation) errors[id] = error.toString();
        rethrow;
      } finally {
        _notify();
      }
    });
  }

  Future<void> validate(String id) {
    final generation = _invalidate(id);
    final config = Map<String, Object?>.of(draft(id));
    final secrets = Map<String, String>.of(_secrets[id] ?? const {});
    return _queue(id, () async {
      try {
        await _cancelJobs(id);
        if (_generation(id) != generation) return;
        await _saveNow(id, generation, config, secrets);
        if (_generation(id) != generation) return;
        final response = await _request('validate', {
          'plugin_id': id,
          'expected_revision': entry(id)!.revision,
        }) as Map;
        if (_generation(id) == generation)
          messages[id] =
              response['message'] as String? ?? 'Configuration is ready';
      } catch (error) {
        if (error.toString().contains('configuration changed') ||
            error.toString().contains('Configuration changed'))
          _conflicts.add(id);
        if (_generation(id) == generation) errors[id] = error.toString();
        rethrow;
      } finally {
        _notify();
      }
    });
  }

  Future<void> _cancelJobs(String id) async {
    final pending = Map.of(_jobs);
    await Future.wait(
      pending.entries.where((entry) => entry.value.plugin == id).map((
        entry,
      ) async {
        var finished = false;
        unawaited(entry.value.done.then((_) => finished = true));
        while (!finished) {
          try {
            await _request('cancel', {'request_id': entry.key});
          } catch (_) {}
          await Future.any([
            entry.value.done,
            Future<void>.delayed(const Duration(milliseconds: 80)),
          ]);
        }
      }),
    );
  }

  Future<void> cancel(String id) async {
    _invalidate(id);
    _notify();
    await _cancelJobs(id);
  }

  void reportError(String id, Object error) {
    errors[id] = error.toString();
    _notify();
  }

  void clearError(String id) {
    errors.remove(id);
    _notify();
  }

  Future<void> reload(String id) async {
    _invalidate(id);
    await _cancelJobs(id);
    await (_writes[id] ?? Future<void>.value());
    _drafts.remove(id);
    _secrets.remove(id);
    _conflicts.remove(id);
    await load();
    final current = entry(id);
    if (current != null) _drafts[id] = Map.of(current.config);
    errors.remove(id);
    _conflicts.remove(id);
    _notify();
  }

  Future<void> openHelp(String url) async {
    final uri = Uri.tryParse(url);
    if (uri == null ||
        uri.scheme != 'https' ||
        uri.host.isEmpty ||
        uri.userInfo.isNotEmpty)
      throw StateError('Invalid plugin help link');
    if (!await _openLink(url))
      throw StateError('Could not open plugin help link');
  }

  Future<void> suspend() async {
    _accepting = false;
    for (final entry in entries) {
      _invalidate(entry.id);
    }
    await Future.wait(entries.map((entry) => _cancelJobs(entry.id)));
    await Future.wait(_writes.values);
    _notify();
  }

  void resume() {
    if (!_disposed) _accepting = true;
  }

  @override
  void dispose() {
    _disposed = true;
    _mountedPages.clear();
    unawaited(suspend());
    super.dispose();
  }
}
