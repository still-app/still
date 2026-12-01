import 'dart:async';
import 'dart:convert';
import 'dart:ui' show Locale;

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';

import '../../l10n/l10n.dart';
import '../../models/wallpaper_asset.dart';
import '../../models/wallpaper_story.dart';
import '../../models/widget_plugin.dart';
import '../../models/widget_text_input.dart';
import '../../services/core_bridge.dart';
import '../../services/desktop_widget_surface.dart';
import '../../services/story_translation_service.dart';
import 'bounds.dart';
import 'text_import.dart';

typedef WidgetIdGenerator = String Function();
typedef WidgetInstanceEdit = WidgetInstance Function(WidgetInstance current);

/// Owns widget plugin activation state, widget instances, coalesced refresh
/// scheduling, content rendering via Rust/Wasm, and desktop surface syncing.
final class WidgetsWorkspaceController extends ChangeNotifier {
  WidgetsWorkspaceController({
    required this.bridge,
    required DesktopWidgetSurface surface,
    required this.locale,
    required this.selectedAsset,
    required this.currentDesktopAsset,
    required this.translation,
    required WidgetIdGenerator newId,
    void Function(String, Object)? onError,
    VoidCallback? onConfigurationChanged,
  }) : _surface = surface,
       _newId = newId,
       _onError = onError {
    _onConfigurationChanged = onConfigurationChanged;
    _surface.setHandlers(
      onWidgetMoved: _handleDesktopWidgetMoved,
      onMonitorsChanged: _handleMonitorsChanged,
    );
  }

  final CoreBridge bridge;
  final DesktopWidgetSurface _surface;
  final ValueListenable<Locale?> locale;
  final WallpaperAsset? Function() selectedAsset;
  final WallpaperAsset? Function() currentDesktopAsset;
  final StoryTranslationService translation;
  final WidgetIdGenerator _newId;
  final void Function(String, Object)? _onError;
  VoidCallback? _onConfigurationChanged;

  DesktopSurfaceCapabilities _capabilities =
      const DesktopSurfaceCapabilities.unavailable();
  List<DesktopMonitorGeometry> _monitors = const [];
  List<WidgetPluginDescriptor> _plugins = const [];
  List<WidgetInstance> _instances = const [];
  final Map<String, WidgetContentResult> _contents = {};
  final Map<String, List<WidgetTextSourceStatus>> _sourceStatuses = {};
  final Map<String, int> _renderVersions = {};
  final Map<String, int> _nonces = {};
  final Map<String, DateTime> _nextDue = {};
  final Set<Future<void>> _pending = {};
  String _revision = 'initial';
  String? _selectedId, _error;
  bool _accepting = true, _disposed = false;
  int _queuedMutations = 0;
  Future<void> _writes = Future.value();
  _WidgetEditBatch? _editBatch;
  Timer? _refreshTimer;

  DesktopSurfaceCapabilities get capabilities => _capabilities;
  List<DesktopMonitorGeometry> get monitors => List.unmodifiable(_monitors);
  List<WidgetPluginDescriptor> get plugins => List.unmodifiable(_plugins);
  List<WidgetPluginDescriptor> get enabledPlugins =>
      List.unmodifiable(_plugins.where((p) => p.enabled));
  List<WidgetInstance> get instances => List.unmodifiable(_instances);
  String? get selectedInstanceId => _selectedId;
  WidgetInstance? get selectedInstance =>
      _instances.where((item) => item.id == _selectedId).firstOrNull;
  String? get error => _error;
  bool get busy => _queuedMutations > 0;
  bool get accepting => _accepting && !_disposed;

  bool isPluginEnabled(String pluginId) =>
      _plugins.any((plugin) => plugin.id == pluginId && plugin.enabled);

  WidgetPluginDescriptor? pluginById(String pluginId) =>
      _plugins.where((plugin) => plugin.id == pluginId).firstOrNull;

  WidgetContentResult? contentFor(String instanceId) => _contents[instanceId];
  List<WidgetTextSourceStatus> sourceStatusesFor(String instanceId) =>
      _sourceStatuses[instanceId] ?? const [];
  String newTextSourceId() => 't_${_newId().replaceAll('-', '')}';

