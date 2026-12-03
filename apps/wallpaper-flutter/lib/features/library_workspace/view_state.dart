import 'package:material_ui/material_ui.dart' show Color, HSLColor;

import '../../models/wallpaper_asset.dart';
import '../../services/image_exif_reader.dart';
import '../../services/local_library_repository.dart';

enum LibraryView { home, saved, favorites }

enum LibraryWatchHealth { starting, watching, recovering, suspended }

enum LibraryChangeDomain {
  selection,
  catalog,
  favorites,
  diagnostics,
  error,
  persistence,
}

enum WallpaperToneFilter { any, dark, light }

enum WallpaperColorFilter {
  any,
  red,
  orange,
  yellow,
  green,
  cyan,
  blue,
  purple,
  monochrome,
}

enum WallpaperResolutionFilter { any, uhd4k, qhd2k }

class LibraryQuery {
  const LibraryQuery({
    this.search = '',
    this.sourceFilters,
    this.scrollOffset = 0,
    this.landscapeOnly = false,
    this.portraitOnly = false,
    this.fitScreenResolution = false,
    this.toneFilter = WallpaperToneFilter.any,
    this.colorFilter = WallpaperColorFilter.any,
    this.resolutionFilter = WallpaperResolutionFilter.any,
  });
  final String search;

  /// Null selects every available source. The query is the only filter owner.
  final Set<String>? sourceFilters;
  final double scrollOffset;
  final bool landscapeOnly;
  final bool portraitOnly;
  final bool fitScreenResolution;
  final WallpaperToneFilter toneFilter;
  final WallpaperColorFilter colorFilter;
  final WallpaperResolutionFilter resolutionFilter;

  static final Expando<String> _haystackCache = Expando<String>(
    'librarySearchHaystack',
  );

  bool get hasAestheticFilters =>
      landscapeOnly ||
      portraitOnly ||
      fitScreenResolution ||
      toneFilter != WallpaperToneFilter.any ||
      colorFilter != WallpaperColorFilter.any ||
      resolutionFilter != WallpaperResolutionFilter.any;

  bool matches(
    WallpaperAsset asset, {
    int minDisplayWidth = 0,
    int minDisplayHeight = 0,
  }) {
    if (sourceFilters != null && !sourceFilters!.contains(asset.source.name))
      return false;
    if (landscapeOnly &&
        asset.width > 0 &&
        asset.height > 0 &&
        asset.width <= asset.height) {
      return false;
    }
    if (portraitOnly &&
        asset.width > 0 &&
        asset.height > 0 &&
        asset.height <= asset.width) {
      return false;
    }
    if (resolutionFilter == WallpaperResolutionFilter.uhd4k &&
        asset.width > 0 &&
        asset.height > 0 &&
        (asset.width < 3840 && asset.height < 2160)) {
      return false;
    }
    if (resolutionFilter == WallpaperResolutionFilter.qhd2k &&
        asset.width > 0 &&
        asset.height > 0 &&
        (asset.width < 2560 && asset.height < 1440)) {
      return false;
    }
    if (fitScreenResolution && asset.width > 0 && asset.height > 0) {
      final minW = minDisplayWidth > 0 ? (minDisplayWidth * 0.8).round() : 1536;
      final minH = minDisplayHeight > 0
          ? (minDisplayHeight * 0.8).round()
          : 864;
      if (asset.width < minW || asset.height < minH) return false;
    }
    if (toneFilter != WallpaperToneFilter.any) {
      if (asset.palette.isEmpty) return false;
      final luma = _averagePaletteLuminance(asset.palette);
      if (toneFilter == WallpaperToneFilter.dark && luma >= 0.42) return false;
      if (toneFilter == WallpaperToneFilter.light && luma < 0.42) return false;
    }
    if (colorFilter != WallpaperColorFilter.any) {
      if (asset.palette.isEmpty ||
          !_matchesColorFilter(asset.palette, colorFilter)) {
        return false;
      }
    }
    final text = search.trim().toLowerCase();
    if (text.isEmpty) return true;
    final tokens = text.split(RegExp(r'\s+')).where((t) => t.isNotEmpty);
    final baseHaystack = _haystackCache[asset] ??= _buildSearchHaystack(asset);
    final exif = LocalPhotoExif.peekCached(asset.assetPath);
    final String haystack;
    if (exif != null && !exif.isEmpty) {
      haystack = '$baseHaystack ${exif.chips.join(' ').toLowerCase()}';
    } else {
      haystack = baseHaystack;
    }
    for (final token in tokens) {
      if (!haystack.contains(token)) return false;
    }
    return true;
  }

