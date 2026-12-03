import 'dart:async';
import 'dart:ui' show ImageFilter, TileMode;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_staggered_grid_view/flutter_staggered_grid_view.dart';
import 'package:material_ui/material_ui.dart';

import '../../../capabilities/image_preview.dart';
import '../../../capabilities/wallpaper_actions.dart';
import '../../../l10n/l10n.dart';
import '../../../models/wallpaper_asset.dart';
import '../../../theme/still_design_system.dart';
import '../../../widgets/glass_surface.dart';
import '../../../widgets/wallpaper_image.dart';
import '../controller.dart';
import '../presentation/slots.dart';
import 'library_toolbar.dart';
import 'tile_guide_frame.dart';
import 'wallpaper_detail_card.dart';

/// One library surface for home, saved images and favorites. The controller
/// owns each query and selection; the widget owns only scroll/layout machinery.
class LibraryWorkspacePage extends StatelessWidget {
  const LibraryWorkspacePage({
    super.key,
    required this.controller,
    required this.actions,
    required this.preview,
    this.slots = const LibraryPresentationSlots(),
  });
  final LibraryWorkspaceController controller;
  final WallpaperActions actions;
  final ImagePreviewCapability preview;
  final LibraryPresentationSlots slots;
  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: controller.masonryListenable,
    builder: (context, _) => _LibrarySurface(
      key: ValueKey(controller.view.activeView),
      controller: controller,
      view: controller.view,
      actions: actions,
      preview: preview,
      slots: slots,
    ),
  );
}

class _LibrarySurface extends StatefulWidget {
  const _LibrarySurface({
    super.key,
    required this.controller,
    required this.view,
    required this.actions,
    required this.preview,
    required this.slots,
  });
  final LibraryWorkspaceController controller;
  final LibraryViewState view;
  final WallpaperActions actions;
  final ImagePreviewCapability preview;
  final LibraryPresentationSlots slots;
  @override
  State<_LibrarySurface> createState() => _LibrarySurfaceState();
}

class _LibrarySurfaceState extends State<_LibrarySurface> {
  late final _scroll = ScrollController(
    initialScrollOffset: widget.controller.scrollOffsetFor(
      widget.view.activeView,
    ),
  );
  final Key _centerKey = const ValueKey('library-home-center');
  final Map<String, GlobalKey> _tileKeys = {};
  final ValueNotifier<bool> _dockControlsOpen = ValueNotifier(false);
  bool _scheduled = false, _resizing = false, _userScrolledUp = false;
  late double _lastScrollOffset = widget.controller.scrollOffsetFor(
    widget.view.activeView,
  );
  Size? _viewport;
  @override
  void initState() {
    super.initState();
    _scroll.addListener(_scrolled);
    widget.controller.scrollRequestListenable.addListener(_revealSelected);
    _scheduleLoad();
  }

