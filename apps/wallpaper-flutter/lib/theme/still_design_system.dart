import 'package:material_ui/material_ui.dart';

/// Canonical spacing scale (strict 4px grid) for all Still surfaces.
abstract final class StillSpace {
  static const double xxs = 4;
  static const double xs = 8;
  static const double sm = 12;
  static const double md = 16;
  static const double lg = 20;
  static const double xl = 24;
  static const double xxl = 32;
  static const double pageX = 36;
  static const double pageY = 32;
}

/// Canonical layout & control dimensions aligned with the Gallery & Dock.
abstract final class StillMetrics {
  static const double contentMaxWidth = 1120;
  static const double readingMaxWidth = 680;
  static const double chromeHeight = 52;
  static const double controlHeight = 40;
  static const double compactControlHeight = 40;
  static const double formControlHeight = 48;
  static const double iconSm = 16;
  static const double iconMd = 20;
  static const double iconLg = 24;
  static const double pluginIconSize = 42;

  /// HiDPI-safe 1-physical-pixel hairline clamped to a readable range.
  static double hairline(BuildContext context) {
    final dpr = MediaQuery.devicePixelRatioOf(context);
    if (dpr <= 0) return 1.0;
    return (1.0 / dpr).clamp(0.5, 1.0);
  }
}

/// Canonical motion timings honoring OS reduced-motion preferences.
abstract final class StillMotion {
  static const Duration fast = Duration(milliseconds: 140);
  static const Duration medium = Duration(milliseconds: 220);
  static const Curve curve = Curves.easeOutCubic;

  static Duration duration(BuildContext context, Duration preferred) =>
      MediaQuery.disableAnimationsOf(context) ? Duration.zero : preferred;
}

/// Signature monochrome graphite & frost tokens anchored to the Gallery & Dock.
abstract final class StillPalette {
  static const Color dockCharcoal = Color(0xFF20252A);
  static const Color dockInk = Color(0xFFF4F6F8);
  static const Color dockMuted = Color(0xFFC3C8CE);
  static const Color dockOutline = Color(0xFF555B62);
  static const Color dockSlate = Color(0xFF424A52);
}

/// Unified Latin + CJK typography stacks and editorial text hierarchy.
abstract final class StillTypography {
  static const List<String> sansFallback = [
    'Segoe UI',
    'PingFang SC',
    'Microsoft YaHei UI',
    'Noto Sans CJK SC',
    'Noto Sans SC',
    'Noto Sans Arabic',
    'Noto Sans',
    'DejaVu Sans',
    'Helvetica Neue',
    'sans-serif',
  ];

  static const List<String> serifFallback = [
    'Times New Roman',
    'Georgia',
    'Noto Serif CJK SC',
    'Source Han Serif SC',
    'Songti SC',
    'SimSun',
    'serif',
  ];

