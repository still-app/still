import 'package:material_ui/material_ui.dart';

import '../../../l10n/l10n.dart';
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
              if (extensions != null) extensions!(context),
            ],
          );
        },
      ),
    );
  }
}
