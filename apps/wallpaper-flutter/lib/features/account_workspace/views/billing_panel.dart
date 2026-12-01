import 'package:material_ui/material_ui.dart';

import '../../../l10n/l10n.dart';
import '../../../widgets/pages/page_components.dart';
import '../controller.dart';

class CloudBillingPanel extends StatelessWidget {
  const CloudBillingPanel({required this.controller, super.key});

  final AccountWorkspaceController controller;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final zh = Localizations.localeOf(context).languageCode == 'zh';
    final status = controller.billingStatus;
    final available = status?.available == true;
    final busy = controller.accountDataBusy || controller.syncBusy;
    final pending =
        status?.checkoutPending == true || controller.checkoutPolling;
    final activeLifetime =
        status?.lifetime == true ||
        controller.syncPlanName?.toLowerCase() == 'lifetime';
    return TonalSection(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  l10n.cloudSubscription,
                  style: Theme.of(context).textTheme.titleMedium,
                ),
              ),
              IconButton(
                tooltip: l10n.refreshSubscription,
                onPressed: busy ? null : controller.refreshBilling,
                icon: const Icon(Icons.refresh),
              ),
            ],
          ),
          Text(
            activeLifetime
                ? (zh
                      ? '此账户已永久激活 Still Cloud（元数据、偏好与壁纸记录映射跨设备同步）。'
                      : 'Still Cloud Lifetime is active on this account (metadata, preferences, and wallpaper record sync across devices).')
                : available
                ? l10n.subscriptionHint
                : l10n.subscriptionUnavailable,
          ),
          if (pending && status?.hasActiveSubscription != true) ...[
            const SizedBox(height: 10),
            Row(
              children: [
                const SizedBox.square(
                  dimension: 14,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    zh ? '正在确认付款状态，完成后将自动开启云同步…' : 'Confirming payment — Cloud sync will unlock automatically once confirmed…',
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                ),
              ],
            ),
          ],
          if (controller.billingError != null) ...[
            const SizedBox(height: 8),
            Text(
              l10n.subscriptionFailed,
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
          ],
          if (available) ...[
            const SizedBox(height: 16),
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