  List<WidgetInstance> get activeInAppInstances => List.unmodifiable(
    _instances.where(
      (item) =>
          item.enabled &&
          isPluginEnabled(item.pluginId) &&
          (item.surface == 'in_app' || item.surface == 'both'),
    ),
  );

  void selectInstance(String? id) {
    if (_selectedId == id || _disposed) return;
    _selectedId = id;
    _changed();
  }

  Future<T> _track<T>(Future<T> operation) {
    final settled = operation.then<void>(
      (_) {},
      onError: (Object _, StackTrace __) {},
    );
    _pending.add(settled);
    unawaited(settled.whenComplete(() => _pending.remove(settled)));
    return operation;
  }

  Future<void> initialize() => _track(_writes.then((_) => _loadAll()));

  Future<void> reload() =>
      !accepting ? Future.value() : _track(_writes.then((_) => _loadAll()));

  /// Mutations enter one lifecycle-owned queue. Each intent reads the latest
  /// instance and revision only when it reaches the head, so rapid edits never
  /// compete with this controller's earlier writes. Suspension drains admitted
  /// intents; it prevents new admission without discarding queued user input.
  Future<T> _mutate<T>(Future<T> Function() action) {
    _editBatch = null;
    _queuedMutations++;
    _changed();
    final operation = _writes.then((_) => action()).whenComplete(() {
      _queuedMutations--;
      _changed();
    });
    _writes = operation.then<void>(
      (_) {},
      onError: (Object _, StackTrace __) {},
    );
    return _track(operation);
  }

  Future<void> _loadAll() async {
    if (!bridge.available) {
      _plugins = const [];
      _instances = const [];
      _contents.clear();
      _changed();
      return;
    }
    _capabilities = await _surface.capabilities();
    _monitors = _capabilities.monitors;
    try {
      final listResponse = await bridge.request('widgets', {'command': 'list'});
      final instancesResponse = await bridge.request('widgets', {
        'command': 'list_instances',
      });
      if (_disposed) return;
      if (listResponse is! Map || instancesResponse is! Map) {
        _plugins = const [];
        _instances = const [];
        _contents.clear();
        _error = null;
        return;
      }
      _revision = instancesResponse['revision'] as String? ?? 'initial';
      _plugins = [
        for (final raw in listResponse['plugins'] as List? ?? const [])
          WidgetPluginDescriptor.fromJson(raw as Map),
      ];
      _instances = [
        for (final raw in instancesResponse['instances'] as List? ?? const [])
          WidgetInstance.fromJson(raw as Map),
      ];
      if (_selectedId != null &&
          !_instances.any((item) => item.id == _selectedId)) {
        _selectedId = _instances.firstOrNull?.id;
      } else {
        _selectedId ??= _instances.firstOrNull?.id;
      }
      _error = null;
      await _renderActiveInstances();
      _scheduleNextRefresh();
      await _syncDesktopOverlays();
    } catch (failure) {
      _error = failure.toString();
      _onError?.call('widgets_load_failed', failure);
    } finally {
      _changed();
    }
  }

  Future<void> setPluginEnabled(String pluginId, bool enabled) => !accepting
      ? Future.value()
      : _mutate(() => _setPluginEnabled(pluginId, enabled));

  Future<void> _setPluginEnabled(String pluginId, bool enabled) async {
    _error = null;
    _changed();
    try {
      final response = await bridge.request('widgets', {
        'command': 'set_plugin_enabled',
        'plugin_id': pluginId,
        'enabled': enabled,
        'expected_revision': _revision,
      }) as Map;
      _revision = response['revision'] as String? ?? _revision;
      await _loadAll();
      _onConfigurationChanged?.call();
    } catch (failure) {
      _error = failure.toString();
      _onError?.call('widget_plugin_toggle_failed', failure);
      rethrow;
    } finally {
      _changed();
    }
  }

  Future<WidgetInstance?> createInstance(String pluginId) => !accepting
      ? Future.value(null)
      : _mutate(() => _createInstance(pluginId));

