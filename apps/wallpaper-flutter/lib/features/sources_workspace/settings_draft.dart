import 'package:flutter/foundation.dart';

import '../../models/source_instance.dart';
import '../../models/source_plugin.dart';
import '../../services/source_manager.dart';

/// Session-owned input for one instance/content; secret values leave only in
/// saveArguments, never through presentation state or diagnostic serialization.
final class SourceSettingsDraft extends ChangeNotifier {
  SourceSettingsDraft({
    required SourcePlugin plugin,
    required SourceInstance instance,
    this.contentId,
    this.editContent = false,
    String newContentName = '',
  }) : _plugin = plugin,
       _instance = instance,
       _newContentName = newContentName;

  SourcePlugin _plugin;
  SourceInstance _instance;
  final String? contentId;
  final bool editContent;
  final String _newContentName;
  final Map<String, Object?> _before = {}, _changes = {};
  final Map<String, String> _secrets = {};
  final Set<String> _cleared = {}, _inherit = {};
  final Map<String, Object?> _inheritBefore = {};
  bool _accepting = true;
  int revision = 0;

  String get instanceId => _instance.id;
  String get pluginId => _plugin.id;
  List<PluginSetting> get fields =>
      editContent ? _plugin.contentSettings : _plugin.settings;
  SourceContent? get _content => _instance.contents
      .where((content) => content.id == contentId)
      .firstOrNull;
  String get name => _read('@name') as String;
  bool get enabled => _read('@enabled') as bool;
  bool get useProxy => _read('@proxy') as bool;
  bool get accepting => _accepting;
  bool get dirty =>
      _changes.isNotEmpty ||
      _secrets.isNotEmpty ||
      _cleared.isNotEmpty ||
      _inherit.isNotEmpty;
  Set<String> get pendingSecretKeys => Set.unmodifiable(_secrets.keys);
  Set<String> get clearedSecretKeys => Set.unmodifiable(_cleared);
  Set<String> get configuredSecrets =>
      Set.unmodifiable(_instance.configuredSecrets.difference(_cleared));
  Object? value(String id) => _read('field:$id');

  Map<String, Object?> get effectiveConfig => {
    ...settingDefaults(fields),
    ..._instance.config,
    if (editContent) ...?_content?.config,
    for (final field in fields)
      if (field.type != PluginSettingType.secret) field.id: value(field.id),
  };

  Object? _canonical(String key) {
    if (key == '@name') {
      return editContent ? _content?.name ?? _newContentName : _instance.name;
    }
    if (key == '@enabled') {
      return editContent ? _content?.enabled ?? true : _instance.enabled;
    }
    if (key == '@proxy') return _instance.useProxy;
    final id = key.substring(6);
    return {
      ...settingDefaults(fields),
      ..._instance.config,
      if (editContent) ...?_content?.config,
    }[id];
  }

  Object? _read(String key) {
    if (_changes.containsKey(key)) return _changes[key];
    if (key.startsWith('field:') && _inherit.contains(key.substring(6))) {
      return {...settingDefaults(fields), ..._instance.config}[key.substring(
        6,
      )];
    }
    return _canonical(key);
  }

  void _set(String key, Object? value) {
    if (!_accepting) return;
    _before.putIfAbsent(key, () => _canonical(key));
    if (sourceValuesEqual(value, _before[key])) {
      _changes.remove(key);
      _before.remove(key);
    } else {
      _changes[key] = value;
    }
    notifyListeners();
  }

  void setName(String value) => _set('@name', value);
  void setEnabled(bool value) => _set('@enabled', value);
  void setUseProxy(bool value) => _set('@proxy', value);

  void setValue(PluginSetting field, Object? value) {
    if (!_accepting) return;
    if (field.type == PluginSettingType.secret) {
      final text = value as String? ?? '';
      if (text.isEmpty) {
        _secrets.remove(field.id);
      } else {
        _secrets[field.id] = text;
        _cleared.remove(field.id);
      }
      notifyListeners();
      return;
    }
    _inherit.remove(field.id);
    _inheritBefore.remove(field.id);
    _set('field:${field.id}', value);
  }

