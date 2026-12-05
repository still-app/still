import 'dart:async';
import 'dart:ui' show Locale;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../../l10n/l10n.dart';
import '../../models/persisted_app_data.dart';
import '../../platform/portable_paths.dart';
import '../../services/app_update_service.dart';
import '../../services/application_data_session.dart';
import '../../services/core_bridge.dart';
import '../../services/core_cache_service.dart';
import '../../services/portable_data_service.dart';
import '../../services/portable_log_service.dart';
import '../../services/startup_service.dart';
import 'diagnostics.dart';
import 'preferences.dart';

export 'diagnostics.dart';
export 'preferences.dart';

enum SettingsDataOperation { backup, restore, delete, diagnostics }

/// Owns device preferences and their service operations. The application keeps
/// the existing combined settings writer and the sole maintenance lifecycle.
final class SettingsWorkspaceController extends ChangeNotifier {
  SettingsWorkspaceController({
    required StartupService startup,
    required CoreCacheStore cache,
    required PortableDataStore portableData,
    required this.paths,
    required ApplicationDataSession Function() dataSession,
    required VoidCallback persistPreferences,
    required VoidCallback downloadPreferencesChanged,
    required void Function(Set<String>) invalidateThumbnails,
    required Future<SettingsDiagnosticsSnapshot> Function() diagnostics,
    required StillLogSink logs,
    CoreBridge? coreBridge,
    AppUpdateService? updateService,
    void Function(String, Object)? onError,
  }) : _startup = startup,
       _cache = cache,
       _portableData = portableData,
       _dataSession = dataSession,
       _persist = persistPreferences,
       _downloadChanged = downloadPreferencesChanged,
       _invalidateThumbnails = invalidateThumbnails,
       _diagnostics = diagnostics,
       _logs = logs,
       _updateService =
           updateService ??
           AppUpdateService(coreBridge: coreBridge, rootPath: paths.root),
       _ownsUpdateService = updateService == null,
       _onError = onError {
    _updateService.addListener(_changed);
  }
  final StartupService _startup;
  final CoreCacheStore _cache;
  final PortableDataStore _portableData;
  final PortablePaths paths;
  final ApplicationDataSession Function() _dataSession;
  final VoidCallback _persist, _downloadChanged;
  final void Function(Set<String>) _invalidateThumbnails;
  final Future<SettingsDiagnosticsSnapshot> Function() _diagnostics;
  final StillLogSink _logs;
  final AppUpdateService _updateService;
  final bool _ownsUpdateService;
  final void Function(String, Object)? _onError;
  SettingsPreferences _preferences = const SettingsPreferences();
  final ValueNotifier<SettingsPreferences> _preferencesNotifier = ValueNotifier(
    const SettingsPreferences(),
  );
  final ValueNotifier<Locale?> _locale = ValueNotifier(null);
  final Set<Future<void>> _pending = {};
  bool _accepting = true, _disposed = false, _initialized = false;
  bool _startupBusy = false, _cacheClearing = false;
  SettingsDataOperation? _dataOperation;
  bool _inspectRequested = false,
      _enforceRequested = false,
      _clearRequested = false;
  Future<void>? _cacheTask;
  Timer? _cacheTimer;
  CoreCacheUsage _cacheUsage = CoreCacheUsage.empty;
  String? _startupError, _cacheError, _portableError, _portableNotice;
  List<PortableBackupInfo> _backups = const [];
  PortableDiagnosticsInfo? _latestDiagnostics;

