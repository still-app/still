import 'package:intl/intl.dart';

import '../../l10n/l10n.dart';
import '../../models/app_state_models.dart';

String readableFolderPath(String path) {
  if (path.startsWith(r'\\?\UNC\')) return r'\\' + path.substring(8);
  if (path.startsWith(r'\\?\')) return path.substring(4);
  return path;
}

String folderDisplayName(String path) {
  final readable = readableFolderPath(path);
  final parts = readable
      .split(RegExp(r'[/\\]'))
      .where((part) => part.isNotEmpty);
  return parts.isEmpty ? readable : parts.last;
}

String formatDuration(AppLocalizations l10n, Duration duration) {
  if (duration.inSeconds < 60) return l10n.secondsValue(duration.inSeconds);
  if (duration.inMinutes < 60) return l10n.minutesValue(duration.inMinutes);
  return l10n.hoursValue(duration.inHours);
}

String historyActionLabel(AppLocalizations l10n, HistoryAction action) =>
    switch (action) {
      HistoryAction.desktop => l10n.historyDesktop,
      HistoryAction.lockScreen => l10n.historyLockScreen,
      HistoryAction.rotation => l10n.historyRotation,
    };

String wallpaperFitLabel(AppLocalizations l10n, WallpaperFit fit) =>
    switch (fit) {
      WallpaperFit.cover => l10n.fitFill,
      WallpaperFit.contain => l10n.fitContain,
      WallpaperFit.center => l10n.fitCenter,
    };

String syncCategoryLabel(AppLocalizations l10n, SyncCategory category) =>
    switch (category) {
      SyncCategory.favorites => l10n.syncFavorites,
      SyncCategory.history => l10n.syncHistory,
      SyncCategory.rotation => l10n.syncRotation,
      SyncCategory.sources => l10n.syncSources,
      SyncCategory.preferences => l10n.syncPreferences,
    };

String relativeTimeLabel(
  AppLocalizations l10n,
  DateTime value, {
  DateTime? now,
}) {
  final current = (now ?? DateTime.now()).toLocal();
  final local = value.toLocal();
  final elapsed = current.difference(local);
  if (elapsed.inMinutes < 1) return l10n.timeJustNow;
  if (elapsed.inHours < 1) return l10n.minutesAgo(elapsed.inMinutes);
  if (elapsed.inDays < 1) return l10n.hoursAgo(elapsed.inHours);
  if (elapsed.inDays < 7) return l10n.daysAgo(elapsed.inDays);
  return (local.year == current.year
          ? DateFormat.MMMd(l10n.localeName)
          : DateFormat.yMMMd(l10n.localeName))
      .format(local);
}

String localizedSyncError(AppLocalizations l10n, String code) =>
    switch (code.split(':').first) {
      'browser_open_failed' => l10n.syncErrorBrowser,
      'sign_in_timeout' => l10n.syncErrorTimeout,
      'invalid_authorization_state' ||
      'authorization_code_missing' => l10n.syncErrorAuthorization,
      'invalid_service_configuration' ||
      'insecure_service_configuration' => l10n.syncErrorConfiguration,
      'reauthorization_required' ||
      'unauthorized' ||
      'invalid_grant' => l10n.syncErrorReauthorization,
      'sync_entitlement_required' => l10n.syncErrorEntitlement,
      'email_verification_required' => l10n.syncErrorVerifyEmail,
      'local_sync_journal_full' ||
      'server_accepted_no_changes' => l10n.syncErrorJournal,
      _ => l10n.syncErrorGeneric,
    };

String localizedPlatformError(AppLocalizations l10n, String message) {
  final normalized = message.toLowerCase();
  if (normalized.contains('desktop_snapshot_conflict'))
    return l10n.undoDesktopConflict;
  if (message.contains('不支持当前系统') ||
      normalized.contains('unsupported_platform') ||
      normalized.contains('unsupported platform') ||
      normalized.contains('does not support')) {
    return l10n.driverUnsupportedPlatform;
  }
  if (message.contains('内容已变化') ||
      normalized.contains('driver_changed_reauthorization_required') ||
      normalized.contains('authorization required') ||
      normalized.contains('changed')) {
    return l10n.driverChangedReauthorize;
  }
  if (normalized.contains('manifest') ||
      normalized.contains('driver.json') ||
      normalized.contains('package') ||
      normalized.contains('executable') ||
      normalized.contains('placeholder') ||
      normalized.contains('capability') ||
      normalized.contains('driver id') ||
      normalized.contains('driver api') ||
      normalized.contains('json')) {
    return l10n.driverInvalidPackage;
  }
  if (message.contains('驱动不可用') ||
      message.contains('找不到平台驱动') ||
      normalized.contains('driver_unavailable') ||
      normalized.contains('driver_not_found') ||
      normalized.contains('platform_driver_manager_unavailable') ||
      normalized.contains('unavailable') ||
      normalized.contains('not found')) {
    return l10n.driverUnavailable;
  }
  return l10n.platformOperationFailed;
}