  Future<WidgetInstance?> _createInstance(String pluginId) async {
    final descriptor = pluginById(pluginId);
    if (descriptor == null) return null;
    final tag = locale.value?.toLanguageTag() ?? 'en';
    final defaultConfig = <String, Object?>{
      for (final field in descriptor.fields)
        if (field.defaultValue != null) field.id: field.defaultValue,
    };
    final instance = WidgetInstance(
      id: 'w_${_newId().replaceAll('-', '').substring(0, 12)}',
      pluginId: pluginId,
      name: descriptor.label(tag),
      enabled: true,
      binding: descriptor.supportedBindings.first,
      surface:
          _capabilities.supported &&
              descriptor.supportedSurfaces.contains('desktop')
          ? 'desktop'
          : 'in_app',
      config: defaultConfig,
      placement: WidgetPlacement(
        displayId: _monitors.where((m) => m.primary).firstOrNull?.id,
        width: descriptor.defaultSize.width.toDouble(),
        height: descriptor.defaultSize.height.toDouble(),
      ),
    );
    await _upsert(instance);
    _selectedId = instance.id;
    _changed();
    return instance;
  }

  Future<void> updateInstance(WidgetInstance instance) =>
      !accepting ? Future.value() : _mutate(() => _upsert(instance));

  /// Remote commits use the same authoritative queue and native validation.
  /// A failed write must remain unacknowledged for the replication coordinator.
  Future<void> applyRemoteInstance({
    required String id,
    required bool deleted,
    Map<String, Object?>? payload,
  }) {
    if (!accepting)
      return Future.error(StateError('Widgets are temporarily unavailable'));
    return _mutate(() async {
      if (deleted) {
        await _delete(id, throwErrors: true);
        return;
      }
      if (payload == null || payload['id'] != id)
        throw const FormatException('Invalid widget synchronization');
      final incoming = WidgetInstance.fromJson(payload);
      final current = _instances.where((v) => v.id == id).firstOrNull;
      if (current != null && current.pluginId != incoming.pluginId)
        throw const FormatException('Widget plugin identity changed');
      final next = incoming.copyWith(
        placement: incoming.placement.copyWith(
          displayId: current?.placement.displayId,
        ),
      );
      await _upsert(next, throwErrors: true);
    });
  }

  Future<void> saveTextSource(
    String instanceId,
    String inputKey,
    WidgetTextSource source,
  ) {
    if (!accepting)
      return Future.error(StateError('Widgets are temporarily unavailable'));
    return _mutate(() async {
      final current = _instances.where((v) => v.id == instanceId).firstOrNull;
      if (current == null) throw StateError('Widget no longer exists');
      final items = [...?current.textSources[inputKey]];
      final previous = items.indexWhere((v) => v.id == source.id);
      if (previous < 0) {
        items.add(source);
      } else {
        items[previous] = source;
      }
      await _upsert(
        current.copyWith(
          textSources: {...current.textSources, inputKey: items},
        ),
        throwErrors: true,
      );
    });
  }

  Future<void> removeTextSource(
    String instanceId,
    String inputKey,
    String sourceId,
  ) {
    if (!accepting)
      return Future.error(StateError('Widgets are temporarily unavailable'));
    return _mutate(() async {
      final current = _instances.where((v) => v.id == instanceId).firstOrNull;
      if (current == null) return;
      await _upsert(
        current.copyWith(
          textSources: {
            ...current.textSources,
            inputKey: [
              for (final source
                  in current.textSources[inputKey] ?? <WidgetTextSource>[])
                if (source.id != sourceId) source,
            ],
          },
        ),
        throwErrors: true,
      );
    });
  }

  Future<void> importTextSource(
    String instanceId,
    WidgetTextInputDefinition input,
    String path,
    String format,
    String label,
  ) async {
    if (!accepting) throw StateError('Widgets are temporarily unavailable');
    final current = _instances.where((v) => v.id == instanceId).firstOrNull;
    if (current == null) throw StateError('Widget no longer exists');
    final source = await _track(
      importWidgetTextCollection(
        bridge: bridge,
        pluginId: current.pluginId,
        input: input,
        path: path,
        format: format,
        label: label,
        id: newTextSourceId(),
      ),
    );
    await saveTextSource(instanceId, input.key, source);
  }

  Future<void> editInstance(String instanceId, WidgetInstanceEdit edit) {
    if (!accepting) return Future.value();
    final tail = _editBatch;
    if (tail != null && tail.instanceId == instanceId) {
      tail.edits.add(edit);
      return tail.done;
    }
    final batch = _WidgetEditBatch(instanceId, edit);
    batch.done = _mutate(() async {
      if (identical(_editBatch, batch)) _editBatch = null;
      final current = _instances
          .where((item) => item.id == instanceId)
          .firstOrNull;
      // A preceding delete wins over edits still queued for that instance.
      if (current == null) return;
      var next = current;
      for (final intent in batch.edits) {
        next = intent(next);
      }
      await _upsert(next);
    });
    _editBatch = batch;
    return batch.done;
  }