  static String _buildSearchHaystack(WallpaperAsset asset) {
    final buf = StringBuffer()
      ..write(asset.title)
      ..write(' ')
      ..write(asset.author)
      ..write(' ')
      ..write(asset.description ?? '')
      ..write(' ')
      ..write(asset.attributionText ?? '')
      ..write(' ')
      ..write(asset.source.label)
      ..write(' ')
      ..write(asset.source.name)
      ..write(' ')
      ..write(asset.sourceDetail)
      ..write(' ')
      ..write(asset.license)
      ..write(' ')
      ..write(asset.resolution);
    if (asset.tags.isNotEmpty) {
      for (final tag in asset.tags) {
        buf
          ..write(' ')
          ..write(tag);
      }
    }
    if (asset.location case final loc? when loc.isNotEmpty) {
      buf
        ..write(' ')
        ..write(loc);
    }
    if (asset.width >= 3840) buf.write(' 4k uhd');
    if (asset.width >= 2560) buf.write(' 2k qhd');
    if (asset.width > 0 && asset.height > 0) {
      if (asset.height > asset.width) {
        buf.write(' portrait vertical');
      } else {
        buf.write(' landscape horizontal');
        if (asset.width / asset.height >= 2.0) buf.write(' ultrawide');
      }
    }
    final path = asset.assetPath;
    final sep = path.lastIndexOf(RegExp(r'[/\\]'));
    buf
      ..write(' ')
      ..write(sep >= 0 ? path.substring(sep + 1) : path);
    return buf.toString().toLowerCase();
  }

  LibraryQuery withScroll(double value) => copyWith(scrollOffset: value);

  LibraryQuery copyWith({
    String? search,
    Set<String>? sourceFilters,
    bool keepSourceFilters = true,
    double? scrollOffset,
    bool? landscapeOnly,
    bool? portraitOnly,
    bool? fitScreenResolution,
    WallpaperToneFilter? toneFilter,
    WallpaperColorFilter? colorFilter,
    WallpaperResolutionFilter? resolutionFilter,
  }) => LibraryQuery(
    search: search ?? this.search,
    sourceFilters: keepSourceFilters ? this.sourceFilters : sourceFilters,
    scrollOffset: scrollOffset ?? this.scrollOffset,
    landscapeOnly: landscapeOnly ?? this.landscapeOnly,
    portraitOnly: portraitOnly ?? this.portraitOnly,
    fitScreenResolution: fitScreenResolution ?? this.fitScreenResolution,
    toneFilter: toneFilter ?? this.toneFilter,
    colorFilter: colorFilter ?? this.colorFilter,
    resolutionFilter: resolutionFilter ?? this.resolutionFilter,
  );
}

bool _matchesColorFilter(List<Color> palette, WallpaperColorFilter filter) {
  for (final color in palette.take(3)) {
    final hsl = HSLColor.fromColor(color);
    if (filter == WallpaperColorFilter.monochrome) {
      if (hsl.saturation < 0.14) return true;
      continue;
    }
    if (hsl.saturation < 0.14 || hsl.lightness < 0.08 || hsl.lightness > 0.94) {
      continue;
    }
    final hue = hsl.hue;
    final matched = switch (filter) {
      WallpaperColorFilter.red => hue < 18 || hue >= 340,
      WallpaperColorFilter.orange => hue >= 18 && hue < 45,
      WallpaperColorFilter.yellow => hue >= 45 && hue < 75,
      WallpaperColorFilter.green => hue >= 75 && hue < 160,
      WallpaperColorFilter.cyan => hue >= 160 && hue < 200,
      WallpaperColorFilter.blue => hue >= 200 && hue < 260,
      WallpaperColorFilter.purple => hue >= 260 && hue < 340,
      WallpaperColorFilter.monochrome || WallpaperColorFilter.any => false,
    };
    if (matched) return true;
  }
  return false;
}

double _averagePaletteLuminance(List<Color> palette) {
  var total = 0.0;
  for (final color in palette) {
    total += color.computeLuminance();
  }
  return total / palette.length;
}

class LibrarySavedState {
  const LibrarySavedState({
    this.favoriteIds = const {},
    this.bannedIds = const {},
    this.selectedAssetId,
    this.sourceFilters,
    this.landscapeOnly = false,
    this.fitScreenResolution = false,
    this.toneFilter = WallpaperToneFilter.any,
    this.feedSeed,
    this.seenIds = const [],
    this.homeScrollOffset = 0,
  });
  final Set<String> favoriteIds;
  final Set<String> bannedIds;
  final String? selectedAssetId;
  final Set<String>? sourceFilters;
  final bool landscapeOnly;
  final bool fitScreenResolution;
  final WallpaperToneFilter toneFilter;
  final int? feedSeed;
  final List<String> seenIds;
  final double homeScrollOffset;
}

class LibrarySourceInstanceSummary {
  LibrarySourceInstanceSummary({
    required this.id,
    required this.pluginId,
    required this.name,
    required this.enabled,
    required Map<String, String> failures,
  }) : failures = Map.unmodifiable(failures);
  final String id, pluginId, name;
  final bool enabled;

  /// Folder path or content ID -> failure. Instance identity is never inferred
  /// from an error string and no mutable source manager escapes to the UI.
  final Map<String, String> failures;
}

