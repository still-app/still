import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';

/// Resolves the masonry column count for [width] and user-selected [tileSize].
int masonryColumnsForExtent(double width, String tileSize) {
  return switch (tileSize) {
    'large' =>
      width >= 2400
          ? 4
          : width >= 1600
          ? 3
          : width >= 900
          ? 2
          : 1,
    'compact' =>
      width >= 2560
          ? 6
          : width >= 1920
          ? 5
          : width >= 1280
          ? 4
          : width >= 760
          ? 3
          : 2,
    _ =>
      width >= 2400
          ? 5
          : width >= 1600
          ? 4
          : width >= 900
          ? 3
          : 2,
  };
}

/// Deterministic aspect-ratio-driven masonry geometry for Flutter's native
/// [SliverGrid].
///
/// Every tile's exact top, height, column, and cumulative extent are derived
/// purely from [aspectRatios], [crossAxisCount], and [crossAxisExtent], so
/// rebuilding, jumping to an arbitrary saved offset, switching tabs, or
/// refreshing the catalog never loses layout coordinates or resets scroll to 0.
final class SliverAspectMasonryGridLayout extends SliverGridLayout {
  SliverAspectMasonryGridLayout({
    required this.crossAxisCount,
    required this.crossAxisExtent,
    required List<double> aspectRatios,
    required this.reverseCrossAxis,
    this.mainAxisSpacing = 0.0,
    this.crossAxisSpacing = 0.0,
  }) : _count = aspectRatios.length,
       _tileWidth = crossAxisCount > 0
           ? math.max(
               0.0,
               (crossAxisExtent - crossAxisSpacing * (crossAxisCount - 1)) /
                   crossAxisCount,
             )
           : 0.0,
       _tops = Float64List(aspectRatios.length),
       _heights = Float64List(aspectRatios.length),
       _bottoms = Float64List(aspectRatios.length),
       _prefixMaxBottoms = Float64List(aspectRatios.length),
       _columns = Int32List(aspectRatios.length) {
    if (_count == 0 || crossAxisCount <= 0) {
      _totalExtent = 0.0;
      return;
    }
    final columnBottoms = Float64List(crossAxisCount);
    final columnCounts = Int32List(crossAxisCount);
    var runningMax = 0.0;

    for (var i = 0; i < _count; i++) {
      var col = 0;
      var minBottom = columnBottoms[0];
      for (var c = 1; c < crossAxisCount; c++) {
        final candidate = columnBottoms[c];
        if (candidate < minBottom) {
          minBottom = candidate;
          col = c;
        }
      }
      final rawRatio = aspectRatios[i];
      final ratio = rawRatio.isFinite && rawRatio > 0.05 ? rawRatio : 1.4;
      final top = columnCounts[col] == 0 ? 0.0 : minBottom + mainAxisSpacing;
      final height = _tileWidth / ratio;
      final bottom = top + height;

      _tops[i] = top;
      _heights[i] = height;
      _bottoms[i] = bottom;
      _columns[i] = col;
      columnBottoms[col] = bottom;
      columnCounts[col]++;

      if (bottom > runningMax) {
        runningMax = bottom;
      }
      _prefixMaxBottoms[i] = runningMax;
    }

    _totalExtent = runningMax;
  }

  final int crossAxisCount;
  final double crossAxisExtent;
  final bool reverseCrossAxis;
  final double mainAxisSpacing;
  final double crossAxisSpacing;

  final int _count;
  final double _tileWidth;
  final Float64List _tops;
  final Float64List _heights;
  final Float64List _bottoms;
  final Float64List _prefixMaxBottoms;
  final Int32List _columns;
  late final double _totalExtent;

  double get _stride => _tileWidth + crossAxisSpacing;

  /// Total scrollable main-axis extent of all items in this layout.
  double get totalScrollExtent => _totalExtent;

  /// Top scroll offset of the tile at [index].
  double scrollOffsetForIndex(int index) {
    if (_count == 0) return 0.0;
    if (index <= 0) return _tops[0];
    if (index >= _count) return _totalExtent;
    return _tops[index];
  }

  /// Bottom scroll offset of the tile at [index].
  double tileBottomForIndex(int index) {
    if (_count == 0) return 0.0;
    if (index < 0) return 0.0;
    if (index >= _count) return _totalExtent;
    return _bottoms[index];
  }