  Future<void> moveInstanceBy(String instanceId, double dx, double dy) =>
      editInstance(instanceId, (current) {
        if (current.placement.locked) return current;
        final rect = resolveWidgetPixelRect(current.placement, _monitors);
        final monitor = resolveWidgetMonitor(current.placement, _monitors);
        return current.copyWith(
          placement: placementFromDraggedPosition(
            current.placement,
            monitor,
            rect.x + dx,
            rect.y + dy,
          ),
        );
      });

  Future<void> _upsert(
    WidgetInstance instance, {
    bool throwErrors = false,
  }) async {
    _error = null;
    _changed();
    try {
      final response = await bridge.request('widgets', {
        'command': 'upsert_instance',
        'instance': instance.toJson(),
        'expected_revision': _revision,
      }) as Map;
      _revision = response['revision'] as String? ?? _revision;
      final saved = WidgetInstance.fromJson(response['instance'] as Map);
      final idx = _instances.indexWhere((item) => item.id == saved.id);
      if (idx >= 0) {
        _instances[idx] = saved;
      } else {
        _instances.add(saved);
      }
      if (saved.enabled && isPluginEnabled(saved.pluginId)) {
        await _renderOne(saved);
      } else {
        _contents.remove(saved.id);
        _nextDue.remove(saved.id);
      }
      _scheduleNextRefresh();
      await _syncDesktopOverlays();
      _onConfigurationChanged?.call();
    } catch (failure) {
      _error = failure.toString();
      _onError?.call('widget_save_failed', failure);
      if (throwErrors) rethrow;
    } finally {
      _changed();
    }
  }

  Future<void> deleteInstance(String instanceId) =>
      !accepting ? Future.value() : _mutate(() => _delete(instanceId));

  Future<void> _delete(String instanceId, {bool throwErrors = false}) async {
    _error = null;
    _changed();
    try {
      final response = await bridge.request('widgets', {
        'command': 'delete_instance',
        'instance_id': instanceId,
        'expected_revision': _revision,
      }) as Map;
      _revision = response['revision'] as String? ?? _revision;
      _instances.removeWhere((item) => item.id == instanceId);
      _contents.remove(instanceId);
      _sourceStatuses.remove(instanceId);
      _renderVersions.remove(instanceId);
      _nextDue.remove(instanceId);
      if (_selectedId == instanceId) {
        _selectedId = _instances.firstOrNull?.id;
      }
      _scheduleNextRefresh();
      await _surface.removeWidget(instanceId);
      _onConfigurationChanged?.call();
    } catch (failure) {
      _error = failure.toString();
      _onError?.call('widget_delete_failed', failure);
      if (throwErrors) rethrow;
    } finally {
      _changed();
    }
  }

  Future<void> refreshInstance(String instanceId) {
    if (!accepting) return Future.value();
    final instance = _instances
        .where((item) => item.id == instanceId)
        .firstOrNull;
    if (instance == null ||
        !instance.enabled ||
        !isPluginEnabled(instance.pluginId)) {
      return Future.value();
    }
    _nonces[instanceId] = (_nonces[instanceId] ?? 0) + 1;
    return _track(() async {
      await _renderOne(instance, refreshSources: true);
      _scheduleNextRefresh();
      await _syncDesktopOverlays();
      _changed();
    }());
  }

  /// Called by application wiring when current wallpaper, gallery selection, or
  /// active story translation changes. Only matching bound instances re-render.
  void notifyContextChanged({
    bool selectionChanged = false,
    bool wallpaperChanged = false,
  }) {
    if (!accepting || _instances.isEmpty) return;
    final affected = _instances.where((item) {
      if (!item.enabled || !isPluginEnabled(item.pluginId)) return false;
      if (selectionChanged && item.binding == 'selected_wallpaper') return true;
      if (wallpaperChanged && item.binding == 'current_wallpaper') return true;
      return !selectionChanged &&
          !wallpaperChanged &&
          (item.binding == 'current_wallpaper' ||
              item.binding == 'selected_wallpaper');
    }).toList();
    if (affected.isEmpty) return;
    unawaited(
      _track(() async {
        var changed = false;
        for (final item in affected) {
          final previousHash = _contents[item.id]?.contentHash;
          await _renderOne(item);
          if (_contents[item.id]?.contentHash != previousHash) changed = true;
        }
        if (changed) {
          await _syncDesktopOverlays();
          _changed();
        }
      }()),
    );
  }