  static TextTheme buildTextTheme(TextTheme base, ColorScheme scheme) {
    TextStyle? tune(
      TextStyle? style, {
      double? size,
      double? height,
      FontWeight? weight,
      double? spacing,
      Color? color,
    }) => (style ?? const TextStyle()).copyWith(
      fontFamilyFallback: sansFallback,
      fontSize: size,
      height: height,
      fontWeight: weight,
      letterSpacing: spacing,
      color: color,
    );

    return base.copyWith(
      headlineLarge: tune(
        base.headlineLarge,
        size: 28,
        height: 1.22,
        weight: FontWeight.w400,
        spacing: -0.5,
        color: scheme.onSurface,
      ),
      headlineSmall: tune(
        base.headlineSmall,
        size: 22,
        height: 1.25,
        weight: FontWeight.w400,
        spacing: -0.25,
        color: scheme.onSurface,
      ),
      titleLarge: tune(
        base.titleLarge,
        size: 18,
        height: 1.3,
        weight: FontWeight.w500,
        spacing: -0.15,
        color: scheme.onSurface,
      ),
      titleMedium: tune(
        base.titleMedium,
        size: 15,
        height: 1.35,
        weight: FontWeight.w500,
        spacing: -0.05,
        color: scheme.onSurface,
      ),
      titleSmall: tune(
        base.titleSmall,
        size: 13.5,
        height: 1.35,
        weight: FontWeight.w500,
        spacing: 0,
        color: scheme.onSurface,
      ),
      bodyLarge: tune(
        base.bodyLarge,
        size: 14.5,
        height: 1.56,
        weight: FontWeight.w400,
        color: scheme.onSurface,
      ),
      bodyMedium: tune(
        base.bodyMedium,
        size: 13.5,
        height: 1.5,
        weight: FontWeight.w400,
        color: scheme.onSurface,
      ),
      bodySmall: tune(
        base.bodySmall,
        size: 12,
        height: 1.46,
        weight: FontWeight.w400,
        color: scheme.onSurfaceVariant,
      ),
      labelLarge: tune(
        base.labelLarge,
        size: 13.5,
        height: 1.3,
        weight: FontWeight.w500,
        spacing: 0.05,
        color: scheme.onSurface,
      ),
      labelMedium: tune(
        base.labelMedium,
        size: 11.5,
        height: 1.25,
        weight: FontWeight.w500,
        spacing: 0.25,
        color: scheme.onSurfaceVariant,
      ),
      labelSmall: tune(
        base.labelSmall,
        size: 10.5,
        height: 1.25,
        weight: FontWeight.w500,
        spacing: 0.4,
        color: scheme.onSurfaceVariant,
      ),
    );
  }
}

/// Cool monochrome architectural gallery theme aligned 1:1 with Gallery & Dock.
abstract final class StillTheme {
  static const RoundedRectangleBorder squareShape = RoundedRectangleBorder(
    borderRadius: BorderRadius.zero,
  );

  static ColorScheme _colorScheme(Brightness brightness) {
    if (brightness == Brightness.dark) {
      return const ColorScheme(
        brightness: Brightness.dark,
        primary: StillPalette.dockInk,
        onPrimary: StillPalette.dockCharcoal,
        primaryContainer: StillPalette.dockSlate,
        onPrimaryContainer: StillPalette.dockInk,
        secondary: StillPalette.dockMuted,
        onSecondary: StillPalette.dockCharcoal,
        secondaryContainer: Color(0xFF2D333A),
        onSecondaryContainer: StillPalette.dockInk,
        tertiary: Color(0xFF9EA6AF),
        onTertiary: StillPalette.dockCharcoal,
        tertiaryContainer: Color(0xFF2A3037),
        onTertiaryContainer: StillPalette.dockInk,
        error: Color(0xFFE07A7A),
        onError: Color(0xFF241010),
        errorContainer: Color(0xFF3E2224),
        onErrorContainer: Color(0xFFF6D5D5),
        surface: Color(0xFF1A1E23),
        onSurface: StillPalette.dockInk,
        onSurfaceVariant: StillPalette.dockMuted,
        surfaceContainerLowest: Color(0xFF14181C),
        surfaceContainerLow: StillPalette.dockCharcoal,
        surfaceContainer: Color(0xFF262C32),
        surfaceContainerHigh: Color(0xFF2D343B),
        surfaceContainerHighest: Color(0xFF363E46),
        outline: Color(0xFF707880),
        outlineVariant: Color(0xFF3E454D),
        shadow: Color(0xFF000000),
        scrim: Color(0xFF000000),
        inverseSurface: StillPalette.dockInk,
        onInverseSurface: StillPalette.dockCharcoal,
        inversePrimary: StillPalette.dockCharcoal,
        surfaceTint: Colors.transparent,
      );
    }
    return const ColorScheme(
      brightness: Brightness.light,
      primary: StillPalette.dockCharcoal,
      onPrimary: StillPalette.dockInk,
      primaryContainer: Color(0xFFE4E8EC),
      onPrimaryContainer: StillPalette.dockCharcoal,
      secondary: Color(0xFF474E56),
      onSecondary: StillPalette.dockInk,
      secondaryContainer: Color(0xFFE9EDF1),
      onSecondaryContainer: StillPalette.dockCharcoal,
      tertiary: Color(0xFF5A626B),
      onTertiary: StillPalette.dockInk,
      tertiaryContainer: Color(0xFFECEFF3),
      onTertiaryContainer: StillPalette.dockCharcoal,
      error: Color(0xFFB33A3A),
      onError: Color(0xFFFFFFFF),
      errorContainer: Color(0xFFF6E4E4),
      onErrorContainer: Color(0xFF5E1B1B),
      surface: Color(0xFFF3F5F7),
      onSurface: Color(0xFF1A1E23),
      onSurfaceVariant: Color(0xFF5D656F),
      surfaceContainerLowest: Color(0xFFECEFF2),
      surfaceContainerLow: Color(0xFFFAFBFD),
      surfaceContainer: Color(0xFFEDF0F3),
      surfaceContainerHigh: Color(0xFFE4E8EC),
      surfaceContainerHighest: Color(0xFFDCE1E6),
      outline: Color(0xFF8B939D),
      outlineVariant: Color(0xFFD5DAE0),
      shadow: Color(0xFF000000),
      scrim: Color(0xFF000000),
      inverseSurface: StillPalette.dockCharcoal,
      onInverseSurface: StillPalette.dockInk,
      inversePrimary: StillPalette.dockInk,
      surfaceTint: Colors.transparent,
    );
  }

