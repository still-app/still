import 'package:material_ui/material_ui.dart';

import '../../../l10n/l10n.dart';
import '../../../theme/still_components.dart';
import '../../../theme/still_design_system.dart';
import '../../../widgets/pages/page_components.dart';
import '../controller.dart';
import 'widget_inspector.dart';

class WidgetsWorkspacePage extends StatelessWidget {
  const WidgetsWorkspacePage({
    super.key,
    required this.controller,
    required this.onOpenPlugins,
    this.extensions,
  });

  final WidgetsWorkspaceController controller;
  final VoidCallback onOpenPlugins;
  final WidgetBuilder? extensions;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: controller,
    builder: (context, _) => _build(context),
  );

  Widget _build(BuildContext context) {
    final l10n = context.l10n;
    final languageTag = Localizations.localeOf(context).toLanguageTag();
    final enabled = controller.enabledPlugins;
    final selected = controller.selectedInstance;
    return PageFrame(
      pageKey: 'page-widgets',
      title: l10n.navWidgets,
      description: l10n.widgetsDescription,
      actions: [
        if (enabled.isNotEmpty)
          MenuAnchor(
            builder: (context, menuController, _) => FilledButton.icon(
              key: const ValueKey('add-widget-button'),
              onPressed: controller.busy
                  ? null
                  : () => menuController.isOpen
                        ? menuController.close()
                        : menuController.open(),
              icon: const Icon(Icons.add),
              label: Text(l10n.widgetAdd),
            ),
            menuChildren: [
              for (final plugin in enabled)
                MenuItemButton(
                  key: ValueKey('add-widget-plugin-${plugin.id}'),
                  onPressed: () => controller.createInstance(plugin.id),
                  child: Text(plugin.label(languageTag)),
                ),
            ],
          ),
      ],
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Icon(
                controller.capabilities.supported
                    ? Icons.desktop_windows_outlined
                    : Icons.layers_outlined,
                size: 16,
              ),
              const SizedBox(width: 8),
              Flexible(
                child: Text(
                  controller.capabilities.supported
                      ? l10n.widgetSurfaceDesktop
                      : l10n.widgetSurfaceStatusInAppOnly,
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ),
            ],
          ),
          if (controller.error != null) ...[
            const SizedBox(height: StillSpace.sm),
            StillInfoBanner(
              icon: Icons.error_outline,
              message: controller.error!,
              isError: true,
            ),
          ],
          const SizedBox(height: 16),
          if (enabled.isEmpty && controller.instances.isEmpty)
            Column(
              children: [
                EmptyPageState(
                  icon: Icons.widgets_outlined,
                  title: l10n.widgetsNoPluginsTitle,
                  message: l10n.widgetsNoPluginsMessage,
                ),
                FilledButton.icon(
                  key: const ValueKey('widgets-open-plugins'),
                  onPressed: onOpenPlugins,
                  icon: const Icon(Icons.extension_outlined),
                  label: Text(l10n.openPluginCenter),
                ),
              ],
            )
          else if (controller.instances.isEmpty)
            EmptyPageState(
              icon: Icons.add_box_outlined,
              title: l10n.widgetsEmptyTitle,
              message: l10n.widgetsEmptyMessage,
            )
          else
            LayoutBuilder(
              builder: (context, constraints) {
                final list = TonalSection(
                  padding: const EdgeInsets.all(12),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      for (final item in controller.instances)
                        ListTile(
                          key: ValueKey('widget-item-${item.id}'),
                          selected: item.id == selected?.id,
                          selectedColor: Theme.of(context)
                              .colorScheme
                              .onSurface,
                          selectedTileColor: Theme.of(context)
                              .colorScheme
                              .onSurface
                              .withValues(alpha: .07),
                          title: Text(item.name),
                          subtitle: Text(
                            '${switch (item.surface) {
                              'desktop' => l10n.widgetSurfaceDesktop,
                              'both' => l10n.widgetSurfaceBoth,
                              _ => l10n.widgetSurfaceInApp,
                            }} · ${controller.isPluginEnabled(item.pluginId) ? (item.enabled ? l10n.widgetStatusActive : l10n.widgetStatusPaused) : l10n.widgetStatusPluginDisabled}',
                          ),
                          onTap: () => controller.selectInstance(item.id),
                        ),
                    ],
                  ),
                );
                final inspector = selected == null
                    ? const SizedBox.shrink()
                    : TonalSection(
                        padding: const EdgeInsets.all(16),
                        child: StillWidgetInspector(
                          controller: controller,
                          instance: selected,
                          plugin: controller.pluginById(selected.pluginId),
                        ),
                      );
                if (constraints.maxWidth < 840) {
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [list, const SizedBox(height: 12), inspector],
                  );
                }
                return Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    SizedBox(width: 220, child: list),
                    const SizedBox(width: 24),
                    Expanded(child: inspector),
                  ],
                );
              },
            ),
          if (extensions != null) ...[
            const SizedBox(height: 16),
            extensions!(context),
          ],
        ],
      ),
    );
  }
}
