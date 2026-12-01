import 'package:flutter/foundation.dart';

import '../../models/image_processor.dart';
import '../../platform/wallpaper_platform.dart';

/// Choices for an editor, not a second copy of its saved configuration. Missing
/// saved IDs remain part of the draft even when absent from these choices.
@immutable
class RuleEditorCatalog {
  RuleEditorCatalog({
    required Iterable<DisplayDescriptor> displays,
    required Map<String, String> sourceNames,
    required Iterable<ImageProcessingChoice> processingChoices,
    required Map<String, String> processorNames,
    required Set<String> placements,
  }) : displays = List.unmodifiable(displays),
       sourceNames = Map.unmodifiable(sourceNames),
       processingChoices = List.unmodifiable(processingChoices),
       processorNames = Map.unmodifiable(processorNames),
       placements = Set.unmodifiable(placements);
  final List<DisplayDescriptor> displays;
  final Map<String, String> sourceNames, processorNames;
  final List<ImageProcessingChoice> processingChoices;
  final Set<String> placements;
}