  Future<void> _renderActiveInstances() async {
    final activeIds = <String>{};
    for (final instance in _instances) {
      if (!instance.enabled || !isPluginEnabled(instance.pluginId)) continue;
      activeIds.add(instance.id);
      await _renderOne(instance);
    }
    _contents.removeWhere((id, _) => !activeIds.contains(id));
    _nextDue.removeWhere((id, _) => !activeIds.contains(id));
  }

  Future<void> _renderOne(
    WidgetInstance instance, {
    bool refreshSources = false,
  }) async {
    if (!bridge.available) return;
    final version = (_renderVersions[instance.id] ?? 0) + 1;
    _renderVersions[instance.id] = version;
    final asset = switch (instance.binding) {
      'current_wallpaper' => currentDesktopAsset(),
      'selected_wallpaper' => selectedAsset(),
      _ => null,
    };
    Map<String, Object?>? wallpaperPayload;
    if (asset != null) {
      final story = WallpaperStory.fromAsset(asset);
      final hasMatchingTranslation =
          translation.enabled &&
          translation.hasTranslation &&
          translation.original == story.body;
      final l10n = lookupAppLocalizations(
        resolveSupportedLocale(locale.value?.toLanguageTag()),
      );
      final sourceName = asset.source == WallpaperSource.local
          ? l10n.localSource
          : (asset.sourceDetail.trim().isNotEmpty
                ? asset.sourceDetail.trim()
                : asset.source.label);
      wallpaperPayload = {
        'asset_id': asset.id,
        'title': asset.title,
        'story_body': story.body,
        'story_translated': hasMatchingTranslation
            ? translation.result!.translated
            : null,
        'translation_active':
            hasMatchingTranslation && !translation.showOriginal,
        'author': asset.author,
        'credit': asset.attributionText ?? asset.license,
        'source_name': sourceName,
        'source_page_url': asset.sourceUri,
        'width': asset.width,
        'height': asset.height,
      };
    }
    try {
      final response = await bridge.request('widgets', {
        'command': 'render_instance',
        'instance_id': instance.id,
        'locale': locale.value?.toLanguageTag() ?? 'en',
        'now_unix_seconds':
            DateTime.now().toUtc().millisecondsSinceEpoch ~/ 1000,
        'refresh_nonce': _nonces[instance.id] ?? 0,
        'wallpaper': wallpaperPayload,
        'refresh_sources': refreshSources,
      }) as Map;
      if (_disposed ||
          !accepting ||
          _renderVersions[instance.id] != version ||
          !_instances.any((v) => v.id == instance.id && v.enabled) ||
          !isPluginEnabled(instance.pluginId))
        return;
      _sourceStatuses[instance.id] = [
        for (final status in response['input_statuses'] as List? ?? const [])
          WidgetTextSourceStatus.fromJson(status as Map),
      ];
      final content = WidgetContentResult.fromBridgeJson(response);
      _contents[instance.id] = content;
      final plugin = pluginById(instance.pluginId);
      final minSec = plugin?.updatePolicy.minSeconds ?? 60;
      final nextSec = content.nextRefreshSeconds;
      if (nextSec != null && nextSec > 0) {
        final bounded = nextSec < minSec ? minSec : nextSec;
        _nextDue[instance.id] = DateTime.now().add(Duration(seconds: bounded));
      } else {
        _nextDue.remove(instance.id);
      }
    } catch (failure) {
      _onError?.call('widget_render_failed', failure);
      if (_renderVersions[instance.id] == version) {
        _sourceStatuses[instance.id] = [
          WidgetTextSourceStatus(
            id: instance.id,
            label: instance.name,
            error: failure.toString(),
          ),
        ];
      }
    }
  }

