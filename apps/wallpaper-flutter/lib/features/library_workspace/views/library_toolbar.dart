import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../../l10n/l10n.dart';
import '../../../services/window_control.dart';
import '../../../theme/still_design_system.dart';
import '../../../widgets/glass_surface.dart';
import '../controller.dart';
import '../presentation/slots.dart';

Future<void> _importImages(
  BuildContext context,
  LibraryWorkspaceController controller,
) async {
  final paths = await WindowControl.pickImages();
  if (paths.isEmpty) return;
  final report = await controller.importFiles(paths);
  if (!context.mounted || report == null) return;
  final message = report.hasConflicts
      ? context.l10n.libraryImportConflicts(
          report.imported,
          report.duplicates,
          report.renamed,
          report.rejected,
        )
      : context.l10n.libraryImportComplete(report.imported);
  ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(message)));
}

/// Unified, sharp 90-degree frosted-glass search bar shared across Home,
/// Local Library, and Favorites. Always visible on Local Library; quietly
/// collapsible on Home & Favorites so the gallery stays edge-to-edge pure.
class LibrarySearchStrip extends StatefulWidget {
  const LibrarySearchStrip({
    super.key,
    required this.controller,
    required this.view,
    this.showImport = false,
    this.dismissible = false,
    this.autofocus = false,
  });

  final LibraryWorkspaceController controller;
  final LibraryView view;
  final bool showImport;
  final bool dismissible;
  final bool autofocus;

  @override
  State<LibrarySearchStrip> createState() => _LibrarySearchStripState();
}

class _LibrarySearchStripState extends State<LibrarySearchStrip> {
  late final TextEditingController _search = TextEditingController(
    text: widget.controller.view.queries[widget.view]?.search ?? '',
  );
  final FocusNode _focus = FocusNode();
  Timer? _debounce;

