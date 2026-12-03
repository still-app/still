import 'package:material_ui/material_ui.dart';

import '../../../capabilities/wallpaper_actions.dart';
import '../../../l10n/l10n.dart';
import '../../../models/app_state_models.dart';
import '../../../models/wallpaper_asset.dart';
import '../../../widgets/pages/page_components.dart';
import '../../../widgets/pages/page_labels.dart';
import '../../../widgets/still_glass_dialog.dart';
import '../../../widgets/wallpaper_image.dart';
import '../history.dart';

/// Reads the session's existing history projection. Clear and retry commands
/// are injected session entry points and therefore keep their execution queue.
class WallpaperHistoryPage extends StatefulWidget {
  const WallpaperHistoryPage({
    super.key,
    required this.history,
    required this.actions,
    required this.retry,
    required this.clear,
    required this.assetLookup,
    this.resolveEntryAsset,
    this.showAsset,
    this.isFavorite,
    this.onToggleFavorite,
    this.favoritesListenable,
    this.extensions,
  });

  final WallpaperHistory history;
  final WallpaperActions actions;
  final Future<void> Function() retry, clear;
  final WallpaperAsset? Function(String id) assetLookup;
  final WallpaperAsset? Function(WallpaperHistoryEntry entry)?
  resolveEntryAsset;
  final void Function(String id)? showAsset;
  final bool Function(String id)? isFavorite;
  final void Function(String id)? onToggleFavorite;
  final Listenable? favoritesListenable;
  final WidgetBuilder? extensions;

  @override
  State<WallpaperHistoryPage> createState() => _WallpaperHistoryPageState();
}

enum _HistoryCommand { confirmingClear, clearing, retrying }

class _WallpaperHistoryPageState extends State<WallpaperHistoryPage> {
  _HistoryCommand? _command;
  bool get _busy => _command != null;
  String? _error;

  Future<void> _run(
    Future<void> Function() action, {
    _HistoryCommand command = _HistoryCommand.retrying,
  }) async {
    setState(() {
      _command = command;
      _error = null;
    });
    try {
      await action();
    } catch (failure) {
      if (mounted) setState(() => _error = failure.toString());
    } finally {
      if (mounted) setState(() => _command = null);
    }
  }

  Future<void> _clear() => _run(() async {
    final l10n = context.l10n;
    final approved = await showStillConfirmDialog(
      context: context,
      title: l10n.clearHistory,
      content: Text(l10n.clearHistoryConfirm),
      cancelLabel: l10n.cancel,
      confirmLabel: l10n.clear,
      destructive: true,
      confirmKey: const ValueKey('confirm-clear-history'),
    );
    if (approved && mounted) {
      setState(() => _command = _HistoryCommand.clearing);
      await widget.clear();
    }
  }, command: _HistoryCommand.confirmingClear);

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: Listenable.merge([
      widget.history,
      widget.actions,
      if (widget.favoritesListenable != null) widget.favoritesListenable!,
    ]),
    builder: (context, _) {
      final entries = widget.history.entries;
      final l10n = context.l10n;
      final applying =
          widget.actions.view.applyingDesktop ||
          widget.actions.view.applyingLockScreen;
      final historyError = widget.history.error;
      return PageFrame(
        pageKey: 'page-history',
        title: l10n.navHistory,
        description: l10n.historyDescription,
        actions: [
          if (entries.isNotEmpty)
            IconButton(
              key: const ValueKey('clear-history'),
              tooltip: l10n.clearHistory,
              onPressed: _busy || applying ? null : _clear,
              icon: const Icon(Icons.delete_sweep_outlined),
            ),
        ],
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (historyError != null) ...[
              SelectableText(
                historyError,
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton(
                  key: const ValueKey('retry-history'),
                  onPressed: _busy || applying
                      ? null
                      : () => _run(widget.retry),
                  child: Text(l10n.wallpaperRecoveryRetry),
                ),
              ),
              const SizedBox(height: 12),
            ],
            if (_error != null)
              Padding(
                padding: const EdgeInsets.only(bottom: 12),
                child: SelectableText(
                  _error!,
                  key: const ValueKey('history-command-error'),
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
              ),
            if (_command != null && _command != _HistoryCommand.confirmingClear)
              const LinearProgressIndicator(),
            if (entries.isEmpty)
              EmptyPageState(
                icon: Icons.history,
                title: l10n.historyEmptyTitle,
                message: l10n.historyEmptyMessage,
              )
            else
              for (var i = 0; i < entries.length; i++) ...[
                Builder(
                  builder: (context) {
                    final entry = entries[i];
                    final asset =
                        widget.resolveEntryAsset?.call(entry) ??
                        widget.assetLookup(entry.wallpaperId);
                    return TonalSection(
                      padding: EdgeInsets.zero,
                      child: _HistoryRow(
                        entry: entry,
                        asset: asset,
                        displaysLoaded: widget.actions.view.targets.isNotEmpty,
                        busy: _busy || applying,
                        favorite:
                            asset != null &&
                            (widget.isFavorite?.call(asset.id) ?? false),
                        onTap: asset == null || widget.showAsset == null
                            ? null
                            : () => widget.showAsset!(asset.id),
                        onReapply:
                            asset == null || !widget.actions.view.canSetDesktop
                            ? null
                            : () => _run(
                                () => widget.actions.applyDesktop(
                                  asset,
                                  target: widget.actions.view.target,
                                ),
                              ),
                        onToggleFavorite:
                            asset == null || widget.onToggleFavorite == null
                            ? null
                            : () => widget.onToggleFavorite!(asset.id),
                      ),
                    );
                  },
                ),
                if (i != entries.length - 1) const SizedBox(height: 8),
              ],
            if (widget.extensions case final extensions?) extensions(context),
          ],
        ),
      );
    },
  );
}

