import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'application/application_presentation.dart';
import 'l10n/l10n.dart';
import 'models/wallpaper_asset.dart';
import 'services/app_state_repository.dart';
import 'services/core_bridge.dart';
import 'services/core_cache_service.dart';
import 'services/local_library_repository.dart';
import 'services/portable_data_service.dart';
import 'services/portable_log_service.dart';
import 'services/startup_service.dart';
import 'services/sync_service.dart';
import 'services/wallpaper_application_service.dart';
import 'services/window_control.dart';
import 'state/still_app_state.dart';
import 'theme/still_design_system.dart';
import 'widgets/material_shell.dart';
import 'widgets/plugin_i18n_scope.dart';

class StillApp extends StatefulWidget {
  const StillApp({
    this.wallpaperService,
    this.stateRepository,
    this.localLibraryRepository,
    this.coreCacheStore,
    this.coreBridge,
    this.portableDataStore,
    this.logSink,
    this.startupService,
    this.syncService,
    this.initialLaunchArguments = const [],
    this.onInitialized,
    this.initialWallpapers = const [],
    super.key,
  });

  final WallpaperApplicationService? wallpaperService;
  final AppStateRepository? stateRepository;
  final LocalLibraryStore? localLibraryRepository;
  final CoreCacheStore? coreCacheStore;
  final CoreBridge? coreBridge;
  final PortableDataStore? portableDataStore;
  final StillLogSink? logSink;
  final StartupService? startupService;
  final SyncService? syncService;
  final List<String> initialLaunchArguments;
  final Future<void> Function()? onInitialized;
  final List<WallpaperAsset> initialWallpapers;

  @override
  State<StillApp> createState() => _StillAppState();
}

class _StillAppState extends State<StillApp> {
  late final StillAppState _state;
  late final ApplicationPresentation _presentation;
  late final int _defaultImageCacheMaxEntries;
  late final int _defaultImageCacheMaxBytes;
  Timer? _backgroundTrimTimer;

  @override
  void initState() {
    super.initState();
    final imageCache = PaintingBinding.instance.imageCache;
    _defaultImageCacheMaxEntries = imageCache.maximumSize;
    _defaultImageCacheMaxBytes = imageCache.maximumSizeBytes;
    _state = StillAppState(
      wallpaperService: widget.wallpaperService,
      stateRepository: widget.stateRepository,
      localLibraryRepository: widget.localLibraryRepository,
      coreCacheStore: widget.coreCacheStore,
      coreBridge: widget.coreBridge,
      portableDataStore: widget.portableDataStore,
      logSink: widget.logSink,
      startupService: widget.startupService,
      syncService: widget.syncService,
      initialWallpapers: widget.initialWallpapers,
    );
    _presentation = ApplicationPresentation(_state);
    _state.settingsWorkspace.locale.addListener(_syncNativeLocale);
    _syncNativeLocale();
    WindowControl.windowVisible.addListener(_handleWindowVisibilityChanged);
    _handleWindowVisibilityChanged();
    WindowControl.setSystemEventHandlers(
      onSystemWake: _state.handleSystemResume,
      onDisplaysChanged: _state.handleDisplayMetricsChanged,
      onExternalCommand: _state.handleExternalCommand,
      onPrepareToQuit: _state.prepareToQuit,
    );
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(_initializeAndDispatchLaunchArguments());
    });
  }

  Future<void> _initializeAndDispatchLaunchArguments() async {
    await _state.initialize();
    if (!mounted) return;
    if (widget.initialLaunchArguments.isNotEmpty)
      await _state.handleExternalCommand(widget.initialLaunchArguments);
    if (mounted) await widget.onInitialized?.call();
    if (mounted && !WindowControl.windowVisible.value) {
      _reclaimHiddenMemory();
    }
  }

  @override
  void dispose() {
    _backgroundTrimTimer?.cancel();
    _backgroundTrimTimer = null;
    WindowControl.windowVisible.removeListener(_handleWindowVisibilityChanged);
    WindowControl.clearSystemEventHandlers();
    _state.settingsWorkspace.locale.removeListener(_syncNativeLocale);
    final imageCache = PaintingBinding.instance.imageCache;
    imageCache.maximumSize = _defaultImageCacheMaxEntries;
    imageCache.maximumSizeBytes = _defaultImageCacheMaxBytes;
    _presentation.dispose();
    _state.dispose();
    super.dispose();
  }

  void _reclaimHiddenMemory() {
    if (!mounted || WindowControl.windowVisible.value) return;
    final imageCache = PaintingBinding.instance.imageCache;
    imageCache.maximumSize = 0;
    imageCache.maximumSizeBytes = 0;
    imageCache.clear();
    imageCache.clearLiveImages();
    unawaited(_state.trimMemory().whenComplete(WindowControl.trimWorkingSet));
  }

  void _handleWindowVisibilityChanged() {
    final visible = WindowControl.windowVisible.value;
    _state.setWindowVisible(visible);
    if (visible) {
      _backgroundTrimTimer?.cancel();
      _backgroundTrimTimer = null;
      final imageCache = PaintingBinding.instance.imageCache;
      imageCache.maximumSize = _defaultImageCacheMaxEntries;
      imageCache.maximumSizeBytes = _defaultImageCacheMaxBytes;
      return;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) => _reclaimHiddenMemory());
    _backgroundTrimTimer?.cancel();
    _backgroundTrimTimer = Timer(
      const Duration(milliseconds: 1500),
      _reclaimHiddenMemory,
    );
  }

  void _syncNativeLocale() {
    unawaited(_applyNativeLocale());
  }

  Future<void> _applyNativeLocale() async {
    try {
      await WindowControl.setLocale(
        _state.settingsWorkspace.locale.value?.toLanguageTag(),
      );
    } on MissingPluginException {
      // Headless tests and embedders without a tray keep Flutter localization.
    }
  }

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<bool>(
      valueListenable: WindowControl.windowVisible,
      builder: (context, visible, child) =>
          TickerMode(enabled: visible, child: child!),
      child: ValueListenableBuilder<Locale?>(
        valueListenable: _state.settingsWorkspace.locale,
        builder: (context, locale, _) => MaterialApp(
          onGenerateTitle: (context) => context.l10n.appName,
          debugShowCheckedModeBanner: false,
          locale: locale,
          localizationsDelegates: const [
            AppLocalizations.delegate,
            ...GlobalMaterialLocalizations.delegates,
          ],
          supportedLocales: AppLocalizations.supportedLocales,
          localeResolutionCallback: (preferred, _) =>
              resolveSupportedLocale(preferred?.toLanguageTag()),
          theme: StillTheme.build(Brightness.light),
          darkTheme: StillTheme.build(Brightness.dark),
          themeMode: ThemeMode.system,
          home: ValueListenableBuilder<bool>(
            valueListenable: WindowControl.windowVisible,
            builder: (context, visible, _) {
              if (!visible) return const SizedBox.shrink();
              return ListenableBuilder(
                listenable: _state.pluginsWorkspace,
                builder: (context, _) => PluginI18nScope(
                  registry: _state.pluginsWorkspace.i18n,
                  child: MaterialStillShell(
                    state: _state,
                    contributions: _presentation.contributions,
                  ),
                ),
              );
            },
          ),
        ),
      ),
    );
  }
}
