import 'package:material_ui/material_ui.dart';

/// Architectural viewfinder guide frame indicating the active Dock / playback
/// position directly inside the masonry gallery.
class TileGuideFrame extends StatelessWidget {
  const TileGuideFrame({
    super.key,
    required this.positionIndex,
    required this.totalCount,
    required this.playing,
    required this.compact,
  });

  final int positionIndex;
  final int totalCount;
  final bool playing;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final inset = compact ? 5.0 : 8.0;
    return Stack(
      fit: StackFit.expand,
      children: [
        CustomPaint(painter: _ViewfinderFramePainter(compact: compact)),
        PositionedDirectional(
          start: inset,
          top: inset,
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: const Color(0xC2161B21),
              border: Border.all(
                color: Colors.white.withValues(alpha: 0.36),
                width: 1,
              ),
            ),
            child: Padding(
              padding: EdgeInsets.symmetric(
                horizontal: compact ? 6 : 8,
                vertical: compact ? 2 : 3,
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (playing) ...[
                    const Icon(Icons.play_arrow, size: 13, color: Colors.white),
                    const SizedBox(width: 2),
                  ],
                  Text(
                    '$positionIndex / $totalCount',
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 11.5,
                      fontWeight: FontWeight.w600,
                      letterSpacing: 0.2,
                      fontFeatures: [FontFeature.tabularFigures()],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ],
    );
  }
}

class _ViewfinderFramePainter extends CustomPainter {
  const _ViewfinderFramePainter({required this.compact});
  final bool compact;

  @override
  void paint(Canvas canvas, Size size) {
    final outer = Offset.zero & size;
    canvas.drawRect(
      outer.deflate(0.5),
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.0
        ..color = Colors.black.withValues(alpha: 0.45),
    );
    canvas.drawRect(
      outer.deflate(2.0),
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.0
        ..color = Colors.white.withValues(alpha: 0.90),
    );

    final len = compact ? 12.0 : 18.0;
    const pad = 2.0;
    final bracket = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 3.2
      ..strokeCap = StrokeCap.square
      ..color = Colors.white;
    final path = Path()
      ..moveTo(pad, pad + len)
      ..lineTo(pad, pad)
      ..lineTo(pad + len, pad)
      ..moveTo(size.width - pad - len, pad)
      ..lineTo(size.width - pad, pad)
      ..lineTo(size.width - pad, pad + len)
      ..moveTo(pad, size.height - pad - len)
      ..lineTo(pad, size.height - pad)
      ..lineTo(pad + len, size.height - pad)
      ..moveTo(size.width - pad - len, size.height - pad)
      ..lineTo(size.width - pad, size.height - pad)
      ..lineTo(size.width - pad, size.height - pad - len);
    canvas.drawPath(path, bracket);
  }

  @override
  bool shouldRepaint(_ViewfinderFramePainter old) => old.compact != compact;
}
