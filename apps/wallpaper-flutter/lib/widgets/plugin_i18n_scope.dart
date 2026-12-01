import 'package:flutter/widgets.dart';

import '../services/plugin_i18n_registry.dart';

/// Exposes the live [PluginI18nRegistry] integrated from all installed plugins'
/// `i18n/<locale>.json` files to the entire Flutter widget tree.
class PluginI18nScope extends InheritedWidget {
  const PluginI18nScope({
    super.key,
    required this.registry,
    required super.child,
  });

  final PluginI18nRegistry registry;

  static PluginI18nRegistry of(BuildContext context) {
    return context
            .dependOnInheritedWidgetOfExactType<PluginI18nScope>()
            ?.registry ??
        const PluginI18nRegistry.empty();
  }

  @override
  bool updateShouldNotify(PluginI18nScope oldWidget) =>
      !identical(registry, oldWidget.registry);
}
