import 'package:material_ui/material_ui.dart';

import '../../models/plugin_ui.dart';
import '../../plugins/plugin_contributions.dart';
import '../../services/image_processing_service.dart';
import '../../services/source_manager.dart';
import '../wallpaper_session/displays.dart';
import 'controller.dart';
import 'editor_choices.dart';
import 'views/configuration_panel.dart';
import 'views/workspace_page.dart';

/// Hidden compiled core module: same page contribution contract, no market card
/// or host-owned navigation branch. Its domain lifetime belongs to the data session.
final class AutomationWorkspacePlugin extends ChangeNotifier
    implements PluginContributionProvider {
  AutomationWorkspacePlugin({
    required this.controller,
    required SourceManager sources,
    required WallpaperDisplaySource displays,
    required ImageProcessingService processing,
    required Listenable processingChanges,
    required String? Function(String) sourcePluginName,
    this.extensions,
  }) : catalog = AutomationEditorChoices(
         sources: sources,
         displays: displays,
         processing: processing,
         processingChanges: processingChanges,
         sourcePluginName: sourcePluginName,
       );
  static const id = 'org.still.core.automation';
  final AutomationWorkspaceController controller;
  final AutomationEditorChoices catalog;
  final WidgetBuilder? extensions;
  @override
  String get ownerId => id;

  PluginUiRoute get route => const PluginUiRoute(
    pluginId: id,
    pageId: 'rotation',
    icon: 'rotation',
    title: {
      'en': 'Automatic wallpapers',
      'zh': '自动壁纸',
      'zh-Hant': '自動桌布',
      'ja': '壁紙の自動切り替え',
      'ko': '자동 배경화면',
      'de': 'Automatischer Wechsel',
      'fr': 'Fonds automatiques',
      'es': 'Fondos automáticos',
      'pt': 'Fundos automáticos',
      'it': 'Sfondi automatici',
      'ru': 'Автосмена обоев',
      'ar': 'خلفيات تلقائية',
    },
    placement: 'navigation',
  );

  Widget _configuration(BuildContext context) => ValueListenableBuilder(
    valueListenable: catalog,
    builder: (context, options, _) => AutomationConfigurationPanel(
      draft: controller.configurationDraft,
      displayNames: {for (final d in options.displays) d.id: d.name},
    ),
  );

  @override
  Iterable<PluginPageContribution> get pages => [
    PluginPageContribution(
      route: route,
      order: 4,
      body: (_) => AutomationWorkspacePage(
        controller: controller,
        catalog: catalog,
        configurationPanel: _configuration,
        extensions: extensions,
      ),
    ),
  ];

  @override
  void dispose() {
    catalog.dispose();
    super.dispose();
  }
}
