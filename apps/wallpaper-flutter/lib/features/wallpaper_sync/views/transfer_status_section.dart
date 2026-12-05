import 'package:material_ui/material_ui.dart';

import '../../../l10n/l10n.dart';
import '../../../widgets/pages/page_components.dart';
import '../controller.dart';
import '../models.dart';

const _defaultVisibleTransferCount = 5;

class SyncTransferStatusSection extends StatefulWidget {
  const SyncTransferStatusSection({super.key, required this.controller});

  final WallpaperSyncController controller;

  @override
  State<SyncTransferStatusSection> createState() =>
      _SyncTransferStatusSectionState();
}

class _SyncTransferStatusSectionState extends State<SyncTransferStatusSection> {
  bool _expanded = false;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final transfers = widget.controller.transfers;
    final colorScheme = Theme.of(context).colorScheme;
    final hasFinished = transfers.any((t) => !t.canCancel);
    final visible =
        _expanded || transfers.length <= _defaultVisibleTransferCount
        ? transfers
        : transfers.sublist(0, _defaultVisibleTransferCount);

    return TonalSection(
      key: const ValueKey('wallpaper-sync-transfers'),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  l10n.wallpaperSyncTransfersTitle,
                  style: Theme.of(context).textTheme.titleMedium,
                ),
              ),
              if (hasFinished)
                TextButton(
                  key: const ValueKey('clear-finished-transfers'),
                  onPressed: widget.controller.clearFinishedTransfers,
                  child: Text(l10n.wallpaperSyncClearFinished),
                ),
            ],
          ),
          const SizedBox(height: 8),
          if (transfers.isEmpty)
            Text(
              l10n.wallpaperSyncNoTransfers,
              style: Theme.of(context).textTheme.bodyMedium
                  ?.copyWith(color: colorScheme.onSurfaceVariant),
            )
          else ...[
            for (var i = 0; i < visible.length; i++) ...[
              _TransferRow(controller: widget.controller, record: visible[i]),
              if (i != visible.length - 1) const Divider(height: 16),
            ],
            if (transfers.length > _defaultVisibleTransferCount) ...[
              const SizedBox(height: 8),
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton(
                  key: const ValueKey('toggle-all-transfers'),
                  onPressed: () => setState(() => _expanded = !_expanded),
                  child: Text(
                    _expanded
                        ? l10n.wallpaperSyncShowFewerTransfers
                        : l10n.wallpaperSyncShowAllTransfers(transfers.length),
                  ),
                ),
              ),
            ],
          ],
        ],
      ),
    );
  }
}

class _TransferRow extends StatelessWidget {
  const _TransferRow({required this.controller, required this.record});

  final WallpaperSyncController controller;
  final SyncTransferRecord record;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final colorScheme = Theme.of(context).colorScheme;
    final transportLabel = record.transport == SyncTransportKind.lan
        ? l10n.wallpaperSyncTransportLan
        : l10n.wallpaperSyncTransportCloud;
    final direction = record.incoming
        ? l10n.wallpaperSyncDirectionReceived
        : l10n.wallpaperSyncDirectionSent;
    final intentLabel = record.intent == WallpaperSyncIntent.liveDesktop
        ? l10n.wallpaperSyncIntentLiveDesktop
        : l10n.wallpaperSyncCopyFavoritesTitle;
    final statusLine =
        '$transportLabel • $direction • $intentLabel • '
        '${_transferLabel(l10n, record.transferPhase)} / ${_applyLabel(l10n, record.applyPhase)}';

    return Column(
      key: ValueKey('sync-transfer-${record.id}'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Icon(
              record.transport == SyncTransportKind.lan
                  ? Icons.lan_outlined
                  : Icons.cloud_outlined,
              size: 18,
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    record.targetLabel,
                    style: Theme.of(context).textTheme.titleSmall,
                  ),
                  Text(
                    statusLine,
                    style: Theme.of(context).textTheme.bodySmall
                        ?.copyWith(color: colorScheme.onSurfaceVariant),
                  ),
                ],
              ),
            ),
            if (record.canCancel)
              TextButton(
                key: ValueKey('cancel-transfer-${record.id}'),
                onPressed: () => controller.cancelTransfer(record.id),
                child: Text(l10n.cancel),
              ),
            if (record.canRetry)
              TextButton(
                key: ValueKey('retry-transfer-${record.id}'),
                onPressed: () => controller.retryTransfer(record.id),
                child: Text(l10n.bootstrapRetry),
              ),
          ],
        ),
        if (record.canCancel) ...[
          const SizedBox(height: 6),
          LinearProgressIndicator(value: record.progress),
        ],
        if (record.reason != null) ...[
          const SizedBox(height: 4),
          Text(
            record.reason!,
            style: Theme.of(context).textTheme.bodySmall?.copyWith(
              color: record.transferPhase == SyncTransferPhase.failed
                  ? colorScheme.error
                  : colorScheme.onSurfaceVariant,
            ),
          ),
        ],
      ],
    );
  }

  String _transferLabel(AppLocalizations l10n, SyncTransferPhase phase) =>
      switch (phase) {
        SyncTransferPhase.pending => l10n.wallpaperSyncPhasePending,
        SyncTransferPhase.uploading => l10n.wallpaperSyncPhaseUploading,
        SyncTransferPhase.downloading => l10n.wallpaperSyncPhaseDownloading,
        SyncTransferPhase.receivedVerified => l10n.wallpaperSyncPhaseVerified,
        SyncTransferPhase.reusedLocal => l10n.wallpaperSyncPhaseReusedLocal,
        SyncTransferPhase.failed => l10n.wallpaperSyncPhaseFailed,
        SyncTransferPhase.cancelled => l10n.wallpaperSyncPhaseCancelled,
      };

  String _applyLabel(AppLocalizations l10n, SyncApplyPhase phase) =>
      switch (phase) {
        SyncApplyPhase.notApplicable => l10n.wallpaperSyncApplyLibraryOnly,
        SyncApplyPhase.pending => l10n.wallpaperSyncApplyPending,
        SyncApplyPhase.applied => l10n.wallpaperSyncApplyApplied,
        SyncApplyPhase.skippedSuperseded => l10n.wallpaperSyncApplySuperseded,
        SyncApplyPhase.skippedManualOverride =>
          l10n.wallpaperSyncApplyManualOverride,
        SyncApplyPhase.rejectedDisabled =>
          l10n.wallpaperSyncApplyRejectedDisabled,
        SyncApplyPhase.failed => l10n.wallpaperSyncApplyFailed,
      };
}
