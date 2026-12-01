import 'package:material_ui/material_ui.dart';

import '../../../l10n/l10n.dart';
import '../../../models/widget_plugin.dart';
import '../../../theme/still_components.dart';
import '../../../theme/still_design_system.dart';
import '../../../widgets/pages/page_components.dart';
import '../../../widgets/still_glass_dialog.dart';
import '../../../widgets/still_glass_switch.dart';
import '../../../widgets/wallpaper_image.dart';
import '../controller.dart';
import 'widget_appearance_settings.dart';
import 'widget_card_renderer.dart';
import 'widget_content_settings.dart';
import 'widget_position_settings.dart';

class StillWidgetInspector extends StatefulWidget {
  const StillWidgetInspector({
    super.key,
    required this.controller,
    required this.instance,
    required this.plugin,
  });
  final WidgetsWorkspaceController controller;
  final WidgetInstance instance;
  final WidgetPluginDescriptor? plugin;
  @override
  State<StillWidgetInspector> createState() => _StillWidgetInspectorState();
}

class _StillWidgetInspectorState extends State<StillWidgetInspector> {
  int _section = 0;
  @override
  Widget build(BuildContext context) {
    final instance = widget.instance;
    final controller = widget.controller;
    final l10n = context.l10n;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                instance.name,
                style: Theme.of(context).textTheme.titleLarge,
              ),
            ),
            if (widget.plugin?.supportsManualRefresh == true)
              IconButton(
                key: ValueKey('refresh-widget-${instance.id}'),
                tooltip: l10n.widgetRefresh,
                onPressed: () => controller.refreshInstance(instance.id),
                icon: const Icon(Icons.refresh, size: 20),
              ),
            StillGlassSwitch(
              key: ValueKey('toggle-widget-${instance.id}'),
              value: instance.enabled,
              onChanged: (value) => controller.editInstance(
                instance.id,
                (current) => current.copyWith(enabled: value),
              ),
            ),
            IconButton(
              key: ValueKey('delete-widget-${instance.id}'),
              tooltip: l10n.widgetDelete,
              icon: const Icon(Icons.delete_outline, size: 20),
              onPressed: () async {
                if (await showStillConfirmDialog(
                  context: context,
                  title: l10n.widgetDelete,
                  content: Text(instance.name),
                  cancelLabel: l10n.cancel,
                  confirmLabel: l10n.widgetDelete,
                  destructive: true,
                )) {
                  await controller.deleteInstance(instance.id);
                }
              },
            ),
          ],
        ),
        const SizedBox(height: 16),
        _ReadingPreview(
          instance: instance,
          content: controller.contentFor(instance.id),
        ),
        const SizedBox(height: 20),
        StillSegmentedTabs<int>(
          value: _section,
          onChanged: (value) => setState(() => _section = value),
          tabs: [
            StillTabItem(
              value: 0,
              itemKey: const ValueKey('widget-section-0'),
              icon: Icons.article_outlined,
              label: l10n.widgetTabContent,
            ),
            StillTabItem(
              value: 1,
              itemKey: const ValueKey('widget-section-1'),
              icon: Icons.palette_outlined,
              label: l10n.widgetTabAppearance,
            ),
            StillTabItem(
              value: 2,
              itemKey: const ValueKey('widget-section-2'),
              icon: Icons.aspect_ratio_outlined,
              label: l10n.widgetTabPlacement,
            ),
          ],
        ),
        const SizedBox(height: 20),
        AnimatedSize(
          duration: StillMotion.duration(context, StillMotion.fast),
          curve: StillMotion.curve,
          alignment: Alignment.topCenter,
          child: switch (_section) {
            1 => WidgetAppearanceSettings(
              controller: controller,
              instance: instance,
              plugin: widget.plugin,
            ),
            2 => WidgetPositionSettings(
              controller: controller,
              instance: instance,
              plugin: widget.plugin,
            ),
            _ => WidgetContentSettings(
              controller: controller,
              instance: instance,
              plugin: widget.plugin,
            ),
          },
        ),
      ],
    );
  }
}

/// A legible reading preview, separate from the proportional placement map.
/// No backdrop filter is nested under FittedBox (the native ANGLE limitation).
class _ReadingPreview extends StatelessWidget {
  const _ReadingPreview({required this.instance, required this.content});
  final WidgetInstance instance;
  final WidgetContentResult? content;
  @override
  Widget build(BuildContext context) {
    final ambient = StillAmbientBackdropScope.maybeOf(context);
    return ClipRect(
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 200, maxHeight: 320),
        child: AspectRatio(
          aspectRatio: 1.8,
          child: Stack(
            fit: StackFit.expand,
            children: [
              if (ambient?.imagePath case final path?)
                WallpaperImage(
                  path: path,
                  revision: ambient?.imageRevision ?? path,
                  fit: BoxFit.cover,
                  cacheWidth: 1000,
                )
              else
                const ColoredBox(color: Color(0xFF525A61)),
              Padding(
                padding: const EdgeInsets.all(24),
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: WidgetCardRenderer(
                    style: instance.style,
                    content: content,
                    width: instance.placement.width,
                    height: instance.placement.height,
                    enableBackdropBlur: false,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
