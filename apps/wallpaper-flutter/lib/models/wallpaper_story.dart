import 'wallpaper_asset.dart';

/// Separates prose from source-supplied copyright without inventing metadata.
class WallpaperStory {
  const WallpaperStory({required this.body, required this.credit});

  factory WallpaperStory.fromAsset(WallpaperAsset asset) {
    final description = asset.description?.trim() ?? '';
    final attribution = asset.attributionText?.trim() ?? '';
    final embeddedCredit = RegExp(r'\s*[（(](©[^)）]+)[)）]\s*$')
        .firstMatch(description);
    return WallpaperStory(
      body: embeddedCredit == null
          ? description
          : description.substring(0, embeddedCredit.start).trim(),
      credit:
          embeddedCredit?.group(1) ??
          (attribution == description ? '' : attribution),
    );
  }

  final String body;
  final String credit;
}
