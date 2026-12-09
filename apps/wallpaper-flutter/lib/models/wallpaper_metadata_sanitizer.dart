/// Read-only projection helpers for wallpaper titles and stories.
///
/// Technical metadata dump sanitization (such as FITS headers) is performed
/// natively on ingestion and migration in Rust (`metadata_cleanup.rs` /
/// SQLite migration v14). Here we only normalize display fallbacks and drop
/// descriptions that verbatim duplicate the title.
final RegExp _trailingPunctuationPattern = RegExp(
  r'[\s\p{P}\p{S}]+$',
  unicode: true,
);
final RegExp _whitespacePattern = RegExp(r'\s+');
final RegExp _contentHashFilenamePattern = RegExp(
  r'^[0-9a-fA-F]{64}(?:\.[a-zA-Z0-9]{1,8})?$',
);

String _normalizeComparableText(String text) => text
    .trim()
    .replaceAll(_whitespacePattern, ' ')
    .replaceFirst(_trailingPunctuationPattern, '')
    .toLowerCase();

bool isDuplicateMetadataText(String a, String b) {
  final left = _normalizeComparableText(a);
  final right = _normalizeComparableText(b);
  return left.isNotEmpty && left == right;
}

String fallbackFilenameFromPath(String path) {
  final parts = path.split(RegExp(r'[/\\]+')).where((s) => s.isNotEmpty);
  return parts.isEmpty ? path : parts.last;
}

bool isContentHashFilename(String filename) =>
    _contentHashFilenamePattern.hasMatch(filename.trim());

String fallbackSourceTitle({
  required String path,
  String? pluginId,
  String? sourceLabel,
  String? sourceItemId,
}) {
  final file = fallbackFilenameFromPath(path);
  if (pluginId == null || !isContentHashFilename(file)) {
    return file;
  }
  final label = (sourceLabel?.trim().isNotEmpty == true)
      ? sourceLabel!.trim()
      : pluginId;
  final itemId = sourceItemId?.trim() ?? '';
  return itemId.isEmpty ? label : '$label #$itemId';
}

String sanitizeWallpaperTitle(String? raw, {required String fallback}) {
  final trimmed = raw?.trim() ?? '';
  if (trimmed.isEmpty) {
    return fallback;
  }
  return trimmed;
}

String? sanitizeWallpaperDescription(String? raw, {String? title}) {
  final trimmed = raw?.trim() ?? '';
  if (trimmed.isEmpty) {
    return null;
  }
  if (title != null && isDuplicateMetadataText(trimmed, title)) {
    return null;
  }
  return trimmed;
}
