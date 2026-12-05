import 'wallpaper_asset.dart';
import 'wallpaper_metadata_sanitizer.dart';

/// Separates prose from source-supplied copyright without inventing metadata.
class WallpaperStory {
  const WallpaperStory({required this.body, required this.credit});

  factory WallpaperStory.fromAsset(WallpaperAsset asset) {
    final description =
        sanitizeWallpaperDescription(asset.description, title: asset.title) ??
        '';
    final attribution = asset.attributionText?.trim() ?? '';
    final embeddedCredit = RegExp(r'\s*[（(](©[^)）]+)[)）]\s*$')
        .firstMatch(description);
    final rawBody = embeddedCredit == null
        ? description
        : description.substring(0, embeddedCredit.start).trim();
    final body =
        sanitizeWallpaperDescription(rawBody, title: asset.title) ?? '';
    return WallpaperStory(
      body: body,
      credit:
          embeddedCredit?.group(1) ??
          (attribution == description ? '' : attribution),
    );
  }

  final String body;
  final String credit;
}
