import '../features/account_workspace/controller.dart';
import '../features/automation_workspace/controller.dart';
import '../features/library_workspace/controller.dart';
import '../features/settings_workspace/diagnostics.dart';
import '../features/wallpaper_session/controller.dart';
import '../services/core_bridge.dart';

/// Diagnostics consumes public owner snapshots and excludes configuration,
/// credentials and local image paths.
SettingsDiagnosticsSnapshot buildSettingsDiagnostics({
  required CoreBridge core,
  required LibraryWorkspaceController library,
  required WallpaperSession wallpaper,
  required AutomationWorkspaceController automation,
  required AccountWorkspaceController account,
  required String? persistenceError,
}) => SettingsDiagnosticsSnapshot(
  coreAvailable: core.available,
  wallpapers: library.assets.length,
  favorites: library.savedState.favoriteIds.length,
  history: wallpaper.history.entries.length,
  rules: automation.view.rules.length,
  signedIn: account.signedIn,
  syncEnabled: account.syncEnabled,
  capabilities: wallpaper.displays.view.capabilities,
  displays: wallpaper.displays.view.displays,
  libraryWatch: library.view.watchHealth.name,
  libraryAvailable: library.view.scanReport?.available,
  libraryUnreadable: library.view.scanReport?.unreadable,
  libraryLastScanAt: library.view.scanReport?.completedAt,
  persistenceError: persistenceError,
  platformError: wallpaper.error,
  automationError: automation.view.error,
  syncError: account.syncError,
);
