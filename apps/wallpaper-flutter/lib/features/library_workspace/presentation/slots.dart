import 'package:flutter/widgets.dart';

import '../../../models/wallpaper_asset.dart';

typedef LibraryStoryBodyBuilder = Widget Function(
  BuildContext context,
  WallpaperAsset asset,
  Widget originalFallback,
);
typedef LibrarySourceBadgeBuilder = Widget Function(
  BuildContext context,
  WallpaperAsset asset,
);

/// Optional presentation contributions. Core reading remains complete when no
/// provider is enabled; there are no plugin IDs or service lookups in the dock.
@immutable
class LibraryPresentationSlots {
  const LibraryPresentationSlots({
    this.toolbarActions = const [],
    this.storyBody,
    this.sourceBadge,
  });
  final List<WidgetBuilder> toolbarActions;
  final LibraryStoryBodyBuilder? storyBody;

  /// Complete source identity and navigation entry; the dock does not wrap it
  /// in an additional link or repeat its affordance.
  final LibrarySourceBadgeBuilder? sourceBadge;
}
