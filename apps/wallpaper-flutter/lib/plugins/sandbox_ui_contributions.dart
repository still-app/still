import 'package:flutter/foundation.dart';

import '../models/plugin_ui.dart';
import '../services/plugin_ui_service.dart';
import '../widgets/plugin_ui_page.dart';
import 'plugin_contributions.dart';

/// Presents the existing sandbox service through the shared contribution
/// catalog. Configuration, actions and data-session drain stay with [service].
final class SandboxUiContributions {
  SandboxUiContributions({required this.service, required this.contributions}) {
    service.addListener(_reconcile);
    try {
      _reconcile();
    } on Object {
      dispose();
      rethrow;
    }
  }

  final PluginUiService service;
  final PluginContributions contributions;
  final Map<String, _SandboxProvider> _providers = {};
  bool _disposed = false;

  void _reconcile() {
    if (_disposed) return;
    final current = {for (final entry in service.entries) entry.id: entry};
    for (final id in _providers.keys.toList()) {
      if (current.containsKey(id)) continue;
      contributions.detach(id);
      _providers.remove(id)!.dispose();
    }
    for (final entry in current.values) {
      final existing = _providers[entry.id];
      if (existing != null) {
        existing.update(entry);
      } else {
        final provider = _SandboxProvider(service, entry);
        try {
          contributions.attach(provider);
        } on Object {
          provider.dispose();
          rethrow;
        }
        _providers[entry.id] = provider;
      }
    }
  }

  /// Unmounts this adapter's presentations without owning the external service.
  /// The mounted PluginUiPage sessions release their existing view leases.
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    service.removeListener(_reconcile);
    for (final entry in _providers.entries) {
      contributions.detach(entry.key);
      entry.value.dispose();
    }
    _providers.clear();
  }
}

final class _SandboxProvider extends ChangeNotifier
    implements PluginContributionProvider {
  _SandboxProvider(this.service, PluginUiEntry entry) : ownerId = entry.id {
    update(entry);
  }

  final PluginUiService service;
  @override
  final String ownerId;
  List<PluginPageContribution> _pages = const [];
  @override
  Iterable<PluginPageContribution> get pages => _pages;

  void update(PluginUiEntry entry) {
    final next = [
      for (final page in entry.pages)
        if (page.placement == 'settings' ||
            entry.enabled &&
                entry.interactive &&
                (page.placement != 'region' ||
                    page.body.visible(service.effectiveConfig(ownerId))))
          PluginPageContribution(
            route: PluginUiRoute(
              pluginId: ownerId,
              pageId: page.id,
              title: page.title,
              icon: page.icon,
              placement: page.placement,
            ),
            region: page.region,
            order: page.order,
            body: (context) => PluginUiPage(
              key: ValueKey('contribution:plugin:$ownerId:${page.id}'),
              service: service,
              pluginId: ownerId,
              pageId: page.id,
              embedded: page.placement == 'region',
            ),
          ),
    ];
    // Drafts, progress and action messages update PluginUiPage directly. They
    // need not rebuild the window's navigation when its surfaces did not change.
    if (_pages.length == next.length &&
        Iterable<int>.generate(next.length)
            .every((index) => _samePresentation(_pages[index], next[index]))) {
      return;
    }
    _pages = List.unmodifiable(next);
    notifyListeners();
  }
}

bool _samePresentation(
  PluginPageContribution left,
  PluginPageContribution right,
) =>
    left.route.key == right.route.key &&
    left.route.placement == right.route.placement &&
    left.route.icon == right.route.icon &&
    mapEquals(left.route.title, right.route.title) &&
    left.region == right.region &&
    left.order == right.order;
