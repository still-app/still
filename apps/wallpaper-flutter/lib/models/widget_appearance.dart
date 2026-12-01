import 'package:flutter/foundation.dart';

@immutable
class WidgetStyle {
  const WidgetStyle({
    this.fontFamily = '',
    this.fontSize = 16,
    this.textColor = '#FFF4F6F8',
    this.backgroundColor = '#FF182029',
    this.backgroundOpacity = 0.68,
    this.borderColor = '#2EFFFFFF',
    this.borderWidth = 1,
    this.borderRadius = 0,
    this.shadowEnabled = false,
    this.shadowBlur = 0,
    this.shadowOpacity = 0.0,
    this.glass = true,
    this.padding = 24,
    this.alignment = 'left',
    this.effects = const {},
  });

  factory WidgetStyle.fromJson(Map value) {
    // Upgrade the old stock appearance; explicit custom colors/fonts survive.
    if (value['font_family'] == 'Georgia' &&
        value['font_size'] == 15 &&
        value['text_color'] == '#FFF4F6F8' &&
        value['background_color'] == '#FF20252A' &&
        value['background_opacity'] == .62 &&
        value['border_width'] == 0 &&
        value['padding'] == 22 &&
        value['shadow_enabled'] != true &&
        (value['effects'] as Map? ?? const {}).isEmpty &&
        (value['alignment'] ?? 'left') == 'left' &&
        (value['border_radius'] ?? 0) == 0) {
      return const WidgetStyle();
    }
    return WidgetStyle(
      fontFamily: value['font_family'] as String? ?? '',
      fontSize: (value['font_size'] as num?)?.toDouble() ?? 16,
      textColor: value['text_color'] as String? ?? '#FFF4F6F8',
      backgroundColor: value['background_color'] as String? ?? '#FF182029',
      backgroundOpacity:
          (value['background_opacity'] as num?)?.toDouble() ?? 0.68,
      borderColor: value['border_color'] as String? ?? '#2EFFFFFF',
      borderWidth: (value['border_width'] as num?)?.toDouble() ?? 1,
      borderRadius: (value['border_radius'] as num?)?.toDouble() ?? 0,
      shadowEnabled: value['shadow_enabled'] == true,
      shadowBlur: (value['shadow_blur'] as num?)?.toDouble() ?? 0,
      shadowOpacity: (value['shadow_opacity'] as num?)?.toDouble() ?? 0.0,
      glass: value['glass'] != false,
      padding: (value['padding'] as num?)?.toDouble() ?? 24,
      alignment: value['alignment'] as String? ?? 'left',
      effects: Map<String, Object?>.unmodifiable(
        (value['effects'] as Map? ?? const {}).cast<String, Object?>(),
      ),
    );
  }

  final String fontFamily, textColor, backgroundColor, borderColor, alignment;
  final double fontSize,
      backgroundOpacity,
      borderWidth,
      borderRadius,
      shadowBlur,
      shadowOpacity,
      padding;
  final bool shadowEnabled, glass;
  final Map<String, Object?> effects;

  WidgetStyle copyWith({
    String? fontFamily,
    double? fontSize,
    String? textColor,
    String? backgroundColor,
    double? backgroundOpacity,
    String? borderColor,
    double? borderWidth,
    double? borderRadius,
    bool? shadowEnabled,
    double? shadowBlur,
    double? shadowOpacity,
    bool? glass,
    double? padding,
    String? alignment,
    Map<String, Object?>? effects,
  }) => WidgetStyle(
    fontFamily: fontFamily ?? this.fontFamily,
    fontSize: fontSize ?? this.fontSize,
    textColor: textColor ?? this.textColor,
    backgroundColor: backgroundColor ?? this.backgroundColor,
    backgroundOpacity: backgroundOpacity ?? this.backgroundOpacity,
    borderColor: borderColor ?? this.borderColor,
    borderWidth: borderWidth ?? this.borderWidth,
    borderRadius: borderRadius ?? this.borderRadius,
    shadowEnabled: shadowEnabled ?? this.shadowEnabled,
    shadowBlur: shadowBlur ?? this.shadowBlur,
    shadowOpacity: shadowOpacity ?? this.shadowOpacity,
    glass: glass ?? this.glass,
    padding: padding ?? this.padding,
    alignment: alignment ?? this.alignment,
    effects: effects ?? this.effects,
  );

  Map<String, Object?> toJson() => {
    'font_family': fontFamily,
    'font_size': fontSize,
    'text_color': textColor,
    'background_color': backgroundColor,
    'background_opacity': backgroundOpacity,
    'border_color': borderColor,
    'border_width': borderWidth,
    'border_radius': borderRadius,
    'shadow_enabled': shadowEnabled,
    'shadow_blur': shadowBlur,
    'shadow_opacity': shadowOpacity,
    'glass': glass,
    'padding': padding,
    'alignment': alignment,
    'effects': effects,
  };
}

@immutable
class WidgetPlacement {
  const WidgetPlacement({
    this.displayId,
    this.anchor = 'bottom_left',
    this.offsetX = 36,
    this.offsetY = 48,
    this.width = 400,
    this.height = 196,
    this.layer = 'desktop_bottom',
    this.locked = false,
    this.clickThrough = false,
  });

  factory WidgetPlacement.fromJson(Map value) => WidgetPlacement(
    displayId: value['display_id'] as String?,
    anchor: value['anchor'] as String? ?? 'bottom_left',
    offsetX: (value['offset_x'] as num?)?.toDouble() ?? 36,
    offsetY: (value['offset_y'] as num?)?.toDouble() ?? 48,
    width: (value['width'] as num?)?.toDouble() ?? 400,
    height: (value['height'] as num?)?.toDouble() ?? 196,
    layer: value['layer'] as String? ?? 'desktop_bottom',
    locked: value['locked'] == true,
    clickThrough: value['click_through'] == true,
  );

  final String? displayId;
  final String anchor, layer;
  final double offsetX, offsetY, width, height;
  final bool locked, clickThrough;

  WidgetPlacement copyWith({
    Object? displayId = _unset,
    String? anchor,
    double? offsetX,
    double? offsetY,
    double? width,
    double? height,
    String? layer,
    bool? locked,
    bool? clickThrough,
  }) => WidgetPlacement(
    displayId: identical(displayId, _unset)
        ? this.displayId
        : displayId as String?,
    anchor: anchor ?? this.anchor,
    offsetX: offsetX ?? this.offsetX,
    offsetY: offsetY ?? this.offsetY,
    width: width ?? this.width,
    height: height ?? this.height,
    layer: layer ?? this.layer,
    locked: locked ?? this.locked,
    clickThrough: clickThrough ?? this.clickThrough,
  );

  Map<String, Object?> toJson() => {
    'display_id': displayId,
    'anchor': anchor,
    'offset_x': offsetX,
    'offset_y': offsetY,
    'width': width,
    'height': height,
    'layer': layer,
    'locked': locked,
    'click_through': clickThrough,
  };
}

const _unset = Object();
