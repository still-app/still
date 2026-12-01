import 'package:flutter/widgets.dart';

import '../models/plugin_ui.dart';

/// A page is owned by the session providing it, including its toolbar. The
/// window renders these surfaces without knowing the feature's state or name.
final class PluginPageContribution {
  const PluginPageContribution({
    required this.route,
    required this.body,
    this.toolbar,
    this.backdrop,
    this.onActivate,
    this.region,
    this.order = 100,
    this.defaultDestination = false,
  });

  final PluginUiRoute route;
  final WidgetBuilder body;
  final WidgetBuilder? toolbar;
  final WidgetBuilder? backdrop;
  final VoidCallback? onActivate;
  final String? region;
  final int order;
  final bool defaultDestination;
}

/// Compiled modules and the sandbox UI adapter publish the same page contract.
/// Their domain services retain ownership of activation and data-session drain.
abstract interface class PluginContributionProvider implements Listenable {
  String get ownerId;
  Iterable<PluginPageContribution> get pages;
}

/// Publishes complete provider snapshots. This is a presentation catalog, not
/// another configuration store, dependency container or execution scheduler.
final class PluginContributions extends ChangeNotifier {
  final Map<String, PluginContributionProvider> _providers = {};
  List<PluginPageContribution> _pages = const [];
  bool _disposed = false;

  List<PluginPageContribution> get pages => _pages;
  List<PluginPageContribution> get destinations => List.unmodifiable(
    <PluginPageContribution>[
      ..._pages.where((page) => page.route.placement == 'navigation'),
      for (final owner in _providers.keys)
        if (!_pages.any(
          (page) =>
              page.route.pluginId == owner &&
              page.route.placement == 'navigation',
        ))
          ..._pages
              .where(
                (page) =>
                    page.route.pluginId == owner &&
                    page.route.placement == 'tab',
              )
              .take(1),
    ]..sort(_compare),
  );

  List<PluginPageContribution> region(String name) =>
      List.unmodifiable(_pages.where((page) => page.region == name));

  PluginPageContribution? page(String key) =>
      _pages.where((page) => page.route.key == key).firstOrNull;

  PluginPageContribution? get defaultDestination =>
      destinations.where((page) => page.defaultDestination).firstOrNull ??
      destinations.firstOrNull;

  void attach(PluginContributionProvider provider) {
    if (_disposed) throw StateError('Plugin contributions are closed');
    if (provider.ownerId.isEmpty || _providers.containsKey(provider.ownerId)) {
      throw StateError('A contribution owner must have a unique identity');
    }
    final next = _snapshot([..._providers.values, provider]);
    _providers[provider.ownerId] = provider;
    provider.addListener(_refresh);
    _pages = next;
    notifyListeners();
  }

  void detach(String ownerId) {
    final provider = _providers.remove(ownerId);
    if (provider == null) return;
    provider.removeListener(_refresh);
    _pages = _snapshot(_providers.values);
    if (!_disposed) notifyListeners();
  }

  void _refresh() {
    if (_disposed) return;
    // Build and validate before publishing, so an invalid update cannot leave
    // half a navigation tree visible to the window.
    final next = _snapshot(_providers.values);
    _pages = next;
    notifyListeners();
  }

  static List<PluginPageContribution> _snapshot(
    Iterable<PluginContributionProvider> providers,
  ) {
    final keys = <String>{};
    final pages = <PluginPageContribution>[];
    for (final provider in providers) {
      for (final page in provider.pages) {
        if (page.route.pluginId != provider.ownerId ||
            page.route.pageId.isEmpty ||
            (page.route.placement == 'region' &&
                (page.region == null || page.region!.isEmpty)) ||
            (page.route.placement != 'region' && page.region != null) ||
            !keys.add(page.route.key)) {
          throw StateError('Invalid or duplicate plugin page contribution');
        }
        pages.add(page);
      }
    }
    pages.sort(_compare);
    return List.unmodifiable(pages);
  }

  static int _compare(
    PluginPageContribution left,
    PluginPageContribution right,
  ) {
    final order = left.order.compareTo(right.order);
    return order == 0 ? left.route.key.compareTo(right.route.key) : order;
  }

  @override
  void dispose() {
    _disposed = true;
    for (final provider in _providers.values) {
      provider.removeListener(_refresh);
    }
    _providers.clear();
    _pages = const [];
    super.dispose();
  }
}