  static ThemeData build(Brightness brightness) {
    final scheme = _colorScheme(brightness);
    final isDark = brightness == Brightness.dark;
    final base = ThemeData(
      useMaterial3: true,
      colorScheme: scheme,
      fontFamilyFallback: StillTypography.sansFallback,
      visualDensity: VisualDensity.standard,
      materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
      splashFactory: NoSplash.splashFactory,
    );
    final textTheme = StillTypography.buildTextTheme(base.textTheme, scheme);

    // Keep foreground/background colors derived from the active ColorScheme so
    // local dark-glass subtrees (such as the floating Dock) resolve crisp ink
    // automatically instead of inheriting the outer light ColorScheme.
    final primaryButtonStyle = ButtonStyle(
      shape: const WidgetStatePropertyAll(squareShape),
      elevation: const WidgetStatePropertyAll(0),
      minimumSize: const WidgetStatePropertyAll(
        Size(StillMetrics.controlHeight, StillMetrics.controlHeight),
      ),
      padding: const WidgetStatePropertyAll(
        EdgeInsets.symmetric(horizontal: 14, vertical: 0),
      ),
      textStyle: WidgetStatePropertyAll(textTheme.labelLarge),
    );

    final secondaryButtonStyle = ButtonStyle(
      shape: const WidgetStatePropertyAll(squareShape),
      elevation: const WidgetStatePropertyAll(0),
      minimumSize: const WidgetStatePropertyAll(
        Size(StillMetrics.controlHeight, StillMetrics.controlHeight),
      ),
      padding: const WidgetStatePropertyAll(
        EdgeInsets.symmetric(horizontal: 14, vertical: 0),
      ),
      backgroundColor: WidgetStateProperty.resolveWith((states) {
        if (states.contains(WidgetState.disabled)) {
          return scheme.onSurface.withValues(alpha: isDark ? 0.04 : 0.03);
        }
        if (states.contains(WidgetState.hovered)) {
          return scheme.onSurface.withValues(alpha: isDark ? 0.17 : 0.11);
        }
        return scheme.onSurface.withValues(alpha: isDark ? 0.11 : 0.065);
      }),
      side: const WidgetStatePropertyAll(BorderSide.none),
      textStyle: WidgetStatePropertyAll(textTheme.labelLarge),
    );

    final textButtonStyle = ButtonStyle(
      shape: const WidgetStatePropertyAll(squareShape),
      minimumSize: const WidgetStatePropertyAll(
        Size(StillMetrics.controlHeight, StillMetrics.controlHeight),
      ),
      padding: const WidgetStatePropertyAll(
        EdgeInsets.symmetric(horizontal: 12, vertical: 0),
      ),
      textStyle: WidgetStatePropertyAll(textTheme.labelLarge),
    );

    final menuStyle = MenuStyle(
      shape: const WidgetStatePropertyAll(squareShape),
      backgroundColor: WidgetStatePropertyAll(
        scheme.surface.withValues(alpha: isDark ? 0.86 : 0.90),
      ),
      surfaceTintColor: const WidgetStatePropertyAll(Colors.transparent),
      elevation: const WidgetStatePropertyAll(0),
      side: WidgetStatePropertyAll(
        BorderSide(color: scheme.onSurface.withValues(alpha: 0.08)),
      ),
    );

    final inputBorder = UnderlineInputBorder(
      borderRadius: BorderRadius.zero,
      borderSide: BorderSide(
        color: scheme.onSurface.withValues(alpha: isDark ? 0.16 : 0.14),
      ),
    );
    final focusedBorder = UnderlineInputBorder(
      borderRadius: BorderRadius.zero,
      borderSide: BorderSide(color: scheme.onSurface, width: 1.25),
    );
    final errorBorder = UnderlineInputBorder(
      borderRadius: BorderRadius.zero,
      borderSide: BorderSide(color: scheme.error),
    );
    final inputDecoration = InputDecorationThemeData(
      isDense: false,
      floatingLabelBehavior: FloatingLabelBehavior.always,
      constraints: const BoxConstraints(
        minHeight: StillMetrics.formControlHeight,
      ),
      filled: true,
      fillColor: scheme.onSurface.withValues(alpha: isDark ? 0.07 : 0.045),
      contentPadding: const EdgeInsets.symmetric(
        horizontal: StillSpace.sm,
        vertical: StillSpace.xxs,
      ),
      labelStyle: textTheme.bodyMedium?.copyWith(
        color: scheme.onSurfaceVariant,
      ),
      floatingLabelStyle: textTheme.labelMedium?.copyWith(
        color: scheme.onSurface,
      ),
      border: inputBorder,
      enabledBorder: inputBorder,
      focusedBorder: focusedBorder,
      errorBorder: errorBorder,
      focusedErrorBorder: errorBorder,
    );

    return base.copyWith(
      textTheme: textTheme,
      scaffoldBackgroundColor: scheme.surfaceContainerLowest,
      dividerTheme: DividerThemeData(
        color: scheme.onSurface.withValues(alpha: isDark ? 0.10 : 0.08),
        thickness: 1,
        space: 1,
      ),
      cardTheme: CardThemeData(
        shape: squareShape,
        elevation: 0,
        margin: EdgeInsets.zero,
        color: scheme.surface.withValues(alpha: isDark ? 0.34 : 0.48),
        surfaceTintColor: Colors.transparent,
      ),
      dialogTheme: DialogThemeData(
        shape: squareShape,
        elevation: 0,
        backgroundColor: scheme.surface.withValues(alpha: isDark ? 0.88 : 0.92),
        surfaceTintColor: Colors.transparent,
      ),
      bottomSheetTheme: BottomSheetThemeData(
        shape: squareShape,
        backgroundColor: scheme.surface.withValues(alpha: isDark ? 0.88 : 0.92),
        surfaceTintColor: Colors.transparent,
      ),
      drawerTheme: const DrawerThemeData(
        width: 304,
        elevation: 0,
        shadowColor: Colors.transparent,
        surfaceTintColor: Colors.transparent,
        shape: squareShape,
        endShape: squareShape,
        clipBehavior: Clip.none,
      ),
      searchBarTheme: const SearchBarThemeData(
        shape: WidgetStatePropertyAll(squareShape),
        elevation: WidgetStatePropertyAll(0),
      ),
      searchViewTheme: const SearchViewThemeData(shape: squareShape),
      navigationDrawerTheme: NavigationDrawerThemeData(
        elevation: 0,
        shadowColor: Colors.transparent,
        surfaceTintColor: Colors.transparent,
        tileHeight: 48,
        indicatorShape: squareShape,
        indicatorSize: const Size(304, 48),
        indicatorColor: scheme.onSurface.withValues(
          alpha: isDark ? 0.12 : 0.08,
        ),
        iconTheme: WidgetStateProperty.resolveWith(
          (states) => IconThemeData(
            size: 20,
            color: states.contains(WidgetState.selected)
                ? scheme.onSurface
                : scheme.onSurfaceVariant,
          ),
        ),
        labelTextStyle: WidgetStateProperty.resolveWith(
          (states) => textTheme.labelLarge?.copyWith(
            fontWeight: states.contains(WidgetState.selected)
                ? FontWeight.w600
                : FontWeight.w400,
            color: states.contains(WidgetState.selected)
                ? scheme.onSurface
                : scheme.onSurfaceVariant,
          ),
        ),
      ),
      navigationRailTheme: const NavigationRailThemeData(
        indicatorShape: squareShape,
      ),
      listTileTheme: const ListTileThemeData(shape: squareShape),
      expansionTileTheme: ExpansionTileThemeData(
        shape: const Border(),
        collapsedShape: const Border(),
        iconColor: scheme.onSurface,
        collapsedIconColor: scheme.onSurfaceVariant,
        textColor: scheme.onSurface,
        collapsedTextColor: scheme.onSurface,
      ),
      switchTheme: SwitchThemeData(
        thumbColor: WidgetStateProperty.resolveWith((states) {
          if (states.contains(WidgetState.disabled)) {
            return Colors.white.withValues(alpha: isDark ? 0.35 : 0.65);
          }
          return Colors.white.withValues(alpha: isDark ? 0.92 : 0.96);
        }),
        trackColor: WidgetStateProperty.resolveWith((states) {
          if (states.contains(WidgetState.disabled)) {
            return scheme.onSurface.withValues(alpha: 0.08);
          }
          if (states.contains(WidgetState.selected)) {
            return isDark ? const Color(0x8C9EB2C8) : const Color(0xBD5E7288);
          }
          return isDark ? const Color(0x28FFFFFF) : const Color(0x458A98A8);
        }),
        trackOutlineColor: WidgetStatePropertyAll(
          isDark
              ? Colors.white.withValues(alpha: 0.22)
              : Colors.white.withValues(alpha: 0.72),
        ),
        trackOutlineWidth: const WidgetStatePropertyAll(1),
        materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
      ),
      sliderTheme: SliderThemeData(
        trackHeight: 2,
        trackShape: const RectangularSliderTrackShape(),
        activeTrackColor: scheme.onSurface,
        inactiveTrackColor: scheme.onSurface.withValues(
          alpha: isDark ? 0.16 : 0.14,
        ),
        disabledActiveTrackColor: scheme.onSurface.withValues(alpha: 0.28),
        disabledInactiveTrackColor: scheme.onSurface.withValues(alpha: 0.08),
        thumbColor: scheme.onSurface,
        disabledThumbColor: scheme.onSurface.withValues(alpha: 0.34),
        overlayColor: Colors.transparent,
        thumbShape: const _SquareSliderThumbShape(),
        overlayShape: SliderComponentShape.noOverlay,
        tickMarkShape: SliderTickMarkShape.noTickMark,
        valueIndicatorShape: const RectangularSliderValueIndicatorShape(),
        valueIndicatorColor: StillPalette.dockCharcoal,
        valueIndicatorTextStyle: textTheme.labelSmall?.copyWith(
          color: StillPalette.dockInk,
        ),
      ),
      progressIndicatorTheme: ProgressIndicatorThemeData(
        color: scheme.primary,
        linearTrackColor: scheme.onSurface.withValues(alpha: 0.12),
        borderRadius: BorderRadius.zero,
      ),
      floatingActionButtonTheme: const FloatingActionButtonThemeData(
        shape: squareShape,
      ),
      toggleButtonsTheme: const ToggleButtonsThemeData(
        borderRadius: BorderRadius.zero,
      ),
      chipTheme: base.chipTheme.copyWith(
        shape: squareShape,
        backgroundColor: scheme.onSurface.withValues(
          alpha: isDark ? 0.08 : 0.055,
        ),
        selectedColor: scheme.onSurface.withValues(alpha: isDark ? 0.18 : 0.12),
        side: BorderSide.none,
        // Reserve one line at the same height whether the checkmark is present
        // or not. The selected state must never resize its neighbouring chips.
        padding: const EdgeInsets.symmetric(
          horizontal: StillSpace.xs,
          vertical: 4,
        ),
        labelPadding: const EdgeInsets.symmetric(horizontal: 4, vertical: 4),
        labelStyle: textTheme.labelLarge?.copyWith(color: scheme.onSurface),
        iconTheme: const IconThemeData(size: StillMetrics.iconMd),
        avatarBoxConstraints: const BoxConstraints.tightFor(
          width: 20,
          height: 20,
        ),
      ),
      filledButtonTheme: FilledButtonThemeData(style: primaryButtonStyle),
      elevatedButtonTheme: ElevatedButtonThemeData(style: primaryButtonStyle),
      outlinedButtonTheme: OutlinedButtonThemeData(style: secondaryButtonStyle),
      textButtonTheme: TextButtonThemeData(style: textButtonStyle),
      iconButtonTheme: IconButtonThemeData(
        style: IconButton.styleFrom(
          shape: squareShape,
          minimumSize: const Size(
            StillMetrics.compactControlHeight,
            StillMetrics.compactControlHeight,
          ),
          iconSize: StillMetrics.iconMd,
          padding: const EdgeInsets.all(10),
        ),
      ),
      segmentedButtonTheme: SegmentedButtonThemeData(
        style: ButtonStyle(
          shape: const WidgetStatePropertyAll(squareShape),
          backgroundColor: WidgetStateProperty.resolveWith((states) {
            if (states.contains(WidgetState.disabled)) {
              return scheme.onSurface.withValues(
                alpha: states.contains(WidgetState.selected)
                    ? (isDark ? 0.14 : 0.10)
                    : (isDark ? 0.03 : 0.02),
              );
            }
            if (states.contains(WidgetState.selected)) {
              return scheme.primary;
            }
            if (states.contains(WidgetState.hovered)) {
              return scheme.onSurface.withValues(alpha: isDark ? 0.12 : 0.08);
            }
            return scheme.onSurface.withValues(alpha: isDark ? 0.06 : 0.04);
          }),
          foregroundColor: WidgetStateProperty.resolveWith((states) {
            if (states.contains(WidgetState.disabled)) {
              return scheme.onSurface.withValues(alpha: 0.38);
            }
            if (states.contains(WidgetState.selected)) {
              return scheme.onPrimary;
            }
            return scheme.onSurface;
          }),
          side: WidgetStateProperty.resolveWith((states) {
            return BorderSide(
              color: scheme.onSurface.withValues(
                alpha: states.contains(WidgetState.disabled) ? 0.06 : 0.12,
              ),
            );
          }),
          minimumSize: const WidgetStatePropertyAll(
            Size(StillMetrics.compactControlHeight, StillMetrics.controlHeight),
          ),
        ),
      ),
      menuTheme: MenuThemeData(style: menuStyle),
      menuButtonTheme: MenuButtonThemeData(style: textButtonStyle),
      popupMenuTheme: PopupMenuThemeData(
        shape: squareShape,
        elevation: 0,
        color: scheme.surface.withValues(alpha: isDark ? 0.86 : 0.90),
        surfaceTintColor: Colors.transparent,
      ),
      dropdownMenuTheme: DropdownMenuThemeData(
        menuStyle: menuStyle,
        inputDecorationTheme: inputDecoration,
      ),
      inputDecorationTheme: inputDecoration,
      checkboxTheme: CheckboxThemeData(
        shape: squareShape,
        fillColor: WidgetStateProperty.resolveWith((states) {
          if (states.contains(WidgetState.disabled)) {
            return states.contains(WidgetState.selected)
                ? scheme.onSurface.withValues(alpha: 0.24)
                : Colors.transparent;
          }
          if (states.contains(WidgetState.selected)) return scheme.primary;
          return Colors.transparent;
        }),
        checkColor: WidgetStateProperty.resolveWith((states) {
          if (states.contains(WidgetState.disabled)) {
            return scheme.surface.withValues(alpha: 0.72);
          }
          return scheme.onPrimary;
        }),
        side: WidgetStateBorderSide.resolveWith((states) {
          if (states.contains(WidgetState.disabled)) {
            return BorderSide(color: scheme.onSurface.withValues(alpha: 0.18));
          }
          return BorderSide(color: scheme.onSurface.withValues(alpha: 0.36));
        }),
      ),
      snackBarTheme: SnackBarThemeData(
        shape: squareShape,
        backgroundColor: StillPalette.dockCharcoal.withValues(alpha: 0.90),
        contentTextStyle: textTheme.bodyMedium?.copyWith(
          color: StillPalette.dockInk,
        ),
        actionTextColor: StillPalette.dockInk,
        disabledActionTextColor: StillPalette.dockMuted.withValues(alpha: 0.55),
      ),
      scrollbarTheme: const ScrollbarThemeData(radius: Radius.zero),
      tooltipTheme: TooltipThemeData(
        decoration: ShapeDecoration(
          color: StillPalette.dockCharcoal.withValues(alpha: 0.90),
          shape: squareShape,
        ),
        textStyle: textTheme.labelSmall?.copyWith(
          color: StillPalette.dockInk,
          letterSpacing: 0.1,
        ),
      ),
      datePickerTheme: const DatePickerThemeData(shape: squareShape),
      timePickerTheme: const TimePickerThemeData(shape: squareShape),
    );
  }
}

