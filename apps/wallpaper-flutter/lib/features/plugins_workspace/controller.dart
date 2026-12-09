import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../models/image_processor.dart';
import '../../models/source_plugin.dart';
import '../../platform/application_resources.dart';
import '../../platform/portable_paths.dart';
import '../../services/content_policy_controller.dart';
import '../../services/core_bridge.dart';
import '../../services/download_policy.dart';
import '../../services/image_processing_service.dart';
import '../../services/installed_plugin_inventory.dart';
import '../../services/plugin_i18n_registry.dart';
import '../../services/plugin_ui_service.dart';
import '../../services/plugin_updates.dart';
import '../../services/source_manager.dart';
import '../../services/story_translation_service.dart';
import '../widgets_workspace/controller.dart';
import 'entries.dart';

/// Owns installed discovery, catalog browsing and package updates. Capability
/// services retain their configuration, credentials and execution lifetimes.
final class PluginsWorkspaceController extends ChangeNotifier {
  PluginsWorkspaceController({
    required this.bridge,
    required PortablePaths paths,
    required this.sources,
    required this.processing,
    required this.policy,
    required this.translation,
    required this.ui,
    required this.onCatalogChanged,
    required this.onError,
    this.widgets,
    ApplicationResources? resources,
    ChannelDownload? download,
    DownloadPolicy? downloadPolicy,
  }) {
    updates = PluginUpdates(
      bridge,
      paths,
      resources: resources,
      download: download,
      downloadPolicy: downloadPolicy,
      install: _installPackage,
    )..addListener(_changed);
    sources.addListener(_sourcesChanged);
  }

  final CoreBridge bridge;
  final SourceManager sources;
  final ImageProcessingService processing;
  final ContentPolicyController policy;
  final StoryTranslationService translation;
  final PluginUiService ui;
  final WidgetsWorkspaceController? widgets;
  final VoidCallback onCatalogChanged;
  final void Function(String code, Object error) onError;
  final _inventory = InstalledPluginInventory();
  late final PluginUpdates updates;
  final Set<Future<void>> _pending = {};
  Timer? _updateTimer;
  Future<void>? _reloading, _contextRefresh;
  bool _accepting = true,
      _disposed = false,
      _backgroundStarted = false,
      _bootstrapping = false,
      _lastBootstrapUpdated = false;
  int _sourceRevision = -1, _loadedContextRevision = -1;
  int _reloadRevision = 0;
  String _query = '', _filter = 'installed', channelDraft = '';
  String? _expandedId, _installingId, _error;
  bool _loaded = false;

  bool get accepting => _accepting && !_disposed;
  bool get busy => !accepting || updates.busy || _installingId != null;
  bool get bootstrapping => _bootstrapping;
  bool get lastBootstrapUpdated => _lastBootstrapUpdated;
  String get query => _query;
  String get filter => _filter;
  String? get expandedId => _expandedId;
  String? get installingId => _installingId;
  String? get error => _error;
  bool get loaded => _loaded;
  void reportError(Object error) {
    _error = error.toString();
    _changed();
  }

  List<SourcePlugin> get sourcePlugins => _inventory.sourcePlugins;
  List<Map<String, Object?>> get descriptors => _inventory.descriptors;
  PluginI18nRegistry get i18n => _inventory.i18n;
  String? get inventoryError => _inventory.error;
  SourcePlugin? sourcePluginById(String? id) => id == null
      ? null
      : sourcePlugins.where((plugin) => plugin.id == id).firstOrNull;
  int instanceCount(String id) =>
      sources.instances.where((instance) => instance.pluginId == id).length;

  List<PluginCenterEntry> get allEntries => collectPluginCenterEntries(
    sources: sourcePlugins,
    processors: processing.plugins,
    policies: policy.plugins,
    texts: translation.plugins,
    widgets: widgets?.plugins ?? const [],
    nativeUi: ui.entries,
    catalog: updates.catalog,
    descriptors: descriptors,
    includeBuiltin: false,
  );

  List<PluginCenterEntry> get localEntries => allEntries
      .where((entry) => entry.installed && entry.matches(query))
      .toList(growable: false);

  List<PluginCenterEntry> get storeEntries => allEntries
      .where((entry) => entry.catalog != null && entry.matches(query))
      .toList(growable: false);

  bool visible(PluginCenterEntry entry) =>
      entry.matches(query) &&
      switch (filter) {
        'installed' => entry.installed,
        'store' || 'available' => entry.catalog != null,
        _ => true,
      };
  List<PluginCenterEntry> get visibleEntries =>
      allEntries.where(visible).toList(growable: false);

  void setQuery(String value) {
    if (_query == value) return;
    _query = value;
    _changed();
  }

