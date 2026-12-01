import 'package:material_ui/material_ui.dart';

import '../../../l10n/l10n.dart';
import '../../../models/widget_plugin.dart';
import '../../../theme/still_design_system.dart';
import '../../../widgets/still_glass_switch.dart';
import '../controller.dart';
import 'widget_preview_canvas.dart';

class WidgetPositionSettings extends StatelessWidget {
  const WidgetPositionSettings({
    super.key,
    required this.controller,
    required this.instance,
    required this.plugin,
  });
  final WidgetsWorkspaceController controller;
  final WidgetInstance instance;
  final WidgetPluginDescriptor? plugin;
  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final placement = instance.placement;
    final monitors = controller.monitors;
    final desktopOk =
        controller.capabilities.supported &&
        (plugin?.supportedSurfaces.contains('desktop') ?? false);
    final usesDesktop =
        instance.surface == 'desktop' || instance.surface == 'both';
    void save(WidgetInstanceEdit edit) =>
        controller.editInstance(instance.id, edit);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (monitors.isNotEmpty)
          WidgetPreviewCanvas(
            instance: instance,
            content: controller.contentFor(instance.id),
            monitors: monitors,
            onDragDelta: (delta) =>
                controller.moveInstanceBy(instance.id, delta.dx, delta.dy),
          )
        else
          Text(l10n.disconnectedDisplay),
        const SizedBox(height: StillSpace.lg),
        Text(
          l10n.widgetDisplaySurfaceAndPosition,
          style: Theme.of(context).textTheme.titleMedium,
        ),
        const SizedBox(height: 8),
        SegmentedButton<String>(
          segments: [
            ButtonSegment(
              value: 'in_app',
              label: Text(l10n.widgetSurfaceInApp),
            ),
            ButtonSegment(
              value: 'desktop',
              enabled: desktopOk,
              label: Text(l10n.widgetSurfaceDesktop),
            ),
            ButtonSegment(
              value: 'both',
              enabled: desktopOk,
              label: Text(l10n.widgetSurfaceBoth),
            ),
          ],
          selected: {instance.surface},
          onSelectionChanged: (values) =>
              save((latest) => latest.copyWith(surface: values.first)),
        ),
        if (!desktopOk && controller.capabilities.limitation != null) ...[
          const SizedBox(height: 6),
          Text(
            controller.capabilities.limitation!,
            style: Theme.of(context).textTheme.bodySmall?.copyWith(
              color: Theme.of(context).colorScheme.onSurfaceVariant,
            ),
          ),
        ],
        const SizedBox(height: 12),
        if (usesDesktop && monitors.isNotEmpty) ...[
          DropdownButtonFormField<String>(
            key: ValueKey('display-${instance.id}-${placement.displayId}'),
            initialValue:
                placement.displayId ??
                (monitors.where((m) => m.primary).firstOrNull ?? monitors.first)
                    .id,
            isExpanded: true,
            borderRadius: BorderRadius.zero,
            elevation: 0,
            decoration: InputDecoration(labelText: l10n.widgetTargetDisplay),
            items: [
              if (placement.displayId != null &&
                  !monitors.any((m) => m.id == placement.displayId))
                DropdownMenuItem(
                  value: placement.displayId,
                  child: Text(
                    '${l10n.disconnectedDisplay} · ${placement.displayId}',
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              for (final m in monitors)
                DropdownMenuItem(
                  value: m.id,
                  child: Text(
                    '${m.id} (${m.width.round()}×${m.height.round()} · ${(m.dpiScale * 100).round()}%)',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
            ],
            onChanged: (value) => save(
              (latest) => latest.copyWith(
                placement: latest.placement.copyWith(displayId: value),
              ),
            ),
          ),
          const SizedBox(height: 12),
        ],
        Wrap(
          spacing: 12,
          runSpacing: 12,
          children: [
            SizedBox(
              width: 210,
              child: DropdownButtonFormField<String>(
                key: ValueKey('anchor-${instance.id}-${placement.anchor}'),
                initialValue: placement.anchor,
                isExpanded: true,
                borderRadius: BorderRadius.zero,
                elevation: 0,
                decoration: InputDecoration(labelText: l10n.widgetAnchor),
                items: [
                  for (final anchor in const [
                    'top_left',
                    'top_center',
                    'top_right',
                    'center_left',
                    'center',
                    'center_right',
                    'bottom_left',
                    'bottom_center',
                    'bottom_right',
                  ])
                    DropdownMenuItem(
                      value: anchor,
                      child: Text(
                        _anchorLabel(anchor, l10n),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                ],
                onChanged: (value) {
                  if (value != null) {
                    save(
                      (latest) => latest.copyWith(
                        placement: latest.placement.copyWith(anchor: value),
                      ),
                    );
                  }
                },
              ),
            ),
            if (usesDesktop)
              SizedBox(
                width: 210,
                child: DropdownButtonFormField<String>(
                  key: ValueKey('layer-${instance.id}-${placement.layer}'),
                  initialValue: placement.layer,
                  isExpanded: true,
                  borderRadius: BorderRadius.zero,
                  elevation: 0,
                  decoration: InputDecoration(labelText: l10n.widgetLayer),
                  items: [
                    DropdownMenuItem(
                      value: 'desktop_bottom',
                      child: Text(
                        l10n.widgetLayerDesktopBottom,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    DropdownMenuItem(
                      value: 'normal',
                      child: Text(
                        l10n.widgetLayerNormal,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    DropdownMenuItem(
                      value: 'always_on_top',
                      child: Text(
                        l10n.widgetLayerAlwaysOnTop,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ],
                  onChanged: (value) {
                    if (value != null) {
                      save(
                        (latest) => latest.copyWith(
                          placement: latest.placement.copyWith(layer: value),
                        ),
                      );
                    }
                  },
                ),
              ),
          ],
        ),
        StillGlassSwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: Text(l10n.widgetLockPosition),
          value: placement.locked,
          onChanged: (value) => save(
            (latest) => latest.copyWith(
              placement: latest.placement.copyWith(locked: value),
            ),
          ),
        ),
        if (usesDesktop)
          StillGlassSwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: Text(l10n.widgetClickThrough),
            value: placement.clickThrough,
            onChanged: desktopOk
                ? (value) => save(
                    (latest) => latest.copyWith(
                      placement: latest.placement.copyWith(clickThrough: value),
                    ),
                  )
                : null,
          ),
        Align(
          alignment: AlignmentDirectional.centerStart,
          child: OutlinedButton(
            onPressed: () => save(
              (latest) => latest.copyWith(
                placement: latest.placement.copyWith(
                  anchor: 'bottom_left',
                  offsetX: 32,
                  offsetY: 48,
                  width: (plugin?.defaultSize.width ?? 360).toDouble(),
                  height: (plugin?.defaultSize.height ?? 180).toDouble(),
                ),
              ),
            ),
            child: Text(l10n.widgetResetPosition),
          ),
        ),
      ],
    );
  }
}

String _anchorLabel(String anchor, AppLocalizations l10n) => switch (anchor) {
  'top_left' => l10n.widgetAnchorTopLeft,
  'top_center' => l10n.widgetAnchorTopCenter,
  'top_right' => l10n.widgetAnchorTopRight,
  'center_left' => l10n.widgetAnchorCenterLeft,
  'center' => l10n.widgetAnchorCenter,
  'center_right' => l10n.widgetAnchorCenterRight,
  'bottom_left' => l10n.widgetAnchorBottomLeft,
  'bottom_center' => l10n.widgetAnchorBottomCenter,
  'bottom_right' => l10n.widgetAnchorBottomRight,
  _ => anchor,
};
