import 'dart:math' as math;

import '../../models/widget_plugin.dart';
import '../../services/desktop_widget_surface.dart';

class ClampedWidgetRect {
  const ClampedWidgetRect({
    required this.monitorId,
    required this.x,
    required this.y,
    required this.width,
    required this.height,
    required this.dpiScale,
  });
  final String monitorId;
  final int x, y, width, height;
  final double dpiScale;
}

DesktopMonitorGeometry resolveWidgetMonitor(
  WidgetPlacement placement,
  List<DesktopMonitorGeometry> monitors,
) {
  return monitors.where((m) => m.id == placement.displayId).firstOrNull ??
      monitors.where((m) => m.primary).firstOrNull ??
      monitors.firstOrNull ??
      const DesktopMonitorGeometry(
        id: 'primary',
        left: 0,
        top: 0,
        width: 1920,
        height: 1080,
        workLeft: 0,
        workTop: 0,
        workWidth: 1920,
        workHeight: 1040,
        dpiScale: 1.0,
        primary: true,
      );
}

/// Resolves a widget's anchor and logical offsets into physical pixel bounds on
/// the selected monitor (or primary fallback if disconnected), clamping so the
/// widget can never drift off-screen across HiDPI or resolution changes.
ClampedWidgetRect resolveWidgetPixelRect(
  WidgetPlacement placement,
  List<DesktopMonitorGeometry> monitors,
) {
  final monitor = resolveWidgetMonitor(placement, monitors);
  final scale = monitor.dpiScale;
  final maxW = math.max(120.0, monitor.workWidth);
  final maxH = math.max(64.0, monitor.workHeight);
  final pixelW = (placement.width * scale).clamp(120.0, maxW);
  final pixelH = (placement.height * scale).clamp(64.0, maxH);
  final ox = placement.offsetX * scale;
  final oy = placement.offsetY * scale;

  final wl = monitor.workLeft;
  final wt = monitor.workTop;
  final wr = monitor.workLeft + monitor.workWidth;
  final wb = monitor.workTop + monitor.workHeight;

  final double rawX = switch (placement.anchor) {
    'top_left' || 'center_left' || 'bottom_left' => wl + ox,
    'top_center' ||
    'center' ||
    'bottom_center' => wl + (monitor.workWidth - pixelW) / 2 + ox,
    _ => wr - pixelW - ox,
  };
  final double rawY = switch (placement.anchor) {
    'top_left' || 'top_center' || 'top_right' => wt + oy,
    'center_left' ||
    'center' ||
    'center_right' => wt + (monitor.workHeight - pixelH) / 2 + oy,
    _ => wb - pixelH - oy,
  };

  final clampedX = rawX.clamp(wl, math.max(wl, wr - pixelW));
  final clampedY = rawY.clamp(wt, math.max(wt, wb - pixelH));
  return ClampedWidgetRect(
    monitorId: monitor.id,
    x: clampedX.round(),
    y: clampedY.round(),
    width: pixelW.round(),
    height: pixelH.round(),
    dpiScale: scale,
  );
}

/// Converts a dragged desktop window's top-left pixel coordinate back into
/// logical offsets relative to the placement's current anchor on [monitor].
WidgetPlacement placementFromDraggedPosition(
  WidgetPlacement current,
  DesktopMonitorGeometry monitor,
  double pixelX,
  double pixelY,
) {
  final scale = monitor.dpiScale;
  final pixelW = (current.width * scale).clamp(120.0, monitor.workWidth);
  final pixelH = (current.height * scale).clamp(64.0, monitor.workHeight);
  final wl = monitor.workLeft;
  final wt = monitor.workTop;
  final wr = monitor.workLeft + monitor.workWidth;
  final wb = monitor.workTop + monitor.workHeight;
  final clampedX = pixelX.clamp(wl, math.max(wl, wr - pixelW));
  final clampedY = pixelY.clamp(wt, math.max(wt, wb - pixelH));

  final double logicalX = switch (current.anchor) {
    'top_left' || 'center_left' || 'bottom_left' => (clampedX - wl) / scale,
    'top_center' || 'center' || 'bottom_center' =>
      (clampedX - (wl + (monitor.workWidth - pixelW) / 2)) / scale,
    _ => (wr - pixelW - clampedX) / scale,
  };
  final double logicalY = switch (current.anchor) {
    'top_left' || 'top_center' || 'top_right' => (clampedY - wt) / scale,
    'center_left' || 'center' || 'center_right' =>
      (clampedY - (wt + (monitor.workHeight - pixelH) / 2)) / scale,
    _ => (wb - pixelH - clampedY) / scale,
  };
  return current.copyWith(
    displayId: monitor.id,
    offsetX: double.parse(logicalX.toStringAsFixed(1)),
    offsetY: double.parse(logicalY.toStringAsFixed(1)),
  );
}
