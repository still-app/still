import 'package:flutter/foundation.dart';

import '../../models/wallpaper_asset.dart';
import 'view_state.dart';

typedef AmbientBackdropRecord = ({String id, String path});
typedef PlaybackStripRecord = ({int index, int total, bool playing});
typedef DockGeometryRecord = ({bool hasSelection, bool wideProse});
typedef LibraryStatusRecord = ({
  int visibleCount,
  int selectedIndex,
  bool playing,
  bool busy,
});

/// Fine-grained equality-guarded value slices derived from [LibraryViewState].
/// Every slice notifies only when its own projected tuple actually changes,
/// preventing root shell, backdrop, status bar, and Dock subtrees from
/// rebuilding on unrelated library updates.
final class LibraryDockSlices {
  final ValueNotifier<WallpaperAsset?> selectedAsset = ValueNotifier(null);
  final ValueNotifier<String?> selectedId = ValueNotifier(null);
  final ValueNotifier<bool> selectedFavorite = ValueNotifier(false);
  final ValueNotifier<PlaybackStripRecord> playbackStrip = ValueNotifier((
    index: -1,
    total: 0,
    playing: false,
  ));
  final ValueNotifier<DockGeometryRecord> dockGeometry = ValueNotifier((
    hasSelection: false,
    wideProse: false,
  ));
  final ValueNotifier<AmbientBackdropRecord?> ambientAsset = ValueNotifier(
    null,
  );
  final ValueNotifier<LibraryStatusRecord> statusSummary = ValueNotifier((
    visibleCount: 0,
    selectedIndex: -1,
    playing: false,
    busy: false,
  ));
  final ValueNotifier<bool> searchOpen = ValueNotifier(false);

  void update(LibraryViewState view, {WallpaperAsset? activeDesktop}) {
    final selected = view.selected;
    if (!_sameAssetContent(selectedAsset.value, selected)) {
      selectedAsset.value = selected;
    }
    selectedId.value = selected?.id;
    selectedFavorite.value = selected?.favorite ?? false;

    final idx = view.selectedIndex;
    final total = view.visible.length;
    playbackStrip.value = (index: idx, total: total, playing: view.playing);

    final proseLen = selected?.description?.trim().length ?? 0;
    dockGeometry.value = (
      hasSelection: selected != null,
      wideProse: proseLen > 200,
    );

    final ambient = selected ?? activeDesktop ?? view.visible.firstOrNull;
    final ambientPath = ambient?.thumbnailPath ?? ambient?.assetPath;
    ambientAsset.value = ambient == null || ambientPath == null
        ? null
        : (id: ambient.id, path: ambientPath);

    statusSummary.value = (
      visibleCount: total,
      selectedIndex: view.playing ? idx : -1,
      playing: view.playing,
      busy: view.busy || view.feed.busy,
    );
  }

  static bool _sameAssetContent(WallpaperAsset? a, WallpaperAsset? b) {
    if (identical(a, b)) return true;
    if (a == null || b == null) return false;
    return a.id == b.id &&
        a.title == b.title &&
        a.assetPath == b.assetPath &&
        a.author == b.author &&
        a.description == b.description &&
        a.attributionText == b.attributionText &&
        a.license == b.license &&
        a.sourceUri == b.sourceUri &&
        a.favorite == b.favorite &&
        a.width == b.width &&
        a.height == b.height &&
        a.fileSize == b.fileSize &&
        a.location == b.location &&
        a.isPreview == b.isPreview &&
        listEquals(a.tags, b.tags) &&
        listEquals(a.palette, b.palette);
  }

  void dispose() {
    selectedAsset.dispose();
    selectedId.dispose();
    selectedFavorite.dispose();
    playbackStrip.dispose();
    dockGeometry.dispose();
    ambientAsset.dispose();
    statusSummary.dispose();
    searchOpen.dispose();
  }
}