  SettingsPreferences get preferences => _preferences;
  ValueListenable<SettingsPreferences> get preferencesListenable =>
      _preferencesNotifier;
  ValueListenable<Locale?> get locale => _locale;
  TrayMenuPreferences get trayMenu => _preferences.trayMenu;
  bool get accepting =>
      _accepting &&
      !_disposed &&
      _dataSession().phase == DataSessionPhase.running;
  bool get restartRequired => _dataSession().restartRequired;
  bool get launchAtStartup => _preferences.launchAtStartup;
  bool get wifiOnly => _preferences.wifiOnly;
  double get cacheLimitGb => _preferences.cacheLimitGb;
  String get downloadQuality => _preferences.downloadQuality;
  bool get importLandscapeOnly => _preferences.importLandscapeOnly;
  String get importMinResolution => _preferences.importMinResolution;
  String get galleryTileSize => _preferences.galleryTileSize;
  String get localePreference => _preferences.localePreference;
  bool get autoCheckUpdates => _preferences.autoCheckUpdates;
  String get currentAppVersion => _updateService.currentVersion;
  AppUpdateStatus get updateStatus => _updateService.status;
  AppReleaseInfo? get availableRelease => _updateService.availableRelease;
  DateTime? get lastUpdateCheckAt => _updateService.lastCheckedAt;
  String? get updateErrorMessage => _updateService.errorMessage;
  bool get updateAvailable =>
      _updateService.status == AppUpdateStatus.available;
  bool get checkingForUpdates => _updateService.checking;
  bool get downloadingUpdate => _updateService.downloading;
  bool get updateReadyToInstall =>
      _updateService.status == AppUpdateStatus.readyToInstall;
  bool get installingUpdate =>
      _updateService.status == AppUpdateStatus.installing;
  bool get canSelfUpdate => _updateService.canSelfUpdate;
  String? get packageManagerHint =>
      _updateService.installInspection?.packageManagerHint;
  double? get updateDownloadFraction => _updateService.downloadFraction;
  int get updateReceivedBytes => _updateService.receivedBytes;
  int? get updateTotalBytes => _updateService.totalBytes;
  bool get startupBusy => _startupBusy;
  String? get startupError => _startupError;
  bool get coreCacheBusy => _cacheTask != null;
  bool get coreCacheClearing => _cacheClearing;
  CoreCacheUsage get coreCacheUsage => _cacheUsage;
  String? get coreCacheError => _cacheError;
  bool get portableDataBusy => _dataOperation != null;
  SettingsDataOperation? get activeDataOperation => _dataOperation;
  bool get portableDataRestartRequired => restartRequired;
  String? get portableDataError => _portableError;
  String? get portableDataNotice => _portableNotice;
  List<PortableBackupInfo> get portableBackups => List.unmodifiable(_backups);
  PortableDiagnosticsInfo? get latestDiagnostics => _latestDiagnostics;
  String get portableDataRoot => paths.root;

  void _changed() {
    if (!_disposed) {
      _preferencesNotifier.value = _preferences;
      notifyListeners();
    }
  }

  Future<T> _track<T>(Future<T> operation) {
    final settled = operation.then<void>(
      (_) {},
      onError: (Object _, StackTrace __) {},
    );
    _pending.add(settled);
    unawaited(settled.whenComplete(() => _pending.remove(settled)));
    return operation;
  }

  void restorePreferences(PersistedAppSettings settings) {
    _preferences = SettingsPreferences.fromPersisted(settings);
    _publishLocale();
    _changed();
  }

  void _publishLocale() =>
      _locale.value = localeFromPreference(localePreference);
  void setWifiOnly(bool value) {
    if (!accepting || value == wifiOnly) return;
    _preferences = _preferences.copyWith(wifiOnly: value);
    _downloadChanged();
    _persist();
    _changed();
  }

  void setDownloadQuality(String value) {
    if (!accepting ||
        value == downloadQuality ||
        !const {'original', 'balanced', 'spaceSaver'}.contains(value))
      return;
    _preferences = _preferences.copyWith(downloadQuality: value);
    _downloadChanged();
    _persist();
    _changed();
  }

  void setImportLandscapeOnly(bool value) {
    if (!accepting || value == importLandscapeOnly) return;
    _preferences = _preferences.copyWith(importLandscapeOnly: value);
    _downloadChanged();
    _persist();
    _changed();
  }

  void setImportMinResolution(String value) {
    if (!accepting ||
        value == importMinResolution ||
        !const {'matchDisplay', 'fhd', 'qhd', 'uhd', 'any'}.contains(value)) {
      return;
    }
    _preferences = _preferences.copyWith(importMinResolution: value);
    _downloadChanged();
    _persist();
    _changed();
  }

  void setGalleryTileSize(String value) {
    if (!accepting ||
        value == galleryTileSize ||
        !const {'compact', 'comfortable', 'large'}.contains(value))
      return;
    _preferences = _preferences.copyWith(galleryTileSize: value);
    _persist();
    _changed();
  }

  void setLocalePreference(String value) {
    if (!accepting ||
        value == localePreference ||
        !supportedLocalePreferences.contains(value))
      return;
    _preferences = _preferences.copyWith(localePreference: value);
    _publishLocale();
    _persist();
    _changed();
  }

  void setAutoCheckUpdates(bool value) {
    if (!accepting || value == autoCheckUpdates) return;
    _preferences = _preferences.copyWith(autoCheckUpdates: value);
    _persist();
    _changed();
  }

  void setTrayMenuPreferences(TrayMenuPreferences value) {
    if (!accepting || value == _preferences.trayMenu) return;
    _preferences = _preferences.copyWith(trayMenu: value);
    _persist();
    _changed();
  }

  void resetTrayMenuPreferences() =>
      setTrayMenuPreferences(const TrayMenuPreferences());

  Future<void> checkForUpdates({bool silent = false}) {
    if (_disposed || !accepting) return Future.value();
    return _updateService.checkForUpdates(silent: silent);
  }

