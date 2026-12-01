import 'dart:async';
import 'dart:io';

import 'package:still_desktop/capabilities/wallpaper_actions.dart';
import 'package:still_desktop/features/library_workspace/controller.dart';
import 'package:still_desktop/models/image_processor.dart';
import 'package:still_desktop/models/wallpaper_asset.dart';
import 'package:still_desktop/services/command_driver_configuration_service.dart';
import 'package:still_desktop/state/still_app_state.dart';

/// Test fixture conveniences over public domain APIs. Production pages invoke
/// their domain owners directly; these helpers contain no application state.
extension StateFixtureActions on StillAppState {
  Set<WallpaperSource> get _librarySourceFilters {
    final selected = library.view.queries[LibraryView.home]!.sourceFilters;
    return {
      for (final source in library.sourceChoices)
        if (selected == null || selected.contains(source.name)) source,
    };
  }

  Set<WallpaperSource> get librarySourceFilters =>
      Set.unmodifiable(_librarySourceFilters);

  bool get allLibrarySourcesSelected =>
      library.sourceChoices.every(_librarySourceFilters.contains);

  bool get selectedIsDesktopWallpaper =>
      library.view.selected != null &&
      wallpaperSession.isDesktop(
        library.view.selected!,
        wallpaperSession.view.target,
      );

  bool get selectedIsLockScreenWallpaper =>
      library.view.selected != null &&
      wallpaperSession.lockScreen.assetId == library.view.selected!.id;

  bool get canUndoDesktop => wallpaperSession.undo.desktop != null;

  bool get desktopUndoRestoresAppearance =>
      wallpaperSession.undo.desktop?.before.exact ?? false;

  bool get canUndoLockScreen => wallpaperSession.undo.lockScreen != null;

  bool get basicRotationEnabled =>
      automationWorkspace.view.defaultPolicy?.enabled ?? false;

  String? get rotationRulesError =>
      automationWorkspace.view.error ?? wallpaperSession.history.error;

  void clearHistory() {
    unawaited(wallpaperSession.clearHistory());
  }

  int get favoriteCount =>
      library.assets.where((asset) => asset.favorite).length;

  Future<void> loadMoreHomeFeed() => library.ensureMore(nearEnd: true);

  void clearSelection() => library.select(null);

  void setSelectedAsDesktopWallpaper() {
    final asset = library.view.selected;
    if (asset == null ||
        dataOperationsPaused ||
        wallpaperSession.desktop.applying)
      return;
    unawaited(
      wallpaperSession.desktop
          .apply(
            asset,
            displayId: _platformDisplayId(
              wallpaperSession.displays.view.targetIndex,
            ),
            choice: _validImageProcessingPreview,
          )
          .catchError((Object _) {}),
    );
  }

  void setSelectedAsLockScreenWallpaper() {
    if (dataOperationsPaused || wallpaperSession.lockScreen.applying) return;
    if (selectedIsLockScreenWallpaper) {
      unawaited(wallpaperSession.undoLockScreen().catchError((Object _) {}));
      return;
    }
    final asset = library.view.selected;
    if (asset == null) return;
    unawaited(
      wallpaperSession.lockScreen
          .apply(asset, choice: _validImageProcessingPreview)
          .catchError((Object _) {}),
    );
  }

  bool isLibrarySourceSelected(WallpaperSource source) =>
      _librarySourceFilters.contains(source);

  void setAllLibrarySources(bool selected) {
    final query = library.view.queries[LibraryView.home]!;
    library.setQuery(
      LibraryQuery(
        search: query.search,
        sourceFilters: selected ? null : const {},
      ),
      view: LibraryView.home,
    );
    unawaited(library.ensureMore());
  }

  void toggleLibrarySource(WallpaperSource source) {
    final query = library.view.queries[LibraryView.home]!;
    final ids = query.sourceFilters == null
        ? library.sourceChoices.map((source) => source.name).toSet()
        : Set<String>.of(query.sourceFilters!);
    if (!ids.add(source.name)) ids.remove(source.name);
    library.setQuery(
      LibraryQuery(search: query.search, sourceFilters: ids),
      view: LibraryView.home,
    );
    unawaited(library.ensureMore());
  }

  void toggleRotation() {
    if (dataOperationsPaused) return;
    unawaited(
      automationWorkspace.setEnabled(!automationWorkspace.view.enabled),
    );
  }

  WallpaperAsset? desktopWallpaperFor(int display) => library.asset(
    wallpaperSession.displays.data.indexBindings[display] ?? '',
  );

  Future<DriverCommandTestResult> testCommandDriverConfiguration(
    String id,
    Map<String, Object?> configuration, {
    WallpaperAsset? fallbackAsset,
  }) => wallpaperSession.drivers.testConfiguration(
    id,
    configuration,
    fallbackAsset: fallbackAsset,
    language:
        settingsWorkspace.locale.value?.languageCode ??
        (Platform.localeName.startsWith('zh') ? 'zh' : 'en'),
  );

  ImageProcessingChoice? get _validImageProcessingPreview =>
      wallpaperSession.preview.view.hasOverride
      ? wallpaperSession.preview.view.choice
      : null;

  Future<void> setDefaultImageProcessing(
    ImageProcessingChoice choice, {
    required int displayTarget,
  }) => wallpaperSession
      .setDefaultProcessing(
        choice,
        wallpaperSession.displays.idForIndex(displayTarget),
      )
      .catchError((Object _) {});

  Future<String?> previewImageProcessing(WallpaperAsset asset) =>
      wallpaperSession.preview.render(
        asset,
        target:
            wallpaperSession.preview.view.target ??
            const WallpaperTarget(id: null, name: ''),
        choice: _validImageProcessingPreview,
      );

  Future<void> refreshSourceLibrary() async {
    await library.refreshSources();
    await library.ensureMore();
  }

  String? _platformDisplayId(int target) =>
      (wallpaperSession.displays.view.capabilities?.perDisplay ?? false)
      ? wallpaperSession.displays.idForIndex(target)
      : null;
}
