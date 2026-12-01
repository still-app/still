import 'package:material_ui/material_ui.dart';

import '../../../models/widget_plugin.dart';
import '../../../services/desktop_widget_surface.dart';
import '../../../widgets/pages/page_components.dart';
import '../../../widgets/wallpaper_image.dart';
import '../bounds.dart';
import 'widget_card_renderer.dart';

/// Proportional monitor preview canvas showing live widget content, anchor
/// placement, and drag-to-reposition (when unlocked).
class WidgetPreviewCanvas extends StatelessWidget {
  const WidgetPreviewCanvas({
    super.key,
    required this.instance,
    required this.content,
    required this.monitors,
    required this.onDragDelta,
  });

  final WidgetInstance instance;
  final WidgetContentResult? content;
  final List<DesktopMonitorGeometry> monitors;
  final ValueChanged<Offset> onDragDelta;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final monitor = resolveWidgetMonitor(instance.placement, monitors);
    final aspect = (monitor.width / monitor.height).clamp(0.5, 3.0);
    final rect = resolveWidgetPixelRect(instance.placement, [monitor]);
    return ConstrainedBox(
      constraints: const BoxConstraints(maxHeight: 260),
      child: Align(
        alignment: Alignment.centerLeft,
        child: AspectRatio(
          aspectRatio: aspect,
          child: LayoutBuilder(
            builder: (context, constraints) {
              final scaleX = constraints.maxWidth / monitor.width;
              final scaleY = constraints.maxHeight / monitor.height;
              final left = (rect.x - monitor.left) * scaleX;
              final top = (rect.y - monitor.top) * scaleY;
              final width = (rect.width * scaleX).clamp(
                64.0,
                constraints.maxWidth,
              );
              final height = (rect.height * scaleY).clamp(
                40.0,
                constraints.maxHeight,
              );
              final ambient = StillAmbientBackdropScope.maybeOf(context);
              final ambientPath = ambient?.imagePath;
              return DecoratedBox(
                key: const ValueKey('widget-preview-canvas'),
                decoration: BoxDecoration(
                  color: colorScheme.brightness == Brightness.dark
                      ? const Color(0xFF1A1E23)
                      : const Color(0xFF262C32),
                ),
                child: Stack(
                  clipBehavior: Clip.hardEdge,
                  children: [
                    if (ambientPath != null)
                      Positioned.fill(
                        child: IgnorePointer(
                          child: WallpaperImage(
                            path: ambientPath,
                            revision: ambient?.imageRevision ?? ambientPath,
                            cacheWidth: 640,
                            fit: BoxFit.cover,
                          ),
                        ),
                      ),
                    Positioned(
                      left: left.clamp(0.0, constraints.maxWidth - width),
                      top: top.clamp(0.0, constraints.maxHeight - height),
                      width: width,
                      height: height,
                      child: GestureDetector(
                        onPanUpdate: instance.placement.locked
                            ? null
                            : (details) {
                                onDragDelta(
                                  Offset(
                                    details.delta.dx / scaleX,
                                    details.delta.dy / scaleY,
                                  ),
                                );
                              },
                        child: FittedBox(
                          fit: BoxFit.scaleDown,
                          alignment: Alignment.topLeft,
                          child: WidgetCardRenderer(
                            style: instance.style,
                            content: content,
                            width: instance.placement.width,
                            height: instance.placement.height,
                            // Avoid nesting a second BackdropFilter inside
                            // FittedBox + PageFrame's outer StillGlassSurface
                            // (causes ANGLE/D3D11 nvwgf2umx.dll fast-fail).
                            enableBackdropBlur: false,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              );
            },
          ),
        ),
      ),
    );
  }
}
