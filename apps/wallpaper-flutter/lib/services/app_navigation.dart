import 'package:flutter/foundation.dart';

import '../models/plugin_ui.dart';
import '../models/wallpaper_asset.dart';
import '../plugins/plugin_contributions.dart';
import 'plugin_ui_service.dart';

/// Owns navigation independently from wallpaper execution and persistence.
class AppNavigation {
  final section = ValueNotifier(AppSection.library);
  final pluginPage = ValueNotifier<PluginUiRoute?>(null);
  bool _setup = false;
  PluginContributions? _contributions;
  bool _awaitingDefault = false;
  bool _activating = false;
  bool _disposed = false;

  List<PluginUiRoute> entries(PluginUiService plugins) {
    final contributions = _contributions;
    if (contributions != null) {
      return List.unmodifiable(
        contributions.destinations.map((page) => page.route),
      );
    }
    return [
      ...plugins.navigationEntries,
      for (final route in plugins.tabEntries)
        if (!plugins.navigationEntries.any(
              (nav) => nav.pluginId == route.pluginId,
            ) &&
            plugins.tabEntries
                    .firstWhere((tab) => tab.pluginId == route.pluginId)
                    .key ==
                route.key)
          route,
    ];
  }

  /// Both compiled and sandbox contributions share this catalog. Binding owns
  /// only a listener, never the providers or their service lifetimes.
  void bind(PluginContributions contributions) {
    if (_disposed) throw StateError('Navigation is closed');
    if (identical(_contributions, contributions)) return;
    _contributions?.removeListener(_reconcileContributions);
    _contributions = contributions;
    contributions.addListener(_reconcileContributions);
    _awaitingDefault = pluginPage.value == null;
    _reconcileContributions();
  }

  void open(PluginUiRoute route) {
    if (_disposed) return;
    final page = _contributions?.page(route.key);
    if (page == null || page.route.placement == 'region') return;
    _activate(page);
  }

  void _activate(PluginPageContribution page) {
    final wasAwaitingDefault = _awaitingDefault;
    // Activation can publish provider updates; mark the transition before
    // invoking it so a new default cannot recursively activate itself.
    _awaitingDefault = false;
    _activating = true;
    try {
      page.onActivate?.call();
    } on Object {
      _awaitingDefault = wasAwaitingDefault;
      rethrow;
    } finally {
      _activating = false;
    }
    final current = _contributions?.page(page.route.key);
    if (current == null || current.route.placement == 'region') {
      _setup = false;
      pluginPage.value = null;
      _awaitingDefault = true;
      _reconcileContributions();
      return;
    }
    _setup = current.route.placement == 'settings';
    pluginPage.value = current.route;
  }

  void _reconcileContributions() {
    if (_disposed || _activating) return;
    final contributions = _contributions!;
    final selected = pluginPage.value;
    if (selected != null) {
      final current = contributions.page(selected.key);
      if (current != null && current.route.placement != 'region') {
        // Catalog updates may change translated labels without a new user
        // navigation action. Adopt metadata without activating the page again.
        _setup = current.route.placement == 'settings';
        pluginPage.value = current.route;
        return;
      }
      _awaitingDefault = true;
    }
    if (!_awaitingDefault) return;
    final destination = contributions.defaultDestination;
    if (destination == null) {
      _setup = false;
      pluginPage.value = null;
    } else {
      _activate(destination);
    }
  }

  void selectSection(AppSection value) {
    // Explicit legacy navigation remains until that feature owns a provider;
    // unrelated catalog refreshes must not redirect it to the default route.
    _awaitingDefault = false;
    _setup = false;
    pluginPage.value = null;
    section.value = value;
  }

  void selectPlugin(PluginUiService plugins, PluginUiRoute route) {
    if (_contributions != null) {
      open(route);
      return;
    }
    if (!plugins.containsRoute(route.key)) return;
    _setup = route.placement == 'settings';
    pluginPage.value = route;
  }

  void configurePlugin(PluginUiService plugins, String id, String pageId) {
    final contributions = _contributions;
    if (contributions != null) {
      final page = contributions.page('plugin:$id:$pageId');
      if (page != null) open(page.route);
      return;
    }
    final page = plugins.entry(id)?.page(pageId);
    if (page == null) return;
    _setup = true;
    pluginPage.value = PluginUiRoute(
      pluginId: id,
      pageId: pageId,
      title: page.title,
      icon: page.icon,
      placement: 'settings',
    );
  }

  void reconcile(PluginUiService plugins) {
    if (_contributions != null) {
      _reconcileContributions();
      return;
    }
    final selected = pluginPage.value;
    if (selected == null) return;
    final exists = _setup
        ? plugins.entry(selected.pluginId)?.page(selected.pageId) != null
        : plugins.containsRoute(selected.key);
    if (!exists)
      selectSection(_setup ? AppSection.plugins : AppSection.library);
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _contributions?.removeListener(_reconcileContributions);
    _contributions = null;
    section.dispose();
    pluginPage.dispose();
  }
}
