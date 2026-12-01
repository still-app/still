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
    if (_search.text != text) {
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

  @override
  void dispose() {
    _focus.dispose();
    _search.dispose();
    super.dispose();
  }

  void _updateQuery(String value) {
    final current = widget.controller.view;
    final query = current.queries[widget.view] ?? const LibraryQuery();
    widget.controller.setQuery(
      query.copyWith(search: value),
      view: widget.view,
    );
  }

  void _clearOrDismiss() {
    if (_search.text.isNotEmpty) {
      _search.clear();
      _updateQuery('');
    } else if (widget.dismissible) {
      widget.controller.setSearchOpen(false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final isSaved = widget.view == LibraryView.saved;
    final hairline = StillMetrics.hairline(context);
    final hasQuery = _search.text.trim().isNotEmpty;
    final visibleCount = widget.controller.view.visible.length;
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 14, 20, 10),
      child: Row(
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
                        if (hasQuery)
                          Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 6),
                            child: Text(
                              '$visibleCount',
                              style: TextStyle(
                                color: Colors.white.withValues(alpha: 0.78),
                                fontSize: 12,
                                fontFeatures: const [
                                  FontFeature.tabularFigures(),
                                ],
                              ),
                            ),
                          ),
                        if (hasQuery || widget.dismissible)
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
                icon: const Icon(Icons.add_photo_alternate_outlined, size: 20),
              ),
            ),
          ],
        ],
      ),
    );
  }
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
          bool? fitScreenResolution,
          WallpaperToneFilter? toneFilter,
        }) => controller.setQuery(
          view.query.copyWith(
            landscapeOnly: landscapeOnly,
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
                    onChanged: (value) =>
                        updateAesthetic(landscapeOnly: value == true),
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