  Future<void> downloadAndStageUpdate() {
    if (_disposed || !accepting) return Future.value();
    return _updateService.downloadAndStageUpdate();
  }

  Future<void> cancelUpdateDownload() => _updateService.cancelDownload();

  Future<void> installStagedUpdate() {
    if (_disposed || !accepting) return Future.value();
    return _updateService.installAndRestart();
  }

  Future<bool> openUpdateDownload() => _updateService.openDownload();

  Future<void> applySharedPreferences({
    bool? wifiOnly,
    String? downloadQuality,
    bool? importLandscapeOnly,
    String? importMinResolution,
    String? locale,
  }) async {
    // Account drains accepted remote changes before this owner is suspended.
    // Global quiescing therefore closes public UI, not that accepted upstream.
    if (!_accepting || _disposed)
      throw StateError('Settings are paused during maintenance');
    final quality =
        const {'original', 'balanced', 'spaceSaver'}.contains(downloadQuality)
        ? downloadQuality
        : null;
    final minRes =
        const {
          'matchDisplay',
          'fhd',
          'qhd',
          'uhd',
          'any',
        }.contains(importMinResolution)
        ? importMinResolution
        : null;
    final language = supportedLocalePreferences.contains(locale)
        ? locale
        : null;
    final downloadChanged =
        (wifiOnly != null && wifiOnly != this.wifiOnly) ||
        (quality != null && quality != this.downloadQuality) ||
        (importLandscapeOnly != null &&
            importLandscapeOnly != this.importLandscapeOnly) ||
        (minRes != null && minRes != this.importMinResolution);
    final localeChanged = language != null && language != localePreference;
    if (!downloadChanged && !localeChanged) return;
    _preferences = _preferences.copyWith(
      wifiOnly: wifiOnly,
      downloadQuality: quality,
      importLandscapeOnly: importLandscapeOnly,
      importMinResolution: minRes,
      localePreference: language,
    );
    if (downloadChanged) _downloadChanged();
    if (localeChanged) _publishLocale();
    _persist();
    _changed();
  }

  void setCacheLimitGb(double value) {
    if (!accepting ||
        !value.isFinite ||
        value < 1 ||
        value > 512 ||
        value == cacheLimitGb)
      return;
    _preferences = _preferences.copyWith(cacheLimitGb: value);
    _persist();
    _enforceRequested = true;
    _scheduleCache();
    _changed();
  }

  void _scheduleCache() {
    _cacheTimer?.cancel();
    _cacheTimer = Timer(const Duration(milliseconds: 350), () {
      _cacheTimer = null;
      if (accepting) unawaited(refreshCoreCache());
    });
  }

  void scheduleCacheInspection() {
    if (!accepting) return;
    _inspectRequested = true;
    _scheduleCache();
  }

  Future<void> setLaunchAtStartup(bool value) {
    if (!accepting || _startupBusy || value == launchAtStartup)
      return Future.value();
    return _track(_changeStartup(value));
  }

  Future<void> _changeStartup(bool value) async {
    _startupBusy = true;
    _startupError = null;
    _changed();
    try {
      await _startup.setEnabled(value);
      // This OS operation was accepted before suspension. Commit its result so
      // the application's later flush includes it, even while ingress is shut.
      if (!_disposed) {
        _preferences = _preferences.copyWith(launchAtStartup: value);
        _persist();
      }
    } catch (error) {
      _startupError = error.toString();
      _onError?.call('registration_update_failed', error);
    } finally {
      _startupBusy = false;
      _changed();
    }
  }

  Future<void> initialize() async {
    if (_initialized || !accepting) return;
    _initialized = true;
    await Future.wait([
      _track(_reconcileStartup()),
      refreshCoreCache(enforceLimit: true),
      refreshBackups(),
    ]);
  }

  Future<void> _reconcileStartup() async {
    _startupBusy = true;
    _startupError = null;
    _changed();
    try {
      final registered = await _startup.isEnabled();
      if (registered != launchAtStartup)
        await _startup.setEnabled(launchAtStartup);
    } on MissingPluginException {
      // Headless/custom runners keep their preference without claiming OS work.
    } catch (error) {
      _startupError = error.toString();
      _onError?.call('registration_reconcile_failed', error);
    } finally {
      _startupBusy = false;
      _changed();
    }
  }

  /// A single cache task coalesces inspections/limit changes. It never owns an
  /// application queue or touches source-plugin cache namespaces.
  Future<void> refreshCoreCache({bool enforceLimit = false}) {
    if (!accepting) return Future.value();
    if (enforceLimit)
      _enforceRequested = true;
    else
      _inspectRequested = true;
    return _startCache();
  }

  Future<void> clearCoreCache() {
    if (!accepting) return Future.value();
    _clearRequested = true;
    return _startCache();
  }