  @override
  int getMinChildIndexForScrollOffset(double scrollOffset) {
    if (_count == 0 || scrollOffset <= 0.0) return 0;
    if (scrollOffset >= _totalExtent) return _count;

    // Smallest index i where _prefixMaxBottoms[i] > scrollOffset.
    var lo = 0;
    var hi = _count - 1;
    while (lo < hi) {
      final mid = lo + ((hi - lo) >> 1);
      if (_prefixMaxBottoms[mid] > scrollOffset) {
        hi = mid;
      } else {
        lo = mid + 1;
      }
    }
    return lo;
  }

  @override
  int getMaxChildIndexForScrollOffset(double scrollOffset) {
    if (_count == 0) return 0;
    if (scrollOffset >= _totalExtent) return _count - 1;

    final minIndex = getMinChildIndexForScrollOffset(scrollOffset)
        .clamp(0, _count - 1);

    // Largest index i where _tops[i] <= scrollOffset (_tops is non-decreasing).
    var lo = 0;
    var hi = _count - 1;
    var ans = 0;
    while (lo <= hi) {
      final mid = lo + ((hi - lo) >> 1);
      if (_tops[mid] <= scrollOffset) {
        ans = mid;
        lo = mid + 1;
      } else {
        hi = mid - 1;
      }
    }
    return math.max(ans, minIndex);
  }

  @override
  SliverGridGeometry getGeometryForChildIndex(int index) {
    if (_count == 0 || index < 0 || index >= _count) {
      return SliverGridGeometry(
        scrollOffset: _totalExtent,
        crossAxisOffset: 0.0,
        mainAxisExtent: 0.0,
        crossAxisExtent: _tileWidth,
      );
    }
    final column = reverseCrossAxis
        ? (crossAxisCount - 1 - _columns[index])
        : _columns[index];
    return SliverGridGeometry(
      scrollOffset: _tops[index],
      crossAxisOffset: column * _stride,
      mainAxisExtent: _heights[index],
      crossAxisExtent: _tileWidth,
    );
  }

  @override
  double computeMaxScrollOffset(int childCount) {
    if (childCount <= 0 || _count == 0) return 0.0;
    if (childCount >= _count) return _totalExtent;
    return _prefixMaxBottoms[childCount - 1];
  }
}

/// [SliverGridDelegate] for variable-aspect-ratio wallpaper masonry grids.
final class SliverAspectMasonryGridDelegate extends SliverGridDelegate {
  SliverAspectMasonryGridDelegate({
    required this.aspectRatios,
    required this.tileSize,
    this.mainAxisSpacing = 0.0,
    this.crossAxisSpacing = 0.0,
  });

  final List<double> aspectRatios;
  final String tileSize;
  final double mainAxisSpacing;
  final double crossAxisSpacing;

  double? _cachedCrossAxisExtent;
  bool? _cachedReversed;
  SliverAspectMasonryGridLayout? _cachedLayout;

  @override
  SliverAspectMasonryGridLayout getLayout(SliverConstraints constraints) {
    final reversed = axisDirectionIsReversed(constraints.crossAxisDirection);
    final cached = _cachedLayout;
    if (cached != null &&
        _cachedCrossAxisExtent == constraints.crossAxisExtent &&
        _cachedReversed == reversed) {
      return cached;
    }
    final columns = masonryColumnsForExtent(
      constraints.crossAxisExtent,
      tileSize,
    );
    final layout = SliverAspectMasonryGridLayout(
      crossAxisCount: columns,
      crossAxisExtent: constraints.crossAxisExtent,
      aspectRatios: aspectRatios,
      reverseCrossAxis: reversed,
      mainAxisSpacing: mainAxisSpacing,
      crossAxisSpacing: crossAxisSpacing,
    );
    _cachedCrossAxisExtent = constraints.crossAxisExtent;
    _cachedReversed = reversed;
    _cachedLayout = layout;
    return layout;
  }

  @override
  bool shouldRelayout(covariant SliverAspectMasonryGridDelegate oldDelegate) {
    return tileSize != oldDelegate.tileSize ||
        mainAxisSpacing != oldDelegate.mainAxisSpacing ||
        crossAxisSpacing != oldDelegate.crossAxisSpacing ||
        !listEquals(aspectRatios, oldDelegate.aspectRatios);
  }
}