  @override
  void initState() {
    super.initState();
    if (widget.autofocus) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _focus.requestFocus();
      });
    }
  }

  @override
  void didUpdateWidget(LibrarySearchStrip oldWidget) {
    super.didUpdateWidget(oldWidget);
    final text = widget.controller.view.queries[widget.view]?.search ?? '';
    if (_search.text != text && !_debounceActive) {
      _search.value = TextEditingValue(
        text: text,
        selection: TextSelection.collapsed(offset: text.length),
      );
    }
    if (!oldWidget.autofocus && widget.autofocus) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _focus.requestFocus();
      });
    }
  }

  bool get _debounceActive => _debounce?.isActive ?? false;

  @override
  void dispose() {
    _debounce?.cancel();
    _focus.dispose();
    _search.dispose();
    super.dispose();
  }

  void _updateQuery(String value, {bool immediate = false}) {
    _debounce?.cancel();
    void apply() {
      if (!mounted) return;
      final current = widget.controller.view;
      final query = current.queries[widget.view] ?? const LibraryQuery();
      if (query.search == value) return;
      widget.controller.setQuery(
        query.copyWith(search: value),
        view: widget.view,
      );
    }

    if (immediate || value.trim().isEmpty) {
      apply();
    } else {
      _debounce = Timer(const Duration(milliseconds: 150), apply);
    }
  }

  void _clearOrDismiss() {
    _debounce?.cancel();
    final query =
        widget.controller.view.queries[widget.view] ?? const LibraryQuery();
    if (_search.text.isNotEmpty) {
      _search.clear();
      _updateQuery('', immediate: true);
    } else if (query.hasAestheticFilters) {
      _clearFilters();
    } else if (widget.dismissible) {
      widget.controller.setSearchOpen(false);
    }
  }

  void _clearFilters() {
    final current = widget.controller.view;
    final query = current.queries[widget.view] ?? const LibraryQuery();
    widget.controller.setQuery(
      query.copyWith(
        landscapeOnly: false,
        portraitOnly: false,
        fitScreenResolution: false,
        toneFilter: WallpaperToneFilter.any,
        colorFilter: WallpaperColorFilter.any,
        resolutionFilter: WallpaperResolutionFilter.any,
      ),
      view: widget.view,
    );
  }

  void _triggerOnlineSearch() {
    final value = _search.text.trim();
    if (value.isEmpty) return;
    _updateQuery(value, immediate: true);
    unawaited(widget.controller.searchOnline(value));
  }

  @override
  Widget build(BuildContext context) {
    final isSaved = widget.view == LibraryView.saved;
    final isHome = widget.view == LibraryView.home;
    final hairline = StillMetrics.hairline(context);
    final query =
        widget.controller.view.queries[widget.view] ?? const LibraryQuery();
    final hasQuery = _search.text.trim().isNotEmpty;
    final matchCount = widget.controller.view.totalMatchCount;
    final canOnline = isHome && widget.controller.canSearchOnline;
    final popularTags = widget.controller.popularTags;
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 12, 20, 8),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Focus(
                  onKeyEvent: (_, event) {
                    if (event is KeyDownEvent &&
                        event.logicalKey == LogicalKeyboardKey.escape) {
                      _clearOrDismiss();
                      return KeyEventResult.handled;
                    }
                    return KeyEventResult.ignored;
                  },
                  child: ListenableBuilder(
                    listenable: _focus,
                    builder: (context, child) => StillGlassSurface(
                      blurSigma: 28,
                      surfaceColor: const Color(0xFF1A1E24),
                      surfaceOpacity: 0.72,
                      border: Border.all(
                        color: Colors.white.withValues(
                          alpha: _focus.hasFocus ? 0.52 : 0.18,
                        ),
                        width: hairline,
                      ),
                      child: child!,
                    ),
                    child: TextField(
                      key: ValueKey(
                        isSaved
                            ? 'local-library-search'
                            : 'library-search-${widget.view.name}',
                      ),
                      controller: _search,
                      focusNode: _focus,
                      style: const TextStyle(color: Colors.white, fontSize: 14),
                      cursorColor: Colors.white,
                      textInputAction: canOnline
                          ? TextInputAction.search
                          : TextInputAction.done,
                      onSubmitted: (_) {
                        _updateQuery(_search.text, immediate: true);
                        if (canOnline && _search.text.trim().isNotEmpty) {
                          _triggerOnlineSearch();
                        }
                      },
                      decoration: InputDecoration(
                        isDense: true,
                        constraints: const BoxConstraints(
                          minHeight: StillMetrics.controlHeight,
                        ),
                        hintText: context.l10n.localLibrarySearch,
                        hintStyle: TextStyle(
                          color: Colors.white.withValues(alpha: 0.68),
                        ),
                        prefixIcon: Icon(
                          Icons.search,
                          size: 18,
                          color: Colors.white.withValues(alpha: 0.78),
                        ),
                        prefixIconConstraints: const BoxConstraints(
                          minWidth: 40,
                          minHeight: 40,
                        ),
                        suffixIconConstraints: const BoxConstraints(
                          minWidth: 40,
                          minHeight: 40,
                        ),
                        suffixIcon: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            if (hasQuery || query.hasAestheticFilters)
                              Padding(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 6,
                                ),
                                child: Text(
                                  '$matchCount',
                                  style: TextStyle(
                                    color: Colors.white.withValues(alpha: 0.78),
                                    fontSize: 12,
                                    fontFeatures: const [
                                      FontFeature.tabularFigures(),
                                    ],
                                  ),
                                ),
                              ),
                            if (canOnline && hasQuery)
                              ValueListenableBuilder<bool>(
                                valueListenable:
                                    widget.controller.onlineSearchingListenable,
                                builder: (context, searching, _) => searching
                                    ? Padding(
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 10,
                                        ),
                                        child: SizedBox.square(
                                          dimension: 16,
                                          child: CircularProgressIndicator(
                                            strokeWidth: 2,
                                            color: Colors.white.withValues(
                                              alpha: 0.85,
                                            ),
                                          ),
                                        ),
                                      )
                                    : TextButton.icon(
                                        key: const ValueKey(
                                          'library-search-online',
                                        ),
                                        onPressed: _triggerOnlineSearch,
                                        style: TextButton.styleFrom(
                                          foregroundColor: Colors.white,
                                          minimumSize: const Size(0, 32),
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: 10,
                                          ),
                                          backgroundColor: Colors.white
                                              .withValues(alpha: 0.12),
                                          textStyle: const TextStyle(
                                            fontSize: 12,
                                            fontWeight: FontWeight.w500,
                                          ),
                                        ),
                                        icon: const Icon(
                                          Icons.travel_explore,
                                          size: 15,
                                        ),
                                        label: Text(context.l10n.searchOnline),
                                      ),
                              ),
                            if (hasQuery ||
                                query.hasAestheticFilters ||
                                widget.dismissible)
                              IconButton(
                                key: const ValueKey('library-search-clear'),
                                tooltip: context.l10n.cancel,
                                onPressed: _clearOrDismiss,
                                icon: Icon(
                                  Icons.close,
                                  size: 16,
                                  color: Colors.white.withValues(alpha: 0.78),
                                ),
                              ),
                          ],
                        ),
                        filled: false,
                        border: InputBorder.none,
                        enabledBorder: InputBorder.none,
                        focusedBorder: InputBorder.none,
                        contentPadding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 8,
                        ),
                      ),
                      onChanged: _updateQuery,
                    ),
                  ),
                ),
              ),
              if (widget.showImport) ...[
                const SizedBox(width: 10),
                StillGlassSurface(
                  blurSigma: 28,
                  surfaceColor: const Color(0xFF1A1E24),
                  surfaceOpacity: 0.72,
                  border: Border.all(
                    color: Colors.white.withValues(alpha: 0.16),
                    width: hairline,
                  ),
                  child: IconButton(
                    key: const ValueKey('local-library-import'),
                    tooltip: context.l10n.importLocalImages,
                    style: IconButton.styleFrom(
                      foregroundColor: Colors.white,
                      minimumSize: const Size(
                        StillMetrics.controlHeight,
                        StillMetrics.controlHeight,
                      ),
                      shape: const RoundedRectangleBorder(),
                    ),
                    onPressed:
                        widget.controller.view.busy ||
                            widget.controller.view.importing
                        ? null
                        : () => _importImages(context, widget.controller),
                    icon: const Icon(
                      Icons.add_photo_alternate_outlined,
                      size: 20,
                    ),
                  ),
                ),
              ],
            ],
          ),
          ListenableBuilder(
            listenable: _focus,
            builder: (context, _) {
              final showChips =
                  _focus.hasFocus ||
                  hasQuery ||
                  query.hasAestheticFilters ||
                  popularTags.isNotEmpty;
              if (!showChips) return const SizedBox.shrink();
              return Padding(
                padding: const EdgeInsets.only(top: 8),
                child: SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    children: [
                      _SearchFilterChip(
                        key: const ValueKey('quick-filter-landscape'),
                        label: context.l10n.filterLandscapeOnly,
                        selected: query.landscapeOnly,
                        onTap: () => widget.controller.setQuery(
                          query.copyWith(
                            landscapeOnly: !query.landscapeOnly,
                            portraitOnly: query.landscapeOnly
                                ? query.portraitOnly
                                : false,
                          ),
                          view: widget.view,
                        ),
                      ),
                      const SizedBox(width: 6),
                      _SearchFilterChip(
                        key: const ValueKey('quick-filter-portrait'),
                        label: context.l10n.filterPortraitOnly,
                        selected: query.portraitOnly,
                        onTap: () => widget.controller.setQuery(
                          query.copyWith(
                            portraitOnly: !query.portraitOnly,
                            landscapeOnly: query.portraitOnly
                                ? query.landscapeOnly
                                : false,
                          ),
                          view: widget.view,
                        ),
                      ),
                      const SizedBox(width: 6),
                      _SearchFilterChip(
                        key: const ValueKey('quick-filter-2k'),
                        label: '2K+',
                        selected:
                            query.resolutionFilter ==
                            WallpaperResolutionFilter.qhd2k,
                        onTap: () => widget.controller.setQuery(
                          query.copyWith(
                            resolutionFilter:
                                query.resolutionFilter ==
                                    WallpaperResolutionFilter.qhd2k
                                ? WallpaperResolutionFilter.any
                                : WallpaperResolutionFilter.qhd2k,
                          ),
                          view: widget.view,
                        ),
                      ),
                      const SizedBox(width: 6),
                      _SearchFilterChip(
                        key: const ValueKey('quick-filter-4k'),
                        label: '4K+',
                        selected:
                            query.resolutionFilter ==
                            WallpaperResolutionFilter.uhd4k,
                        onTap: () => widget.controller.setQuery(
                          query.copyWith(
                            resolutionFilter:
                                query.resolutionFilter ==
                                    WallpaperResolutionFilter.uhd4k
                                ? WallpaperResolutionFilter.any
                                : WallpaperResolutionFilter.uhd4k,
                          ),
                          view: widget.view,
                        ),
                      ),
                      const SizedBox(width: 6),
                      _SearchFilterChip(
                        key: const ValueKey('quick-filter-dark'),
                        label: context.l10n.filterToneDark,
                        selected: query.toneFilter == WallpaperToneFilter.dark,
                        onTap: () => widget.controller.setQuery(
                          query.copyWith(
                            toneFilter:
                                query.toneFilter == WallpaperToneFilter.dark
                                ? WallpaperToneFilter.any
                                : WallpaperToneFilter.dark,
                          ),
                          view: widget.view,
                        ),
                      ),
                      const SizedBox(width: 6),
                      _SearchFilterChip(
                        key: const ValueKey('quick-filter-light'),
                        label: context.l10n.filterToneLight,
                        selected: query.toneFilter == WallpaperToneFilter.light,
                        onTap: () => widget.controller.setQuery(
                          query.copyWith(
                            toneFilter:
                                query.toneFilter == WallpaperToneFilter.light
                                ? WallpaperToneFilter.any
                                : WallpaperToneFilter.light,
                          ),
                          view: widget.view,
                        ),
                      ),
                      const SizedBox(width: 10),
                      for (final (filter, swatch, label) in [
                        (
                          WallpaperColorFilter.red,
                          const Color(0xFFD64545),
                          context.l10n.filterColorRed,
                        ),
                        (
                          WallpaperColorFilter.orange,
                          const Color(0xFFE07D38),
                          context.l10n.filterColorOrange,
                        ),
                        (
                          WallpaperColorFilter.yellow,
                          const Color(0xFFE0B838),
                          context.l10n.filterColorYellow,
                        ),
                        (
                          WallpaperColorFilter.green,
                          const Color(0xFF4BA35A),
                          context.l10n.filterColorGreen,
                        ),
                        (
                          WallpaperColorFilter.cyan,
                          const Color(0xFF39A3AE),
                          context.l10n.filterColorCyan,
                        ),
                        (
                          WallpaperColorFilter.blue,
                          const Color(0xFF3F7AD6),
                          context.l10n.filterColorBlue,
                        ),
                        (
                          WallpaperColorFilter.purple,
                          const Color(0xFF8B5CC4),
                          context.l10n.filterColorPurple,
                        ),
                        (
                          WallpaperColorFilter.monochrome,
                          const Color(0xFF9EA5AE),
                          context.l10n.filterColorMonochrome,
                        ),
                      ]) ...[
                        _ColorSwatchChip(
                          key: ValueKey('quick-color-${filter.name}'),
                          tooltip: '${context.l10n.filterColorLabel}: $label',
                          color: swatch,
                          selected: query.colorFilter == filter,
                          onTap: () => widget.controller.setQuery(
                            query.copyWith(
                              colorFilter: query.colorFilter == filter
                                  ? WallpaperColorFilter.any
                                  : filter,
                            ),
                            view: widget.view,
                          ),
                        ),
                        const SizedBox(width: 4),
                      ],
                      if (popularTags.isNotEmpty) const SizedBox(width: 6),
                      for (final tag in popularTags.take(6)) ...[
                        _SearchFilterChip(
                          label: '#$tag',
                          selected: query.search
                              .trim()
                              .toLowerCase()
                              .split(RegExp(r'\s+'))
                              .contains(tag.toLowerCase()),
                          onTap: () {
                            _search.value = TextEditingValue(
                              text: tag,
                              selection: TextSelection.collapsed(
                                offset: tag.length,
                              ),
                            );
                            _updateQuery(tag, immediate: true);
                          },
                        ),
                        const SizedBox(width: 6),
                      ],
                      if (query.hasAestheticFilters)
                        _SearchFilterChip(
                          key: const ValueKey('quick-filter-clear'),
                          label: context.l10n.filterClearAll,
                          selected: false,
                          onTap: _clearFilters,
                        ),
                    ],
                  ),
                ),
              );
            },
          ),
          ValueListenableBuilder<String?>(
            valueListenable: widget.controller.onlineSearchMessageListenable,
            builder: (context, message, _) {
              if (message == null || message.isEmpty) {
                return const SizedBox.shrink();
              }
              return Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Text(
                  message,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: Colors.white.withValues(alpha: 0.78),
                    fontSize: 12,
                  ),
                ),
              );
            },
          ),
        ],
      ),
    );
  }
}