  void clearCredential(String id, bool clear) {
    if (!_accepting) return;
    if (clear) {
      _cleared.add(id);
      _secrets.remove(id);
    } else {
      _cleared.remove(id);
    }
    notifyListeners();
  }

  void inheritSettings() {
    if (!_accepting || !editContent) return;
    for (final field in fields) {
      _changes.remove('field:${field.id}');
      _before.remove('field:${field.id}');
      _inherit.add(field.id);
      _inheritBefore[field.id] = _content?.config[field.id];
    }
    revision++;
    notifyListeners();
  }

  String? get conflict {
    if (editContent && contentId != null && _content == null) {
      return 'source_content_removed_externally';
    }
    for (final key in _changes.keys) {
      final current = _canonical(key);
      if (!sourceValuesEqual(current, _before[key]) &&
          !sourceValuesEqual(current, _changes[key])) {
        return 'source_configuration_changed_externally';
      }
    }
    for (final id in _inherit) {
      if (!sourceValuesEqual(_content?.config[id], _inheritBefore[id])) {
        return 'source_configuration_changed_externally';
      }
    }
    return null;
  }

  void adopt(SourcePlugin plugin, SourceInstance instance) {
    final changed =
        !sourceValuesEqual(_instance.arguments(), instance.arguments()) ||
        !sourceValuesEqual(
          _instance.contents
              .map((c) => [c.id, c.name, c.enabled, c.config])
              .toList(),
          instance.contents
              .map((c) => [c.id, c.name, c.enabled, c.config])
              .toList(),
        );
    _plugin = plugin;
    _instance = instance;
    if (changed) revision++;
    notifyListeners();
  }

  void setAccepting(bool value) {
    _accepting = value;
    notifyListeners();
  }

  void discard() {
    if (!_accepting) return;
    _clear();
    revision++;
    notifyListeners();
  }

  void _clear() {
    _changes.clear();
    _before.clear();
    _secrets.clear();
    _cleared.clear();
    _inherit.clear();
    _inheritBefore.clear();
  }

  /// Three-way edits merge into the newest canonical record.
  Map<String, Object?> saveArguments() {
    if (!_accepting) throw StateError('sources_workspace_suspended');
    if (conflict case final failure?) throw StateError(failure);
    final config = <String, Object?>{
      ...editContent ? _content?.config ?? {} : _instance.config,
    };
    for (final id in _inherit) {
      config.remove(id);
    }
    for (final entry in _changes.entries) {
      if (!entry.key.startsWith('field:')) continue;
      final id = entry.key.substring(6);
      final inherited = {...settingDefaults(fields), ..._instance.config}[id];
      if (editContent && sourceValuesEqual(entry.value, inherited)) {
        config.remove(id);
      } else {
        config[id] = entry.value;
      }
    }
    return {
      if (editContent) ...{
        'instance_id': instanceId,
        'id': contentId,
      } else ...{
        'id': instanceId,
        'use_proxy': useProxy,
        'secret_values': Map<String, String>.of(_secrets),
        'cleared_secret_keys': _cleared.toList(),
      },
      'name': name.trim(),
      'enabled': enabled,
      'config': config,
    };
  }

  void saved(SourcePlugin plugin, SourceInstance instance) {
    _plugin = plugin;
    _instance = instance;
    _clear();
    revision++;
    notifyListeners();
  }

  @override
  void dispose() {
    _secrets.clear();
    _cleared.clear();
    super.dispose();
  }
}

bool sourceValuesEqual(Object? a, Object? b) {
  if (identical(a, b)) return true;
  if (a is Map && b is Map) {
    return a.length == b.length &&
        a.keys.every(
          (key) => b.containsKey(key) && sourceValuesEqual(a[key], b[key]),
        );
  }
  if (a is List && b is List) {
    return a.length == b.length &&
        Iterable<int>.generate(a.length)
            .every((index) => sourceValuesEqual(a[index], b[index]));
  }
  return a == b;
}
