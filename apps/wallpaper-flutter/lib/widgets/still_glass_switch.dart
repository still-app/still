import 'dart:ui' show ImageFilter;

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../theme/still_design_system.dart';

/// Rounded frosted track and a clear magnifying backdrop lens, with a
/// specular edge rather than an opaque white thumb or mechanical bevel.
class StillGlassSwitch extends StatefulWidget {
  const StillGlassSwitch({
    super.key,
    required this.value,
    required this.onChanged,
    this.autofocus = false,
  });

  final bool value;
  final ValueChanged<bool>? onChanged;
  final bool autofocus;

  @override
  State<StillGlassSwitch> createState() => _StillGlassSwitchState();
}

class _StillGlassSwitchState extends State<StillGlassSwitch>
    with TickerProviderStateMixin {
  late final AnimationController _slide = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 200),
    value: widget.value ? 1.0 : 0.0,
  );
  late final AnimationController _press = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 120),
    value: 0.0,
  );
  bool _hovered = false;
  bool _focused = false;

  bool get _enabled => widget.onChanged != null;

  @override
  void didUpdateWidget(StillGlassSwitch oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.value != widget.value) {
      final duration = StillMotion.duration(
        context,
        const Duration(milliseconds: 200),
      );
      _slide.duration = duration;
      if (duration == Duration.zero) {
        _slide.value = widget.value ? 1.0 : 0.0;
      } else {
        _slide.animateTo(widget.value ? 1.0 : 0.0, curve: Curves.easeOutCubic);
      }
    }
  }

  @override
  void dispose() {
    _slide.dispose();
    _press.dispose();
    super.dispose();
  }

  void _toggle() {
    if (!_enabled) return;
    widget.onChanged!(!widget.value);
  }

  void _setPressed(bool down) {
    if (!_enabled) return;
    final duration = StillMotion.duration(
      context,
      const Duration(milliseconds: 120),
    );
    _press.duration = duration;
    if (duration == Duration.zero) {
      _press.value = down ? 1.0 : 0.0;
    } else {
      _press.animateTo(down ? 1.0 : 0.0, curve: Curves.easeOutCubic);
    }
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).colorScheme.brightness == Brightness.dark;
    return Semantics(
      toggled: widget.value,
      enabled: _enabled,
      onTap: _enabled ? _toggle : null,
      child: FocusableActionDetector(
        enabled: _enabled,
        autofocus: widget.autofocus,
        mouseCursor: _enabled
            ? SystemMouseCursors.click
            : SystemMouseCursors.basic,
        onShowHoverHighlight: (value) {
          if (_hovered != value) setState(() => _hovered = value);
        },
        onShowFocusHighlight: (value) {
          if (_focused != value) setState(() => _focused = value);
        },
        shortcuts: const <ShortcutActivator, Intent>{
          SingleActivator(LogicalKeyboardKey.space): ActivateIntent(),
          SingleActivator(LogicalKeyboardKey.enter): ActivateIntent(),
        },
        actions: <Type, Action<Intent>>{
          ActivateIntent: CallbackAction<ActivateIntent>(
            onInvoke: (_) {
              _toggle();
              return null;
            },
          ),
        },
        child: GestureDetector(
          excludeFromSemantics: true,
          behavior: HitTestBehavior.opaque,
          onTap: _enabled ? _toggle : null,
          onTapDown: _enabled ? (_) => _setPressed(true) : null,
          onTapUp: _enabled ? (_) => _setPressed(false) : null,
          onTapCancel: _enabled ? () => _setPressed(false) : null,
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 9, horizontal: 3),
            child: AnimatedBuilder(
              animation: Listenable.merge([_slide, _press]),
              builder: (context, _) {
                // The lens shares the track's exact end-cap geometry. An inset
                // creates a second concentric arc at the occupied end.
                const width = 46.0, height = 26.0, inset = 0.0;
                const thumbHeight = height - inset * 2;
                final thumbWidth = thumbHeight + _press.value * 3;
                final rtl = Directionality.of(context) == TextDirection.rtl;
                final position = rtl ? 1 - _slide.value : _slide.value;
                final left =
                    inset + position * (width - inset * 2 - thumbWidth);
                final lensMatrix = Matrix4.diagonal3Values(1.14, 1.14, 1)
                  ..setTranslationRaw(-thumbWidth * .07, -thumbHeight * .07, 0);
                return SizedBox(
                  key: const ValueKey('glass-switch-track'),
                  width: width,
                  height: height,
                  child: Stack(
                    clipBehavior: Clip.none,
                    children: [
                      Positioned.fill(
                        child: ClipRRect(
                          borderRadius: BorderRadius.circular(height / 2),
                          child: BackdropFilter(
                            filter: ImageFilter.blur(sigmaX: 3, sigmaY: 3),
                            child: const ColoredBox(color: Colors.transparent),
                          ),
                        ),
                      ),
                      Positioned(
                        key: const ValueKey('glass-switch-lens'),
                        left: left,
                        top: inset,
                        width: thumbWidth,
                        height: thumbHeight,
                        child: ClipRRect(
                          borderRadius: BorderRadius.circular(thumbHeight / 2),
                          child: BackdropFilter(
                            filter: ImageFilter.compose(
                              outer: ImageFilter.blur(sigmaX: .4, sigmaY: .4),
                              inner: ImageFilter.matrix(lensMatrix.storage),
                            ),
                            child: CustomPaint(
                              painter: _GlassLensPainter(
                                isDark: isDark,
                                enabled: _enabled,
                                hovered: _hovered,
                              ),
                            ),
                          ),
                        ),
                      ),
                      // The lens samples the backdrop before the track is drawn.
                      // This prevents the rim from becoming a second crescent.
                      IgnorePointer(
                        child: CustomPaint(
                          size: const Size(width, height),
                          painter: _GlassTrackPainter(
                            position: _slide.value,
                            lens: Rect.fromLTWH(
                              left,
                              inset,
                              thumbWidth,
                              thumbHeight,
                            ),
                            isDark: isDark,
                            enabled: _enabled,
                            focused: _focused,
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
      ),
    );
  }
}

class _GlassTrackPainter extends CustomPainter {
  const _GlassTrackPainter({
    required this.position,
    required this.lens,
    required this.isDark,
    required this.enabled,
    required this.focused,
  });
  final double position;
  final Rect lens;
  final bool isDark, enabled, focused;
  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    final capsule = RRect.fromRectAndRadius(rect, const Radius.circular(13));
    final opacity = enabled ? 1.0 : .45;
    Color fade(Color c) => c.withValues(alpha: c.a * opacity);
    if (focused && enabled)
      canvas.drawRRect(
        capsule.inflate(3),
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2
          ..color = const Color(0xFF92B7D6).withValues(alpha: .8),
      );
    canvas.save();
    canvas.clipPath(
      Path.combine(
        PathOperation.difference,
        Path()..addRect(rect.inflate(4)),
        Path()..addRRect(
          RRect.fromRectAndRadius(lens, Radius.circular(lens.height / 2)),
        ),
      ),
    );
    final off = isDark ? const Color(0x384D535C) : const Color(0x24838A92);
    final on = isDark ? const Color(0x6C9AAFC1) : const Color(0x687B94A9);
    canvas.drawRRect(
      capsule,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [
            fade(Color.lerp(off, on, position)!),
            fade(Color.lerp(off, on, position)!.withValues(alpha: .12)),
            fade(Colors.white.withValues(alpha: isDark ? .10 : .32)),
          ],
          stops: const [0, .58, 1],
        ).createShader(rect),
    );
    canvas.drawRRect(
      capsule.deflate(.55),
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.1
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [
            fade(Colors.white.withValues(alpha: isDark ? .52 : .88)),
            fade(const Color(0xFF607484).withValues(alpha: .28)),
            fade(Colors.white.withValues(alpha: .62)),
          ],
          stops: const [0, .5, 1],
        ).createShader(rect),
    );
    canvas.restore();
  }

  @override
  bool shouldRepaint(_GlassTrackPainter old) =>
      old.position != position ||
      old.lens != lens ||
      old.isDark != isDark ||
      old.enabled != enabled ||
      old.focused != focused;
}

/// A real backdrop lens: the image behind the thumb is magnified and remains
/// visible through its nearly clear centre. Only the edge carries strong light.
class _GlassLensPainter extends CustomPainter {
  const _GlassLensPainter({
    required this.isDark,
    required this.enabled,
    required this.hovered,
  });
  final bool isDark, enabled, hovered;
  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    final glass = RRect.fromRectAndRadius(
      rect,
      Radius.circular(size.height / 2),
    );
    final opacity = enabled ? 1.0 : .45;
    Color light(double alpha) =>
        Colors.white.withValues(alpha: alpha * opacity);
    canvas.drawRRect(
      glass,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [light(.38), light(.06), light(.04), light(.25)],
          stops: const [0, .38, .70, 1],
        ).createShader(rect),
    );
    canvas.drawRRect(
      glass.deflate(.6),
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.2
        ..shader = SweepGradient(
          center: const Alignment(-.15, -.15),
          colors: [
            light(hovered ? 1 : .90),
            light(.25),
            light(.14),
            light(.8),
            light(.95),
          ],
          stops: const [0, .25, .5, .77, 1],
        ).createShader(rect),
    );
  }

  @override
  bool shouldRepaint(_GlassLensPainter old) =>
      old.isDark != isDark || old.enabled != enabled || old.hovered != hovered;
}

/// Drop-in replacement for [SwitchListTile] using [StillGlassSwitch].
class StillGlassSwitchListTile extends StatelessWidget {
  const StillGlassSwitchListTile({
    super.key,
    required this.value,
    required this.onChanged,
    this.title,
    this.subtitle,
    this.secondary,
    this.contentPadding,
    this.dense,
    this.controlAffinity = ListTileControlAffinity.platform,
    this.autofocus = false,
  });

  final bool value;
  final ValueChanged<bool>? onChanged;
  final Widget? title;
  final Widget? subtitle;
  final Widget? secondary;
  final EdgeInsetsGeometry? contentPadding;
  final bool? dense;
  final ListTileControlAffinity controlAffinity;
  final bool autofocus;

  @override
  Widget build(BuildContext context) {
    final control = ExcludeFocus(
      child: StillGlassSwitch(
        value: value,
        onChanged: onChanged,
        autofocus: autofocus,
      ),
    );
    final leading = controlAffinity == ListTileControlAffinity.leading
        ? control
        : secondary;
    final trailing = controlAffinity == ListTileControlAffinity.leading
        ? secondary
        : control;
    return MergeSemantics(
      child: ListTile(
        leading: leading,
        title: title,
        subtitle: subtitle,
        trailing: trailing,
        contentPadding: contentPadding,
        dense: dense,
        enabled: onChanged != null,
        onTap: onChanged == null ? null : () => onChanged!(!value),
      ),
    );
  }
}
