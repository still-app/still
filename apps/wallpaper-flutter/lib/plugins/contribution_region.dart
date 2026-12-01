import 'package:material_ui/material_ui.dart';

import 'plugin_contributions.dart';

/// A content-flow region consumes the same catalog as navigation. The provider
/// owns visibility and action sessions; empty regions have no layout footprint.
class PluginContentRegion extends StatelessWidget {
  const PluginContentRegion({
    super.key,
    required this.contributions,
    required this.name,
  });
  final PluginContributions contributions;
  final String name;
  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: contributions,
    builder: (context, _) => Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final entry in contributions.region(name))
          Padding(
            key: ValueKey('region-${entry.route.key}'),
            padding: const EdgeInsets.only(top: 12),
            child: Card(margin: EdgeInsets.zero, child: entry.body(context)),
          ),
      ],
    ),
  );
}
