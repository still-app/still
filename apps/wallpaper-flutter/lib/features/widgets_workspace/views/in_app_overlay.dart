import 'package:material_ui/material_ui.dart';

import '../../../models/widget_plugin.dart';
import '../controller.dart';
import 'widget_card_renderer.dart';

/// Renders active in-app widgets on the Still window surface without blocking
/// normal navigation or underlying pointer events when click-through is set.
class InAppWidgetsOverlay extends StatelessWidget {
  const InAppWidgetsOverlay({
    super.key,
    required this.controller,
    this.hidden = false,
  });

  final WidgetsWorkspaceController controller;
  final bool hidden;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: controller,
    builder: (context, _) {
      if (hidden) return const SizedBox.shrink();
      final active = controller.activeInAppInstances;
      if (active.isEmpty) return const SizedBox.shrink();
      return Stack(
        children: [
          for (final instance in active)
            _PositionedInAppWidget(
              instance: instance,
              content: controller.contentFor(instance.id),
            ),
        ],
      );
    },
  );
}

class _PositionedInAppWidget extends StatelessWidget {
  const _PositionedInAppWidget({required this.instance, required this.content});

  final WidgetInstance instance;
  final WidgetContentResult? content;

  Alignment _alignment(String anchor) => switch (anchor) {
    'top_left' => Alignment.topLeft,
    'top_center' => Alignment.topCenter,
    'top_right' => Alignment.topRight,
    'center_left' => Alignment.centerLeft,
    'center' => Alignment.center,
    'center_right' => Alignment.centerRight,
    'bottom_left' => Alignment.bottomLeft,
    'bottom_center' => Alignment.bottomCenter,
    _ => Alignment.bottomRight,
  };

  @override
  Widget build(BuildContext context) {
    final placement = instance.placement;
    final card = ConstrainedBox(
      constraints: BoxConstraints(
        maxWidth: placement.width.clamp(160, 520),
        maxHeight: placement.height.clamp(80, 360),
      ),
      child: WidgetCardRenderer(
        key: ValueKey('in-app-widget-${instance.id}'),
        style: instance.style,
        content: content,
        width: placement.width.clamp(160, 520),
      ),
    );
    return Align(
      alignment: _alignment(placement.anchor),
      child: Padding(
        padding: EdgeInsets.symmetric(
          horizontal: placement.offsetX.clamp(8, 64),
          vertical: placement.offsetY.clamp(8, 64),
        ),
        child: IgnorePointer(ignoring: placement.clickThrough, child: card),
      ),
    );
  }
}