class LibraryFeedState {
  LibraryFeedState({
    required this.loading,
    required this.busy,
    required this.waitingForWifi,
    required this.waitingForSources,
    required this.hasMore,
    required this.hasUnfetched,
    required this.hasBuffered,
    required this.canRefresh,
    required this.error,
    required this.updateLabel,
    required Iterable<LibrarySourceInstanceSummary> instances,
  }) : instances = List.unmodifiable(instances);
  final bool loading, busy, waitingForWifi, waitingForSources;
  final bool hasMore, hasUnfetched, hasBuffered, canRefresh;
  final String? error, updateLabel;
  final List<LibrarySourceInstanceSummary> instances;
  bool get ended =>
      !loading &&
      !busy &&
      !hasMore &&
      !hasUnfetched &&
      !hasBuffered &&
      !waitingForWifi &&
      !waitingForSources;
}

class LibraryChange {
  LibraryChange({
    required Iterable<LibraryChangeDomain> domains,
    Iterable<String> addedIds = const [],
    Iterable<String> removedIds = const [],
    Map<String, String> identityMigration = const {},
  }) : domains = Set.unmodifiable(domains),
       addedIds = Set.unmodifiable(addedIds),
       removedIds = Set.unmodifiable(removedIds),
       identityMigration = Map.unmodifiable(identityMigration);
  final Set<LibraryChangeDomain> domains;
  final Set<String> addedIds, removedIds;
  final Map<String, String> identityMigration;
}

/// An immutable render snapshot. Wallpaper application and navigation belong
/// to other capabilities and are deliberately absent from this view.
class LibraryViewState {
  LibraryViewState({
    required this.activeView,
    required Map<LibraryView, LibraryQuery> queries,
    required Iterable<WallpaperAsset> assets,
    required Iterable<WallpaperAsset> visible,
    Iterable<WallpaperAsset> earlierVisible = const [],
    required this.selected,
    required Iterable<WallpaperSource> sourceCatalog,
    required this.busy,
    required this.error,
    required this.watchHealth,
    required this.watchError,
    required this.scanReport,
    required this.importReport,
    required this.feed,
    required this.importing,
    this.bannedCount = 0,
    this.playing = false,
    this.scrollRequestVersion = 0,
    this.tileSize = 'comfortable',
    int? totalMatchCount,
  }) : queries = Map.unmodifiable(queries),
       assets = List.unmodifiable(assets),
       visible = List.unmodifiable(visible),
       earlierVisible = List.unmodifiable(earlierVisible),
       sourceCatalog = List.unmodifiable(sourceCatalog),
       totalMatchCount = totalMatchCount ?? visible.length;

  LibraryViewState._({
    required this.activeView,
    required this.queries,
    required this.assets,
    required this.visible,
    required this.earlierVisible,
    required this.selected,
    required this.sourceCatalog,
    required this.busy,
    required this.error,
    required this.watchHealth,
    required this.watchError,
    required this.scanReport,
    required this.importReport,
    required this.feed,
    required this.importing,
    required this.bannedCount,
    required this.playing,
    required this.scrollRequestVersion,
    required this.tileSize,
    required this.totalMatchCount,
  });

  LibraryViewState withQueries(Map<LibraryView, LibraryQuery> nextQueries) =>
      LibraryViewState._(
        activeView: activeView,
        queries: Map.unmodifiable(nextQueries),
        assets: assets,
        visible: visible,
        earlierVisible: earlierVisible,
        selected: selected,
        sourceCatalog: sourceCatalog,
        busy: busy,
        error: error,
        watchHealth: watchHealth,
        watchError: watchError,
        scanReport: scanReport,
        importReport: importReport,
        feed: feed,
        importing: importing,
        bannedCount: bannedCount,
        playing: playing,
        scrollRequestVersion: scrollRequestVersion,
        tileSize: tileSize,
        totalMatchCount: totalMatchCount,
      );
  final LibraryView activeView;
  final Map<LibraryView, LibraryQuery> queries;
  LibraryQuery get query => queries[activeView]!;
  final List<WallpaperAsset> assets, visible, earlierVisible;
  final WallpaperAsset? selected;
  final List<WallpaperSource> sourceCatalog;
  final bool busy;
  final String? error;
  final LibraryWatchHealth watchHealth;
  final String? watchError;
  final LocalLibraryScanReport? scanReport;
  final LocalLibraryImportReport? importReport;
  final LibraryFeedState feed;
  final bool importing;
  final int bannedCount;
  final bool playing;
  final int scrollRequestVersion;
  final String tileSize;
  final int totalMatchCount;
  int get selectedIndex => selected == null
      ? -1
      : visible.indexWhere((asset) => asset.id == selected!.id);
  bool get feedLoading => feed.loading;
  bool get hasBuffered => feed.hasBuffered;
  bool get waitingForSources => feed.waitingForSources;
  bool get waitingForWifi => feed.waitingForWifi;
  String? get sourceError => feed.error;
}
