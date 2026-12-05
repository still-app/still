import 'dart:math' as math;
import 'dart:ui' show PathMetric;

import 'package:material_ui/material_ui.dart';

import '../../../l10n/l10n.dart';
import '../../../theme/still_components.dart';

/// Native Flutter realization of Draft A ("延展单线"): monoline `-13°` italic
/// vector typography for "for Vespera" whose strokes bleed cleanly off all
/// four card borders, directly echoing Still's wordmark design language.
///
/// Runs a single 1550 ms stroke-draw choreography inside an isolated
/// [RepaintBoundary] and halts completely at rest (0% idle CPU/GPU). Tapping
/// the card replays the sequence.
class VesperaDedicationCard extends StatefulWidget {
  const VesperaDedicationCard({super.key});

  @override
  State<VesperaDedicationCard> createState() => _VesperaDedicationCardState();
}

class _VesperaDedicationCardState extends State<VesperaDedicationCard>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1550),
  );
  final _StrokeCache _strokeCache = _StrokeCache();
  bool _started = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_started) return;
    _started = true;
    if (MediaQuery.disableAnimationsOf(context)) {
      _controller.value = 1.0;
    } else {
      _controller.forward();
    }
  }

  void _replay() {
    if (MediaQuery.disableAnimationsOf(context)) {
      _controller.value = 1.0;
      return;
    }
    _controller.forward(from: 0.0);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final scheme = Theme.of(context).colorScheme;
    final isDark = scheme.brightness == Brightness.dark;
    final primaryInk = isDark
        ? const Color(0xFFF1F3F6)
        : const Color(0xFF1A1F26);
    final secondaryInk = primaryInk.withValues(alpha: isDark ? 0.56 : 0.52);

    return Semantics(
      container: true,
      excludeSemantics: true,
      label: l10n.settingsDedicationTitle,
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: _replay,
          child: StillSurfaceCard(
            padding: EdgeInsets.zero,
            child: ClipRect(
              child: RepaintBoundary(
                child: AnimatedBuilder(
                  animation: _controller,
                  builder: (context, _) => CustomPaint(
                    painter: _VesperaMonolinePainter(
                      progress: _controller.value,
                      primaryInk: primaryInk,
                      secondaryInk: secondaryInk,
                      cache: _strokeCache,
                    ),
                    child: const SizedBox.expand(),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

final class _MonolineStroke {
  const _MonolineStroke({
    required this.path,
    required this.length,
    required this.delayMs,
    required this.durationMs,
    required this.width,
    required this.isSecondary,
  });

  final Path path;
  final double length;
  final int delayMs;
  final int durationMs;
  final double width;
  final bool isSecondary;
}

final class _StrokeCache {
  static const double _designWidth = 500.0;
  static const double _designHeight = 214.0;
  static final double _tan13 = math.tan(13.0 * math.pi / 180.0);

  Size? _size;
  double _scale = 1.0;
  double _dx = 0.0;
  double _dy = 0.0;
  List<_MonolineStroke> _strokes = const [];

  void ensureForSize(Size size) {
    if (_size == size) return;
    _size = size;
    _scale = math.min(size.width / _designWidth, size.height / _designHeight);
    if (_scale <= 0 || !_scale.isFinite) {
      _strokes = const [];
      return;
    }
    _dx = (size.width - _designWidth * _scale) / 2.0;
    _dy = (size.height - _designHeight * _scale) / 2.0;

    final originX = _dx + 132.0 * _scale;
    final originY = _dy + 8.0 * _scale;

    final xLeft = math.min(-180.0, -originX / _scale + 41.0 * _tan13 - 8.0);
    final yTop = math.min(-28.0, -originY / _scale - 8.0);
    final xVTop = 26.0 + (yTop - 134.0) * (-40.0 / 162.0);
    final yBottom = math.max(240.0, (size.height - originY) / _scale + 8.0);
    final xRight = math.max(
      540.0,
      (size.width - originX) / _scale + 134.0 * _tan13 + 8.0,
    );

    _MonolineStroke compile(
      Path path, {
      required int delayMs,
      required int durationMs,
      required double width,
      bool isSecondary = false,
    }) {
      var total = 0.0;
      for (final PathMetric metric in path.computeMetrics()) {
        total += metric.length;
      }
      return _MonolineStroke(
        path: path,
        length: total,
        delayMs: delayMs,
        durationMs: durationMs,
        width: width,
        isSecondary: isSecondary,
      );
    }

    _strokes = <_MonolineStroke>[
      // "for" group: subtle ink, crossbar entering cleanly from the left edge.
      compile(
        Path()
          ..moveTo(xLeft, 41)
          ..lineTo(-59, 41),
        delayMs: 0,
        durationMs: 460,
        width: 1.85,
        isSecondary: true,
      ),
      compile(
        Path()
          ..moveTo(-56, 26)
          ..cubicTo(-62, 23, -68, 27, -68, 35)
          ..lineTo(-68, 60),
        delayMs: 120,
        durationMs: 320,
        width: 1.85,
        isSecondary: true,
      ),
      compile(
        Path()
          ..moveTo(-42.5, 40)
          ..cubicTo(-37, 40, -34, 44.5, -34, 50)
          ..cubicTo(-34, 55.5, -37, 60, -42.5, 60)
          ..cubicTo(-48, 60, -51, 55.5, -51, 50)
          ..cubicTo(-51, 44.5, -48, 40, -42.5, 40),
        delayMs: 210,
        durationMs: 340,
        width: 1.85,
        isSecondary: true,
      ),
      compile(
        Path()
          ..moveTo(-25, 40)
          ..lineTo(-25, 60),
        delayMs: 290,
        durationMs: 220,
        width: 1.85,
        isSecondary: true,
      ),
      compile(
        Path()
          ..moveTo(-25, 47)
          ..cubicTo(-23, 42, -19.5, 40, -15.5, 40)
          ..cubicTo(-14.5, 40, -13.8, 40.3, -13.2, 40.7),
        delayMs: 330,
        durationMs: 220,
        width: 1.85,
        isSecondary: true,
      ),

      // "Vespera" main monoline wordmark: V -> top, p -> bottom, a -> right.
      compile(
        Path()
          ..moveTo(10, 66)
          ..lineTo(26, 134)
          ..lineTo(xVTop, yTop),
        delayMs: 240,
        durationMs: 540,
        width: 2.55,
      ),
      compile(
        Path()
          ..moveTo(52, 113)
          ..lineTo(78, 113)
          ..cubicTo(78, 99, 72, 91, 64.5, 91)
          ..cubicTo(55, 91, 50, 100, 50, 113)
          ..cubicTo(50, 126, 56, 134, 65, 134)
          ..cubicTo(71, 134, 75, 131, 77.5, 127),
        delayMs: 360,
        durationMs: 460,
        width: 2.55,
      ),
      compile(
        Path()
          ..moveTo(113, 97)
          ..cubicTo(110, 92, 104, 91, 99, 91)
          ..cubicTo(92, 91, 89, 95, 89, 101)
          ..cubicTo(89, 108, 97, 110, 103, 112.5)
          ..cubicTo(110, 115, 116, 118, 116, 125)
          ..cubicTo(116, 131, 110, 134, 102, 134)
          ..cubicTo(95, 134, 90, 131, 87.5, 127),
        delayMs: 460,
        durationMs: 440,
        width: 2.55,
      ),
      compile(
        Path()
          ..moveTo(131, 91)
          ..lineTo(131, yBottom),
        delayMs: 560,
        durationMs: 520,
        width: 2.55,
      ),
      compile(
        Path()
          ..moveTo(131, 103)
          ..cubicTo(135, 94, 142, 91, 148, 91)
          ..cubicTo(157, 91, 162, 99, 162, 113)
          ..cubicTo(162, 127, 156, 134, 147, 134)
          ..cubicTo(140, 134, 135, 130, 131, 122),
        delayMs: 610,
        durationMs: 440,
        width: 2.55,
      ),
      compile(
        Path()
          ..moveTo(176, 113)
          ..lineTo(202, 113)
          ..cubicTo(202, 99, 196, 91, 188.5, 91)
          ..cubicTo(179, 91, 174, 100, 174, 113)
          ..cubicTo(174, 126, 180, 134, 189, 134)
          ..cubicTo(195, 134, 199, 131, 201.5, 127),
        delayMs: 700,
        durationMs: 450,
        width: 2.55,
      ),
      compile(
        Path()
          ..moveTo(216, 91)
          ..lineTo(216, 134),
        delayMs: 790,
        durationMs: 250,
        width: 2.55,
      ),
      compile(
        Path()
          ..moveTo(216, 106)
          ..cubicTo(220, 95, 227, 91, 235, 91)
          ..cubicTo(237, 91, 239, 91.6, 240.5, 92.4),
        delayMs: 830,
        durationMs: 240,
        width: 2.55,
      ),
      compile(
        Path()
          ..moveTo(280, 103)
          ..cubicTo(276, 94, 269, 91, 263, 91)
          ..cubicTo(254, 91, 249, 99, 249, 113)
          ..cubicTo(249, 127, 255, 134, 264, 134)
          ..cubicTo(271, 134, 276, 129, 280, 120),
        delayMs: 890,
        durationMs: 420,
        width: 2.55,
      ),
      compile(
        Path()
          ..moveTo(280, 91)
          ..lineTo(280, 123)
          ..cubicTo(280, 131, 283, 134, 293, 134)
          ..lineTo(xRight, 134),
        delayMs: 960,
        durationMs: 560,
        width: 2.55,
      ),
    ];
  }
}

class _VesperaMonolinePainter extends CustomPainter {
  const _VesperaMonolinePainter({
    required this.progress,
    required this.primaryInk,
    required this.secondaryInk,
    required this.cache,
  });

  static const int _totalMs = 1550;
  static const Cubic _easeOutExpo = Cubic(0.16, 1.0, 0.3, 1.0);

  final double progress;
  final Color primaryInk;
  final Color secondaryInk;
  final _StrokeCache cache;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    cache.ensureForSize(size);
    if (cache._strokes.isEmpty || cache._scale <= 0) return;

    canvas.save();
    canvas.translate(
      cache._dx + 132.0 * cache._scale,
      cache._dy + 8.0 * cache._scale,
    );
    canvas.scale(cache._scale, cache._scale);
    canvas.skew(-_StrokeCache._tan13, 0.0);

    final elapsedMs = progress * _totalMs;
    final primaryPaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..isAntiAlias = true
      ..color = primaryInk;
    final secondaryPaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..isAntiAlias = true
      ..color = secondaryInk;

    for (final stroke in cache._strokes) {
      if (elapsedMs <= stroke.delayMs) continue;
      final paint = stroke.isSecondary ? secondaryPaint : primaryPaint;
      paint.strokeWidth = stroke.width;

      final localT = ((elapsedMs - stroke.delayMs) / stroke.durationMs).clamp(
        0.0,
        1.0,
      );
      if (localT >= 1.0 || stroke.length <= 0) {
        canvas.drawPath(stroke.path, paint);
      } else {
        final eased = _easeOutExpo.transform(localT);
        final targetLen = stroke.length * eased;
        for (final metric in stroke.path.computeMetrics()) {
          final partial = metric.extractPath(
            0.0,
            math.min(targetLen, metric.length),
          );
          canvas.drawPath(partial, paint);
        }
      }
    }

    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _VesperaMonolinePainter oldDelegate) {
    return progress != oldDelegate.progress ||
        primaryInk != oldDelegate.primaryInk ||
        secondaryInk != oldDelegate.secondaryInk;
  }
}
