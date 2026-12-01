import 'package:material_ui/material_ui.dart';

import '../../models/plugin_ui.dart';
import '../../plugins/plugin_contributions.dart';
import 'controller.dart';
import 'views/workspace_page.dart';

final class WidgetsWorkspacePlugin extends ChangeNotifier
    implements PluginContributionProvider {
  WidgetsWorkspacePlugin({
    required this.controller,
    required this.onOpenPlugins,
    this.extensions,
  }) : _visible = _shouldShow(controller) {
    controller.addListener(_syncVisibility);
  }

  static const id = 'org.still.core.widgets';
  final WidgetsWorkspaceController controller;
  final VoidCallback onOpenPlugins;
  final WidgetBuilder? extensions;
  bool _visible;

  static bool _shouldShow(WidgetsWorkspaceController controller) =>
      controller.plugins.isNotEmpty || controller.instances.isNotEmpty;

  void _syncVisibility() {
    final next = _shouldShow(controller);
    if (next == _visible) return;
    _visible = next;
    notifyListeners();
  }

  @override
  String get ownerId => id;

  PluginUiRoute get route => const PluginUiRoute(
    pluginId: id,
    pageId: 'widgets',
    icon: 'widgets',
    title: {
      'en': 'Widgets',
      'zh': '小组件',
      'zh-Hant': '小工具',
      'ja': 'ウィジェット',
      'ko': '위젯',
      'de': 'Widgets',
      'fr': 'Widgets',
      'es': 'Widgets',
      'pt': 'Widgets',
      'it': 'Widget',
      'ru': 'Виджеты',
      'ar': 'الأدوات',
    },
    placement: 'navigation',
  );

  @override
  Iterable<PluginPageContribution> get pages => _visible
      ? [
          PluginPageContribution(
            route: route,
            order: 6,
            body: (_) => WidgetsWorkspacePage(
              controller: controller,
              onOpenPlugins: onOpenPlugins,
              extensions: extensions,
            ),
          ),
        ]
      : const [];

  @override
  void dispose() {
    controller.removeListener(_syncVisibility);
    super.dispose();
  }
}