  void _scheduleNextRefresh() {
    _refreshTimer?.cancel();
    _refreshTimer = null;
    if (!accepting || _nextDue.isEmpty) return;
    DateTime? earliest;
    for (final due in _nextDue.values) {
      if (earliest == null || due.isBefore(earliest)) earliest = due;
    }
    if (earliest == null) return;
    final delay = earliest.difference(DateTime.now());
    _refreshTimer = Timer(
      delay.isNegative ? const Duration(seconds: 1) : delay,
      () => unawaited(_runDueRefreshes()),
    );
  }

  Future<void> _runDueRefreshes() async {
    if (!accepting) return;
    final now = DateTime.now();
    final dueIds = [
      for (final entry in _nextDue.entries)
        if (!entry.value.isAfter(now)) entry.key,
    ];
    if (dueIds.isEmpty) {
      _scheduleNextRefresh();
      return;
    }
    await _track(() async {
      for (final id in dueIds) {
        final instance = _instances.where((item) => item.id == id).firstOrNull;
        if (instance != null &&
            instance.enabled &&
            isPluginEnabled(instance.pluginId)) {
          await _renderOne(instance);
        } else {
          _nextDue.remove(id);
        }
      }
      _scheduleNextRefresh();
      await _syncDesktopOverlays();
      _changed();
    }());
  }

  Future<void> _syncDesktopOverlays() async {
    if (!_capabilities.supported) return;
    final payloads = <Map<String, Object?>>[];
    for (final instance in _instances) {
      if (!instance.enabled || !isPluginEnabled(instance.pluginId)) continue;
      if (instance.surface != 'desktop' && instance.surface != 'both') continue;
      final content = _contents[instance.id];
      if (content == null) continue;
      final rect = resolveWidgetPixelRect(instance.placement, _monitors);
      final renderHash = sha256
          .convert(
            utf8.encode(
              jsonEncode({
                'content': content.contentHash,
                'style': instance.style.toJson(),
                'w': rect.width,
                'h': rect.height,
                'dpi': rect.dpiScale,
              }),
            ),
          )
          .toString();
      payloads.add({
        'id': instance.id,
        'renderHash': renderHash,
        'x': rect.x,
        'y': rect.y,
        'width': rect.width,
        'height': rect.height,
        'dpiScale': rect.dpiScale,
        'layer': instance.placement.layer,
        'locked': instance.placement.locked,
        'clickThrough': instance.placement.clickThrough,
        'style': instance.style.toJson(),
        'content': content.toSurfaceJson(),
      });
    }
    await _surface.syncWidgets(payloads);
  }

  void _handleDesktopWidgetMoved(
    String id,
    String monitorId,
    double x,
    double y,
  ) {
    if (!accepting) return;
    final instance = _instances.where((item) => item.id == id).firstOrNull;
    final monitor = _monitors.where((m) => m.id == monitorId).firstOrNull;
    if (instance == null || monitor == null || instance.placement.locked)
      return;
    unawaited(
      editInstance(
        id,
        (current) => current.copyWith(
          placement: placementFromDraggedPosition(
            current.placement,
            monitor,
            x,
            y,
          ),
        ),
      ),
    );
  }

  void _handleMonitorsChanged(List<DesktopMonitorGeometry> monitors) {
    if (_disposed) return;
    _monitors = monitors;
    unawaited(_syncDesktopOverlays());
    _changed();
  }

  Future<void> suspend() async {
    _accepting = false;
    _refreshTimer?.cancel();
    _refreshTimer = null;
    await Future.wait(_pending.toList());
    if (_capabilities.supported) {
      await _surface.clearAll();
    }
    _changed();
  }

  void resume() {
    if (_disposed) return;
    _accepting = true;
    if (_plugins.isNotEmpty || _instances.isNotEmpty) {
      unawaited(reload());
    }
  }

  void _changed() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _accepting = false;
    _refreshTimer?.cancel();
    _surface.setHandlers();
    if (_capabilities.supported) {
      unawaited(_surface.clearAll());
    }
    super.dispose();
  }
}

/// Only adjacent edits for one instance share a pending commit. Lifecycle and
/// other mutations form barriers, preserving user order without per-frame I/O.
final class _WidgetEditBatch {
  _WidgetEditBatch(this.instanceId, WidgetInstanceEdit edit) : edits = [edit];
  final String instanceId;
  final List<WidgetInstanceEdit> edits;
  late final Future<void> done;
}
