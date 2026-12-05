import 'dart:math' as math;

import 'package:flutter/rendering.dart';
import 'package:material_ui/material_ui.dart';

import '../../../l10n/l10n.dart';
import '../../../services/app_update_service.dart';
import '../../../services/external_link.dart';
import '../../../theme/still_components.dart';
import '../../../theme/still_design_system.dart';
import '../../../widgets/pages/page_components.dart';
import '../../../widgets/still_glass_switch.dart';
import '../controller.dart';
import 'portable_data_panel.dart';
import 'vespera_dedication_card.dart';
import 'view_labels.dart';

class SettingsWorkspacePage extends StatelessWidget {
  const SettingsWorkspacePage({
    super.key,
    required this.controller,
    this.libraryStatus,
    this.displayDefaults,
    this.extensions,
  });

  final SettingsWorkspaceController controller;
  final WidgetBuilder? libraryStatus, displayDefaults, extensions;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: controller,
    builder: (context, _) => _build(context),
  );

  Widget _build(BuildContext context) {
    final l10n = context.l10n;
    return PageFrame(
      pageKey: 'page-settings',
      title: l10n.navSettings,
      description: l10n.settingsDescription,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final behavior = TonalSection(
            child: Column(
              children: [
                StillGlassSwitchListTile(
                  key: const ValueKey('launch-at-startup'),
                  contentPadding: EdgeInsets.zero,
                  secondary: controller.startupBusy
                      ? const SizedBox.square(
                          dimension: 22,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.power_settings_new_outlined),
                  title: Text(l10n.launchAtStartup),
                  subtitle: Text(
                    controller.startupError == null
                        ? l10n.launchAtStartupDescription
                        : l10n.startupOperationFailed,
                    style: controller.startupError == null
                        ? null
                        : TextStyle(color: Theme.of(context).colorScheme.error),
                  ),
                  value: controller.launchAtStartup,
                  onChanged: !controller.accepting || controller.startupBusy
                      ? null
                      : controller.setLaunchAtStartup,
                ),
                StillGlassSwitchListTile(
                  key: const ValueKey('wifi-only'),
                  contentPadding: EdgeInsets.zero,
                  secondary: const Icon(Icons.wifi_outlined),
                  title: Text(l10n.wifiOnly),
                  subtitle: Text(l10n.wifiOnlyHint),
                  value: controller.wifiOnly,
                  onChanged: controller.accepting
                      ? controller.setWifiOnly
                      : null,
                ),
                const SizedBox(height: 16),
                DropdownButtonFormField<String>(
                  key: const ValueKey('import-min-resolution'),
                  initialValue: controller.importMinResolution,
                  isExpanded: true,
                  borderRadius: BorderRadius.zero,
                  elevation: 0,
                  decoration: InputDecoration(
                    labelText: l10n.importMinResolution,
                  ),
                  items: [
                    DropdownMenuItem(
                      value: 'matchDisplay',
                      child: Text(
                        l10n.resolutionMatchDisplay,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    DropdownMenuItem(
                      value: 'fhd',
                      child: Text(
                        l10n.resolutionFhd,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    DropdownMenuItem(
                      value: 'qhd',
                      child: Text(
                        l10n.resolutionQhd,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    DropdownMenuItem(
                      value: 'uhd',
                      child: Text(
                        l10n.resolutionUhd,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    DropdownMenuItem(
                      value: 'any',
                      child: Text(
                        l10n.resolutionAny,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ],
                  onChanged: !controller.accepting
                      ? null
                      : (value) {
                          if (value != null) {
                            controller.setImportMinResolution(value);
                          }
                        },
                ),
                const SizedBox(height: 6),
                Text(
                  l10n.importMinResolutionHint,
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: 12),
                StillGlassSwitchListTile(
                  key: const ValueKey('import-landscape-only'),
                  contentPadding: EdgeInsets.zero,
                  secondary: const Icon(Icons.crop_landscape_outlined),
                  title: Text(l10n.importLandscapeOnly),
                  subtitle: Text(l10n.importLandscapeOnlyHint),
                  value: controller.importLandscapeOnly,
                  onChanged: controller.accepting
                      ? controller.setImportLandscapeOnly
                      : null,
                ),
              ],
            ),
          );
          final storage = TonalSection(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                DropdownButtonFormField<String>(
                  key: const ValueKey('download-quality'),
                  initialValue: controller.downloadQuality,
                  isExpanded: true,
                  borderRadius: BorderRadius.zero,
                  elevation: 0,
                  decoration: InputDecoration(labelText: l10n.downloadQuality),
                  items: [
                    DropdownMenuItem(
                      value: 'original',
                      child: Text(
                        l10n.qualityOriginal,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    DropdownMenuItem(
                      value: 'balanced',
                      child: Text(
                        l10n.qualityBalanced,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    DropdownMenuItem(
                      value: 'spaceSaver',
                      child: Text(
                        l10n.qualitySpaceSaver,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ],
                  onChanged: !controller.accepting
                      ? null
                      : (value) {
                          if (value != null)
                            controller.setDownloadQuality(value);
                        },
                ),
                const SizedBox(height: 6),
                Text(
                  l10n.downloadQualityHint,
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: 20),
                DropdownButtonFormField<String>(
                  key: const ValueKey('gallery-tile-size'),
                  initialValue: controller.galleryTileSize,
                  isExpanded: true,
                  borderRadius: BorderRadius.zero,
                  elevation: 0,
                  decoration: InputDecoration(labelText: l10n.galleryTileSize),
                  items: [
                    DropdownMenuItem(
                      value: 'compact',
                      child: Text(
                        l10n.tileSizeCompact,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    DropdownMenuItem(
                      value: 'comfortable',
                      child: Text(
                        l10n.tileSizeComfortable,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    DropdownMenuItem(
                      value: 'large',
                      child: Text(
                        l10n.tileSizeLarge,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ],
                  onChanged: !controller.accepting
                      ? null
                      : (value) {
                          if (value != null) {
                            controller.setGalleryTileSize(value);
                          }
                        },
                ),
                const SizedBox(height: 6),
                Text(
                  l10n.galleryTileSizeHint,
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: 20),
                DropdownButtonFormField<String>(
                  key: const ValueKey('language-selector'),
                  initialValue: controller.localePreference,
                  isExpanded: true,
                  borderRadius: BorderRadius.zero,
                  elevation: 0,
                  decoration: InputDecoration(labelText: l10n.language),
                  items: [
                    DropdownMenuItem(
                      value: 'system',
                      child: Text(
                        l10n.languageSystem,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    DropdownMenuItem(
                      value: 'en',
                      child: Text(
                        l10n.languageEnglish,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    DropdownMenuItem(
                      value: 'zh',
                      child: Text(
                        l10n.languageChinese,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    DropdownMenuItem(
                      value: 'zh_Hant',
                      child: Text(
                        l10n.languageChineseTraditional,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    DropdownMenuItem(
                      value: 'ja',
                      child: Text(
                        l10n.languageJapanese,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    DropdownMenuItem(
                      value: 'ko',
                      child: Text(
                        l10n.languageKorean,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    DropdownMenuItem(
                      value: 'de',
                      child: Text(
                        l10n.languageGerman,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    DropdownMenuItem(
                      value: 'fr',
                      child: Text(
                        l10n.languageFrench,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    DropdownMenuItem(
                      value: 'es',
                      child: Text(
                        l10n.languageSpanish,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    DropdownMenuItem(
                      value: 'pt',
                      child: Text(
                        l10n.languagePortuguese,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    DropdownMenuItem(
                      value: 'it',
                      child: Text(
                        l10n.languageItalian,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    DropdownMenuItem(
                      value: 'ru',
                      child: Text(
                        l10n.languageRussian,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    DropdownMenuItem(
                      value: 'ar',
                      child: Text(
                        l10n.languageArabic,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ],
                  onChanged: !controller.accepting
                      ? null
                      : (value) {
                          if (value != null)
                            controller.setLocalePreference(value);
                        },
                ),
                const SizedBox(height: 12),
                Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: TextButton.icon(
                    key: const ValueKey('help-translate-still-link'),
                    onPressed: () =>
                        ExternalLink.open(defaultTranslationsGuideUrl),
                    icon: const Icon(Icons.translate_outlined, size: 18),
                    label: Text(l10n.helpTranslateStill),
                  ),
                ),
                Text(
                  l10n.helpTranslateStillSubtitle,
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: 24),
                Text(
                  l10n.cacheLimit(controller.cacheLimitGb.round()),
                  style: Theme.of(context).textTheme.titleMedium,
                ),
                Slider(
                  value: controller.cacheLimitGb,
                  min: 1,
                  max: 512,
                  divisions: 511,
                  onChanged: controller.accepting
                      ? controller.setCacheLimitGb
                      : null,
                ),
                const SizedBox(height: 8),
                LayoutBuilder(
                  builder: (context, cacheBounds) {
                    final cacheInfo = Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          l10n.cacheUsage(
                            formatByteCount(controller.coreCacheUsage.bytes),
                            controller.coreCacheUsage.fileCount,
                          ),
                          key: const ValueKey('core-cache-usage'),
                          style: Theme.of(context).textTheme.bodyMedium,
                        ),
                        const SizedBox(height: 3),
                        Text(
                          l10n.coreCacheHint,
                          style: Theme.of(context).textTheme.bodySmall
                              ?.copyWith(
                                color: Theme.of(context)
                                    .colorScheme
                                    .onSurfaceVariant,
                              ),
                        ),
                      ],
                    );
                    final clearButton = OutlinedButton.icon(
                      key: const ValueKey('clear-core-cache'),
                      onPressed:
                          !controller.accepting || controller.coreCacheBusy
                          ? null
                          : controller.clearCoreCache,
                      icon: controller.coreCacheClearing
                          ? const SizedBox.square(
                              dimension: 16,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(Icons.delete_sweep_outlined),
                      label: Text(
                        controller.coreCacheClearing
                            ? l10n.clearingCache
                            : l10n.clearCache,
                      ),
                    );
                    final stack =
                        cacheBounds.maxWidth < 420 ||
                        MediaQuery.textScalerOf(context).scale(1) > 1.15;
                    if (stack) {
                      return Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          cacheInfo,
                          const SizedBox(height: 10),
                          clearButton,
                        ],
                      );
                    }
                    return Row(
                      children: [
                        Expanded(child: cacheInfo),
                        const SizedBox(width: 16),
                        clearButton,
                      ],
                    );
                  },
                ),
                if (controller.coreCacheError != null) ...[
                  const SizedBox(height: 8),
                  Text(
                    l10n.cacheOperationFailed,
                    style: Theme.of(context).textTheme.bodySmall
                        ?.copyWith(color: Theme.of(context).colorScheme.error),
                  ),
                ],
                const SizedBox(height: 16),
                if (libraryStatus != null) libraryStatus!(context),
              ],
            ),
          );
          const dedicationCard = VesperaDedicationCard(
            key: ValueKey('settings-dedication-card'),
          );
          final deviceSettings = constraints.maxWidth < 760
              ? Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    behavior,
                    const SizedBox(height: 12),
                    storage,
                    const SizedBox(height: 12),
                    const SizedBox(height: 168, child: dedicationCard),
                  ],
                )
              : _BalancedTwoColumnSettings(
                  leftTop: behavior,
                  leftBottom: dedicationCard,
                  right: storage,
                  textDirection: Directionality.of(context),
                );
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              deviceSettings,
              if (displayDefaults != null) ...[
                const SizedBox(height: 12),
                displayDefaults!(context),
              ],
              const SizedBox(height: 12),
              PortableDataPanel(controller: controller),
              const SizedBox(height: 12),
              _TrayAndStatusBarSection(controller: controller),
              const SizedBox(height: 12),
              _UpdatesSection(controller: controller),
              if (extensions != null) extensions!(context),
            ],
          );
        },
      ),
    );
  }
}

class _TrayAndStatusBarSection extends StatelessWidget {
  const _TrayAndStatusBarSection({required this.controller});
  final SettingsWorkspaceController controller;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final tray = controller.trayMenu;
    return StillSurfaceCard(
      key: const ValueKey('settings-tray-section'),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          StillSectionHeader(
            title: l10n.trayCustomizationTitle,
            subtitle: l10n.trayCustomizationSubtitle,
            trailing: TextButton(
              key: const ValueKey('reset-tray-menu-button'),
              onPressed: controller.accepting && !tray.isDefault
                  ? controller.resetTrayMenuPreferences
                  : null,
              child: Text(l10n.trayResetDefaults),
            ),
          ),
          const SizedBox(height: StillSpace.sm),
          Text(
            l10n.trayMenuItemsHeading,
            style: Theme.of(context).textTheme.labelLarge,
          ),
          const SizedBox(height: StillSpace.xs),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            children: [
              _trayFilterChip(
                key: const ValueKey('tray-pref-current-wallpaper'),
                label: l10n.trayItemCurrentWallpaper,
                selected: tray.showCurrentWallpaper,
                onSelected: (v) => controller.setTrayMenuPreferences(
                  tray.copyWith(showCurrentWallpaper: v),
                ),
              ),
              _trayFilterChip(
                key: const ValueKey('tray-pref-playback'),
                label: l10n.trayItemPlayback,
                selected: tray.showPlayback,
                onSelected: (v) => controller.setTrayMenuPreferences(
                  tray.copyWith(showPlayback: v),
                ),
              ),
              _trayFilterChip(
                key: const ValueKey('tray-pref-next'),
                label: l10n.trayNextWallpaper,
                selected: tray.showNextWallpaper,
                onSelected: (v) => controller.setTrayMenuPreferences(
                  tray.copyWith(showNextWallpaper: v),
                ),
              ),
              _trayFilterChip(
                key: const ValueKey('tray-pref-favorite'),
                label: l10n.trayFavoriteCurrent,
                selected: tray.showFavorite,
                onSelected: (v) => controller.setTrayMenuPreferences(
                  tray.copyWith(showFavorite: v),
                ),
              ),
              _trayFilterChip(
                key: const ValueKey('tray-pref-open-source'),
                label: l10n.goToSource,
                selected: tray.showOpenSource,
                onSelected: (v) => controller.setTrayMenuPreferences(
                  tray.copyWith(showOpenSource: v),
                ),
              ),
              _trayFilterChip(
                key: const ValueKey('tray-pref-widgets'),
                label: l10n.trayWidgetsSubmenu,
                selected: tray.showWidgets,
                onSelected: (v) => controller.setTrayMenuPreferences(
                  tray.copyWith(showWidgets: v),
                ),
              ),
              _trayFilterChip(
                key: const ValueKey('tray-pref-plugins'),
                label: l10n.trayPluginsSubmenu,
                selected: tray.showPlugins,
                onSelected: (v) => controller.setTrayMenuPreferences(
                  tray.copyWith(showPlugins: v),
                ),
              ),
              _trayFilterChip(
                key: const ValueKey('tray-pref-quick-nav'),
                label: l10n.trayQuickNavigationSubmenu,
                selected: tray.showQuickNavigation,
                onSelected: (v) => controller.setTrayMenuPreferences(
                  tray.copyWith(showQuickNavigation: v),
                ),
              ),
            ],
          ),
          const SizedBox(height: StillSpace.md),
          StillGlassSwitchListTile(
            key: const ValueKey('status-bar-visible-switch'),
            contentPadding: EdgeInsets.zero,
            secondary: const Icon(Icons.view_stream_outlined),
            title: Text(l10n.statusBarShowTitle),
            subtitle: Text(l10n.statusBarShowSubtitle),
            value: tray.showStatusBar,
            onChanged: controller.accepting
                ? (v) => controller.setTrayMenuPreferences(
                    tray.copyWith(showStatusBar: v),
                  )
                : null,
          ),
          if (tray.showStatusBar) ...[
            const SizedBox(height: StillSpace.xs),
            Wrap(
              spacing: 8,
              runSpacing: 6,
              children: [
                _trayFilterChip(
                  key: const ValueKey('status-pref-playback'),
                  label: l10n.trayItemPlayback,
                  selected: tray.showStatusBarPlayback,
                  onSelected: (v) => controller.setTrayMenuPreferences(
                    tray.copyWith(showStatusBarPlayback: v),
                  ),
                ),
                _trayFilterChip(
                  key: const ValueKey('status-pref-wallpaper'),
                  label: l10n.trayItemCurrentWallpaper,
                  selected: tray.showStatusBarWallpaper,
                  onSelected: (v) => controller.setTrayMenuPreferences(
                    tray.copyWith(showStatusBarWallpaper: v),
                  ),
                ),
                _trayFilterChip(
                  key: const ValueKey('status-pref-library'),
                  label: l10n.statusBarLibraryCountLabel,
                  selected: tray.showStatusBarLibrary,
                  onSelected: (v) => controller.setTrayMenuPreferences(
                    tray.copyWith(showStatusBarLibrary: v),
                  ),
                ),
                _trayFilterChip(
                  key: const ValueKey('status-pref-widgets'),
                  label: l10n.trayWidgetsSubmenu,
                  selected: tray.showStatusBarWidgets,
                  onSelected: (v) => controller.setTrayMenuPreferences(
                    tray.copyWith(showStatusBarWidgets: v),
                  ),
                ),
                _trayFilterChip(
                  key: const ValueKey('status-pref-sync'),
                  label: l10n.statusBarSyncStatusLabel,
                  selected: tray.showStatusBarSync,
                  onSelected: (v) => controller.setTrayMenuPreferences(
                    tray.copyWith(showStatusBarSync: v),
                  ),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }

  Widget _trayFilterChip({
    required Key key,
    required String label,
    required bool selected,
    required ValueChanged<bool> onSelected,
  }) => FilterChip(
    key: key,
    label: Text(label),
    selected: selected,
    onSelected: controller.accepting ? onSelected : null,
  );
}

class _UpdatesSection extends StatelessWidget {
  const _UpdatesSection({required this.controller});
  final SettingsWorkspaceController controller;

  String _packageManagerHintText(AppLocalizations l10n, String hint) =>
      switch (hint) {
        'flatpak' => l10n.updateManagedByFlatpak,
        'snap' => l10n.updateManagedBySnap,
        'deb' => l10n.updateManagedByDeb,
        _ => l10n.updateManagedByPackageManager,
      };

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final releaseVersion =
        'v${controller.availableRelease?.version ?? controller.currentAppVersion}';
    final statusText = switch (controller.updateStatus) {
      AppUpdateStatus.checking => l10n.checkingForUpdates,
      AppUpdateStatus.available => l10n.updateAvailableStatus(releaseVersion),
      AppUpdateStatus.downloading => l10n.downloadingUpdateStatus(
        releaseVersion,
      ),
      AppUpdateStatus.verifying => l10n.verifyingUpdateStatus,
      AppUpdateStatus.readyToInstall => l10n.updateReadyToInstallStatus(
        releaseVersion,
      ),
      AppUpdateStatus.installing => l10n.installingUpdateStatus,
      AppUpdateStatus.upToDate => l10n.upToDateStatus,
      AppUpdateStatus.error =>
        controller.updateErrorMessage ?? l10n.updateCheckFailed,
      AppUpdateStatus.idle => l10n.currentVersionLabel(
        'v${controller.currentAppVersion}',
      ),
    };
    final hasUpdate = controller.availableRelease != null;
    final busyTransfer =
        controller.downloadingUpdate || controller.installingUpdate;
    return StillSurfaceCard(
      key: const ValueKey('settings-updates-section'),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          LayoutBuilder(
            builder: (context, bounds) {
              final info = Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  const Icon(Icons.system_update_outlined, size: 22),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          '${l10n.updatesTitle} · v${controller.currentAppVersion}',
                          style: theme.textTheme.titleMedium,
                        ),
                        const SizedBox(height: 2),
                        Text(
                          statusText,
                          key: const ValueKey('settings-update-status-text'),
                          style: theme.textTheme.bodySmall?.copyWith(
                            color:
                                controller.updateStatus == AppUpdateStatus.error
                                ? theme.colorScheme.error
                                : (hasUpdate || controller.updateReadyToInstall)
                                ? theme.colorScheme.primary
                                : theme.colorScheme.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              );
              final actions = Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  if (!busyTransfer && !controller.updateReadyToInstall)
                    OutlinedButton.icon(
                      key: const ValueKey('check-for-updates-button'),
                      onPressed:
                          !controller.accepting || controller.checkingForUpdates
                          ? null
                          : controller.checkForUpdates,
                      icon: controller.checkingForUpdates
                          ? const SizedBox.square(
                              dimension: 16,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(Icons.refresh, size: 18),
                      label: Text(
                        controller.checkingForUpdates
                            ? l10n.checkingForUpdates
                            : l10n.checkForUpdates,
                      ),
                    ),
                  if (controller.updateReadyToInstall)
                    FilledButton.icon(
                      key: const ValueKey('install-update-button'),
                      onPressed: controller.accepting
                          ? controller.installStagedUpdate
                          : null,
                      icon: const Icon(Icons.restart_alt, size: 18),
                      label: Text(l10n.restartToInstallUpdate),
                    )
                  else if (busyTransfer && !controller.installingUpdate)
                    OutlinedButton.icon(
                      key: const ValueKey('cancel-update-button'),
                      onPressed: controller.cancelUpdateDownload,
                      icon: const Icon(Icons.close, size: 18),
                      label: Text(l10n.cancel),
                    )
                  else if (controller.updateAvailable ||
                      (hasUpdate &&
                          controller.updateStatus ==
                              AppUpdateStatus.error)) ...[
                    FilledButton.icon(
                      key: const ValueKey('download-update-button'),
                      onPressed: !controller.accepting
                          ? null
                          : controller.canSelfUpdate
                          ? controller.downloadAndStageUpdate
                          : controller.openUpdateDownload,
                      icon: const Icon(Icons.download_outlined, size: 18),
                      label: Text(
                        controller.canSelfUpdate
                            ? l10n.downloadAndInstallUpdate
                            : l10n.downloadUpdate,
                      ),
                    ),
                    if (controller.canSelfUpdate)
                      TextButton(
                        key: const ValueKey('open-update-browser-button'),
                        onPressed: controller.openUpdateDownload,
                        child: Text(l10n.openInBrowser),
                      ),
                  ],
                ],
              );
              if (bounds.maxWidth < 520) {
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [info, const SizedBox(height: 12), actions],
                );
              }
              return Row(
                children: [
                  Expanded(child: info),
                  const SizedBox(width: 16),
                  actions,
                ],
              );
            },
          ),
          if (controller.downloadingUpdate) ...[
            const SizedBox(height: 12),
            LinearProgressIndicator(value: controller.updateDownloadFraction),
            if (controller.updateTotalBytes case final total? when total > 0)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Text(
                  '${formatByteCount(controller.updateReceivedBytes)} / ${formatByteCount(total)}',
                  style: theme.textTheme.bodySmall,
                ),
              ),
          ],
          if (!controller.canSelfUpdate &&
              controller.packageManagerHint != null &&
              hasUpdate) ...[
            const SizedBox(height: 12),
            StillInfoBanner(
              key: const ValueKey('update-package-manager-hint'),
              icon: Icons.inventory_2_outlined,
              message: _packageManagerHintText(
                l10n,
                controller.packageManagerHint!,
              ),
            ),
          ],
          const SizedBox(height: 8),
          StillGlassSwitchListTile(
            key: const ValueKey('auto-check-updates-switch'),
            contentPadding: EdgeInsets.zero,
            secondary: const Icon(Icons.autorenew_outlined),
            title: Text(l10n.autoCheckUpdatesTitle),
            subtitle: Text(l10n.autoCheckUpdatesSubtitle),
            value: controller.autoCheckUpdates,
            onChanged: controller.accepting
                ? controller.setAutoCheckUpdates
                : null,
          ),
        ],
      ),
    );
  }
}

class _BalancedTwoColumnSettings extends MultiChildRenderObjectWidget {
  _BalancedTwoColumnSettings({
    required Widget leftTop,
    required Widget leftBottom,
    required Widget right,
    required this.textDirection,
  }) : super(children: [leftTop, leftBottom, right]);

  static const double spacing = 12.0;
  final TextDirection textDirection;

  @override
  _RenderBalancedTwoColumnSettings createRenderObject(BuildContext context) {
    return _RenderBalancedTwoColumnSettings(textDirection: textDirection);
  }

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderBalancedTwoColumnSettings renderObject,
  ) {
    renderObject.textDirection = textDirection;
  }
}

class _BalancedTwoColumnParentData extends ContainerBoxParentData<RenderBox> {}

class _RenderBalancedTwoColumnSettings extends RenderBox
    with
        ContainerRenderObjectMixin<RenderBox, _BalancedTwoColumnParentData>,
        RenderBoxContainerDefaultsMixin<
          RenderBox,
          _BalancedTwoColumnParentData
        > {
  _RenderBalancedTwoColumnSettings({required TextDirection textDirection})
    : _textDirection = textDirection;

  TextDirection _textDirection;
  set textDirection(TextDirection value) {
    if (_textDirection == value) return;
    _textDirection = value;
    markNeedsLayout();
  }

  @override
  void setupParentData(RenderBox child) {
    if (child.parentData is! _BalancedTwoColumnParentData) {
      child.parentData = _BalancedTwoColumnParentData();
    }
  }

  @override
  void performLayout() {
    final leftTop = firstChild!;
    final leftBottom = childAfter(leftTop)!;
    final right = childAfter(leftBottom)!;
    const spacing = _BalancedTwoColumnSettings.spacing;

    final colWidth = math.max(0.0, (constraints.maxWidth - spacing) / 2);
    right.layout(
      BoxConstraints.tightFor(width: colWidth),
      parentUsesSize: true,
    );
    leftTop.layout(
      BoxConstraints.tightFor(width: colWidth),
      parentUsesSize: true,
    );

    final rightHeight = right.size.height;
    final leftTopHeight = leftTop.size.height;
    final fillHeight = math.max(156.0, rightHeight - leftTopHeight - spacing);
    leftBottom.layout(
      BoxConstraints.tightFor(width: colWidth, height: fillHeight),
      parentUsesSize: true,
    );

    final isRtl = _textDirection == TextDirection.rtl;
    final leftX = isRtl ? colWidth + spacing : 0.0;
    final rightX = isRtl ? 0.0 : colWidth + spacing;

    (leftTop.parentData! as _BalancedTwoColumnParentData).offset = Offset(
      leftX,
      0.0,
    );
    (leftBottom.parentData! as _BalancedTwoColumnParentData).offset = Offset(
      leftX,
      leftTopHeight + spacing,
    );
    (right.parentData! as _BalancedTwoColumnParentData).offset = Offset(
      rightX,
      0.0,
    );

    final totalHeight = math.max(
      rightHeight,
      leftTopHeight + spacing + leftBottom.size.height,
    );
    size = Size(constraints.maxWidth, totalHeight);
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    defaultPaint(context, offset);
  }

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) {
    return defaultHitTestChildren(result, position: position);
  }
}
