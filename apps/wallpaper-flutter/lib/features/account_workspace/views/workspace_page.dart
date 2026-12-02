import 'package:material_ui/material_ui.dart';

import '../../../l10n/l10n.dart';
import '../../../models/app_state_models.dart';
import '../../../services/sync_service.dart';
import '../../../widgets/pages/page_components.dart';
import '../../../widgets/pages/page_labels.dart';
import '../../../widgets/still_glass_switch.dart';
import '../controller.dart';
import 'billing_panel.dart';
import 'configuration_dialog.dart';
import 'delete_account_dialog.dart';
import 'devices_panel.dart';
import 'password_auth_dialog.dart';

class AccountWorkspacePage extends StatefulWidget {
  const AccountWorkspacePage({
    super.key,
    required this.controller,
    this.extensions,
  });

  final AccountWorkspaceController controller;
  final WidgetBuilder? extensions;

  @override
  State<AccountWorkspacePage> createState() => _AccountWorkspacePageState();
}

class _AccountWorkspacePageState extends State<AccountWorkspacePage>
    with WidgetsBindingObserver {
  AccountWorkspaceController get controller => widget.controller;
  WidgetBuilder? get extensions => widget.extensions;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      controller.handleAppResumed();
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: controller,
    builder: (context, _) => _build(context),
  );

  String _planSubtitle(BuildContext context) {
    final l10n = context.l10n;
    final zh = Localizations.localeOf(context).languageCode == 'zh';
    final plan = controller.syncPlanName?.toLowerCase();
    return switch (plan) {
      'lifetime' => zh ? 'Still Cloud 永久买断' : 'Still Cloud Lifetime',
      'free' => zh ? '免费本地账户（未开通云同步）' : 'Free account (Cloud sync inactive)',
      'preview' => zh ? 'Still Cloud 预览体验' : 'Still Cloud Preview',
      'self_hosted' => zh ? '自托管服务器' : 'Self-hosted server',
      final String other when other.isNotEmpty => other,
      _ => l10n.syncChangesHint,
    };
  }

  Widget _build(BuildContext context) {
    final l10n = context.l10n;
    final accountTitle = controller.signedIn
        ? controller.syncAccountDisplayName ?? l10n.notSignedIn
        : controller.syncAvailable
        ? l10n.notSignedIn
        : l10n.syncServiceUnavailable;
    final accountSubtitle = controller.signedIn
        ? _planSubtitle(context)
        : controller.syncAvailable
        ? l10n.signInSyncHint
        : l10n.syncServiceUnavailableHint;
    final suppressPaymentError =
        controller.syncError == 'sync_entitlement_required' &&
        controller.billingSupported;
    final visibleSyncError = suppressPaymentError ? null : controller.syncError;
    return PageFrame(
      pageKey: 'page-account-sync',
      title: l10n.navAccountSync,
      description: l10n.accountSyncDescription,
      actions: [
        if (controller.signedIn && controller.syncEnabled)
          IconButton(
            key: const ValueKey('sync-now-button'),
            tooltip: l10n.syncNow,
            onPressed: controller.syncBusy ? null : controller.synchronizeNow,
            icon: controller.syncBusy
                ? const SizedBox.square(
                    dimension: 20,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.sync),
          ),
      ],
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          TonalSection(
            padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
            child: LayoutBuilder(
              builder: (context, constraints) {
                final textTheme = Theme.of(context).textTheme;
                final colorScheme = Theme.of(context).colorScheme;
                final accountInfo = Row(
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    Icon(
                      controller.signedIn ? Icons.person : Icons.person_outline,
                      size: 30,
                    ),
                    const SizedBox(width: 16),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(accountTitle, style: textTheme.titleMedium),
                          const SizedBox(height: 2),
                          Text(
                            accountSubtitle,
                            style: textTheme.bodySmall?.copyWith(
                              color: colorScheme.onSurfaceVariant,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                );
                final accountActions = controller.syncBusy
                    ? const SizedBox.square(
                        dimension: 22,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : controller.signedIn
                    ? OutlinedButton(
                        onPressed: controller.accountDataBusy
                            ? null
                            : controller.signOut,
                        child: Text(l10n.signOut),
                      )
                    : controller.configuredAuthMode == SyncAuthMode.password
                    ? Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          if (controller.syncConfigurable)
                            TextButton(
                              key: const ValueKey('configure-sync-service'),
                              onPressed: () =>
                                  configureSyncService(context, controller),
                              child: Text(l10n.configureSync),
                            ),
                          FilledButton(
                            onPressed: controller.syncAvailable
                                ? () => _startSignIn(context)
                                : null,
                            child: Text(l10n.signInOrCreate),
                          ),
                        ],
                      )
                    : Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          if (controller.syncConfigurable)
                            TextButton(
                              key: const ValueKey('configure-sync-service'),
                              onPressed: () =>
                                  configureSyncService(context, controller),
                              child: Text(
                                controller.isOfficialCloud
                                    ? l10n.useSelfHostedServer
                                    : l10n.configureSync,
                              ),
                            ),
                          OutlinedButton(
                            key: const ValueKey('account-register-button'),
                            onPressed: controller.syncAvailable
                                ? () => controller.signIn(register: true)
                                : null,
                            child: Text(l10n.createAccount),
                          ),
                          FilledButton(
                            key: const ValueKey('account-sign-in-button'),
                            onPressed: controller.syncAvailable
                                ? () => _startSignIn(context)
                                : null,
                            child: Text(l10n.signIn),
                          ),
                        ],
                      );
                final stack =
                    constraints.maxWidth < 640 ||
                    MediaQuery.textScalerOf(context).scale(1) > 1.15;
                if (stack) {
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      accountInfo,
                      const SizedBox(height: 12),
                      accountActions,
                    ],
                  );
                }
                return Row(
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    Expanded(child: accountInfo),
                    const SizedBox(width: 16),
                    ConstrainedBox(
                      constraints: BoxConstraints(
                        maxWidth: constraints.maxWidth * 0.55,
                      ),
                      child: accountActions,
                    ),
                  ],
                );
              },
            ),
          ),
          if (!controller.signedIn &&
              controller.syncAvailable &&
              controller.configuredAuthMode == SyncAuthMode.oidc &&
              controller.socialLoginProviders.isNotEmpty) ...[
            const SizedBox(height: 12),
            TonalSection(
              key: const ValueKey('account-social-providers'),
              padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
              child: Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final provider in controller.socialLoginProviders)
                    OutlinedButton.icon(
                      key: ValueKey('social-login-$provider'),
                      onPressed: controller.syncBusy
                          ? null
                          : () => controller.signIn(idpHint: provider),
                      icon: Icon(_socialProviderIcon(provider), size: 18),
                      label: Text(
                        l10n.continueWithProvider(
                          _socialProviderLabel(provider),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ],
          if (visibleSyncError != null) ...[
            const SizedBox(height: 8),
            Text(
              localizedSyncError(l10n, visibleSyncError),
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
          ],
          if (controller.accountDataNotice != null ||
              controller.accountDataError != null) ...[
            const SizedBox(height: 12),
            TonalSection(
              key: const ValueKey('account-data-status'),
              padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 8),
              child: ListTile(
                contentPadding: EdgeInsets.zero,
                leading: Icon(
                  controller.accountDataError == null
                      ? Icons.check_circle_outline
                      : Icons.error_outline,
                  color: controller.accountDataError == null
                      ? Theme.of(context).colorScheme.primary
                      : Theme.of(context).colorScheme.error,
                ),
                title: Text(switch (controller.accountDataError) {
                  'billing_account_in_use' =>
                    l10n.accountDeletionSubscriptionActive,
                  'billing_unavailable' => l10n.subscriptionFailed,
                  _ =>
                    controller.accountDataNotice == 'deleted'
                        ? l10n.accountDeleted
                        : controller.accountDataNotice != null
                        ? l10n.accountExportComplete
                        : l10n.accountDataOperationFailed,
                }),
                subtitle:
                    controller.accountDataNotice != null &&
                        controller.accountDataNotice != 'deleted'
                    ? Text(
                        readableFolderPath(controller.accountDataNotice!),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      )
                    : null,
              ),
            ),
          ],
          if (controller.signedIn) ...[
            const SizedBox(height: 12),
            TonalSection(
              padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
              child: ListTile(
                contentPadding: EdgeInsets.zero,
                leading: Icon(
                  visibleSyncError != null || !controller.syncEnabled
                      ? Icons.cloud_off_outlined
                      : controller.lastSyncAt == null
                      ? Icons.cloud_outlined
                      : Icons.cloud_done_outlined,
                  color: visibleSyncError != null
                      ? Theme.of(context).colorScheme.error
                      : null,
                ),
                title: Text(
                  visibleSyncError != null
                      ? localizedSyncError(l10n, visibleSyncError)
                      : !controller.syncEnabled
                      ? l10n.localDataOnlyHint
                      : controller.lastSyncAt == null
                      ? l10n.syncNeverRun
                      : l10n.syncHealthy,
                ),
                subtitle: controller.lastSyncAt == null
                    ? null
                    : Text(
                        l10n.syncLastRun(
                          relativeTimeLabel(l10n, controller.lastSyncAt!),
                          controller.syncDeviceCount,
                        ),
                      ),
              ),
            ),
            const SizedBox(height: 12),
            SyncDevicesPanel(controller: controller),
          ],
          if (controller.billingSupported) ...[
            const SizedBox(height: 12),
            CloudBillingPanel(controller: controller),
          ],
          const SizedBox(height: 12),
          TonalSection(
            child: StillGlassSwitchListTile(
              contentPadding: EdgeInsets.zero,
              secondary: const Icon(Icons.cloud_outlined),
              title: Text(l10n.cloudSync),
              subtitle: Text(
                !controller.signedIn
                    ? l10n.signInRequired
                    : controller.syncEnabled
                    ? l10n.syncChangesHint
                    : l10n.localDataOnlyHint,
              ),
              value: controller.syncEnabled,
              onChanged: controller.signedIn ? controller.setSyncEnabled : null,
            ),
          ),
          if (controller.signedIn) ...[
            const SizedBox(height: 12),
            TonalSection(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    l10n.syncItems,
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                  const SizedBox(height: 8),
                  for (final category in SyncCategory.values)
                    CheckboxListTile(
                      contentPadding: EdgeInsets.zero,
                      title: Text(syncCategoryLabel(l10n, category)),
                      subtitle: category == SyncCategory.preferences
                          ? Text(l10n.syncPreferencesHint)
                          : null,
                      value: controller.syncCategoryEnabled(category),
                      onChanged: controller.syncEnabled
                          ? (value) => controller.setSyncCategory(
                              category,
                              value ?? false,
                            )
                          : null,
                    ),
                ],
              ),
            ),
          ],
          if (controller.accountDataAvailable) ...[
            const SizedBox(height: 12),
            TonalSection(
              padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 18),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    l10n.accountDataTitle,
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                  const SizedBox(height: 4),
                  Text(
                    l10n.accountDataDescription,
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(
                      color: Theme.of(context).colorScheme.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(height: 16),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      FilledButton.icon(
                        key: const ValueKey('export-account-data'),
                        onPressed:
                            controller.accountDataBusy || controller.syncBusy
                            ? null
                            : controller.exportCloudAccountData,
                        icon: controller.accountDataBusy
                            ? const SizedBox.square(
                                dimension: 16,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                ),
                              )
                            : const Icon(Icons.download_outlined),
                        label: Text(
                          controller.accountDataBusy
                              ? l10n.exportingAccountData
                              : l10n.exportAccountData,
                        ),
                      ),
                      TextButton.icon(
                        key: const ValueKey('delete-cloud-account'),
                        style: TextButton.styleFrom(
                          foregroundColor: Theme.of(context).colorScheme.error,
                        ),
                        onPressed:
                            controller.accountDataBusy || controller.syncBusy
                            ? null
                            : () => confirmDeleteCloudAccount(
                                context,
                                controller,
                              ),
                        icon: const Icon(Icons.delete_outline),
                        label: Text(l10n.deleteCloudAccount),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ],
          if (extensions != null) extensions!(context),
        ],
      ),
    );
  }

  Future<void> _startSignIn(BuildContext context) async {
    if (controller.configuredAuthMode == SyncAuthMode.password) {
      await showPasswordAuthDialog(context, controller);
      return;
    }
    await controller.signIn();
  }

  static IconData _socialProviderIcon(String provider) => switch (provider) {
    'google' => Icons.g_mobiledata_rounded,
    'apple' => Icons.apple,
    'github' => Icons.code,
    _ => Icons.login,
  };

  static String _socialProviderLabel(String provider) => switch (provider) {
    'google' => 'Google',
    'apple' => 'Apple',
    'github' => 'GitHub',
    'microsoft' => 'Microsoft',
    _ =>
      provider.isEmpty
          ? provider
          : '${provider[0].toUpperCase()}${provider.substring(1)}',
  };
}
