import '../../../l10n/l10n.dart';

String formatByteCount(int bytes) {
  if (bytes < 1024) return '$bytes B';
  final kilobytes = bytes / 1024;
  if (kilobytes < 1024) return '${kilobytes.toStringAsFixed(1)} KB';
  final megabytes = kilobytes / 1024;
  if (megabytes < 1024) return '${megabytes.toStringAsFixed(1)} MB';
  return '${(megabytes / 1024).toStringAsFixed(2)} GB';
}

String localizedPortableDataError(AppLocalizations l10n, String message) {
  final normalized = message.toLowerCase();
  if (normalized.contains('portable_data_unwritable') ||
      normalized.contains('not writable') ||
      normalized.contains('permission denied') ||
      normalized.contains('read-only file system')) {
    return l10n.portableDataUnwritable;
  }
  if (normalized.contains('checksum') ||
      normalized.contains('invalid backup') ||
      normalized.contains('invalid archive') ||
      normalized.contains('incomplete archive') ||
      normalized.contains('truncated')) {
    return l10n.portableBackupInvalid;
  }
  return l10n.portableDataOperationFailed;
}
