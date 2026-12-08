/// Read-only projection sanitizers for wallpaper titles and stories.
///
/// Old cached database rows imported before parser upgrades may carry raw
/// technical header dumps (e.g. FITS headers from astronomical feeds) or
/// descriptions that verbatim duplicate the title. These helpers clean them at
/// display/projection time without mutating user-owned library metadata.
final RegExp _fitsMarkerPattern = RegExp(
  r'(?:^|\b)(?:SIMPLE|BITPIX|NAXIS\d?|TELESCOP|INSTRUME|CDELT\d|CRPIX\d|CRVAL\d|EQUINOX|BSCALE|BZERO|EXPTIME)\s*=',
  caseSensitive: false,
);

final RegExp _keyValueLinePattern = RegExp(r'^[A-Z0-9_-]{2,16}\s*=\s*.+$');
final RegExp _trailingPunctuationPattern = RegExp(
  r'[\s\p{P}\p{S}]+$',
  unicode: true,
);
final RegExp _whitespacePattern = RegExp(r'\s+');
final RegExp _contentHashFilenamePattern = RegExp(
  r'^[0-9a-fA-F]{64}(?:\.[a-zA-Z0-9]{1,8})?$',
);

bool isTechnicalMetadataDump(String text) {
  final trimmed = text.trim();
  if (trimmed.isEmpty) return false;
  if (_fitsMarkerPattern.hasMatch(trimmed)) {
    final upper = trimmed.toUpperCase();
    if (upper.contains('SIMPLE') && upper.contains('BITPIX')) return true;
    if (upper.contains('NAXIS') &&
        (upper.contains('CRVAL') || upper.contains('TELESCOP'))) {
      return true;
    }
    if (RegExp(r'\bHISTORY\b').hasMatch(trimmed) && trimmed.contains('=')) {
      return true;
    }
  }
  final lines = trimmed
      .split(RegExp(r'\r?\n'))
      .map((line) => line.trim())
      .where((line) => line.isNotEmpty)
      .toList(growable: false);
  if (lines.length < 3) return false;
  final kvCount = lines.where(_keyValueLinePattern.hasMatch).length;
  return kvCount >= 4 || (lines.length >= 4 && kvCount * 5 >= lines.length * 2);
}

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
  if (trimmed.isEmpty || isTechnicalMetadataDump(trimmed)) {
    return fallback;
  }
  return trimmed;
}

String? sanitizeWallpaperDescription(String? raw, {String? title}) {
  final trimmed = raw?.trim() ?? '';
  if (trimmed.isEmpty || isTechnicalMetadataDump(trimmed)) {
    return null;
  }
  if (title != null && isDuplicateMetadataText(trimmed, title)) {
    return null;
  }
  return trimmed;
}