class _SearchFilterChip extends StatelessWidget {
  const _SearchFilterChip({
    super.key,
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => InkWell(
    onTap: onTap,
    child: Container(
      height: 28,
      padding: const EdgeInsets.symmetric(horizontal: 10),
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: selected ? 0.24 : 0.08),
        border: Border.all(
          color: Colors.white.withValues(alpha: selected ? 0.68 : 0.16),
          width: StillMetrics.hairline(context),
        ),
      ),
      child: Text(
        label,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(
          color: Colors.white.withValues(alpha: selected ? 1.0 : 0.84),
          fontSize: 12,
          fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
        ),
      ),
    ),
  );
}

class _ColorSwatchChip extends StatelessWidget {
  const _ColorSwatchChip({
    super.key,
    required this.tooltip,
    required this.color,
    required this.selected,
    required this.onTap,
  });

  final String tooltip;
  final Color color;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Tooltip(
    message: tooltip,
    child: InkWell(
      onTap: onTap,
      child: Container(
        width: 24,
        height: 24,
        padding: const EdgeInsets.all(2),
        decoration: BoxDecoration(
          border: Border.all(
            color: selected
                ? Colors.white
                : Colors.white.withValues(alpha: 0.22),
            width: selected ? 1.5 : StillMetrics.hairline(context),
          ),
        ),
        child: ColoredBox(color: color),
      ),
    ),
  );
}

