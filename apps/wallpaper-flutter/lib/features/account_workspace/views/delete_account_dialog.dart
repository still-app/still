import 'package:material_ui/material_ui.dart';

import '../../../l10n/l10n.dart';
import '../../../widgets/still_glass_dialog.dart';
import '../controller.dart';

Future<void> confirmDeleteCloudAccount(
  BuildContext context,
  AccountWorkspaceController controller,
) async {
  final confirmed = await showStillDialog<bool>(
    context: context,
    builder: (context) => _DeleteCloudAccountDialog(
      hasSubscription: controller.billingStatus?.canManage == true,
    ),
  );
  if (confirmed == true) await controller.deleteCloudAccount();
}

class _DeleteCloudAccountDialog extends StatefulWidget {
  const _DeleteCloudAccountDialog({required this.hasSubscription});

  final bool hasSubscription;

  @override
  State<_DeleteCloudAccountDialog> createState() =>
      _DeleteCloudAccountDialogState();
}

class _DeleteCloudAccountDialogState extends State<_DeleteCloudAccountDialog> {
  final _controller = TextEditingController();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return StillGlassDialog(
      title: l10n.deleteCloudAccountTitle,
      maxWidth: 480,
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(l10n.deleteCloudAccountDescription),
          if (widget.hasSubscription) ...[
            const SizedBox(height: 12),
            Text(l10n.deleteAccountSubscriptionHint),
          ],
          const SizedBox(height: 20),
          TextField(
            key: const ValueKey('delete-cloud-account-confirmation'),
            controller: _controller,
            autofocus: true,
            autocorrect: false,
            enableSuggestions: false,
            decoration: InputDecoration(
              labelText: l10n.deleteCloudAccountInstruction,
            ),
            onChanged: (_) => setState(() {}),
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context, false),
          child: Text(l10n.cancel),
        ),
        FilledButton(
          key: const ValueKey('confirm-delete-cloud-account'),
          style: FilledButton.styleFrom(
            backgroundColor: Theme.of(context).colorScheme.error,
            foregroundColor: Theme.of(context).colorScheme.onError,
          ),
          onPressed: _controller.text == l10n.deleteCloudAccountConfirmation
              ? () => Navigator.pop(context, true)
              : null,
          child: Text(l10n.deleteCloudAccountConfirmAction),
        ),
      ],
    );
  }
}
