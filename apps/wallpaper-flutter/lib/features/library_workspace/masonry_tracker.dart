import 'package:flutter/foundation.dart';

import '../../models/wallpaper_asset.dart';
import 'view_state.dart';

/// Tracks masonry-level changes independently from tile selection so clicking
/// a wallpaper never forces the masonry sliver to rebuild every mounted tile.
final class LibraryMasonryTracker {
  final ValueNotifier<int> revision = ValueNotifier(0);
  final ValueNotifier<int> scrollRequest = ValueNotifier(0);
  final ValueNotifier<LibraryFeedState?> feedState = ValueNotifier(null);
  final Map<LibraryView, double> scrollOffsets = {};
  final Map<String, ValueNotifier<bool>> selection = {};

  String? _previousSelectedId;
  List<WallpaperAsset> _lastVisible = const [];
  List<WallpaperAsset> _lastEarlierVisible = const [];
  String _lastTileSize = 'comfortable';
  LibraryView _lastView = LibraryView.home;
  bool _lastPlaying = false;
  bool _lastFeedBusy = false;
  bool _lastFeedLoading = false;
  bool _lastWifiWait = false;
  bool _lastBootstrapping = false;
  String? _lastUpdateLabel;
  String? _lastFeedError;
  bool _lastFeedEnded = false;
  int _lastFailureCount = 0;

  ValueListenable<bool> selectionFor(String id, String? currentSelectedId) =>
      selection.putIfAbsent(id, () => ValueNotifier(currentSelectedId == id));

  double scrollOffsetFor(LibraryView view) => scrollOffsets[view] ?? 0;

  void restoreHomeScrollOffset(double value) {
    if (!value.isFinite) return;
    scrollOffsets[LibraryView.home] = value;
  }

  void recordScrollOffset(LibraryView view, double value) {
    if (!value.isFinite ||
        (view != LibraryView.home && value < 0) ||
        scrollOffsets[view] == value) {
      return;
    }
    scrollOffsets[view] = value;
  }

  void bumpScrollRequest(int version) => scrollRequest.value = version;

  void update({
    required Set<LibraryChangeDomain> domains,
    required LibraryView activeView,
    required List<WallpaperAsset> visible,
    List<WallpaperAsset> earlierVisible = const [],
    required String? selectedId,
    required bool playing,
    required LibraryFeedState feed,
    String tileSize = 'comfortable',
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
    if (selection.length > visible.length + 64) {
      final keepIds = <String>{
        if (selectedId != null) selectedId,
        for (final asset in visible) asset.id,
      };
      selection.removeWhere((id, notifier) {
        if (keepIds.contains(id)) return false;
        notifier.dispose();
        return true;
      });
    }
    final failureCount = feed.instances.fold<int>(
      0,
      (sum, item) => sum + item.failures.length,
    );
    final feedChanged =
        feedState.value == null ||
        feed.busy != _lastFeedBusy ||
        feed.loading != _lastFeedLoading ||
        feed.waitingForWifi != _lastWifiWait ||
        feed.updateLabel != _lastUpdateLabel ||
        feed.error != _lastFeedError ||
        feed.ended != _lastFeedEnded ||
        failureCount != _lastFailureCount;
    if (feedChanged) {
      feedState.value = feed;
    }
    final emptyFeedStateChanged =
        visible.isEmpty &&
        (feed.busy != _lastFeedBusy ||
            feed.loading != _lastFeedLoading ||
            feed.waitingForWifi != _lastWifiWait);
    final changed =
        activeView != _lastView ||
        playing != _lastPlaying ||
        bootstrapping != _lastBootstrapping ||
        tileSize != _lastTileSize ||
        emptyFeedStateChanged ||
        domains.contains(LibraryChangeDomain.catalog) ||
        domains.contains(LibraryChangeDomain.favorites) ||
        !listEquals(visible, _lastVisible) ||
        !listEquals(earlierVisible, _lastEarlierVisible);
    _lastFeedBusy = feed.busy;
    _lastFeedLoading = feed.loading;
    _lastWifiWait = feed.waitingForWifi;
    _lastUpdateLabel = feed.updateLabel;
    _lastFeedError = feed.error;
    _lastFeedEnded = feed.ended;
    _lastFailureCount = failureCount;
    if (changed) {
      _lastVisible = visible;
      _lastEarlierVisible = earlierVisible;
      _lastTileSize = tileSize;
      _lastView = activeView;
      _lastPlaying = playing;
      _lastBootstrapping = bootstrapping;
      revision.value++;
    }
  }

  void dispose() {
    revision.dispose();
    scrollRequest.dispose();
    feedState.dispose();
    for (final notifier in selection.values) {
      notifier.dispose();
    }
    selection.clear();
  }
}