  @override
  void didUpdateWidget(_LibrarySurface oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller.scrollRequestListenable.removeListener(
        _revealSelected,
      );
      widget.controller.scrollRequestListenable.addListener(_revealSelected);
    }
    if (oldWidget.view.activeView != widget.view.activeView) {
      _dockControlsOpen.value = false;
    }
    if (_tileKeys.length > widget.view.visible.length + 64) {
      final keepIds = {for (final asset in widget.view.visible) asset.id};
      _tileKeys.removeWhere((id, _) => !keepIds.contains(id));
    }
  }

  void _revealSelected() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final view = widget.controller.view;
      final selected = view.selected;
      if (selected == null) return;
      final duration = MediaQuery.disableAnimationsOf(context)
          ? Duration.zero
          : const Duration(milliseconds: 280);
      final targetContext = _tileKeys[selected.id]?.currentContext;
      if (targetContext != null) {
        unawaited(
          Scrollable.ensureVisible(
            targetContext,
            alignment: 0.22,
            duration: duration,
            curve: Curves.easeOutCubic,
          ),
        );
        return;
      }
      if (!_scroll.hasClients) return;
      final index = view.selectedIndex;
      final total = view.visible.length;
      if (index < 0 || total <= 1) return;
      final maxExtent = _scroll.position.maxScrollExtent;
      if (maxExtent <= 0) return;
      final estimated = (index / (total - 1) * maxExtent).clamp(0.0, maxExtent);
      if (duration == Duration.zero) {
        _scroll.jumpTo(estimated);
      } else {
        unawaited(
          _scroll
              .animateTo(
                estimated,
                duration: duration,
                curve: Curves.easeOutCubic,
              )
              .then((_) {
                if (!mounted) return;
                final mountedContext = _tileKeys[selected.id]?.currentContext;
                if (mountedContext != null) {
                  unawaited(
                    Scrollable.ensureVisible(
                      mountedContext,
                      alignment: 0.22,
                      duration: const Duration(milliseconds: 180),
                      curve: Curves.easeOutCubic,
                    ),
                  );
                }
              }),
        );
      }
    });
  }

  GlobalKey _keyForTile(String id) =>
      _tileKeys.putIfAbsent(id, () => GlobalKey(debugLabel: 'tile-$id'));

  @override
  void dispose() {
    widget.controller.scrollRequestListenable.removeListener(_revealSelected);
    _dockControlsOpen.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _scrolled() {
    final isHome = widget.view.activeView == LibraryView.home;
    final offset = _scroll.offset;
    if (isHome && (offset < _lastScrollOffset - 4 || offset < 0)) {
      _userScrolledUp = true;
    }
    _lastScrollOffset = offset;
    widget.controller.setScrollOffset(
      isHome ? offset : offset.clamp(0, double.infinity),
      view: widget.view.activeView,
    );
    _scheduleLoad();
  }

  void _scheduleLoad() {
    if (_scheduled || !mounted || widget.view.activeView != LibraryView.home) {
      return;
    }
    _scheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _scheduled = false;
      if (!mounted || widget.view.activeView != LibraryView.home) return;
      final nearEnd =
          _scroll.hasClients &&
          _scroll.position.extentAfter <
              _scroll.position.viewportDimension * 2.0;
      final nearStart =
          _userScrolledUp &&
          _scroll.hasClients &&
          _scroll.position.extentBefore <
              _scroll.position.viewportDimension * 1.5;
      if (nearStart) {
        unawaited(widget.controller.loadEarlier());
      }
      unawaited(widget.controller.ensureMore(nearEnd: nearEnd));
    });
  }

  @override
  Widget build(BuildContext context) {
    _scheduleLoad();
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.keyF, control: true): () =>
            widget.controller.setSearchOpen(true),
        const SingleActivator(LogicalKeyboardKey.keyF, meta: true): () =>
            widget.controller.setSearchOpen(true),
      },
      child: LayoutBuilder(
        builder: (context, constraints) {
          final viewport = Size(constraints.maxWidth, constraints.maxHeight);
          if (_viewport != viewport) {
            _viewport = viewport;
            _resizing = true;
            WidgetsBinding.instance.addPostFrameCallback(
              (_) => _resizing = false,
            );
          }
          final textScale = MediaQuery.textScalerOf(context).scale(16) / 16;
          return Stack(
            key: ValueKey('page-${widget.view.activeView.name}'),
            children: [
              Positioned.fill(
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    ValueListenableBuilder<AmbientBackdropRecord?>(
                      valueListenable: widget.controller.ambientAssetListenable,
                      builder: (context, ambient, _) {
                        if (ambient == null) return const SizedBox.shrink();
                        return RepaintBoundary(
                          child: ClipRect(
                            child: ImageFiltered(
                              imageFilter: ImageFilter.blur(
                                sigmaX: 18,
                                sigmaY: 18,
                                tileMode: TileMode.clamp,
                              ),
                              child: WallpaperImage(
                                path: ambient.path,
                                cacheWidth: 160,
                                revision: ambient.id,
                                fit: BoxFit.cover,
                              ),
                            ),
                          ),
                        );
                      },
                    ),
                    const RepaintBoundary(
                      child: StillGlassSurface(
                        key: ValueKey('gallery-glass-background'),
                        blurSigma: 0,
                        surfaceColor: Color(0xFF20252A),
                        surfaceOpacity: .62,
                        child: SizedBox.expand(),
                      ),
                    ),
                  ],
                ),
              ),
              Positioned.fill(
                child: Column(
                  children: [
                    ListenableBuilder(
                      listenable: Listenable.merge([
                        widget.controller.searchOpenListenable,
                        widget.controller,
                      ]),
                      builder: (context, _) {
                        final activeView = widget.view.activeView;
                        final isSaved = activeView == LibraryView.saved;
                        final query = widget.controller.view.query;
                        final hasQuery =
                            query.search.trim().isNotEmpty ||
                            query.hasAestheticFilters;
                        if (!isSaved &&
                            !widget.controller.searchOpenListenable.value &&
                            !hasQuery) {
                          return const SizedBox.shrink();
                        }
                        return LibrarySearchStrip(
                          controller: widget.controller,
                          view: activeView,
                          showImport: isSaved,
                          dismissible: !isSaved,
                          autofocus:
                              !isSaved &&
                              widget.controller.searchOpenListenable.value,
                        );
                      },
                    ),
                    Expanded(
                      child: Listener(
                        onPointerSignal: (event) {
                          if (widget.view.activeView == LibraryView.home &&
                              event is PointerScrollEvent &&
                              event.scrollDelta.dy < 0 &&
                              _scroll.hasClients &&
                              _scroll.position.extentBefore <
                                  _scroll.position.viewportDimension) {
                            _userScrolledUp = true;
                            unawaited(widget.controller.loadEarlier());
                          }
                        },
                        child: NotificationListener<OverscrollNotification>(
                          onNotification: (notification) {
                            if (widget.view.activeView == LibraryView.home &&
                                notification.overscroll < 0) {
                              _userScrolledUp = true;
                              unawaited(widget.controller.loadEarlier());
                            }
                            return false;
                          },
                          child: CustomScrollView(
                            controller: _scroll,
                            center: widget.view.activeView == LibraryView.home
                                ? _centerKey
                                : null,
                            scrollCacheExtent: const ScrollCacheExtent.viewport(
                              0.35,
                            ),
                            slivers: [
                              if (widget.view.activeView == LibraryView.home &&
                                  widget
                                      .controller
                                      .view
                                      .earlierVisible
                                      .isNotEmpty)
                                _WallpaperMasonry(
                                  controller: widget.controller,
                                  tileKeyFor: _keyForTile,
                                  wallpapers:
                                      widget.controller.view.earlierVisible,
                                  allowEmptyPlaceholder: false,
                                ),
                              _WallpaperMasonry(
                                key: widget.view.activeView == LibraryView.home
                                    ? _centerKey
                                    : null,
                                controller: widget.controller,
                                tileKeyFor: _keyForTile,
                                wallpapers: widget.controller.view.visible,
                              ),
                              if (widget.view.activeView == LibraryView.home)
                                SliverToBoxAdapter(
                                  child: _LibraryUpdateStatus(
                                    controller: widget.controller,
                                  ),
                                ),
                              SliverToBoxAdapter(
                                child: ListenableBuilder(
                                  listenable: Listenable.merge([
                                    widget.controller.dockGeometryListenable,
                                    _dockControlsOpen,
                                  ]),
                                  builder: (context, _) {
                                    final geo = widget
                                        .controller
                                        .dockGeometryListenable
                                        .value;
                                    final layout =
                                        ImageIslandLayout.fromMetrics(
                                          viewport,
                                          hasSelection: geo.hasSelection,
                                          wideProse: geo.wideProse,
                                          controlsOpen:
                                              geo.hasSelection &&
                                              _dockControlsOpen.value,
                                          textScale: textScale,
                                        );
                                    return SizedBox(height: layout.height + 40);
                                  },
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              PositionedDirectional(
                end: 20,
                bottom: 20,
                child: ListenableBuilder(
                  listenable: Listenable.merge([
                    widget.controller.dockGeometryListenable,
                    _dockControlsOpen,
                  ]),
                  child: WallpaperDetailCard(
                    controller: widget.controller,
                    actions: widget.actions,
                    preview: widget.preview,
                    slots: widget.slots,
                    onControlsChanged: (open) => _dockControlsOpen.value = open,
                  ),
                  builder: (context, dockChild) {
                    final geo = widget.controller.dockGeometryListenable.value;
                    final layout = ImageIslandLayout.fromMetrics(
                      viewport,
                      hasSelection: geo.hasSelection,
                      wideProse: geo.wideProse,
                      controlsOpen: geo.hasSelection && _dockControlsOpen.value,
                      textScale: textScale,
                    );
                    return AnimatedContainer(
                      width: layout.width,
                      height: layout.height,
                      clipBehavior: Clip.hardEdge,
                      decoration: const BoxDecoration(),
                      duration: Duration(
                        milliseconds:
                            _resizing ||
                                widget.controller.bootstrapping ||
                                MediaQuery.disableAnimationsOf(context)
                            ? 0
                            : 360,
                      ),
                      curve: Curves.easeOutCubic,
                      child: OverflowBox(
                        alignment: AlignmentDirectional.bottomEnd,
                        minWidth: layout.width,
                        maxWidth: layout.width,
                        minHeight: layout.height,
                        maxHeight: layout.height,
                        child: dockChild,
                      ),
                    );
                  },
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}

class _LibraryUpdateStatus extends StatelessWidget {
  const _LibraryUpdateStatus({required this.controller});
  final LibraryWorkspaceController controller;
  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<LibraryFeedState?>(
      valueListenable: controller.feedStateListenable,
      builder: (context, feedState, _) {
        final state = feedState ?? controller.view.feed;
        final failures = [
          for (final source in state.instances)
            for (final failure in source.failures.values)
              '${source.name}: $failure',
        ];
        final showLoading = state.busy || state.loading;
        final showEnd =
            state.ended &&
            state.canRefresh &&
            failures.isEmpty &&
            state.error == null;
        if (!showLoading &&
            !state.waitingForWifi &&
            !showEnd &&
            failures.isEmpty &&
            state.error == null) {
          return const SizedBox.shrink();
        }
        return DefaultTextStyle.merge(
          style: const TextStyle(color: Colors.white),
          child: Padding(
            padding: const EdgeInsets.all(20),
            child: Column(
              children: [
                if (showLoading)
                  Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      SizedBox.square(
                        dimension: 16,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: Colors.white.withValues(alpha: 0.72),
                        ),
                      ),
                      if (state.updateLabel case final label?
                          when label.isNotEmpty) ...[
                        const SizedBox(width: 10),
                        Flexible(
                          child: Text(
                            label,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: Colors.white.withValues(alpha: 0.72),
                              fontSize: 12,
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                if (state.waitingForWifi)
                  Text(context.l10n.downloadWaitingForWifi),
                if (showEnd) Text(context.l10n.libraryStreamEnd),
                if (failures.isNotEmpty)
                  ExpansionTile(
                    textColor: Colors.white,
                    collapsedTextColor: Colors.white,
                    iconColor: Colors.white,
                    collapsedIconColor: Colors.white,
                    title: Text(
                      context.l10n.libraryUpdateFailures(failures.length),
                    ),
                    children: [SelectableText(failures.join('\n'))],
                  ),
                if (state.error case final error?) SelectableText(error),
                if (failures.isNotEmpty || state.error != null)
                  TextButton.icon(
                    key: const ValueKey('retry-library-stream'),
                    onPressed: state.busy ? null : controller.retrySources,
                    style: TextButton.styleFrom(
                      foregroundColor: Colors.white,
                      disabledForegroundColor: Colors.white.withValues(
                        alpha: 0.42,
                      ),
                    ),
                    icon: const Icon(Icons.refresh),
                    label: Text(context.l10n.refresh),
                  ),
              ],
            ),
          ),
        );
      },
    );
  }
}

class _WallpaperMasonry extends StatelessWidget {
  const _WallpaperMasonry({
    super.key,
    required this.controller,
    required this.tileKeyFor,
    required this.wallpapers,
    this.allowEmptyPlaceholder = true,
  });

  final LibraryWorkspaceController controller;
  final GlobalKey Function(String id) tileKeyFor;
  final List<WallpaperAsset> wallpapers;
  final bool allowEmptyPlaceholder;

  static int _columnsForExtent(double width, String tileSize) {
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

  @override
  Widget build(BuildContext context) {
    if (wallpapers.isEmpty) {
      if (!allowEmptyPlaceholder) {
        return const SliverToBoxAdapter(child: SizedBox.shrink());
      }
      final isHome = controller.view.activeView == LibraryView.home;
      final search = controller.view.query.search.trim();
      return SliverFillRemaining(
        hasScrollBody: false,
        child: Center(
          child: ListenableBuilder(
            listenable: controller.masonryListenable,
            builder: (context, _) {
              if (isHome &&
                  search.isEmpty &&
                  (controller.view.feed.busy ||
                      controller.view.feed.loading ||
                      controller.bootstrapping)) {
                return SizedBox.square(
                  dimension: 24,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: Colors.white.withValues(alpha: 0.72),
                  ),
                );
              }
              if (search.isNotEmpty) {
                return Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      context.l10n.emptyLibrary,
                      style: const TextStyle(color: Colors.white),
                    ),
                    const SizedBox(height: 8),
                    TextButton(
                      key: const ValueKey('clear-empty-search'),
                      onPressed: () {
                        final current = controller.view;
                        controller.setQuery(
                          current.query.copyWith(search: ''),
                          view: current.activeView,
                        );
                      },
                      style: TextButton.styleFrom(
                        foregroundColor: Colors.white,
                      ),
                      child: Text(context.l10n.cancel),
                    ),
                  ],
                );
              }
              return Text(
                isHome && controller.view.feed.waitingForWifi
                    ? context.l10n.downloadWaitingForWifi
                    : context.l10n.emptyLibrary,
                style: const TextStyle(color: Colors.white),
              );
            },
          ),
        ),
      );
    }
    final totalCount = wallpapers.length;
    final playing = controller.view.playing;
    final tileSize = controller.view.tileSize;
    return SliverLayoutBuilder(
      builder: (context, constraints) {
        final columnCount = _columnsForExtent(
          constraints.crossAxisExtent,
          tileSize,
        );
        final indices = {
          for (var index = 0; index < wallpapers.length; index++)
            'wallpaper-${wallpapers[index].id}': index,
        };
        return SliverMasonryGrid(
          gridDelegate: SliverSimpleGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: columnCount,
          ),
          delegate: SliverChildBuilderDelegate(
            (context, index) {
              final asset = wallpapers[index];
              return _MasonryImage(
                key: ValueKey('wallpaper-${asset.id}'),
                tileKey: tileKeyFor(asset.id),
                asset: asset,
                positionIndex: index + 1,
                totalCount: totalCount,
                playing: playing,
                selectionListenable: controller.selectionFor(asset.id),
                onTap: () => controller.toggleSelection(asset.id),
                onFavorite: () => controller.toggleFavorite(asset.id),
              );
            },
            childCount: wallpapers.length,
            addAutomaticKeepAlives: false,
            findChildIndexCallback: (key) =>
                key is ValueKey<String> ? indices[key.value] : null,
          ),
        );
      },
    );
  }
}

class _MasonryImage extends StatelessWidget {
  const _MasonryImage({
    required this.tileKey,
    required this.asset,
    required this.positionIndex,
    required this.totalCount,
    required this.playing,
    required this.selectionListenable,
    required this.onTap,
    required this.onFavorite,
    super.key,
  });

  final GlobalKey tileKey;
  final WallpaperAsset asset;
  final int positionIndex;
  final int totalCount;
  final bool playing;
  final ValueListenable<bool> selectionListenable;
  final VoidCallback onTap;
  final VoidCallback onFavorite;

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<bool>(
      valueListenable: selectionListenable,
      // The complete image tile is intentionally passed as [child]. A
      // selection change only rebuilds Semantics and the small selection
      // control below; the image provider and image render tree stay mounted.
      child: _MasonryTileSurface(
        tileKey: tileKey,
        asset: asset,
        positionIndex: positionIndex,
        totalCount: totalCount,
        playing: playing,
        selectionListenable: selectionListenable,
        onTap: onTap,
        onFavorite: onFavorite,
      ),
      builder: (context, selected, child) => Semantics(
        button: true,
        selected: selected,
        label: asset.title,
        child: child,
      ),
    );
  }
}

class _MasonryTileSurface extends StatefulWidget {
  const _MasonryTileSurface({
    required this.tileKey,
    required this.asset,
    required this.positionIndex,
    required this.totalCount,
    required this.playing,
    required this.selectionListenable,
    required this.onTap,
    required this.onFavorite,
  });

  final GlobalKey tileKey;
  final WallpaperAsset asset;
  final int positionIndex;
  final int totalCount;
  final bool playing;
  final ValueListenable<bool> selectionListenable;
  final VoidCallback onTap;
  final VoidCallback onFavorite;

  @override
  State<_MasonryTileSurface> createState() => _MasonryTileSurfaceState();
}

class _MasonryTileSurfaceState extends State<_MasonryTileSurface> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final asset = widget.asset;
    return RepaintBoundary(
      child: MouseRegion(
        onEnter: (_) {
          if (!_hovered) setState(() => _hovered = true);
        },
        onExit: (_) {
          if (_hovered) setState(() => _hovered = false);
        },
        child: LayoutBuilder(
          builder: (context, constraints) {
            // Decode for the physical cover area. Fixed-size thumbnails can become
            // undersized on dense displays or when a portrait is cropped to a tile.
            final sourceWidth = asset.width > 0 ? asset.width : 1;
            final sourceHeight = asset.height > 0 ? asset.height : 1;
            final scaleX = constraints.maxWidth / sourceWidth;
            final scaleY =
                constraints.maxWidth / asset.tileAspectRatio / sourceHeight;
            final coverScale =
                (scaleX > scaleY ? scaleX : scaleY) *
                MediaQuery.devicePixelRatioOf(context);
            final maxEdge = sourceWidth > sourceHeight
                ? sourceWidth
                : sourceHeight;
            final thumbScale = maxEdge > 1280 ? 1280 / maxEdge : 1.0;
            final estimatedThumbWidth = (sourceWidth * thumbScale).round();
            // Buckets avoid repeated decodes during the dock's layout animation.
            final maxDecodeWidth = sourceWidth.clamp(256, 1920);
            final decodeWidth =
                (((sourceWidth * coverScale).ceil() + 127) ~/ 128 * 128).clamp(
                  256,
                  maxDecodeWidth,
                );
            final compact =
                constraints.maxHeight < 120 || constraints.maxWidth < 180;
            final edge = compact ? 4.0 : 8.0;
            final buttonSize = compact ? 32.0 : 40.0;
            final iconSize = compact ? 17.0 : 20.0;
            final buttonStyle = IconButton.styleFrom(
              fixedSize: Size.square(buttonSize),
              minimumSize: Size.square(buttonSize),
              maximumSize: Size.square(buttonSize),
              padding: EdgeInsets.zero,
              foregroundColor: Colors.white,
              backgroundColor: Colors.black.withValues(alpha: 0.42),
            );
            final useThumbnail =
                asset.thumbnailPath != null &&
                decodeWidth <= (estimatedThumbWidth * 1.5).round();
            const basePlaceholder = Color(0xFF262C33);
            final placeholderColor = asset.palette.isEmpty
                ? basePlaceholder
                : Color.lerp(basePlaceholder, asset.palette.first, 0.22)!;
            return AspectRatio(
              key: widget.tileKey,
              aspectRatio: asset.tileAspectRatio,
              child: Stack(
                fit: StackFit.expand,
                children: [
                  KeyedSubtree(
                    key: ValueKey('wallpaper-image-layer-${asset.id}'),
                    child: WallpaperImage(
                      key: ValueKey('wallpaper-image-${asset.id}'),
                      path: useThumbnail
                          ? asset.thumbnailPath!
                          : asset.assetPath,
                      fallbackPath: useThumbnail ? asset.assetPath : null,
                      cacheWidth: decodeWidth,
                      revision: asset.id,
                      placeholderColor: placeholderColor,
                      fit: BoxFit.cover,
                    ),
                  ),
                  Material(
                    color: Colors.transparent,
                    child: InkWell(onTap: widget.onTap),
                  ),
                  Positioned.fill(
                    child: IgnorePointer(
                      child: ValueListenableBuilder<bool>(
                        valueListenable: widget.selectionListenable,
                        builder: (context, selected, _) => AnimatedOpacity(
                          duration: StillMotion.duration(
                            context,
                            const Duration(milliseconds: 180),
                          ),
                          curve: StillMotion.curve,
                          opacity: selected ? 1.0 : 0.0,
                          child: selected
                              ? TileGuideFrame(
                                  key: ValueKey('guide-frame-${asset.id}'),
                                  positionIndex: widget.positionIndex,
                                  totalCount: widget.totalCount,
                                  playing: widget.playing,
                                  compact: compact,
                                )
                              : const SizedBox.shrink(),
                        ),
                      ),
                    ),
                  ),
                  Positioned(
                    left: edge,
                    right: edge,
                    bottom: edge,
                    child: ValueListenableBuilder<bool>(
                      valueListenable: widget.selectionListenable,
                      builder: (context, selected, _) => Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          AnimatedSwitcher(
                            duration: StillMotion.duration(
                              context,
                              const Duration(milliseconds: 190),
                            ),
                            reverseDuration: StillMotion.duration(
                              context,
                              const Duration(milliseconds: 130),
                            ),
                            switchInCurve: Curves.easeOutCubic,
                            switchOutCurve: Curves.easeInCubic,
                            transitionBuilder: (child, animation) =>
                                FadeTransition(
                                  opacity: animation,
                                  child: ScaleTransition(
                                    scale: Tween<double>(
                                      begin: 0.88,
                                      end: 1,
                                    ).animate(animation),
                                    child: child,
                                  ),
                                ),
                            child: selected
                                ? IconButton(
                                    key: ValueKey('selected-${asset.id}'),
                                    tooltip: l10n.cancelSelection,
                                    onPressed: widget.onTap,
                                    style: buttonStyle,
                                    icon: Icon(Icons.check, size: iconSize),
                                  )
                                : SizedBox.square(
                                    key: ValueKey(
                                      'selection-placeholder-${asset.id}',
                                    ),
                                    dimension: buttonSize,
                                  ),
                          ),
                          IgnorePointer(
                            ignoring: !(_hovered || selected || asset.favorite),
                            child: AnimatedOpacity(
                              duration: StillMotion.duration(
                                context,
                                const Duration(milliseconds: 150),
                              ),
                              opacity: (_hovered || selected || asset.favorite)
                                  ? 1.0
                                  : 0.0,
                              child: IconButton(
                                key: ValueKey('favorite-${asset.id}'),
                                tooltip: asset.favorite
                                    ? l10n.removeFavorite
                                    : l10n.favorite,
                                onPressed: widget.onFavorite,
                                style: asset.favorite && !_hovered && !selected
                                    ? buttonStyle.copyWith(
                                        backgroundColor:
                                            const WidgetStatePropertyAll(
                                              Color(0x52101418),
                                            ),
                                      )
                                    : buttonStyle,
                                icon: Icon(
                                  asset.favorite
                                      ? Icons.favorite
                                      : Icons.favorite_border,
                                  size: iconSize,
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            );
          },
        ),
      ),
    );
  }
}
