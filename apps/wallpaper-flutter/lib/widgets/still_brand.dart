import 'package:material_ui/material_ui.dart';

/// Italic fine-line "Still" wordmark with edge-extending terminal strokes,
/// exported at 1248x713 for high-DPI use. Supports full-bleed [BoxFit.cover]
/// inside the floating Dock as well as [BoxFit.contain] in compact headers.
class StillWordmark extends StatelessWidget {
  const StillWordmark({
    super.key,
    this.width = 120,
    this.height = 68,
    this.onDark,
    this.fit = BoxFit.contain,
    this.semanticLabel = 'Still',
  });

  final double? width, height;
  final bool? onDark;
  final BoxFit fit;
  final String semanticLabel;

  @override
  Widget build(BuildContext context) {
    final dark = onDark ?? Theme.of(context).brightness == Brightness.dark;
    return Semantics(
      label: semanticLabel,
      image: true,
      child: Image.asset(
        'assets/brand/wordmark-${dark ? 'dark' : 'light'}.png',
        width: width,
        height: height,
        fit: fit,
        filterQuality: FilterQuality.high,
        excludeFromSemantics: true,
      ),
    );
  }
}

class StillAppIcon extends StatelessWidget {
  const StillAppIcon({super.key, this.size = 96});
  final double size;

  @override
  Widget build(BuildContext context) {
    return Image.asset(
      'assets/brand/app-icon.png',
      width: size,
      height: size,
      fit: BoxFit.contain,
      filterQuality: FilterQuality.high,
      semanticLabel: 'Still',
    );
  }
}
