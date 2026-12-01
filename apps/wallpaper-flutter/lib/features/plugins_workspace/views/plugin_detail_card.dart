import 'dart:ui';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../../l10n/l10n.dart';
import '../../../theme/still_design_system.dart';
import '../../../widgets/glass_surface.dart';
import '../controller.dart';
import '../entries.dart';
import '../slots.dart';
import 'configuration.dart';
import 'plugin_identity.dart';

/// Scaled-up Large Card modal expanding BOTH width and height from a square
/// sticky-note plugin card. Aligned with the Dock's calm frosted-glass framing
/// and monochrome editorial hierarchy.
class PluginDetailLargeCard extends StatelessWidget {
  const PluginDetailLargeCard({
    super.key,
    required this.entry,
    required this.controller,
    required this.slots,
    required this.localeTag,
    required this.categoryLabel,
    required this.onClose,
  });

  final PluginCenterEntry entry;
  final PluginsWorkspaceController controller;
  final PluginsWorkspaceSlots slots;
  final String localeTag;
  final String categoryLabel;
  final VoidCallback onClose;

  String _builtinLabel(BuildContext context) {
    final locale = Localizations.localeOf(context);
    final tag = locale.toLanguageTag().toLowerCase();
    const labels = {
      'en': 'Built-in',
      'zh': '内置',
      'zh-hant': '內建',
      'ja': '内蔵',
      'ko': '내장',
      'de': 'Integriert',
      'fr': 'Intégré',
      'es': 'Integrado',
      'pt': 'Integrado',
      'it': 'Integrato',
      'ru': 'Встроенный',
      'ar': 'مدمج',
    };
    return labels[tag] ??
        labels[locale.languageCode.toLowerCase()] ??
        'Built-in';
  }

