import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../../l10n/l10n.dart';
import '../../models/wallpaper_asset.dart';
import '../../platform/platform_driver_manager.dart';
import '../../platform/wallpaper_platform.dart';
import '../../services/command_driver_configuration_service.dart';
import '../../services/core_library.dart' show localPathKey;
import '../../services/wallpaper_application_service.dart';
import '../../services/wallpaper_execution_queue.dart';
import '../../services/wallpaper_operations_service.dart';
import 'displays.dart';

typedef WallpaperManualExecution = Future<T?> Function<T>(
  WallpaperExecutionKind kind,
  Future<T> Function(WallpaperExecutionLease lease) action, {
  bool pauseAutomation,
});

String _describeError(Object error) => error.toString();

@immutable
class WallpaperDriversView {
  WallpaperDriversView({
    required Iterable<PlatformDriverRecord> drivers,
    required this.selectionMode,
    required this.activeDriverId,
    required this.busy,
    required this.error,
  }) : drivers = List.unmodifiable(drivers);
  final List<PlatformDriverRecord> drivers;
  final String selectionMode;
  final String? activeDriverId;
  final bool busy;
  final String? error;
}

/// Owns driver readiness, authorization and configuration. Native mutations
/// still pass through the application's one manual execution queue and durable
/// operation service, including a user's explicit command-driver test.
final class WallpaperDrivers extends ChangeNotifier {
  WallpaperDrivers({
    required this.application,
    required this.displays,
    required this.manual,
    required this.operations,
    required this.recoverTransactions,
    required this.invalidateUndo,
    this.formatError = _describeError,
  });

  final WallpaperApplicationService application;
  final WallpaperDisplays displays;
  final WallpaperManualExecution manual;
  final WallpaperOperationsService operations;
  final Future<int> Function() recoverTransactions;
  final VoidCallback invalidateUndo;
  final String Function(Object) formatError;
  List<PlatformDriverRecord> _drivers = const [];
  final Set<Future<void>> _pending = {};
  bool _busy = false, _accepting = true, _disposed = false;
  String? _error;
  Future<void>? _initialization;

  PlatformDriverManager? get _manager => application.driverManager;
  WallpaperDriversView get view => WallpaperDriversView(
    drivers: _drivers,
    selectionMode: _manager?.selectionMode ?? 'automatic',
    activeDriverId: _manager?.activeDriverId,
    busy: _busy,
    error: _error,
  );

  Future<void> get pending => Future.wait(_pending);

  /// Startup reads readiness and displays before source discovery. It performs
  /// no wallpaper setting or driver selection and needs no manual intent.
  Future<void> initialize() {
    if (_initialization case final current?) return current;
    final operation = _track(_initializePlatform);
    _initialization = operation;
    return operation.catchError((Object error, StackTrace stack) {
      if (identical(_initialization, operation)) _initialization = null;
      Error.throwWithStackTrace(error, stack);
    });
  }

  Future<void> _initializePlatform() async {
    _busy = true;
    _notify();
    try {
      await application.initializePlatformAdapters();
      if (_disposed || !_accepting) return;
      _drivers = _manager?.drivers ?? const [];
      await displays.probe();
      _error = null;
    } catch (error) {
      _error = formatError(error);
      rethrow;
    } finally {
      _busy = false;
      _notify();
    }
  }

  Future<void> refresh() => _change((manager) => manager.refresh());
  Future<void> install(String sourcePath) => _change((manager) async {
    await manager.installFromDirectory(sourcePath);
  });
  Future<String> fingerprint(String id) {
    final manager = _manager;
    if (manager == null)
      throw StateError('platform_driver_manager_unavailable');
    return manager.fingerprint(id);
  }

  Future<void> authorize(String id, {String? expectedFingerprint}) => _change(
    (manager) => manager.authorizeAndSelect(
      id,
      expectedFingerprint: expectedFingerprint,
    ),
  );
  Future<void> select(String id) => _change((manager) => manager.select(id));
  Future<void> useNative() => _change((manager) => manager.useNative());
  Future<void> disable() => _change((manager) => manager.disable());
  Future<void> revoke(String id) => _change((manager) => manager.revoke(id));
  CommandDriverConfigurationService? configuration(String id) =>
      _manager?.commandConfiguration(id);

  Future<void> saveConfiguration(
    String id,
    CommandDriverConfigurationService service,
    Map<String, Object?> configuration,
  ) {
    _requireReady();
    return _change(
      (manager) => manager.saveCommandConfiguration(id, service, configuration),
      propagateErrors: true,
    );
  }

