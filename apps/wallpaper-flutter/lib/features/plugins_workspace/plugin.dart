import 'package:flutter/widgets.dart';

import '../../models/plugin_ui.dart';
import '../../plugins/plugin_contributions.dart';
import 'controller.dart';
import 'slots.dart';
import 'views/workspace_page.dart';

/// The hidden core plugin-center module uses the same contribution contract as
/// other providers. It does not add itself to its own installed card catalog.
final class PluginsWorkspacePlugin extends ChangeNotifier
    implements PluginContributionProvider {
  PluginsWorkspacePlugin({required this.controller, required this.slots});
  static const id = 'org.still.core.plugins';
  final PluginsWorkspaceController controller;
  final PluginsWorkspaceSlots slots;
  @override
  String get ownerId => id;
  PluginUiRoute get route => const PluginUiRoute(
    pluginId: id,
    pageId: 'plugins',
    title: {
      'en': 'Plugins',
      'zh': '插件',
      'zh-Hant': '外掛',
      'ja': 'プラグイン',
      'ko': '플러그인',
      'de': 'Plugins',
      'fr': 'Extensions',
      'es': 'Complementos',
      'pt': 'Plugins',
      'it': 'Plugin',
      'ru': 'Плагины',
      'ar': 'الإضافات',
    },
    icon: 'extension',
    placement: 'navigation',
  );
  @override
  Iterable<PluginPageContribution> get pages => [
    PluginPageContribution(
      route: route,
      order: 8,
      body: (_) => PluginsWorkspacePage(controller: controller, slots: slots),
    ),
  ];
}
