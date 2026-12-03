part of 'controller.dart';

extension _LibraryWorkspaceProjection on LibraryWorkspaceController {
  List<WallpaperSource> get _sourceChoices => {
    WallpaperSource.local,
    ..._sources,
    ...catalog.assets.map((asset) => asset.source),
  }.toList();

  bool _isLocalLibraryAsset(WallpaperAsset asset) =>
      !catalog.remoteOnlyIds.contains(asset.id) ||
      asset.source == WallpaperSource.local ||
      asset.source.name == 'local' ||
      asset.sourceUri.toLowerCase().startsWith('file:');

  List<WallpaperAsset> get _visible {
    if (_activeView == LibraryView.home) {
      if (_queries[LibraryView.home]!.search.trim().isNotEmpty) {
        return _feed.allMatched;
      }
      return _feed.visible;
    }
    final query = _queries[_activeView]!;
    final (minW, minH) = _displayBounds;
    return interleaveAssetsBySource(
      catalog.assets.where(
        (asset) =>
            !_banned.contains(asset.id) &&
            (_activeView != LibraryView.saved || _isLocalLibraryAsset(asset)) &&
            (_activeView != LibraryView.favorites || asset.favorite) &&
            query.matches(asset, minDisplayWidth: minW, minDisplayHeight: minH),
      ),
    );
  }

  void _clearHiddenSelection() {
    final selected = catalog.byId[_selectedId];
    final (minW, minH) = _displayBounds;
    if (selected == null ||
        _banned.contains(selected.id) ||
        (_activeView == LibraryView.saved && !_isLocalLibraryAsset(selected)) ||
        !_queries[_activeView]!.matches(
          selected,
          minDisplayWidth: minW,
          minDisplayHeight: minH,
        ) ||
        (_activeView == LibraryView.favorites && !selected.favorite)) {
      _selectedId = null;
    }
  }

  void _project(
    Set<LibraryChangeDomain> domains, {
    Map<String, String> migrations = const {},
  }) {
    if (_disposed) return;
    final before = catalog.byId.keys.toSet();
    _projecting = true;
    _catalog.project(_favorites);
    _reconciledPolicyGeneration = contentPolicy.generation;
    _reconcileHomeFeed();
    final removed = before.difference(catalog.byId.keys.toSet());
    final added = catalog.byId.keys.toSet().difference(before);
    final selectionRemoved =
        _selectedId != null && !catalog.byId.containsKey(_selectedId);
    if (selectionRemoved) _selectedId = null;
    _emit(
      {...domains, if (selectionRemoved) LibraryChangeDomain.selection},
      added: added,
      removed: removed,
      migrations: migrations,
    );
  }

  void _metadataChanged() => _project({LibraryChangeDomain.catalog});

  void _feedChanged() {
    if (!_projecting) {
      _emit({LibraryChangeDomain.diagnostics});
      _onLocalPersistenceChanged?.call();
    }
  }

  void _diagnosticsChanged() => _emit({LibraryChangeDomain.diagnostics});

  void _failed(Object error) {
    _error = error.toString();
    _emit({LibraryChangeDomain.error});
  }

  void _emit(
    Set<LibraryChangeDomain> domains, {
    Set<String> added = const {},
    Set<String> removed = const {},
    Map<String, String> migrations = const {},
  }) {
    if (_disposed) return;
    final nextVisible = _visible;
    final nextEarlierVisible =
        _activeView == LibraryView.home &&
            _queries[LibraryView.home]!.search.trim().isEmpty
        ? _feed.earlierVisible
        : const <WallpaperAsset>[];
    final nextTotalMatches = _activeView == LibraryView.home
        ? _feed.totalMatched + nextEarlierVisible.length
        : nextVisible.length;
    final nextFeed = _feed.state;
    _view = LibraryViewState(
      activeView: _activeView,
      queries: _queries,
      assets: catalog.assets,
      visible: nextVisible,
      earlierVisible: nextEarlierVisible,
      selected: catalog.byId[_selectedId],
      sourceCatalog: _sourceChoices,
      busy: _busy,
      error: _error == null && _capabilityErrors.isEmpty
          ? null
          : [
              if (_error != null) _error!,
              ..._capabilityErrors.values,
            ].join('\n'),
      watchHealth: _watch.health,
      watchError: _watch.error,
      scanReport: _scanReport,
      importReport: _importReport,
      feed: nextFeed,
      importing: _importing,
      bannedCount: _banned.length,
      playing: _automation?.enabled ?? false,
      scrollRequestVersion: _scrollRequestVersion,
      tileSize: tileSize,
      totalMatchCount: nextTotalMatches,
    );
    _tracker.update(
      domains: domains,
      activeView: _activeView,
      visible: nextVisible,
      earlierVisible: nextEarlierVisible,
      selectedId: _selectedId,
      playing: _automation?.enabled ?? false,
      feed: nextFeed,
      tileSize: tileSize,
      bootstrapping: bootstrapping,
    );
    _slices.update(_view, activeDesktop: _currentDesktopAsset?.call());
    // ignore: invalid_use_of_protected_member, invalid_use_of_visible_for_testing_member
    notifyListeners();
    if (domains.isNotEmpty || migrations.isNotEmpty) {
      onChanged?.call(
        LibraryChange(
          domains: domains,
          addedIds: added,
          removedIds: removed,
          identityMigration: migrations,
        ),
      );
    }
  }
}
