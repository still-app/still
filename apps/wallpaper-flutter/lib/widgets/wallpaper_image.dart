import 'dart:io';

import 'package:material_ui/material_ui.dart';

class WallpaperImage extends StatelessWidget {
  const WallpaperImage({
    required this.path,
    required this.fit,
    this.revision,
    this.width,
    this.height,
    this.cacheWidth,
    this.cacheHeight,
    this.filterQuality = FilterQuality.medium,
    this.placeholderColor,
    this.fallbackPath,
    super.key,
  });

  final String path;
  final BoxFit fit;
  final String? revision;
  final double? width;
  final double? height;
  final int? cacheWidth;
  final int? cacheHeight;
  final FilterQuality filterQuality;
  final Color? placeholderColor;
  final String? fallbackPath;

  @override
  Widget build(BuildContext context) {
    Widget errorBuilder(
      BuildContext context,
      Object error,
      StackTrace? stackTrace,
    ) {
      if (fallbackPath != null && fallbackPath != path) {
        return WallpaperImage(
          path: fallbackPath!,
          fit: fit,
          revision: revision,
          width: width,
          height: height,
          cacheWidth: cacheWidth,
          cacheHeight: cacheHeight,
          filterQuality: filterQuality,
          placeholderColor: placeholderColor,
        );
      }
      return ColoredBox(
        color: Theme.of(context).colorScheme.surfaceContainerHighest,
        child: Center(
          child: Icon(
            Icons.broken_image_outlined,
            color: Theme.of(context).colorScheme.onSurfaceVariant,
          ),
        ),
      );
    }

    Widget frameBuilder(
      BuildContext context,
      Widget child,
      int? frame,
      bool wasSynchronouslyLoaded,
    ) {
      if (wasSynchronouslyLoaded || placeholderColor == null) {
        return child;
      }
      return ColoredBox(
        color: placeholderColor!,
        child: AnimatedOpacity(
          opacity: frame == null ? 0.0 : 1.0,
          duration: const Duration(milliseconds: 90),
          curve: Curves.easeOut,
          child: child,
        ),
      );
    }

    final file = File(path);
    final ImageProvider provider = file.isAbsolute
        ? ContentFileImage(file, revision)
        : AssetImage(path);
    // Guard GPU texture allocation against ultra-high-resolution originals
    // (e.g. 14,000px+ NASA/Unsplash images) that can exhaust D3D11/ANGLE
    // driver buffers (nvwgf2umx.dll) when fed into BackdropFilter shaders.
    final safeCacheWidth = (cacheWidth ?? 1920).clamp(1, 3840);
    final safeCacheHeight = cacheHeight?.clamp(1, 3840);
    return Image(
      image: ResizeImage.resizeIfNeeded(
        safeCacheWidth,
        safeCacheHeight,
        provider,
      ),
      width: width,
      height: height,
      fit: fit,
      filterQuality: filterQuality,
      gaplessPlayback: true,
      frameBuilder: frameBuilder,
      errorBuilder: errorBuilder,
    );
  }
}

// FileImage normally caches only by path. A watched file can acquire new
// contents at that same path; its content identity must change the cache key.
class ContentFileImage extends FileImage {
  const ContentFileImage(super.file, this.revision);

  final String? revision;

  @override
  bool operator ==(Object other) =>
      other is ContentFileImage && super == other && revision == other.revision;

  @override
  int get hashCode => Object.hash(super.hashCode, revision);
}
