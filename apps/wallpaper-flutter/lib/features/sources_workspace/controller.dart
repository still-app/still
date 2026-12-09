import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../models/source_instance.dart';
import '../../models/source_plugin.dart';
import '../../services/source_manager.dart';
import '../../services/window_control.dart';
import 'previews.dart';
import 'settings_draft.dart';

export 'previews.dart' show SourcePreviewPage;
export 'settings_draft.dart';

/// Source instances, editing and diagnostics share the manager already used by
/// Home. The catalog is borrowed from plugin management, never copied or loaded.
final class SourcesWorkspaceController extends ChangeNotifier {
  SourcesWorkspaceController({
    required this.manager,
    required Listenable catalogChanges,
    required List<SourcePlugin> Function() plugins,
    required Future<void> Function() reloadCatalog,
    String? Function()? inventoryError,
    Future<String?> Function()? pickDirectory,
    this.onConfigurationChanged,
    this.isBootstrapping,
  }) : _catalogChanges = catalogChanges,
       _plugins = plugins,
       _reloadCatalog = reloadCatalog,
       _inventoryError = inventoryError ?? _noError,
       _pickDirectory = pickDirectory ?? WindowControl.pickDirectory {
    _revision = manager.configurationRevision;
    _catalog = List.of(_plugins());
    previews = SourcePreviews(manager, _changed);
    manager.addListener(_managerChanged);
    _catalogChanges.addListener(_catalogChanged);
  }

  final VoidCallback? onConfigurationChanged;
  final bool Function()? isBootstrapping;
  final SourceManager manager;
  final Listenable _catalogChanges;
  final List<SourcePlugin> Function() _plugins;
  final Future<void> Function() _reloadCatalog;
  final String? Function() _inventoryError;
  final Future<String?> Function() _pickDirectory;
  late final SourcePreviews previews;
  final Map<(String, bool, String?), SourceSettingsDraft> _drafts = {};
  final Map<String, String> _selectedInstances = {}, _creationNames = {};
  final Map<String?, String> _errors = {};
  final Set<Future<void>> _pending = {};
  bool _accepting = true, _disposed = false;
  String _query = '';
  int _revision = -1;
  static String? _noError() => null;

  bool get accepting => _accepting && !_disposed;
  bool get busy => manager.busy;
  bool get bootstrapping => isBootstrapping?.call() ?? false;
  void notifyBootstrapChanged() => _changed();
  String get query => _query;
  String? get inventoryError => _inventoryError();
  List<SourcePlugin> get plugins => List.unmodifiable(_plugins());
  List<SourceInstance> get instances => manager.instances;
  List<SourceInstance> get visibleInstances {
    final query = _query.trim().toLowerCase();
    return List.unmodifiable(
      instances.where(
        (instance) =>
            query.isEmpty ||
            '${instance.name} ${pluginById(instance.pluginId)?.name ?? ''}'
                .toLowerCase()
                .contains(query),
      ),
    );
  }

  SourcePlugin? pluginById(String? id) =>
      plugins.where((plugin) => plugin.id == id).firstOrNull;
  SourceInstance? instanceById(String id) =>
      instances.where((instance) => instance.id == id).firstOrNull;
  String? errorFor(String? scope) =>
      _errors[scope] ??
      (manager.operationContext == scope ? manager.error : null);

  void setQuery(String value) {
    _query = value;
    _changed();
  }

  SourceInstance? selectedInstance(String pluginId) {
    final choices = instances.where(
      (instance) => instance.pluginId == pluginId,
    );
    return choices
            .where((instance) => instance.id == _selectedInstances[pluginId])
            .firstOrNull ??
        choices.firstOrNull;
  }

  void selectInstance(String pluginId, String id) {
    if (instances.any(
      (instance) => instance.id == id && instance.pluginId == pluginId,
    )) {
      _selectedInstances[pluginId] = id;
      _changed();
    }
  }

  String creationName(String pluginId) => _creationNames[pluginId] ?? '';
  void setCreationName(String pluginId, String value) {
    if (!accepting) return;
    _creationNames[pluginId] = value;
    _changed();
  }

  SourceSettingsDraft instanceDraft(String id) => _draft(id, false, null, '');
  SourceSettingsDraft contentDraft(
    String instanceId, {
    String? contentId,
    String newContentName = '',
  }) => _draft(instanceId, true, contentId, newContentName);

