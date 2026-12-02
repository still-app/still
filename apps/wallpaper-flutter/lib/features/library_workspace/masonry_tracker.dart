import 'package:flutter/foundation.dart';

import '../../models/wallpaper_asset.dart';
import 'view_state.dart';

/// Tracks masonry-level changes independently from tile selection so clicking
/// a wallpaper never forces the masonry sliver to rebuild every mounted tile.
final class LibraryMasonryTracker {
  final ValueNotifier<int> revision = ValueNotifier(0);
  final ValueNotifier<int> scrollRequest = ValueNotifier(0);
  final Map<LibraryView, double> scrollOffsets = {};
  final Map<String, ValueNotifier<bool>> selection = {};

  String? _previousSelectedId;
  List<WallpaperAsset> _lastVisible = const [];
  LibraryView _lastView = LibraryView.home;
  bool _lastPlaying = false;
  bool _lastFeedBusy = false;
  bool _lastFeedLoading = false;
  bool _lastWifiWait = false;
  bool _lastBootstrapping = false;

  ValueListenable<bool> selectionFor(String id, String? currentSelectedId) =>
      selection.putIfAbsent(id, () => ValueNotifier(currentSelectedId == id));

  double scrollOffsetFor(LibraryView view) => scrollOffsets[view] ?? 0;

  void recordScrollOffset(LibraryView view, double value) {
    if (!value.isFinite || value < 0 || scrollOffsets[view] == value) return;
    scrollOffsets[view] = value;
  }

  void bumpScrollRequest(int version) => scrollRequest.value = version;

  void update({
    required Set<LibraryChangeDomain> domains,
    required LibraryView activeView,
    required List<WallpaperAsset> visible,
    required String? selectedId,
    required bool playing,
    required LibraryFeedState feed,
    bool bootstrapping = false,
  }) {
    if (_previousSelectedId != selectedId) {
      if (_previousSelectedId case final prev?) {
        selection[prev]?.value = false;
      }
      if (selectedId case final curr?) {
        selection[curr]?.value = true;
      }
      _previousSelectedId = selectedId;
    }
    final changed =
        activeView != _lastView ||
        playing != _lastPlaying ||
        bootstrapping != _lastBootstrapping ||
        feed.busy != _lastFeedBusy ||
        feed.loading != _lastFeedLoading ||
        feed.waitingForWifi != _lastWifiWait ||
        domains.contains(LibraryChangeDomain.catalog) ||
        domains.contains(LibraryChangeDomain.favorites) ||
        !listEquals(visible, _lastVisible);
    if (changed) {
      _lastVisible = visible;
      _lastView = activeView;
      _lastPlaying = playing;
      _lastBootstrapping = bootstrapping;
      _lastFeedBusy = feed.busy;
      _lastFeedLoading = feed.loading;
      _lastWifiWait = feed.waitingForWifi;
      revision.value++;
    }
  }

  void dispose() {
    revision.dispose();
    scrollRequest.dispose();
    for (final notifier in selection.values) {
      notifier.dispose();
    }
    selection.clear();
  }
}
