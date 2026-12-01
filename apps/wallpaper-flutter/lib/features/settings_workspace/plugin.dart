import 'package:material_ui/material_ui.dart';

import '../../models/plugin_ui.dart';
import '../../plugins/plugin_contributions.dart';
import 'controller.dart';
import 'views/workspace_page.dart';

final class SettingsWorkspacePlugin extends ChangeNotifier
    implements PluginContributionProvider {
  SettingsWorkspacePlugin({
    required this.controller,
    this.libraryStatus,
    this.displayDefaults,
    this.extensions,
  });
  static const id = 'org.still.core.settings';
  final SettingsWorkspaceController controller;
  final WidgetBuilder? libraryStatus, displayDefaults, extensions;
  @override
  String get ownerId => id;
  PluginUiRoute get route => const PluginUiRoute(
    pluginId: id,
    pageId: 'settings',
    icon: 'settings',
    title: {
      'en': 'Settings',
      'zh': '设置',
      'zh-Hant': '設定',
      'ja': '設定',
      'ko': '설정',
      'de': 'Einstellungen',
      'fr': 'Paramètres',
      'es': 'Ajustes',
      'pt': 'Configurações',
      'it': 'Impostazioni',
      'ru': 'Настройки',
      'ar': 'الإعدادات',
    },
    placement: 'navigation',
  );
  @override
  Iterable<PluginPageContribution> get pages => [
    PluginPageContribution(
      route: route,
      order: 100,
      body: (_) => SettingsWorkspacePage(
        controller: controller,
        libraryStatus: libraryStatus,
        displayDefaults: displayDefaults,
        extensions: extensions,
      ),
    ),
  ];
}