class _HistoryRow extends StatelessWidget {
  const _HistoryRow({
    required this.entry,
    required this.asset,
    required this.displaysLoaded,
    required this.busy,
    required this.favorite,
    required this.onTap,
    this.onReapply,
    this.onToggleFavorite,
  });
  final WallpaperHistoryEntry entry;
  final WallpaperAsset? asset;
  final bool displaysLoaded;
  final bool busy;
  final bool favorite;
  final VoidCallback? onTap;
  final VoidCallback? onReapply;
  final VoidCallback? onToggleFavorite;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final String? target;
    if (entry.action == HistoryAction.lockScreen) {
      target = l10n.targetLockScreen;
    } else if (entry.displayTarget == 0) {
      target = l10n.allDisplays;
    } else if (entry.displayName != null &&
        entry.displayName!.trim().isNotEmpty) {
      target = entry.displayName!.trim();
    } else if (entry.displayTarget != null) {
      target = l10n.targetDisplay(entry.displayTarget!);
    } else if (entry.displayId != null && displaysLoaded) {
      target = l10n.historyDisconnectedDisplay;
    } else {
      target = null;
    }
    final subtitle = target == null
        ? historyActionLabel(l10n, entry.action)
        : '${historyActionLabel(l10n, entry.action)} · $target';
    final previewPath = asset?.assetPath ?? entry.assetPath;
    return LayoutBuilder(
      builder: (context, constraints) {
        final compact = constraints.maxWidth < 620;
        return InkWell(
          key: ValueKey('history-entry-${entry.id}'),
          onTap: onTap,
          child: Padding(
            padding: EdgeInsets.all(compact ? 12 : 16),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SizedBox(
                  width: compact ? 84 : 160,
                  height: compact ? 100 : 112,
                  child: previewPath == null || previewPath.isEmpty
                      ? ColoredBox(
                          color: Theme.of(context)
                              .colorScheme
                              .surfaceContainerHighest,
                          child: const Center(
                            child: Icon(Icons.broken_image_outlined),
                          ),
                        )
                      : WallpaperImage(
                          path: asset?.thumbnailPath ?? previewPath,
                          fallbackPath: previewPath,
                          cacheWidth: 320,
                          revision: asset?.id ?? entry.wallpaperId,
                          fit: BoxFit.cover,
                        ),
                ),
                SizedBox(width: compact ? 12 : 20),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        asset?.title ?? entry.title ?? entry.wallpaperId,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: Theme.of(context).textTheme.titleMedium,
                      ),
                      const SizedBox(height: 4),
                      Text(subtitle),
                      if (!entry.success)
                        Tooltip(
                          message: entry.error ?? l10n.historyFailed,
                          child: Text(
                            entry.error ?? l10n.historyFailed,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: Theme.of(context).colorScheme.error,
                            ),
                          ),
                        ),
                      if (asset == null)
                        Text(
                          l10n.historyAssetUnavailable,
                          style: TextStyle(
                            color: Theme.of(context)
                                .colorScheme
                                .onSurfaceVariant,
                          ),
                        ),
                      const SizedBox(height: 8),
                      Text(
                        relativeTimeLabel(l10n, entry.occurredAt),
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                    ],
                  ),
                ),
                if (onToggleFavorite != null ||
                    onReapply != null ||
                    onTap != null)
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.center,
                    children: [
                      if (onToggleFavorite != null)
                        IconButton(
                          key: ValueKey('history-favorite-${entry.id}'),
                          tooltip: favorite
                              ? l10n.removeFavorite
                              : l10n.favorite,
                          onPressed: onToggleFavorite,
                          icon: Icon(
                            favorite ? Icons.favorite : Icons.favorite_border,
                            size: 18,
                          ),
                        ),
                      if (onReapply != null)
                        IconButton(
                          key: ValueKey('history-reapply-${entry.id}'),
                          tooltip: l10n.setDesktop,
                          onPressed: busy ? null : onReapply,
                          icon: const Icon(Icons.wallpaper_outlined, size: 18),
                        ),
                      if (onTap != null)
                        const SizedBox(
                          width: 28,
                          height: 36,
                          child: Center(child: Icon(Icons.chevron_right)),
                        ),
                    ],
                  ),
              ],
            ),
          ),
        );
      },
    );
  }
}
