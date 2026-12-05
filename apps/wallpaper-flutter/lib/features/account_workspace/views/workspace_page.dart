import 'package:material_ui/material_ui.dart';

import '../../../l10n/l10n.dart';
import '../../../models/app_state_models.dart';
import '../../../services/sync_service.dart';
import '../../../theme/still_components.dart';
import '../../../theme/still_design_system.dart';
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
    final plan = controller.syncPlanName?.toLowerCase();
    return switch (plan) {
      'lifetime' => l10n.accountPlanLifetime,
      'free' => l10n.accountPlanFree,
      'preview' => l10n.accountPlanPreview,
      'self_hosted' => l10n.accountPlanSelfHosted,
      final String other when other.isNotEmpty => other,
      _ => l10n.syncChangesHint,
    };
  }

  Widget _build(BuildContext context) {
    final l10n = context.l10n;
    final suppressPaymentError =
        controller.syncError == 'sync_entitlement_required' &&
        controller.billingSupported;
    final visibleSyncError = suppressPaymentError ? null : controller.syncError;
    final heroCard = _buildHeroCard(context, l10n, visibleSyncError);
    final socialCard = _buildSocialProvidersCard(context, l10n);
    final errorBanner = visibleSyncError == null
        ? null
        : StillInfoBanner(
            icon: Icons.error_outline,
            isError: true,
            message: localizedSyncError(l10n, visibleSyncError),
          );
    final dataNoticeBanner = _buildDataStatusBanner(context, l10n);
    final syncSettingsCard = _buildCloudSyncCard(
      context,
      l10n,
      visibleSyncError,
    );
    final syncCategoriesCard = controller.signedIn
        ? _buildSyncCategoriesCard(context, l10n)
        : null;
    final devicesCard = controller.signedIn
        ? SyncDevicesPanel(controller: controller)
        : null;
    final billingCard = controller.billingSupported
        ? CloudBillingPanel(controller: controller)
        : null;
    final dataCard = controller.accountDataAvailable
        ? _buildAccountDataCard(context, l10n)
        : null;

    return PageFrame(
      pageKey: 'page-account-sync',
      title: l10n.navAccountSync,
      description: l10n.accountSyncDescription,
      actions: [
        if (controller.signedIn && controller.syncEnabled)
          IconButton(
            key: const ValueKey('sync-now-button'),
            tooltip: l10n.syncNow,
            onPressed: controller.syncing || controller.authBusy
                ? null
                : controller.synchronizeNow,
            icon: controller.syncing
                ? const SizedBox.square(
                    dimension: 20,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.sync),
          ),
      ],
      child: LayoutBuilder(
        builder: (context, bounds) {
          final wide = bounds.maxWidth >= 840;
          final leftColumn = <Widget>[
            syncSettingsCard,
            if (syncCategoriesCard != null) syncCategoriesCard,
          ];
          final rightColumn = <Widget>[
            if (devicesCard != null) devicesCard,
            if (billingCard != null) billingCard,
            if (dataCard != null) dataCard,
          ];
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              heroCard,
              if (socialCard != null) ...[
                const SizedBox(height: StillSpace.md),
                socialCard,
              ],
              if (errorBanner != null) ...[
                const SizedBox(height: StillSpace.sm),
                errorBanner,
              ],
              if (dataNoticeBanner != null) ...[
                const SizedBox(height: StillSpace.md),
                dataNoticeBanner,
              ],
              const SizedBox(height: StillSpace.md),
              if (wide && rightColumn.isNotEmpty)
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(flex: 5, child: _spacedColumn(leftColumn)),
                    const SizedBox(width: StillSpace.md),
                    Expanded(flex: 6, child: _spacedColumn(rightColumn)),
                  ],
                )
              else
                _spacedColumn([...leftColumn, ...rightColumn]),
              if (extensions != null) ...[
                const SizedBox(height: StillSpace.md),
                extensions!(context),
              ],
            ],
          );
        },
      ),
    );
  }

  Widget _spacedColumn(List<Widget> items) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      for (var i = 0; i < items.length; i++) ...[
        items[i],
        if (i < items.length - 1) const SizedBox(height: StillSpace.md),
      ],
    ],
  );

  Widget _buildHeroCard(
    BuildContext context,
    AppLocalizations l10n,
    String? visibleSyncError,
  ) {
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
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
    final healthBadge = !controller.signedIn
        ? null
        : visibleSyncError != null
        ? StillStatusBadge(
            label: localizedSyncError(l10n, visibleSyncError),
            tone: StillBadgeTone.warning,
            icon: Icons.error_outline,
          )
        : !controller.syncEnabled
        ? StillStatusBadge(
            label: l10n.localDataOnlyHint,
            tone: StillBadgeTone.neutral,
            icon: Icons.cloud_off_outlined,
          )
        : controller.lastSyncAt == null
        ? StillStatusBadge(
            label: l10n.syncNeverRun,
            tone: StillBadgeTone.neutral,
            icon: Icons.cloud_outlined,
          )
        : StillStatusBadge(
            label: l10n.syncHealthy,
            tone: StillBadgeTone.positive,
            icon: Icons.cloud_done_outlined,
          );
    return StillSurfaceCard(
      highlighted: true,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final accountInfo = Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Container(
                width: 44,
                height: 44,
                decoration: BoxDecoration(
                  color: scheme.onSurface.withValues(
                    alpha: controller.signedIn ? 0.12 : 0.06,
                  ),
                ),
                child: Icon(
                  controller.signedIn ? Icons.person : Icons.person_outline,
                  size: 24,
                  color: scheme.onSurface,
                ),
              ),
              const SizedBox(width: StillSpace.md),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Flexible(
                          child: Text(
                            accountTitle,
                            style: textTheme.titleMedium,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        if (healthBadge != null) ...[
                          const SizedBox(width: StillSpace.xs),
                          healthBadge,
                        ],
                      ],
                    ),
                    const SizedBox(height: 4),
                    Text(
                      accountSubtitle,
                      style: textTheme.bodySmall?.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          );
          final accountActions = _buildAccountActions(context, l10n);
          final stack =
              constraints.maxWidth < 640 ||
              MediaQuery.textScalerOf(context).scale(1) > 1.15;
          if (stack) {
            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                accountInfo,
                const SizedBox(height: StillSpace.md),
                accountActions,
              ],
            );
          }
          return Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Expanded(child: accountInfo),
              const SizedBox(width: StillSpace.md),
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
    );
  }

  Widget _buildAccountActions(BuildContext context, AppLocalizations l10n) {
    if (controller.authBusy) {
      return const SizedBox.square(
        dimension: 22,
        child: CircularProgressIndicator(strokeWidth: 2),
      );
    }
    if (controller.signedIn) {
      return OutlinedButton(
        onPressed: controller.accountDataBusy ? null : controller.signOut,
        child: Text(l10n.signOut),
      );
    }
    if (controller.configuredAuthMode == SyncAuthMode.password) {
      return Wrap(
        spacing: 8,
        runSpacing: 8,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          if (controller.syncConfigurable)
            TextButton(
              key: const ValueKey('configure-sync-service'),
              onPressed: () => configureSyncService(context, controller),
              child: Text(l10n.configureSync),
            ),
          FilledButton(
            onPressed: controller.syncAvailable
                ? () => _startSignIn(context)
                : null,
            child: Text(l10n.signInOrCreate),
          ),
        ],
      );
    }
    return Wrap(
      spacing: 8,
      runSpacing: 8,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        if (controller.syncConfigurable)
          TextButton(
            key: const ValueKey('configure-sync-service'),
            onPressed: () => configureSyncService(context, controller),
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
  }

  Widget? _buildSocialProvidersCard(
    BuildContext context,
    AppLocalizations l10n,
  ) {
    if (controller.signedIn ||
        !controller.syncAvailable ||
        controller.configuredAuthMode != SyncAuthMode.oidc ||
        controller.socialLoginProviders.isEmpty) {
      return null;
    }
    return StillSurfaceCard(
      key: const ValueKey('account-social-providers'),
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
      child: Wrap(
        spacing: 8,
        runSpacing: 8,
        children: [
          for (final provider in controller.socialLoginProviders)
            OutlinedButton.icon(
              key: ValueKey('social-login-$provider'),
              onPressed: controller.authBusy
                  ? null
                  : () => controller.signIn(idpHint: provider),
              icon: Icon(_socialProviderIcon(provider), size: 18),
              label: Text(
                l10n.continueWithProvider(_socialProviderLabel(provider)),
              ),
            ),
        ],
      ),
    );
  }

  Widget? _buildDataStatusBanner(BuildContext context, AppLocalizations l10n) {
    if (controller.accountDataNotice == null &&
        controller.accountDataError == null) {
      return null;
    }
    final isError = controller.accountDataError != null;
    final title = switch (controller.accountDataError) {
      'billing_account_in_use' => l10n.accountDeletionSubscriptionActive,
      'billing_unavailable' => l10n.subscriptionFailed,
      _ =>
        controller.accountDataNotice == 'deleted'
            ? l10n.accountDeleted
            : controller.accountDataNotice != null
            ? l10n.accountExportComplete
            : l10n.accountDataOperationFailed,
    };
    final pathDetail =
        controller.accountDataNotice != null &&
            controller.accountDataNotice != 'deleted'
        ? '\n${readableFolderPath(controller.accountDataNotice!)}'
        : '';
    return KeyedSubtree(
      key: const ValueKey('account-data-status'),
      child: StillInfoBanner(
        icon: isError ? Icons.error_outline : Icons.check_circle_outline,
        isError: isError,
        message: '$title$pathDetail',
      ),
    );
  }

  Widget _buildCloudSyncCard(
    BuildContext context,
    AppLocalizations l10n,
    String? visibleSyncError,
  ) => StillSurfaceCard(
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        StillGlassSwitchListTile(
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
        if (controller.signedIn && controller.lastSyncAt != null) ...[
          const SizedBox(height: StillSpace.xs),
          Row(
            children: [
              Icon(
                visibleSyncError != null || !controller.syncEnabled
                    ? Icons.cloud_off_outlined
                    : Icons.schedule_outlined,
                size: 16,
                color: visibleSyncError != null
                    ? Theme.of(context).colorScheme.error
                    : Theme.of(context).colorScheme.onSurfaceVariant,
              ),
              const SizedBox(width: StillSpace.xs),
              Expanded(
                child: Text(
                  l10n.syncLastRun(
                    relativeTimeLabel(l10n, controller.lastSyncAt!),
                    controller.syncDeviceCount,
                  ),
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ),
            ],
          ),
        ],
      ],
    ),
  );

  Widget _buildSyncCategoriesCard(
    BuildContext context,
    AppLocalizations l10n,
  ) => StillSurfaceCard(
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        StillSectionHeader(title: l10n.syncItems),
        const SizedBox(height: StillSpace.xs),
        for (final category in SyncCategory.values)
          CheckboxListTile(
            contentPadding: EdgeInsets.zero,
            title: Text(syncCategoryLabel(l10n, category)),
            subtitle: category == SyncCategory.preferences
                ? Text(l10n.syncPreferencesHint)
                : null,
            value: controller.syncCategoryEnabled(category),
            onChanged: controller.syncEnabled
                ? (value) =>
                      controller.setSyncCategory(category, value ?? false)
                : null,
          ),
      ],
    ),
  );

  Widget _buildAccountDataCard(BuildContext context, AppLocalizations l10n) =>
      StillSurfaceCard(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            StillSectionHeader(
              title: l10n.accountDataTitle,
              subtitle: l10n.accountDataDescription,
            ),
            const SizedBox(height: StillSpace.md),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                FilledButton.icon(
                  key: const ValueKey('export-account-data'),
                  onPressed: controller.accountDataBusy || controller.authBusy
                      ? null
                      : controller.exportCloudAccountData,
                  icon: controller.accountDataBusy
                      ? const SizedBox.square(
                          dimension: 16,
                          child: CircularProgressIndicator(strokeWidth: 2),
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
                  onPressed: controller.accountDataBusy || controller.authBusy
                      ? null
                      : () => confirmDeleteCloudAccount(context, controller),
                  icon: const Icon(Icons.delete_outline),
                  label: Text(l10n.deleteCloudAccount),
                ),
              ],
            ),
          ],
        ),
      );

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