  void setFilter(String value) {
    final normalized = value == 'available' ? 'store' : value;
    if (!const {'installed', 'store', 'all'}.contains(normalized) ||
        _filter == normalized) {
      return;
    }
    _filter = normalized;
    _changed();
  }

  void openCard(String id) {
    if (_expandedId == id) return;
    _expandedId = id;
    _changed();
  }

  void closeCard() {
    if (_expandedId == null) return;
    _expandedId = null;
    _changed();
  }

  void toggleExpanded(String id) {
    _expandedId = _expandedId == id ? null : id;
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

  Future<bool> _perform(Future<void> Function() action, {String? code}) {
    if (busy || !bridge.available) return Future.value(false);
    return _track(() async {
      _error = null;
      _changed();
      try {
        await action();
        return true;
      } catch (error) {
        _error = error.toString();
        if (code != null) onError(code, error);
        return false;
      } finally {
        _changed();
      }
    }());
  }

  Future<void> initialize({bool installBundled = true}) => _track(() async {
    _lastBootstrapUpdated = false;
    Map<String, Object?>? initialListing;
    if (installBundled && bridge is NativeCoreBridge) {
      _bootstrapping = true;
      _changed();
      try {
        var updatedCount = 0;
        await sources.exclusive(() async {
          await updates.load();
          updatedCount = await updates.check(remote: false);
        }, context: 'bundled-bootstrap');
        _lastBootstrapUpdated = updatedCount > 0;
        initialListing = updatedCount == 0
            ? updates.takeLastListedPlugins()
            : null;
      } catch (error) {
        onError('bundled_install_failed', error);
      } finally {
        _bootstrapping = false;
        _changed();
      }
    }
    await _requestReload(
      committed: false,
      initialListing: initialListing,
    ).catchError((Object _) {});
  }());

  /// Public refresh is read-only and reports failures through inventoryError.
  Future<void> reload() =>
      _requestReload(committed: false).catchError((Object _) {});

  /// An already admitted native mutation must hydrate before its owner drains,
  /// even after maintenance has closed public admission. A failed hydrate is
  /// not an acknowledgement that the committed state is visible.
  Future<void> reloadAfterCommit() => _requestReload(committed: true);

  Future<void> _requestReload({
    required bool committed,
    Map<String, Object?>? initialListing,
  }) {
    if (_disposed || (!committed && !accepting)) return Future.value();
    _reloadRevision++;
    if (_reloading case final pending?) return pending;
    // A package may commit while an older read is still awaiting the bridge.
    // Coalesce reads, but never acknowledge the newer refresh with old data.
    final operation = () async {
      int revision;
      (Object, StackTrace)? failure;
      var cachedListing = initialListing;
      do {
        revision = _reloadRevision;
        failure = await _reloadCatalog(initialListing: cachedListing);
        cachedListing = null;
      } while (revision != _reloadRevision);
      if (failure case (final error, final stack)) {
        Error.throwWithStackTrace(error, stack);
      }
    }();
    _reloading = operation;
    return _track(operation.whenComplete(() => _reloading = null));
  }

  Future<(Object, StackTrace)?> _reloadCatalog({
    Map<String, Object?>? initialListing,
  }) async {
    if (!bridge.available) {
      _inventory.clear('Rust core bridge is required to load plugins');
      _changed();
      return (
        StateError('Rust core bridge is required to load plugins'),
        StackTrace.current,
      );
    }
    try {
      final value =
          initialListing ?? await bridge.request('list_source_plugins');
      if (value is! Map ||
          value['plugins'] is! List ||
          value['issues'] is! List)
        throw const FormatException('Invalid installed plugin list');
      _inventory.adopt(
        (value['plugins'] as List).cast<Object?>(),
        (value['issues'] as List).cast<Object?>(),
      );
      await processing.load(
        descriptors
            .where((item) => item['image_processor'] != null)
            .map(ImageProcessorPlugin.fromJson)
            .toList(),
      );
      Future<void> runOptional(
        String code,
        Future<void> Function() task,
      ) async {
        try {
          await task();
        } catch (error) {
          onError(code, error);
        }
      }

      await Future.wait([
        runOptional('policy_load_failed', policy.load),
        runOptional('translation_load_failed', translation.load),
        if (widgets != null &&
            (descriptors.any((item) => item['widget'] != null) ||
                widgets!.plugins.isNotEmpty ||
                widgets!.instances.isNotEmpty))
          runOptional('widgets_load_failed', widgets!.reload),
        runOptional('sources_load_failed', sources.load),
      ]);
      _sourceRevision = sources.configurationRevision;
      try {
        await ui.load();
      } catch (error) {
        onError('ui_load_failed', error);
      }
      _loadedContextRevision = _sourceRevision;
      return null;
    } catch (error, stack) {
      _inventory.clear(error.toString());
      return (error, stack);
    } finally {
      onCatalogChanged();
      _changed();
    }
  }

  void _sourcesChanged() {
    final revision = sources.configurationRevision;
    if (_sourceRevision == revision) return;
    _sourceRevision = revision;
    _changed();
    if (_reloading == null && accepting) unawaited(_refreshSourceContext());
  }

  Future<void> _refreshSourceContext() {
    if (_contextRefresh case final pending?) return pending;
    final operation = () async {
      while (accepting &&
          _loadedContextRevision != sources.configurationRevision) {
        final revision = sources.configurationRevision;
        try {
          await ui.load();
          _loadedContextRevision = revision;
        } catch (error) {
          onError('ui_context_reload_failed', error);
          break;
        }
      }
    }();
    _contextRefresh = operation;
    return operation.whenComplete(() => _contextRefresh = null);
  }

  Future<Object?> _installPackage(Map<String, Object?> arguments) {
    if (!accepting)
      return Future.error(StateError('Plugin updates are paused'));
    if (_bootstrapping) {
      return bridge.request('sources', arguments);
    }
    return sources.exclusive(() async {
      if (!accepting) throw StateError('Plugin updates are paused');
      final result = await bridge.request('sources', arguments);
      await reloadAfterCommit();
      return result;
    }, context: arguments['id'] as String?);
  }

  Future<bool> browse() => _perform(() async {
    try {
      await updates.browse();
    } finally {
      _loaded = true;
    }
  });

  Future<bool> install(PluginCenterEntry entry) {
    if (entry.catalog == null || _installingId != null)
      return Future.value(false);
    return _perform(() async {
      _installingId = entry.id;
      _changed();
      try {
        await updates.install(entry.catalog!);
        _expandedId = entry.id;
      } finally {
        _installingId = null;
      }
    }, code: 'installation_failed');
  }

  Future<bool> installLocal(String path) => _perform(() async {
    _installingId = 'local';
    _changed();
    try {
      await _installPackage({'command': 'install_plugin', 'package': path});
    } finally {
      _installingId = null;
    }
  }, code: 'installation_failed');

  Future<bool> uninstall(PluginCenterEntry entry) {
    if (!entry.canUninstall || _installingId != null) {
      return Future.value(false);
    }
    return _perform(() async {
      _installingId = entry.id;
      _changed();
      try {
        await sources.exclusive(() async {
          if (!accepting) throw StateError('Plugin updates are paused');
          await bridge.request('sources', {
            'command': 'uninstall_plugin',
            'id': entry.id,
          });
          try {
            await updates.onPluginUninstalled(entry.id);
          } finally {
            await reloadAfterCommit();
          }
        }, context: entry.id);
        if (_expandedId == entry.id) {
          _expandedId = null;
        }
      } finally {
        _installingId = null;
      }
    }, code: 'uninstallation_failed');
  }

  Future<bool> configureUpdates({List<String>? channels, bool? enabled}) =>
      _perform(() async {
        await updates.configure(channels: channels, enabled: enabled);
        if (updates.automatic) await updates.check(force: true);
      }, code: 'update_configuration_failed');

  Future<bool> checkUpdates({bool force = false}) => _perform(() async {
    await updates.check(force: force);
    if (updates.issues.isNotEmpty)
      onError('automatic_update_failed', updates.issues.join('\n'));
  }, code: 'automatic_update_failed');

  Future<Map<String, Object?>> getProxy() async =>
      (await sources.request('get_proxy') as Map).cast<String, Object?>();
  Future<bool> saveProxy(Map<String, Object?> value) => _perform(() async {
    await sources.exclusive(() => sources.request('save_proxy', value));
  });

  void startBackground() {
    _backgroundStarted = true;
    _armUpdates();
    if (accepting && bridge is NativeCoreBridge) unawaited(checkUpdates());
  }

  void _armUpdates() {
    _updateTimer?.cancel();
    if (accepting && _backgroundStarted && bridge is NativeCoreBridge)
      _updateTimer = Timer.periodic(const Duration(minutes: 15), (_) {
        unawaited(checkUpdates());
      });
  }

  void abortNetworkForQuit() {
    _accepting = false;
    _updateTimer?.cancel();
    updates.abortNetwork();
  }

  Future<void> suspend() async {
    _accepting = false;
    _updateTimer?.cancel();
    updates.abortNetwork();
    _changed();
    await Future.wait([
      ..._pending.toList(),
      if (updates.pending case final operation?) operation,
      if (_contextRefresh case final operation?) operation,
    ]);
  }

  void resume() {
    if (_disposed) return;
    updates.resetAbort();
    _accepting = true;
    _armUpdates();
    _changed();
  }

  void _changed() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _accepting = false;
    _updateTimer?.cancel();
    sources.removeListener(_sourcesChanged);
    updates.removeListener(_changed);
    updates.dispose();
    super.dispose();
  }
}