/// Library-owned chrome toolbar shared cleanly across Home, Local Library,
/// and Favorites.
class LibraryWorkspaceToolbar extends StatelessWidget {
  const LibraryWorkspaceToolbar({
    super.key,
    required this.controller,
    this.slots = const LibraryPresentationSlots(),
  });
  final LibraryWorkspaceController controller;
  final LibraryPresentationSlots slots;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([
      controller.masonryListenable,
      controller.searchOpenListenable,
    ]),
    builder: (context, _) => LayoutBuilder(
      builder: (context, bounds) {
        final view = controller.view;
        final isHome = view.activeView == LibraryView.home;
        final isSaved = view.activeView == LibraryView.saved;
        final searchOpen =
            controller.searchOpenListenable.value ||
            view.query.search.trim().isNotEmpty;
        final filters = view.query.sourceFilters;
        final all =
            filters == null ||
            view.sourceCatalog.every((s) => filters.contains(s.name));
        final selectedCount = view.sourceCatalog
            .where((s) => filters == null || filters.contains(s.name))
            .length;
        final filterLabel = all
            ? context.l10n.allSources
            : context.l10n.selectedSourceCount(selectedCount);
        final style = Theme.of(context).textTheme.labelLarge
            ?.merge(TextButtonTheme.of(context).style?.textStyle?.resolve({}));
        var width = slots.toolbarActions.length * 48.0 + (isSaved ? 0 : 44.0);
        for (final label in [
          if (isHome) context.l10n.libraryUpdate,
          context.l10n.importLocalImages,
          filterLabel,
        ]) {
          final painter = TextPainter(
            text: TextSpan(text: label, style: style),
            textDirection: Directionality.of(context),
            textScaler: MediaQuery.textScalerOf(context),
            maxLines: 1,
          )..layout();
          width += painter.width + 52;
          painter.dispose();
        }
        final compact = width > bounds.maxWidth;
        void setFilters(Set<String>? value) => controller.setQuery(
          view.query.copyWith(sourceFilters: value, keepSourceFilters: false),
          view: view.activeView,
        );
        void updateAesthetic({
          bool? landscapeOnly,
          bool? portraitOnly,
          bool? fitScreenResolution,
          WallpaperToneFilter? toneFilter,
        }) => controller.setQuery(
          view.query.copyWith(
            landscapeOnly: landscapeOnly,
            portraitOnly: portraitOnly,
            fitScreenResolution: fitScreenResolution,
            toneFilter: toneFilter,
          ),
          view: view.activeView,
        );
        return SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (!isSaved)
                IconButton(
                  key: const ValueKey('library-search-toggle'),
                  tooltip: context.l10n.localLibrarySearch,
                  onPressed: () {
                    if (searchOpen && view.query.search.trim().isNotEmpty) {
                      controller.setQuery(
                        view.query.copyWith(search: ''),
                        view: view.activeView,
                      );
                      controller.setSearchOpen(false);
                    } else {
                      controller.setSearchOpen(!searchOpen);
                    }
                  },
                  icon: Icon(
                    searchOpen ? Icons.search_off : Icons.search,
                    size: 20,
                  ),
                ),
              if (isHome)
                _ToolbarAction(
                  key: const ValueKey('update-library-sources'),
                  compact: compact,
                  label: context.l10n.libraryUpdate,
                  icon: Icons.refresh,
                  onPressed: view.feed.busy || !view.feed.canRefresh
                      ? null
                      : controller.updateSources,
                ),
              if (!isSaved)
                _ToolbarAction(
                  key: const ValueKey('import-local-images'),
                  compact: compact,
                  label: context.l10n.importLocalImages,
                  icon: Icons.photo_library_outlined,
                  onPressed: view.busy || view.importing
                      ? null
                      : () => _importImages(context, controller),
                ),
              MenuAnchor(
                menuChildren: [
                  CheckboxMenuButton(
                    key: const ValueKey('source-filter-all'),
                    value: all,
                    closeOnActivate: false,
                    onChanged: (value) => setFilters(value == true ? null : {}),
                    child: Text(context.l10n.allSources),
                  ),
                  for (final source in view.sourceCatalog)
                    CheckboxMenuButton(
                      key: ValueKey('source-filter-${source.name}'),
                      value: filters == null || filters.contains(source.name),
                      closeOnActivate: false,
                      onChanged: (_) {
                        final next = filters == null
                            ? view.sourceCatalog.map((s) => s.name).toSet()
                            : Set<String>.of(filters);
                        if (!next.add(source.name)) next.remove(source.name);
                        setFilters(next);
                      },
                      child: Text(
                        source.name == 'local'
                            ? context.l10n.localSource
                            : source.label,
                      ),
                    ),
                  const Divider(height: 1),
                  CheckboxMenuButton(
                    key: const ValueKey('filter-landscape-only'),
                    value: view.query.landscapeOnly,
                    closeOnActivate: false,
                    onChanged: (value) => updateAesthetic(
                      landscapeOnly: value == true,
                      portraitOnly: value == true ? false : null,
                    ),
                    child: Text(context.l10n.filterLandscapeOnly),
                  ),
                  CheckboxMenuButton(
                    key: const ValueKey('filter-match-display'),
                    value: view.query.fitScreenResolution,
                    closeOnActivate: false,
                    onChanged: (value) =>
                        updateAesthetic(fitScreenResolution: value == true),
                    child: Text(context.l10n.filterMatchDisplay),
                  ),
                  const Divider(height: 1),
                  for (final (tone, label) in [
                    (WallpaperToneFilter.any, context.l10n.filterToneAll),
                    (WallpaperToneFilter.dark, context.l10n.filterToneDark),
                    (WallpaperToneFilter.light, context.l10n.filterToneLight),
                  ])
                    MenuItemButton(
                      key: ValueKey('filter-tone-${tone.name}'),
                      closeOnActivate: false,
                      leadingIcon: Icon(
                        view.query.toneFilter == tone
                            ? Icons.radio_button_checked
                            : Icons.radio_button_unchecked,
                        size: 18,
                      ),
                      onPressed: () => updateAesthetic(toneFilter: tone),
                      child: Text(label),
                    ),
                  const Divider(height: 1),
                  for (final (size, label) in [
                    ('compact', context.l10n.tileSizeCompact),
                    ('comfortable', context.l10n.tileSizeComfortable),
                    ('large', context.l10n.tileSizeLarge),
                  ])
                    MenuItemButton(
                      key: ValueKey('filter-tile-size-$size'),
                      closeOnActivate: false,
                      leadingIcon: Icon(
                        view.tileSize == size
                            ? Icons.radio_button_checked
                            : Icons.radio_button_unchecked,
                        size: 18,
                      ),
                      onPressed: () => controller.setTileSize(size),
                      child: Text(label),
                    ),
                  const Divider(height: 1),
                  CheckboxMenuButton(
                    key: const ValueKey('filter-local-taste'),
                    value: controller.taste.enabled,
                    closeOnActivate: false,
                    onChanged: (value) {
                      controller.taste.setEnabled(value == true);
                      controller.rerankFeed();
                    },
                    child: Text(
                      context.l10n.localTasteLearning(
                        controller.taste.signalCount,
                      ),
                    ),
                  ),
                  if (controller.taste.signalCount > 0)
                    MenuItemButton(
                      key: const ValueKey('reset-local-taste'),
                      leadingIcon: const Icon(Icons.restart_alt, size: 18),
                      onPressed: () {
                        controller.taste.reset();
                        controller.rerankFeed();
                      },
                      child: Text(context.l10n.resetTasteProfile),
                    ),
                  if (view.bannedCount > 0) ...[
                    const Divider(height: 1),
                    MenuItemButton(
                      key: const ValueKey('restore-hidden-wallpapers'),
                      leadingIcon: const Icon(
                        Icons.visibility_outlined,
                        size: 18,
                      ),
                      onPressed: controller.clearBanned,
                      child: Text(
                        context.l10n.restoreHiddenWallpapers(view.bannedCount),
                      ),
                    ),
                  ],
                ],
                builder: (context, menu, _) => compact
                    ? IconButton(
                        key: const ValueKey('source-filter-button'),
                        tooltip: filterLabel,
                        onPressed: () =>
                            menu.isOpen ? menu.close() : menu.open(),
                        icon: const Icon(Icons.filter_alt_outlined, size: 20),
                      )
                    : TextButton.icon(
                        key: const ValueKey('source-filter-button'),
                        onPressed: () =>
                            menu.isOpen ? menu.close() : menu.open(),
                        icon: const Icon(Icons.filter_alt_outlined, size: 20),
                        label: Text(filterLabel, maxLines: 1),
                      ),
              ),
              for (final builder in slots.toolbarActions) builder(context),
            ],
          ),
        );
      },
    ),
  );
}

class _ToolbarAction extends StatelessWidget {
  const _ToolbarAction({
    super.key,
    required this.label,
    required this.icon,
    required this.onPressed,
    required this.compact,
  });
  final String label;
  final IconData icon;
  final VoidCallback? onPressed;
  final bool compact;
  @override
  Widget build(BuildContext context) => compact
      ? IconButton(
          tooltip: label,
          onPressed: onPressed,
          icon: Icon(icon, size: 20),
        )
      : TextButton.icon(
          onPressed: onPressed,
          icon: Icon(icon, size: 20),
          label: Text(label, maxLines: 1),
        );
}