  SourceSettingsDraft _draft(
    String id,
    bool content,
    String? contentId,
    String newContentName,
  ) => _drafts.putIfAbsent((id, content, contentId), () {
    final instance = _instance(id), plugin = _plugin(instance.pluginId);
    final draft = SourceSettingsDraft(
      plugin: plugin,
      instance: instance,
      editContent: content,
      contentId: contentId,
      newContentName: newContentName,
    )..setAccepting(accepting);
    draft.addListener(_changed);
    return draft;
  });

  SourceInstance _instance(String id) =>
      instanceById(id) ?? (throw StateError('source_instance_removed'));
  SourcePlugin _plugin(String id) =>
      pluginById(id) ?? (throw StateError('source_plugin_unavailable'));

  Future<T> _track<T>(Future<T> operation) {
    final settled = operation.then<void>(
      (_) {},
      onError: (Object _, StackTrace __) {},
    );
    _pending.add(settled);
    unawaited(settled.whenComplete(() => _pending.remove(settled)));
    return operation;
  }

  Future<T> _command<T>(String? scope, Future<T> Function() action) {
    if (!accepting) throw StateError('sources_workspace_suspended');
    _errors.remove(scope);
    return _track(() async {
      try {
        return await manager.exclusive(action, context: scope);
      } catch (failure) {
        _errors[scope] = failure.toString();
        rethrow;
      } finally {
        _changed();
      }
    }());
  }

  Future<void> saveDraft(SourceSettingsDraft draft) =>
      _command(draft.instanceId, () async {
        final instance = _instance(draft.instanceId);
        draft.adopt(_plugin(instance.pluginId), instance);
        await manager.save(
          draft.editContent ? 'save_content' : 'save_instance',
          draft.saveArguments(),
        );
        final current = _instance(draft.instanceId);
        draft.saved(_plugin(current.pluginId), current);
        if (draft.editContent && draft.contentId == null) {
          discardNewContentDraft(draft.instanceId);
        }
        previews.clear(current.id);
      });

  void discardNewContentDraft(String instanceId) {
    final removed = _drafts.remove((instanceId, true, null));
    if (removed == null) return;
    removed.setAccepting(false);
    removed.removeListener(_changed);
    removed.dispose();
  }

  Future<void> createInstance(
    String pluginId, {
    String? name,
    required String contentName,
  }) => _command(pluginId, () async {
    final plugin = _plugin(pluginId);
    final before = instances.map((instance) => instance.id).toSet();
    final entered = name ?? creationName(pluginId);
    await manager.save('create_instance', {
      'plugin_id': pluginId,
      'name': entered.trim().isEmpty ? plugin.name : entered.trim(),
      'content_name': contentName,
    });
    final created = instances
        .where(
          (instance) =>
              instance.pluginId == pluginId && !before.contains(instance.id),
        )
        .firstOrNull;
    if (created != null) _selectedInstances[pluginId] = created.id;
    _creationNames.remove(pluginId);
  });

  Future<void> setPluginEnabled(String id, bool enabled) =>
      _command(id, () async {
        await manager.request('set_plugin_enabled', {
          'plugin_id': id,
          'enabled': enabled,
        });
        await _reloadCatalog();
      });

  Future<void> setInstanceEnabled(String id, bool enabled) =>
      _command(id, () async {
        await manager.save(
          'save_instance',
          _instance(id).arguments(enabled: enabled),
        );
        if (!enabled) previews.clear(id);
      });

  Future<void> applyRemoteInstance({
    required String id,
    required String pluginId,
    required String name,
    required bool enabled,
    required Map<String, Object?> config,
  }) => _command(id, () async {
    final existing = instanceById(id);
    if (existing == null) {
      await manager.save('create_instance', {
        'id': id,
        'plugin_id': pluginId,
        'name': name,
        'create_default_content': false,
      });
    }
    final current = instanceById(id);
    await manager.save('save_instance', {
      'id': id,
      'name': name,
      'enabled': enabled,
      'use_proxy': current?.useProxy ?? false,
      'config': config,
    });
    previews.clear(id);
  });

