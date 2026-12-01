import 'package:material_ui/material_ui.dart';

import '../plugins/plugin_contributions.dart';
import '../state/still_app_state.dart';
import 'plugin_ui_page.dart';

class StillSectionBody extends StatelessWidget {
  const StillSectionBody({
    required this.state,
    required this.contributions,
    super.key,
  });
  final StillAppState state;
  final PluginContributions contributions;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([
      state.pluginPageListenable,
      state.sectionListenable,
      contributions,
    ]),
    builder: (context, _) {
      final route = state.activePluginPage;
      if (route == null) return const SizedBox.shrink();
      final page = contributions.page(route.key);
      if (page == null) return const SizedBox.shrink();
      final ownerTabs = contributions.pages
          .where(
            (entry) =>
                entry.route.pluginId == route.pluginId &&
                entry.route.placement == 'tab',
          )
          .toList();
      // Navigation destinations are independent pages. Only an explicit tab
      // declaration adds an owner-local tab strip.
      final tabs = ownerTabs.isEmpty
          ? const <PluginPageContribution>[]
          : [
              ...contributions.pages.where(
                (entry) =>
                    entry.route.pluginId == route.pluginId &&
                    entry.route.placement == 'navigation',
              ),
              ...ownerTabs,
            ];
      return Column(
        children: [
          if (tabs.isNotEmpty)
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                children: [
                  for (final tab in tabs)
                    TextButton.icon(
                      key: ValueKey(tab.route.key),
                      onPressed: () => state.selectPluginPage(tab.route),
                      icon: Icon(pluginUiIcon(tab.route.icon)),
                      label: Text(
                        tab.route.label(
                          Localizations.localeOf(context).toLanguageTag(),
                        ),
                        style: tab.route.key == route.key
                            ? const TextStyle(fontWeight: FontWeight.bold)
                            : null,
                      ),
                    ),
                ],
              ),
            ),
          Expanded(
            child: KeyedSubtree(
              key: ValueKey('surface:${route.key}'),
              child: page.body(context),
            ),
          ),
        ],
      );
    },
  );
}
