import 'package:material_ui/material_ui.dart';

import '../../models/plugin_ui.dart';
import '../../plugins/plugin_contributions.dart';
import 'controller.dart';
import 'views/workspace_page.dart';

final class SourcesWorkspacePlugin extends ChangeNotifier
    implements PluginContributionProvider {
  SourcesWorkspacePlugin({
    required this.controller,
    this.onOpenPlugins,
    this.onOpenHome,
    this.extensions,
  });
  static const id = 'org.still.core.sources';
  final SourcesWorkspaceController controller;
  final VoidCallback? onOpenPlugins, onOpenHome;
  final WidgetBuilder? extensions;
  @override
  String get ownerId => id;
  PluginUiRoute get route => const PluginUiRoute(
    pluginId: id,
    pageId: 'sources',
    icon: 'rss_feed',
    title: {
      'en': 'Sources',
      'zh': '来源',
      'zh-Hant': '來源',
      'ja': 'ソース',
      'ko': '소스',
      'de': 'Quellen',
      'fr': 'Sources',
      'es': 'Fuentes',
      'pt': 'Fontes',
      'it': 'Sorgenti',
      'ru': 'Источники',
      'ar': 'المصادر',
    },
    placement: 'navigation',
  );
  @override
  Iterable<PluginPageContribution> get pages => [
    PluginPageContribution(
      route: route,
      order: 7,
      body: (_) => SourcesWorkspacePage(
        controller: controller,
        onOpenPlugins: onOpenPlugins,
        onOpenHome: onOpenHome,
        extensions: extensions,
      ),
    ),
  ];
}
