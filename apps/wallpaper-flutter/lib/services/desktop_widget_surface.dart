import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

@immutable
class DesktopMonitorGeometry {
  const DesktopMonitorGeometry({
    required this.id,
    required this.left,
    required this.top,
    required this.width,
    required this.height,
    required this.workLeft,
    required this.workTop,
    required this.workWidth,
    required this.workHeight,
    required this.dpiScale,
    required this.primary,
  });

  factory DesktopMonitorGeometry.fromMap(
    Map<Object?, Object?> value,
  ) => DesktopMonitorGeometry(
    id: value['id'] as String? ?? 'primary',
    left: ((value['left'] ?? value['x']) as num?)?.toDouble() ?? 0,
    top: ((value['top'] ?? value['y']) as num?)?.toDouble() ?? 0,
    width: (value['width'] as num?)?.toDouble() ?? 1920,
    height: (value['height'] as num?)?.toDouble() ?? 1080,
    workLeft: ((value['workLeft'] ?? value['workX']) as num?)?.toDouble() ?? 0,
    workTop: ((value['workTop'] ?? value['workY']) as num?)?.toDouble() ?? 0,
    workWidth: (value['workWidth'] as num?)?.toDouble() ?? 1920,
    workHeight: (value['workHeight'] as num?)?.toDouble() ?? 1040,
    dpiScale: ((value['dpiScale'] as num?)?.toDouble() ?? 1.0).clamp(0.5, 4.0),
    primary: (value['primary'] ?? value['isPrimary']) == true,
  );

  final String id;
  final double left, top, width, height;
  final double workLeft, workTop, workWidth, workHeight;
  final double dpiScale;
  final bool primary;
}

@immutable
class DesktopSurfaceCapabilities {
  const DesktopSurfaceCapabilities({
    required this.supported,
    required this.backend,
    required this.surfaces,
    required this.supportsClickThrough,
    required this.supportsGlass,
    this.glassMode = 'none',
    this.limitation,
    this.monitors = const [],
  });

  const DesktopSurfaceCapabilities.unavailable({String? limitation})
    : supported = false,
      backend = 'unavailable',
      surfaces = const ['in_app'],
      supportsClickThrough = false,
      supportsGlass = false,
      glassMode = 'none',
      limitation = limitation ?? 'Native desktop overlay surface is not available on this platform; widgets run on the in-app surface.',
      monitors = const [];

  factory DesktopSurfaceCapabilities.fromMap(Map<Object?, Object?> value) =>
      DesktopSurfaceCapabilities(
        supported: value['supported'] == true,
        backend: value['backend'] as String? ?? 'unknown',
        surfaces: List.unmodifiable(
          (value['surfaces'] as List? ?? const ['in_app']).cast<String>(),
        ),
        supportsClickThrough: value['supportsClickThrough'] == true,
        supportsGlass: value['supportsGlass'] == true,
        glassMode: value['glassMode'] as String? ?? 'none',
        limitation: value['limitation'] as String?,
        monitors: List.unmodifiable(
          (value['monitors'] as List? ?? const []).map(
            (item) =>
                DesktopMonitorGeometry.fromMap(item as Map<Object?, Object?>),
          ),
        ),
      );

  final bool supported, supportsClickThrough, supportsGlass;
  final String backend, glassMode;
  final String? limitation;
  final List<String> surfaces;
  final List<DesktopMonitorGeometry> monitors;
}

typedef DesktopWidgetMoveHandler = void Function(
  String id,
  String monitorId,
  double x,
  double y,
);
typedef DesktopMonitorsChangedHandler = void Function(
  List<DesktopMonitorGeometry> monitors,
);

abstract interface class DesktopWidgetSurface {
  Future<DesktopSurfaceCapabilities> capabilities();
  Future<void> syncWidgets(List<Map<String, Object?>> widgets);
  Future<void> removeWidget(String id);
  Future<void> clearAll();
  void setHandlers({
    DesktopWidgetMoveHandler? onWidgetMoved,
    DesktopMonitorsChangedHandler? onMonitorsChanged,
  });
}

final class MethodChannelDesktopWidgetSurface implements DesktopWidgetSurface {
  MethodChannelDesktopWidgetSurface([MethodChannel? channel])
    : _channel = channel ?? const MethodChannel('still/desktop_widgets');

  final MethodChannel _channel;
  DesktopWidgetMoveHandler? _onWidgetMoved;
  DesktopMonitorsChangedHandler? _onMonitorsChanged;
  bool _handlerBound = false;

  void _syncMethodCallHandler() {
    final active = _onWidgetMoved != null || _onMonitorsChanged != null;
    if (!active && !_handlerBound) return;
    try {
      if (!active) {
        _channel.setMethodCallHandler(null);
        _handlerBound = false;
        return;
      }
      _channel.setMethodCallHandler((call) async {
        if (call.method == 'widgetMoved' && call.arguments is Map) {
          final args = call.arguments as Map;
          final id = args['id'] as String?;
          final monitorId = args['monitorId'] as String?;
          final x = (args['x'] as num?)?.toDouble();
          final y = (args['y'] as num?)?.toDouble();
          if (id != null && monitorId != null && x != null && y != null) {
            _onWidgetMoved?.call(id, monitorId, x, y);
          }
        } else if (call.method == 'displaysMetricsChanged' &&
            call.arguments is Map) {
          final raw = (call.arguments as Map)['monitors'];
          if (raw is List) {
            _onMonitorsChanged?.call([
              for (final item in raw)
                if (item is Map<Object?, Object?>)
                  DesktopMonitorGeometry.fromMap(item),
            ]);
          }
        }
        return null;
      });
      _handlerBound = true;
    } on AssertionError {
      // Pure Dart unit tests without WidgetsFlutterBinding have no binary
      // messenger; handlers bind lazily if a channel call actually runs.
    }
  }

  @override
  void setHandlers({
    DesktopWidgetMoveHandler? onWidgetMoved,
    DesktopMonitorsChangedHandler? onMonitorsChanged,
  }) {
    _onWidgetMoved = onWidgetMoved;
    _onMonitorsChanged = onMonitorsChanged;
    _syncMethodCallHandler();
  }

  @override
  Future<DesktopSurfaceCapabilities> capabilities() async {
    _syncMethodCallHandler();
    try {
      final result = await _channel.invokeMethod<Object?>('capabilities');
      if (result is Map<Object?, Object?>) {
        return DesktopSurfaceCapabilities.fromMap(result);
      }
      return const DesktopSurfaceCapabilities.unavailable();
    } on MissingPluginException {
      return const DesktopSurfaceCapabilities.unavailable();
    } on PlatformException catch (error) {
      return DesktopSurfaceCapabilities.unavailable(
        limitation: error.message ?? error.code,
      );
    }
  }

  @override
  Future<void> syncWidgets(List<Map<String, Object?>> widgets) async {
    try {
      await _channel.invokeMethod<void>('syncWidgets', {'widgets': widgets});
    } on MissingPluginException {
      // Non-Windows or headless runners use in-app surface only.
    }
  }

  @override
  Future<void> removeWidget(String id) async {
    try {
      await _channel.invokeMethod<void>('removeWidget', {'id': id});
    } on MissingPluginException {}
  }

  @override
  Future<void> clearAll() async {
    try {
      await _channel.invokeMethod<void>('clearAll');
    } on MissingPluginException {}
  }
}
