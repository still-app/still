import 'package:material_ui/material_ui.dart';

import '../services/plugin_ui_service.dart';
import '../theme/still_components.dart';
import 'plugin_ui_page.dart';

/// Contributions participate in their host's scroll and layout. An empty or
/// disabled region occupies no space and introduces no overlay/hit-test layer.
class PluginUiRegion extends StatelessWidget {
  const PluginUiRegion({
    super.key,
    required this.service,
    required this.region,
  });
  final PluginUiService service;
  final String region;

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: service,
    builder: (context, _) => Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final route
            in service
                .regionEntries(region)
                .where(
                  (route) => service
                      .entry(route.pluginId)!
                      .page(route.pageId)!
                      .body
                      .visible(service.effectiveConfig(route.pluginId)),
                ))
          Padding(
            key: ValueKey('region-${route.key}'),
            padding: const EdgeInsets.only(top: 12),
            child: StillSurfaceCard(
              padding: EdgeInsets.zero,
              child: PluginUiPage(
                service: service,
                pluginId: route.pluginId,
                pageId: route.pageId,
                embedded: true,
              ),
            ),
          ),
      ],
    ),
  );
}
