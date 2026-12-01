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
    super.key,
  });

  final String path;
  final BoxFit fit;
  final String? revision;
  final double? width;
  final double? height;
  final int? cacheWidth;

  @override
  Widget build(BuildContext context) {
    Widget errorBuilder(
      BuildContext context,
      Object error,
      StackTrace? stackTrace,
    ) {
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

    final file = File(path);
    final ImageProvider provider = file.isAbsolute
        ? ContentFileImage(file, revision)
        : AssetImage(path);
    // Guard GPU texture allocation against ultra-high-resolution originals
    // (e.g. 14,000px+ NASA/Unsplash images) that can exhaust D3D11/ANGLE
    // driver buffers (nvwgf2umx.dll) when fed into BackdropFilter shaders.
    final safeCacheWidth = (cacheWidth ?? 1920).clamp(1, 3840);
    return Image(
      image: ResizeImage.resizeIfNeeded(safeCacheWidth, null, provider),
      width: width,
      height: height,
      fit: fit,
      gaplessPlayback: true,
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