  Future<void> _startCache() {
    if (_cacheTask case final task?) return task;
    final task = Future<void>.microtask(_drainCache);
    _cacheTask = task;
    _changed();
    return task.whenComplete(() {
      _cacheTask = null;
      _changed();
    });
  }

  Future<void> _drainCache() async {
    while (!_disposed &&
        (_clearRequested || _enforceRequested || _inspectRequested)) {
      final clear = _clearRequested, enforce = _enforceRequested;
      _clearRequested = false;
      _enforceRequested = false;
      _inspectRequested = false;
      _cacheClearing = clear;
      _cacheError = null;
      _changed();
      try {
        if (clear || enforce) {
          final result = clear
              ? await _cache.clear()
              : await _cache.enforceLimit(
                  (cacheLimitGb * 1024 * 1024 * 1024).round(),
                );
          if (!_disposed) {
            _cacheUsage = result.usage;
            _invalidateThumbnails(result.removedPaths);
          }
        } else {
          final usage = await _cache.inspect();
          if (!_disposed) _cacheUsage = usage;
        }
      } catch (error) {
        _cacheError = error.toString();
        _onError?.call('cache_operation_failed', error);
      } finally {
        _cacheClearing = false;
        _changed();
      }
    }
  }

  Future<void> refreshBackups() {
    if (!accepting) return Future.value();
    return _track(() async {
      try {
        final result = await _portableData.listBackups();
        if (!_disposed) _backups = result;
      } catch (error) {
        _portableError = error.toString();
      }
      _changed();
    }());
  }

  Future<void> _portableOperation(
    Future<void> Function() action, {
    bool maintenance = false,
    required SettingsDataOperation kind,
  }) {
    if (!accepting || portableDataBusy) return Future.value();
    _dataOperation = kind;
    _portableError = null;
    _portableNotice = null;
    _changed();
    final task = () async {
      try {
        await action();
      } catch (error) {
        _portableError = error.toString();
      } finally {
        _dataOperation = null;
        _changed();
      }
    }();
    // The shared lifecycle already awaits its maintenance envelope. Waiting
    // for it in our own suspend would make backup -> suspend -> backup a cycle.
    return maintenance ? task : _track(task);
  }

  Future<void> createPortableBackup({
    bool includeCredentials = false,
    String? password,
  }) => _portableOperation(
    () async {
      final backup = await _dataSession().maintain(
        () => _portableData.createBackup(
          includeCredentials: includeCredentials,
          password: password,
        ),
      );
      final list = await _track(_portableData.listBackups());
      if (!_disposed) {
        _backups = list;
        _portableNotice = backup.path;
      }
    },
    maintenance: true,
    kind: SettingsDataOperation.backup,
  );
  Future<void> restorePortableBackup(String path, {String? password}) =>
      _portableOperation(
        () async {
          await _dataSession().maintain(
            () => _portableData.restoreBackup(path, password: password),
            restartAfterSuccess: true,
          );
          if (!_disposed) _portableNotice = path;
        },
        maintenance: true,
        kind: SettingsDataOperation.restore,
      );
  Future<void> deletePortableBackup(String path) =>
      _portableOperation(() async {
        await _portableData.deleteBackup(path);
        final list = await _portableData.listBackups();
        if (!_disposed) _backups = list;
      }, kind: SettingsDataOperation.delete);
  Future<void> createDiagnosticsReport() => _portableOperation(() async {
    final snapshot = await _diagnostics();
    final recent = await _logs.recent(limit: 50);
    final report = await _portableData.writeDiagnostics(
      snapshot.toJson(
        dataMode: paths.mode,
        cacheUsage: _cacheUsage,
        cacheError: _cacheError,
        recentLogs: recent,
      ),
    );
    if (!_disposed) {
      _latestDiagnostics = report;
      _portableNotice = report.path;
    }
  }, kind: SettingsDataOperation.diagnostics);

  /// Called by the existing lifecycle's notification; no second phase state.
  void sessionChanged() {
    if (accepting &&
        (_enforceRequested || _inspectRequested || _clearRequested))
      _scheduleCache();
    _changed();
  }

  Future<void> suspend() async {
    _accepting = false;
    _cacheTimer?.cancel();
    _cacheTimer = null;
    _changed();
    await Future.wait([
      if (_cacheTask case final task?) task,
      ..._pending.toList(),
    ]);
  }

  void resume() {
    if (_disposed) return;
    _accepting = true;
    sessionChanged();
  }

  @override
  void dispose() {
    _disposed = true;
    _accepting = false;
    _cacheTimer?.cancel();
    _updateService.removeListener(_changed);
    if (_ownsUpdateService) _updateService.dispose();
    _preferencesNotifier.dispose();
    _locale.dispose();
    super.dispose();
  }
}