  Future<void> _change(
    Future<void> Function(PlatformDriverManager manager) change, {
    bool propagateErrors = false,
  }) {
    if (_manager == null || _busy || !_accepting || _disposed)
      return Future.value();
    return _track(() async {
      _busy = true;
      _error = null;
      _notify();
      try {
        await manual<void>(WallpaperExecutionKind.platformChange, (
          lease,
        ) async {
          _checkpoint(lease);
          await change(_manager!);
          invalidateUndo();
          _drivers = _manager!.drivers;
          await displays.probe();
        }, pauseAutomation: false);
      } catch (error) {
        _error = formatError(error);
        if (propagateErrors) rethrow;
      } finally {
        _busy = false;
        _notify();
      }
    });
  }

  Future<DriverCommandTestResult> testConfiguration(
    String id,
    Map<String, Object?> configuration, {
    WallpaperAsset? fallbackAsset,
    String language = 'en',
  }) {
    _requireReady();
    final manager = _manager;
    if (manager == null)
      throw StateError('platform_driver_manager_unavailable');
    return _track(() async {
      _busy = true;
      _error = null;
      _notify();
      final elapsed = Stopwatch()..start();
      final l10n = lookupAppLocalizations(resolveSupportedLocale(language));
      try {
        final result = await manual<DriverCommandTestResult>(
          WallpaperExecutionKind.platformChange,
          (lease) async {
            _checkpoint(lease);
            final current = await manager.currentDesktopWallpapers();
            var image = current.values
                .where((path) => path.isNotEmpty)
                .firstOrNull;
            if (image == null || !await File(image).exists()) {
              if (fallbackAsset == null)
                throw StateError(l10n.driverTestSelectWallpaperFirst);
              image = await application.materialize(fallbackAsset);
            }
            _checkpoint(lease);
            final path = image;
            return manager.withCommandDraft(id, configuration, (driver) async {
              final capabilities = await driver.capabilities();
              if (!capabilities.desktop || capabilities.placements.isEmpty) {
                throw StateError(
                  capabilities.limitation ?? 'Driver cannot set a wallpaper',
                );
              }
              String? displayId;
              if (capabilities.perDisplay) {
                final screens = await driver.listDisplays();
                if (screens.isEmpty)
                  throw StateError('No display is available');
                displayId =
                    (screens.where((d) => d.isPrimary).firstOrNull ??
                            screens.first)
                        .id;
              }
              await recoverTransactions();
              _checkpoint(lease);
              final before = await application.captureDesktopState();
              final plan = await application.prepareDesktopPath(
                imagePath: path,
                placement:
                    capabilities.placements.contains(WallpaperPlacement.fill)
                    ? WallpaperPlacement.fill
                    : capabilities.placements.first,
                displayId: displayId,
                execution: lease,
                targetPlatform: driver,
              );
              await operations.applyDesktop(
                plans: [plan],
                before: before,
                kind: 'test',
                lease: lease,
                onNativeMutation: invalidateUndo,
              );
              final after = await driver.currentDesktopWallpapers();
              final applied = plan.targets
                  .map((target) => localPathKey(target.imagePath))
                  .toSet();
              final observed = after.values.any(
                (value) => applied.contains(localPathKey(value)),
              );
              final mismatch = after.isNotEmpty && !observed;
              return DriverCommandTestResult(
                success: !mismatch,
                message: mismatch
                    ? l10n.driverTestMismatch
                    : observed
                    ? l10n.driverTestVerified
                    : l10n.driverTestUnverified,
                elapsed: elapsed.elapsed,
                nativeStateVerified: observed,
              );
            });
          },
          pauseAutomation: false,
        );
        if (result == null) throw const WallpaperExecutionCancelled();
        return result;
      } catch (error) {
        _error = formatError(error);
        rethrow;
      } finally {
        _busy = false;
        _notify();
      }
    });
  }

  void _checkpoint(WallpaperExecutionLease lease) {
    lease.checkpoint();
    if (_disposed || !_accepting) throw const WallpaperExecutionCancelled();
  }

  void _requireReady() {
    if (_disposed || !_accepting || _busy)
      throw StateError('The data session is busy');
  }

  Future<T> _track<T>(Future<T> Function() action) {
    if (_disposed || !_accepting) throw StateError('The data session is busy');
    final result = Future<T>.sync(action);
    final settled = result.then<void>(
      (_) {},
      onError: (Object _, StackTrace __) {},
    );
    _pending.add(settled);
    unawaited(settled.then((_) => _pending.remove(settled)));
    return result;
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  Future<void> suspend() async {
    _accepting = false;
    await pending;
  }

  void resume() {
    if (!_disposed) _accepting = true;
  }

  @override
  void dispose() {
    _disposed = true;
    _accepting = false;
    super.dispose();
  }
}
