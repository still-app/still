import '../features/account_workspace/controller.dart';
import '../features/automation_workspace/controller.dart';
import '../features/library_workspace/controller.dart';
import '../features/settings_workspace/controller.dart';
import '../features/wallpaper_session/controller.dart';
import '../features/wallpaper_session/displays.dart';
import '../models/persisted_app_data.dart';

/// Composes the existing local file format from owner snapshots. No second
/// mutable preference, library or display state lives in the application.
abstract interface class ApplicationSnapshotReader {
  PersistedAppState captureState();
  PersistedAppSettings captureSettings();
}

final class ApplicationSnapshots implements ApplicationSnapshotReader {
  ApplicationSnapshots({
    required this.library,
    required this.wallpaper,
    required this.automation,
    required this.settings,
    required this.account,
  });
  final LibraryWorkspaceController library;
  final WallpaperSession wallpaper;
  final AutomationWorkspaceController automation;
  final SettingsWorkspaceController settings;
  final AccountWorkspaceController account;

  PersistedAppState captureState() => PersistedAppState(
    favoriteIds: library.savedState.favoriteIds,
    bannedWallpaperIds: library.savedState.bannedIds,
    librarySourceFilters: library.savedState.sourceFilters,
    libraryLandscapeOnly: library.savedState.landscapeOnly,
    libraryFitScreenResolution: library.savedState.fitScreenResolution,
    libraryToneFilter: library.savedState.toneFilter.name,
    libraryFeedSeed: library.savedState.feedSeed,
    librarySeenIds: library.savedState.seenIds,
    libraryHomeScrollOffset: library.savedState.homeScrollOffset,
    history: wallpaper.history.saved,
    desktopWallpaperIds: wallpaper.displays.data.indexBindings,
    desktopWallpaperIdsByDisplay: wallpaper.displays.data.stableBindings,
    lockScreenWallpaperId: wallpaper.lockScreen.assetId,
    selectedWallpaperId: library.savedState.selectedAssetId,
    displayTarget: wallpaper.displays.data.targetIndex,
    displayTargetId: wallpaper.displays.data.targetId,
    rotationEnabled: automation.view.enabled,
    automationManaged: automation.runtime.config != null,
  );

  PersistedAppSettings captureSettings({WallpaperDisplayData? displayData}) {
    final displays = displayData ?? wallpaper.displays.data;
    final preferences = settings.preferences;
    final sync = account.preferences;
    return PersistedAppSettings(
      launchAtStartup: preferences.launchAtStartup,
      wifiOnly: preferences.wifiOnly,
      cacheLimitGb: preferences.cacheLimitGb,
      downloadQuality: preferences.downloadQuality,
      importLandscapeOnly: preferences.importLandscapeOnly,
      importMinResolution: preferences.importMinResolution,
      galleryTileSize: preferences.galleryTileSize,
      locale: preferences.localePreference,
      autoCheckUpdates: preferences.autoCheckUpdates,
      trayMenu: preferences.trayMenu,
      rotationIntervalSeconds: automation.view.interval.inSeconds,
      automationManaged: automation.runtime.config != null,
      rotationFavoritesOnly: automation.view.favoritesOnly,
      rotationShuffle: automation.view.shuffle,
      displayFits: {
        for (final entry in displays.indexFits.entries)
          entry.key: entry.value.name,
      },
      displayFitsByDisplay: {
        for (final entry in displays.stableFits.entries)
          entry.key: entry.value.name,
      },
      displayIdAliases: displays.aliases,
      syncEnabled: sync.enabled,
      syncCategories: {
        for (final entry in sync.categories.entries)
          entry.key.name: entry.value,
      },
    );
  }

  LibrarySavedState restoredLibraryState(PersistedAppState saved) =>
      LibrarySavedState(
        favoriteIds: saved.favoriteIds,
        bannedIds: saved.bannedWallpaperIds,
        selectedAssetId: saved.selectedWallpaperId,
        sourceFilters: saved.librarySourceFilters,
        landscapeOnly: saved.libraryLandscapeOnly,
        fitScreenResolution: saved.libraryFitScreenResolution,
        toneFilter: switch (saved.libraryToneFilter) {
          'dark' => WallpaperToneFilter.dark,
          'light' => WallpaperToneFilter.light,
          _ => WallpaperToneFilter.any,
        },
        feedSeed: saved.libraryFeedSeed,
        seenIds: saved.librarySeenIds,
        homeScrollOffset: saved.libraryHomeScrollOffset,
      );

  /// Preserve the saved display/history fields while migrating local image IDs.
  PersistedAppState migrateLocalIdentity(PersistedAppState state) {
    final ids = library.identityMigration;
    if (ids.isEmpty) return state;
    String? remap(String? id) => ids[id] ?? id;
    return PersistedAppState.fromJson({
      ...state.toJson(),
      'favoriteIds': state.favoriteIds.map(remap).toList(),
      'bannedWallpaperIds': state.bannedWallpaperIds.map(remap).toList(),
      'selectedWallpaperId': remap(state.selectedWallpaperId),
      'lockScreenWallpaperId': remap(state.lockScreenWallpaperId),
      'desktopWallpaperIds': {
        for (final entry in state.desktopWallpaperIds.entries)
          '${entry.key}': remap(entry.value),
      },
      'desktopWallpaperIdsByDisplay': {
        for (final entry in state.desktopWallpaperIdsByDisplay.entries)
          entry.key: remap(entry.value),
      },
      'history': [
        for (final item in state.history)
          {...item.toJson(), 'wallpaperId': remap(item.wallpaperId)},
      ],
    });
  }
}
