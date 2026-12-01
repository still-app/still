import 'package:flutter/foundation.dart';

import '../../platform/wallpaper_platform.dart';
import '../../services/image_processing_service.dart';
import '../../services/source_manager.dart';
import '../wallpaper_session/displays.dart';
import 'editor_catalog.dart';

/// Read-only projection of live dependencies. Editors retain their own draft;
/// a source disappearing or a monitor reconnecting never rewrites saved IDs.
final class AutomationEditorChoices extends ValueNotifier<RuleEditorCatalog> {
  AutomationEditorChoices({
    required this.sources,
    required this.displays,
    required this.processing,
    required this.processingChanges,
    required this.sourcePluginName,
  }) : super(
         RuleEditorCatalog(
           displays: const [],
           sourceNames: const {},
           processingChoices: const [],
           processorNames: const {},
           placements: const {},
         ),
       ) {
    sources.addListener(_refresh);
    displays.addListener(_refresh);
    processingChanges.addListener(_refresh);
    _refresh();
  }
  final SourceManager sources;
  final WallpaperDisplaySource displays;
  final ImageProcessingService processing;
  final Listenable processingChanges;
  final String? Function(String) sourcePluginName;

  void _refresh() {
    final screen = displays.view;
    final names = <String, String>{};
    for (final source in sources.instances) {
      final provider = sourcePluginName(source.pluginId) ?? source.pluginId;
      names[source.id] = source.name == provider
          ? provider
          : '${source.name} · $provider';
    }
    final next = RuleEditorCatalog(
      displays: screen.displays,
      sourceNames: names,
      processingChoices: processing.options,
      processorNames: {
        for (final plugin in processing.plugins) plugin.id: plugin.name,
      },
      placements: {
        for (final placement
            in screen.capabilities?.placements ?? <WallpaperPlacement>{})
          placement.name,
      },
    );
    if (listEquals(value.displays, next.displays) &&
        mapEquals(value.sourceNames, next.sourceNames) &&
        listEquals(value.processingChoices, next.processingChoices) &&
        mapEquals(value.processorNames, next.processorNames) &&
        setEquals(value.placements, next.placements))
      return;
    value = next;
  }

  @override
  void dispose() {
    sources.removeListener(_refresh);
    displays.removeListener(_refresh);
    processingChanges.removeListener(_refresh);
    super.dispose();
  }
}
