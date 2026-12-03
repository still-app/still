import 'package:material_ui/material_ui.dart';

import '../../../l10n/l10n.dart';
import '../../../services/app_update_service.dart';
import '../../../services/external_link.dart';
import '../../../widgets/pages/page_components.dart';
import '../../../widgets/still_glass_switch.dart';
import '../controller.dart';
import 'portable_data_panel.dart';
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
          final deviceSettings = constraints.maxWidth < 760
              ? Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [behavior, const SizedBox(height: 12), storage],
                )
              : Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(child: behavior),
                    const SizedBox(width: 12),
                    Expanded(child: storage),
                  ],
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
              _UpdatesSection(controller: controller),
              if (extensions != null) extensions!(context),
            ],
          );
        },
      ),
    );
  }
}

class _UpdatesSection extends StatelessWidget {
  const _UpdatesSection({required this.controller});
  final SettingsWorkspaceController controller;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final statusText = switch (controller.updateStatus) {
      AppUpdateStatus.checking => l10n.checkingForUpdates,
      AppUpdateStatus.available => l10n.updateAvailableStatus(
        'v${controller.availableRelease?.version ?? controller.currentAppVersion}',
      ),
      AppUpdateStatus.upToDate => l10n.upToDateStatus,
      AppUpdateStatus.error => l10n.updateCheckFailed,
      AppUpdateStatus.idle => l10n.currentVersionLabel(
        'v${controller.currentAppVersion}',
      ),
    };
    return TonalSection(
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
                                : controller.updateAvailable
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
                  if (controller.updateAvailable)
                    FilledButton.icon(
                      key: const ValueKey('download-update-button'),
                      onPressed: controller.openUpdateDownload,
                      icon: const Icon(Icons.download_outlined, size: 18),
                      label: Text(l10n.downloadUpdate),
                    ),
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
