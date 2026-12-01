import 'package:material_ui/material_ui.dart';

import '../../../capabilities/wallpaper_actions.dart';
import '../../../l10n/l10n.dart';
import '../../../models/wallpaper_asset.dart';
import '../../../services/wallpaper_operations_service.dart';
import '../../../services/wallpaper_transaction_store.dart';
import '../../../widgets/pages/page_components.dart';

/// Presents the existing durable journal. Confirming an observed outcome and
/// retrying its accounting never issue a second native wallpaper mutation here.
class WallpaperSessionRecoveryPanel extends StatefulWidget {
  const WallpaperSessionRecoveryPanel({
    super.key,
    required this.operations,
    required this.actions,
    required this.resolve,
    required this.retry,
    this.assetLookup,
  });
  final WallpaperOperationsService operations;
  final WallpaperActions actions;
  final Future<void> Function(
    String id,
    WallpaperTransactionResolution resolution,
  )
  resolve;
  final Future<void> Function() retry;
  final WallpaperAsset? Function(String id)? assetLookup;
  @override
  State<WallpaperSessionRecoveryPanel> createState() =>
      _WallpaperSessionRecoveryPanelState();
}

class _WallpaperSessionRecoveryPanelState
    extends State<WallpaperSessionRecoveryPanel> {
  bool _busy = false;
  String? _error;
  Future<void> _run(Future<void> Function() action) async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await action();
    } catch (failure) {
      if (mounted) setState(() => _error = failure.toString());
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  String _target(BuildContext context, WallpaperTransactionRecord record) {
    final l10n = context.l10n;
    if (record.intent['kind'].toString().contains('lock_screen'))
      return l10n.targetLockScreen;
    final names = <String>{};
    for (final target in record.intent['targets']! as List) {
      final id = (target as Map)['display_id'];
      names.add(
        id == null
            ? l10n.allDisplays
            : widget.actions.view.targets
                      .where((d) => d.id == id)
                      .firstOrNull
                      ?.name ??
                  l10n.historyDisconnectedDisplay,
      );
    }
    return names.join(', ');
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: widget.actions,
    builder: (context, _) {
      final transactions = widget.operations.transactions;
      final records = transactions.pending;
      final failure = _error ?? transactions.error?.toString();
      if (records.isEmpty && failure == null) return const SizedBox.shrink();
      final l10n = context.l10n;
      final blocked =
          _busy ||
          widget.actions.view.applyingDesktop ||
          widget.actions.view.applyingLockScreen;
      return Padding(
        padding: const EdgeInsets.only(bottom: 16),
        child: TonalSection(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                l10n.wallpaperRecoveryTitle,
                style: Theme.of(context).textTheme.titleMedium,
              ),
              const SizedBox(height: 8),
              Text(l10n.wallpaperRecoveryDescription),
              for (final record in records)
                Padding(
                  key: ValueKey('recovery-${record.operationId}'),
                  padding: const EdgeInsets.only(top: 16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      if (record.intent['asset_id'] case final String id)
                        if (widget.assetLookup?.call(id)?.title
                            case final title?)
                          Text(
                            title,
                            style: Theme.of(context).textTheme.titleSmall,
                          ),
                      Text(_target(context, record)),
                      Text(
                        '${MaterialLocalizations.of(context).formatMediumDate(record.createdAt.toLocal())} · ${MaterialLocalizations.of(context).formatTimeOfDay(TimeOfDay.fromDateTime(record.createdAt.toLocal()))}',
                      ),
                      if (record.state ==
                          WallpaperTransactionState.nativeApplied)
                        Text(l10n.wallpaperRecoverySaving),
                      const SizedBox(height: 8),
                      Wrap(
                        spacing: 12,
                        runSpacing: 8,
                        children: [
                          if (record.state ==
                              WallpaperTransactionState.inDoubt) ...[
                            FilledButton(
                              key: ValueKey(
                                'confirm-applied-${record.operationId}',
                              ),
                              onPressed: blocked
                                  ? null
                                  : () => _run(
                                      () => widget.resolve(
                                        record.operationId,
                                        WallpaperTransactionResolution
                                            .confirmedApplied,
                                      ),
                                    ),
                              child: Text(l10n.wallpaperRecoveryApplied),
                            ),
                            TextButton(
                              key: ValueKey('abandon-${record.operationId}'),
                              onPressed: blocked
                                  ? null
                                  : () => _run(
                                      () => widget.resolve(
                                        record.operationId,
                                        WallpaperTransactionResolution
                                            .abandoned,
                                      ),
                                    ),
                              child: Text(l10n.wallpaperRecoveryAbandon),
                            ),
                          ] else
                            OutlinedButton(
                              key: ValueKey('retry-${record.operationId}'),
                              onPressed: blocked
                                  ? null
                                  : () => _run(widget.retry),
                              child: Text(l10n.wallpaperRecoveryRetry),
                            ),
                        ],
                      ),
                    ],
                  ),
                ),
              if (records.isEmpty)
                TextButton(
                  key: const ValueKey('retry-wallpaper-accounting'),
                  onPressed: blocked ? null : () => _run(widget.retry),
                  child: Text(l10n.wallpaperRecoveryRetry),
                ),
              if (_busy) const LinearProgressIndicator(),
              if (failure != null)
                SelectableText(
                  failure,
                  key: const ValueKey('recovery-command-error'),
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
            ],
          ),
        ),
      );
    },
  );
}