  Future<void> applyRemoteContent({
    required String instanceId,
    required String id,
    required String name,
    required bool enabled,
    required Map<String, Object?> config,
  }) => _command(instanceId, () async {
    await manager.save('save_content', {
      'instance_id': instanceId,
      'id': id,
      'name': name,
      'enabled': enabled,
      'config': config,
      'allow_create': true,
    });
    previews.clear(instanceId);
  });
  Future<void> removeInstance(String id) => _command(id, () async {
    await manager.save('remove_instance', {'id': id});
    previews.clear(id);
  });
  Future<void> removeContent(String instanceId, String contentId) =>
      _command(instanceId, () async {
        await manager.save('remove_content', {
          'instance_id': instanceId,
          'id': contentId,
        });
        previews.clear(instanceId);
      });

  Future<void> setContentEnabled(
    String instanceId,
    String contentId,
    bool enabled,
  ) => _command(instanceId, () async {
    final content =
        _instance(instanceId).contents
            .where((content) => content.id == contentId)
            .firstOrNull ??
        (throw StateError('source_content_not_found'));
    await manager.save('save_content', {
      'instance_id': instanceId,
      'id': contentId,
      'name': content.name,
      'enabled': enabled,
      'config': content.config,
    });
    if (!enabled) previews.clear(instanceId);
  });

  Future<void> addFolder(String instanceId, [String? path]) =>
      _command(instanceId, () async {
        final selected = path ?? await _pickDirectory();
        if (selected == null || !accepting) return;
        await manager.request('add_folder', {
          'instance_id': instanceId,
          'path': selected,
        });
        await manager.load();
        await manager.onLibraryChanged?.call();
      });
  Future<void> rescanFolder(String instanceId, String path) =>
      addFolder(instanceId, path);
  Future<void> removeFolder(String instanceId, String path) =>
      _command(instanceId, () async {
        await manager.save('remove_folder', {
          'instance_id': instanceId,
          'path': path,
        });
        await manager.onLibraryChanged?.call();
      });

  Future<void> preview(
    String instanceId,
    String contentId, {
    String? cursor,
    bool testConnection = false,
  }) async {
    if (!accepting) throw StateError('sources_workspace_suspended');
    _errors.remove(instanceId);
    try {
      await previews.load(
        instanceId,
        contentId,
        cursor: cursor,
        connectionTest: testConnection,
      );
    } catch (failure) {
      _errors[instanceId] = failure.toString();
      _changed();
      rethrow;
    }
  }

  void _managerChanged() {
    if (_revision != manager.configurationRevision) {
      _revision = manager.configurationRevision;
      _adoptDrafts();
      onConfigurationChanged?.call();
    }
    _changed();
  }

  List<SourcePlugin> _catalog = const [];
  void _catalogChanged() {
    final next = _plugins();
    if (listEquals(_catalog, next)) return;
    _catalog = List.of(next);
    _adoptDrafts();
    _changed();
  }

  void _adoptDrafts() {
    for (final entry in _drafts.entries.toList()) {
      final instance = instanceById(entry.key.$1);
      final plugin = instance == null ? null : pluginById(instance.pluginId);
      if (instance == null) {
        entry.value.setAccepting(false);
        entry.value.removeListener(_changed);
        entry.value.dispose();
        _drafts.remove(entry.key);
      } else if (plugin == null) {
        // Catalog discovery can fail temporarily. The source still exists, so
        // keep its input and private credentials until its plugin is available.
        entry.value.setAccepting(false);
      } else {
        entry.value.adopt(plugin, instance);
        entry.value.setAccepting(accepting);
      }
    }
  }

  void _changed() {
    if (!_disposed) notifyListeners();
  }

  Future<void> suspend() async {
    _accepting = false;
    for (final draft in _drafts.values) {
      draft.setAccepting(false);
    }
    final previewDrain = previews.suspend();
    final sourceDrain = manager.suspend();
    _changed();
    await Future.wait([previewDrain, sourceDrain, ..._pending.toList()]);
  }

  void resume() {
    if (_disposed) return;
    manager.resume();
    previews.resume();
    _accepting = true;
    _adoptDrafts();
    _changed();
  }

  @override
  void dispose() {
    _disposed = true;
    manager.removeListener(_managerChanged);
    _catalogChanges.removeListener(_catalogChanged);
    previews.dispose();
    for (final draft in _drafts.values) {
      draft.removeListener(_changed);
      draft.dispose();
    }
    _drafts.clear();
    manager.dispose();
    super.dispose();
  }
}
