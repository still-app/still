import 'package:material_ui/material_ui.dart';

import '../../../l10n/l10n.dart';
import '../../../theme/still_components.dart';
import '../../../theme/still_design_system.dart';
import '../controller.dart';

class CloudBillingPanel extends StatelessWidget {
  const CloudBillingPanel({required this.controller, super.key});

  final AccountWorkspaceController controller;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final status = controller.billingStatus;
    final available = status?.available == true;
    final busy = controller.accountDataBusy || controller.authBusy;
    final pending =
        status?.checkoutPending == true || controller.checkoutPolling;
    final activeLifetime =
        status?.lifetime == true ||
        controller.syncPlanName?.toLowerCase() == 'lifetime';
    return StillSurfaceCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          StillSectionHeader(
            title: l10n.cloudSubscription,
            trailing: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (activeLifetime)
                  StillStatusBadge(
                    label: l10n.accountPlanLifetime,
                    tone: StillBadgeTone.positive,
                    icon: Icons.verified_outlined,
                  ),
                IconButton(
                  tooltip: l10n.refreshSubscription,
                  onPressed: busy ? null : controller.refreshBilling,
                  icon: const Icon(Icons.refresh),
                ),
              ],
            ),
          ),
          const SizedBox(height: StillSpace.xs),
          Text(
            activeLifetime
                ? l10n.billingLifetimeActiveSummary
                : available
                ? l10n.subscriptionHint
                : l10n.subscriptionUnavailable,
          ),
          if (pending && status?.hasActiveSubscription != true) ...[
            const SizedBox(height: StillSpace.sm),
            Row(
              children: [
                const SizedBox.square(
                  dimension: 14,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    l10n.billingCheckoutConfirming,
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                ),
              ],
            ),
          ],
          if (controller.billingError != null) ...[
            const SizedBox(height: StillSpace.xs),
            Text(
              l10n.subscriptionFailed,
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
          ],
          if (available) ...[
            const SizedBox(height: StillSpace.md),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                if (status?.hasActiveSubscription != true && !activeLifetime)
                  FilledButton(
                    onPressed: busy
                        ? null
                        : controller.openSubscriptionCheckout,
                    child: Text(l10n.purchaseSubscription),
                  ),
                if (status?.canManage == true)
                  OutlinedButton(
                    onPressed: busy ? null : controller.openSubscriptionPortal,
                    child: Text(l10n.manageSubscription),
                  ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}