  Future<void> _confirmUninstall(BuildContext context, String name) async {
    final l10n = context.l10n;
    final locale = Localizations.localeOf(context);
    final isZh = locale.languageCode.toLowerCase() == 'zh';
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text('${l10n.pluginActionUninstall} $name'),
        content: Text(
          isZh
              ? '确定卸载“$name”？该插件的配置与凭据将被清除，已下载到本地图库的壁纸与收藏会保留。'
              : 'Uninstall "$name"? Its plugin settings and credentials will be removed. Downloaded wallpapers and favorites stay in your local library.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: Text(l10n.cancel),
          ),
          FilledButton(
            key: ValueKey('confirm-uninstall-plugin-${entry.id}'),
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: Text(l10n.pluginActionUninstall),
          ),
        ],
      ),
    );
    if (confirmed == true) {
      await controller.uninstall(entry);
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final isDark = scheme.brightness == Brightness.dark;
    final textTheme = Theme.of(context).textTheme
        .apply(bodyColor: scheme.onSurface, displayColor: scheme.onSurface);
    final l10n = context.l10n;
    final hairline = StillMetrics.hairline(context);
    final name = entry.localizedName(localeTag);
    final description = entry.localizedDescription(localeTag);
    final busy = controller.installingId == entry.id;
    final channelHost = entry.catalog?.channel != null
        ? (Uri.tryParse(entry.catalog!.channel!)?.host ??
              entry.catalog!.channel!)
        : l10n.pluginApplicationPackages;

    return CallbackShortcuts(
      bindings: {const SingleActivator(LogicalKeyboardKey.escape): onClose},
      child: FocusScope(
        autofocus: true,
        child: Stack(
          key: ValueKey('plugin-large-card-overlay-${entry.id}'),
          children: [
            Positioned.fill(
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: onClose,
                child: BackdropFilter(
                  filter: ImageFilter.blur(sigmaX: 20, sigmaY: 20),
                  child: ColoredBox(
                    color: StillPalette.dockCharcoal.withValues(
                      alpha: isDark ? 0.56 : 0.34,
                    ),
                  ),
                ),
              ),
            ),
            Center(
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: StillSpace.xl,
                  vertical: StillSpace.lg,
                ),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(
                    maxWidth: 740,
                    maxHeight: 620,
                  ),
                  child: TweenAnimationBuilder<double>(
                    key: ValueKey('plugin-large-card-anim-${entry.id}'),
                    tween: Tween(begin: 0.965, end: 1.0),
                    duration: StillMotion.duration(context, StillMotion.fast),
                    curve: StillMotion.curve,
                    builder: (context, scale, child) {
                      final t = ((scale - 0.965) / 0.035).clamp(0.0, 1.0);
                      return Transform.scale(
                        scale: scale,
                        child: Opacity(opacity: 0.45 + 0.55 * t, child: child),
                      );
                    },
                    child: StillGlassSurface(
                      key: ValueKey('plugin-large-card-${entry.id}'),
                      blurSigma: 32,
                      surfaceColor: isDark
                          ? StillPalette.dockCharcoal
                          : scheme.surface,
                      surfaceOpacity: isDark ? 0.84 : 0.90,
                      foregroundColor: scheme.onSurface,
                      border: Border.all(
                        color: isDark
                            ? Colors.white.withValues(alpha: .28)
                            : scheme.onSurface.withValues(alpha: .18),
                        width: hairline,
                      ),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          if (busy) const LinearProgressIndicator(minHeight: 2),
                          Padding(
                            padding: const EdgeInsets.fromLTRB(
                              StillSpace.xl,
                              StillSpace.xl,
                              StillSpace.md,
                              StillSpace.md,
                            ),
                            child: Row(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                PluginIdentityMark(logo: entry.logo, size: 44),
                                const SizedBox(width: StillSpace.md),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Wrap(
                                        spacing: StillSpace.xs,
                                        runSpacing: StillSpace.xxs,
                                        crossAxisAlignment:
                                            WrapCrossAlignment.center,
                                        children: [
                                          Text(
                                            name,
                                            style: textTheme.headlineSmall,
                                          ),
                                          PluginInstallStatus(
                                            label: entry.installed
                                                ? l10n.pluginInstalled
                                                : categoryLabel,
                                            installed: entry.installed,
                                          ),
                                          if (entry.builtin)
                                            Text(
                                              _builtinLabel(context),
                                              style: textTheme.labelSmall,
                                            ),
                                        ],
                                      ),
                                      const SizedBox(height: StillSpace.xxs),
                                      Text(
                                        [
                                              'v${entry.version}',
                                              categoryLabel,
                                              entry.id,
                                            ]
                                            .where((s) => s.isNotEmpty)
                                            .join(' · '),
                                        style: textTheme.bodySmall,
                                      ),
                                    ],
                                  ),
                                ),
                                if (entry.canUninstall)
                                  Padding(
                                    padding: const EdgeInsets.only(
                                      right: StillSpace.xs,
                                    ),
                                    child: OutlinedButton.icon(
                                      key: ValueKey(
                                        'uninstall-plugin-${entry.id}',
                                      ),
                                      onPressed: controller.busy
                                          ? null
                                          : () => _confirmUninstall(
                                              context,
                                              name,
                                            ),
                                      style: OutlinedButton.styleFrom(
                                        foregroundColor: scheme.error,
                                        side: BorderSide(
                                          color: scheme.error.withValues(
                                            alpha: 0.45,
                                          ),
                                          width: hairline,
                                        ),
                                      ),
                                      icon: const Icon(
                                        Icons.delete_outline,
                                        size: 16,
                                      ),
                                      label: Text(l10n.pluginActionUninstall),
                                    ),
                                  ),
                                IconButton(
                                  key: const ValueKey(
                                    'close-plugin-large-card',
                                  ),
                                  tooltip: l10n.closeAction,
                                  onPressed: onClose,
                                  icon: const Icon(Icons.close, size: 20),
                                ),
                              ],
                            ),
                          ),
                          if (description.isNotEmpty)
                            Padding(
                              padding: const EdgeInsets.fromLTRB(
                                StillSpace.xl,
                                0,
                                StillSpace.xl,
                                StillSpace.lg,
                              ),
                              child: Text(
                                description,
                                style: textTheme.bodyLarge?.copyWith(
                                  color: scheme.onSurface,
                                  height: 1.6,
                                ),
                              ),
                            ),
                          Divider(
                            height: 1,
                            thickness: hairline,
                            color: scheme.outlineVariant.withValues(
                              alpha: 0.65,
                            ),
                          ),
                          Flexible(
                            child: SingleChildScrollView(
                              padding: const EdgeInsets.all(StillSpace.xl),
                              child: entry.installed
                                  ? PluginCenterConfiguration(
                                      key: ValueKey(entry.id),
                                      controller: controller,
                                      slots: slots,
                                      entry: entry,
                                    )
                                  : Row(
                                      children: [
                                        Icon(
                                          Icons.cloud_download_outlined,
                                          size: StillMetrics.iconMd,
                                          color: scheme.onSurfaceVariant,
                                        ),
                                        const SizedBox(width: StillSpace.sm),
                                        Expanded(
                                          child: Text(
                                            channelHost,
                                            style: textTheme.bodyMedium
                                                ?.copyWith(
                                                  color: scheme.onSurface,
                                                ),
                                          ),
                                        ),
                                        const SizedBox(width: StillSpace.md),
                                        FilledButton.icon(
                                          key: ValueKey(
                                            'install-catalog-${entry.id}',
                                          ),
                                          onPressed: controller.busy
                                              ? null
                                              : () => controller.install(entry),
                                          icon: const Icon(
                                            Icons.download_outlined,
                                            size: 18,
                                          ),
                                          label: Text(l10n.sourceInstallPlugin),
                                        ),
                                      ],
                                    ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