/// Reserves a stable selection-mark slot without an avatar's decorative scrim.
class StillSelectionMarkBorder extends CircleBorder {
  const StillSelectionMarkBorder();

  @override
  void paintInterior(
    Canvas canvas,
    Rect rect,
    Paint paint, {
    TextDirection? textDirection,
  }) {}
}

class _SquareSliderThumbShape extends SliderComponentShape {
  const _SquareSliderThumbShape();

  @override
  Size getPreferredSize(bool isEnabled, bool isDiscrete) => const Size(6, 14);

  @override
  void paint(
    PaintingContext context,
    Offset center, {
    required Animation<double> activationAnimation,
    required Animation<double> enableAnimation,
    required bool isDiscrete,
    required TextPainter labelPainter,
    required RenderBox parentBox,
    required SliderThemeData sliderTheme,
    required TextDirection textDirection,
    required double value,
    required double textScaleFactor,
    required Size sizeWithOverflow,
  }) {
    final enabledColor = sliderTheme.thumbColor ?? Colors.white;
    final disabledColor =
        sliderTheme.disabledThumbColor ?? enabledColor.withValues(alpha: 0.34);
    final color =
        Color.lerp(disabledColor, enabledColor, enableAnimation.value) ??
        enabledColor;
    final rect = Rect.fromCenter(center: center, width: 6, height: 14);
    if (activationAnimation.value > 0) {
      context.canvas.drawRect(
        rect.inflate(3 * activationAnimation.value),
        Paint()
          ..color = color.withValues(alpha: 0.34 * activationAnimation.value)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.5,
      );
    }
    context.canvas.drawRect(rect, Paint()..color = color);
  }
}
