import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../../l10n/l10n.dart';
import '../../../widgets/still_glass_dialog.dart';
import '../controller.dart';
import '../lan_transport.dart';
import '../models.dart';

Future<LanPeer?> showLanPairingDialog(
  BuildContext context,
  WallpaperSyncController controller, {
  LanPeer? initialPeer,
}) => showStillDialog<LanPeer>(
  context: context,
  barrierDismissible: false,
  builder: (_) =>
      _LanPairingDialog(controller: controller, initialPeer: initialPeer),
);

class _LanPairingDialog extends StatefulWidget {
  const _LanPairingDialog({required this.controller, this.initialPeer});
  final WallpaperSyncController controller;
  final LanPeer? initialPeer;
  @override
  State<_LanPairingDialog> createState() => _LanPairingDialogState();
}

class _LanPairingDialogState extends State<_LanPairingDialog> {
  final _input = TextEditingController();
  String? _outgoing, _error;
  String? _requestId;
  LanPairingMessage? _incoming;
  LanPeer? _completed;
  bool _busy = false, _confirmation = false;

  @override
  void initState() {
    super.initState();
    if (widget.initialPeer != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _outgoing == null && _incoming == null && !_busy) {
          _create();
        }
      });
    }
  }

  Future<void> _run(Future<void> Function() action) async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await action();
    } on Object catch (error) {
      if (mounted)
        setState(
          () => _error = error is FormatException
              ? context.l10n.wallpaperSyncV2Invalid
              : error is LanTransportException &&
                    error.code == 'confirmation_target_mismatch'
              ? context.l10n.wallpaperSyncV2IdentityMismatch
              : context.l10n.wallpaperSyncV2ConnectionFailed,
        );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _create() => _run(() async {
    final request = await widget.controller.createLanPairingRequest();
    if (mounted)
      setState(() {
        _outgoing = request;
        _confirmation = false;
        _requestId = LanPairingMessage.parse(
          request,
          DateTime.now().toUtc(),
        ).requestId;
      });
    await Clipboard.setData(ClipboardData(text: request));
  });
  Future<void> _import({bool paste = true}) => _run(() async {
    final text = paste
        ? (await Clipboard.getData(Clipboard.kTextPlain))?.text
        : _input.text;
    if (text == null || text.trim().isEmpty)
      throw const FormatException('Pairing information is empty');
    final message = LanPairingMessage.parse(text, DateTime.now().toUtc());
    _requestId = message.requestId;
    if (message.kind == 'request') {
      if (mounted) setState(() => _incoming = message);
      return;
    }
    final peer = await widget.controller.completeLanPairing(text);
    if (mounted) setState(() => _completed = peer);
  });
  Future<void> _approve() => _run(() async {
    final invitation = await widget.controller.acceptLanPairingRequest(
      _incoming!.encode(),
    );
    if (mounted)
      setState(() {
        _outgoing = invitation;
        _confirmation = true;
      });
    await Clipboard.setData(ClipboardData(text: invitation));
  });
  Future<void> _close(LanPeer? paired) async {
    if (paired == null && _requestId != null) {
      await widget.controller.cancelLanPairing(_requestId!);
    }
    if (mounted) Navigator.pop(context, paired);
  }

  @override
  void dispose() {
    _input.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.controller,
    builder: (context, _) {
      final l = context.l10n;
      final paired =
          _completed ??
          (_confirmation && _incoming != null
              ? widget.controller.lanPeers
                    .where(
                      (p) => p.deviceId == _incoming!.peer.deviceId && p.paired,
                    )
                    .firstOrNull
              : widget.initialPeer != null
              ? widget.controller.lanPeers
                    .where(
                      (p) =>
                          p.deviceId == widget.initialPeer!.deviceId &&
                          p.paired,
                    )
                    .firstOrNull
              : null);
      final targetPeer = widget.initialPeer;
      return StillGlassDialog(
        key: const ValueKey('lan-pairing-dialog'),
        title: l.wallpaperSyncV2Title,
        subtitle: l.wallpaperSyncV2Steps,
        maxWidth: 500,
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (paired != null) ...[
              const Icon(Icons.verified_user_outlined, size: 36),
              const SizedBox(height: 12),
              Text(
                l.wallpaperSyncV2Connected(paired.name),
                style: Theme.of(context).textTheme.titleMedium,
              ),
            ] else ...[
              if (targetPeer != null) ...[
                DecoratedBox(
                  key: const ValueKey('lan-pair-initial-peer'),
                  decoration: BoxDecoration(
                    color: Theme.of(context).colorScheme.surfaceContainerHighest
                        .withValues(alpha: 0.45),
                    border: Border.all(
                      color: Theme.of(context).colorScheme.outlineVariant
                          .withValues(alpha: 0.5),
                    ),
                  ),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 8,
                    ),
                    child: Row(
                      children: [
                        const Icon(Icons.computer, size: 18),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                l.wallpaperSyncV2ConfirmPeer(targetPeer.name),
                                style: Theme.of(context).textTheme.titleSmall,
                              ),
                              Text(
                                '${targetPeer.host}:${targetPeer.httpPort}',
                                style: Theme.of(context).textTheme.bodySmall
                                    ?.copyWith(
                                      color: Theme.of(context)
                                          .colorScheme
                                          .onSurfaceVariant,
                                    ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 12),
              ],
              Text(l.wallpaperSyncV2Instructions),
              const SizedBox(height: 16),
              if (_incoming != null && !_confirmation) ...[
                Text(
                  l.wallpaperSyncV2ConfirmPeer(_incoming!.peer.name),
                  style: Theme.of(context).textTheme.titleMedium,
                ),
                const SizedBox(height: 10),
                FilledButton(
                  onPressed: _busy ? null : _approve,
                  child: Text(l.wallpaperSyncV2Approve),
                ),
              ] else if (_outgoing == null)
                FilledButton.icon(
                  key: const ValueKey('lan-pair-create'),
                  onPressed: _busy ? null : _create,
                  icon: const Icon(Icons.add_link),
                  label: Text(l.wallpaperSyncV2Create),
                ),
              if (_outgoing != null) ...[
                OutlinedButton.icon(
                  key: const ValueKey('lan-pair-copy'),
                  onPressed: _busy
                      ? null
                      : () =>
                            Clipboard.setData(ClipboardData(text: _outgoing!)),
                  icon: const Icon(Icons.copy_outlined),
                  label: Text(
                    _confirmation
                        ? l.wallpaperSyncV2CopyConfirmation
                        : l.wallpaperSyncV2CopyRequest,
                  ),
                ),
                const SizedBox(height: 8),
                Text(l.wallpaperSyncV2Waiting),
              ],
              const SizedBox(height: 16),
              TextField(
                key: const ValueKey('lan-pair-invitation'),
                controller: _input,
                enabled: !_busy,
                decoration: InputDecoration(labelText: l.wallpaperSyncV2Input),
                maxLines: 2,
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton.icon(
                      key: const ValueKey('lan-pair-paste'),
                      onPressed: _busy ? null : _import,
                      icon: const Icon(Icons.content_paste),
                      label: Text(l.wallpaperSyncV2Paste),
                    ),
                  ),
                  IconButton(
                    onPressed: _busy ? null : () => _import(paste: false),
                    tooltip: l.wallpaperSyncV2Paste,
                    icon: const Icon(Icons.arrow_forward),
                  ),
                ],
              ),
            ],
            if (_busy)
              const Padding(
                padding: EdgeInsets.only(top: 12),
                child: LinearProgressIndicator(),
              ),
            if (_error != null)
              Padding(
                padding: const EdgeInsets.only(top: 12),
                child: Text(
                  _error!,
                  key: const ValueKey('lan-pair-error'),
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
              ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => _close(paired),
            child: Text(paired == null ? l.cancel : l.wallpaperSyncV2Done),
          ),
        ],
      );
    },
  );
}
