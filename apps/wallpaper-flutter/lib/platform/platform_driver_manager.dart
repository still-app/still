import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';

import '../services/command_driver_configuration_service.dart';
import 'bundled_platform_drivers.dart';
import 'desktop_wallpaper_snapshot.dart';
import 'platform_driver.dart';
import 'portable_paths.dart';
import 'private_storage.dart';
import 'wallpaper_platform.dart';

class PlatformDriverRecord {
  const PlatformDriverRecord({
    required this.packagePath,
    required this.manifest,
    required this.authorized,
    required this.active,
    this.error,
    this.bundled = false,
    this.runtimeCapabilities,
  });

  final String packagePath;
  final PlatformDriverManifest? manifest;
  final bool authorized;
  final bool active;
  final String? error;
  final bool bundled;
  final WallpaperPlatformCapabilities? runtimeCapabilities;

  String get id => manifest?.id ?? _directoryName(packagePath);
  String get name => manifest?.name ?? _directoryName(packagePath);
  bool get usable => manifest != null && error == null;
}

class PlatformDriverManager
    implements
        WallpaperPlatform,
        DesktopStatePlatform,
        WallpaperExecutionIdentity {
  PlatformDriverManager({
    required this.paths,
    WallpaperPlatform? nativePlatform,
    AssetBundle? bundledAssets,
    bool? installBundled,
    this.nativeBundledDriverId,
  }) : _nativePlatform = nativePlatform,
       _trustStore = PlatformDriverTrustStore(paths),
       _bundled = (installBundled ?? nativePlatform == null)
           ? BundledPlatformDrivers(
               paths: paths,
               assets: bundledAssets ?? rootBundle,
             )
           : null;

  final PortablePaths paths;
  final WallpaperPlatform? _nativePlatform;
  final BundledPlatformDrivers? _bundled;
  final String? nativeBundledDriverId;
  Future<void>? _bundleInstallation;
  final PlatformDriverTrustStore _trustStore;

  Future<void>? _initialization;
  List<PlatformDriverRecord> _drivers = const [];
  String? _activeDriverId;
  String? _selectedDriverId;
  String _selectionMode = 'automatic';
  String? _detectionError;

  List<PlatformDriverRecord> get drivers => List.unmodifiable(_drivers);
  String? get activeDriverId => _activeDriverId;
  bool get usesCustomDriver => _activeManifest != null;
  String get selectionMode => _selectionMode;

  bool get _useNativeInProcess =>
      _nativePlatform != null &&
      nativeBundledDriverId != null &&
      _selectionMode != 'disabled' &&
      (_selectionMode == 'automatic' ||
          _selectedDriverId == nativeBundledDriverId);

  WallpaperPlatform? get _fallbackNativePlatform =>
      nativeBundledDriverId == null ? _nativePlatform : null;

  PlatformDriverManifest? get _activeManifest {
    for (final record in _drivers) {
      if ((record.active ||
              (_selectionMode == 'manual' && record.id == _selectedDriverId)) &&
          record.usable)
        return record.manifest;
    }
    return null;
  }

  Future<void> initialize() => _initialization ??= _refresh();

  Future<void> refresh() async {
    _initialization = _refresh();
    await _initialization;
  }

  Future<String> installFromDirectory(String sourcePath) async {
    return _installFromDirectory(sourcePath);
  }

  Future<String> _installFromDirectory(
    String sourcePath, {
    bool refreshAfter = true,
  }) async {
    await paths.ensureLayout();
    final source = Directory(sourcePath).absolute;
    if (!await source.exists()) {
      throw const PlatformDriverException('Driver package does not exist');
    }
    final sourceManifestFile = File(
      '${source.path}${Platform.pathSeparator}driver.json',
    );
    if (!await sourceManifestFile.exists()) {
      throw const PlatformDriverException('Driver package has no driver.json');
    }
    final sourceManifest = await PlatformDriverManifest.load(
      sourceManifestFile,
    );
    final nonce = DateTime.now().toUtc().microsecondsSinceEpoch;
    final staging = Directory(
      '${paths.temporary}${Platform.pathSeparator}'
      'driver-install-${sourceManifest.id}-$nonce',
    );
    final rollback = Directory(
      '${paths.temporary}${Platform.pathSeparator}'
      'driver-rollback-${sourceManifest.id}-$nonce',
    );
    final target = Directory(
      '${paths.drivers}${Platform.pathSeparator}${sourceManifest.id}',
    );
    final targetType = await FileSystemEntity.type(
      target.path,
      followLinks: false,
    );
    if (targetType != FileSystemEntityType.notFound &&
        targetType != FileSystemEntityType.directory) {
      throw const PlatformDriverException(
        'Installed driver target must be a real directory',
      );
    }
    var preserveRollback = false;
    if (await staging.exists()) await staging.delete(recursive: true);
    await staging.create(recursive: true);
    try {
      await _copyDriverPackage(source, staging);
      final stagedManifest = await PlatformDriverManifest.load(
        File('${staging.path}${Platform.pathSeparator}driver.json'),
      );
      if (stagedManifest.id != sourceManifest.id) {
        throw const PlatformDriverException(
          'Driver identity changed while it was being copied',
        );
      }
      await stagedManifest.fingerprint();

      var movedExisting = false;
      try {
        if (await target.exists()) {
          await target.rename(rollback.path);
          movedExisting = true;
        }
        await staging.rename(target.path);
        if (await rollback.exists()) await rollback.delete(recursive: true);
      } on Object catch (installError) {
        try {
          if (await target.exists()) await target.delete(recursive: true);
          if (movedExisting && await rollback.exists()) {
            await rollback.rename(target.path);
          }
        } on Object catch (rollbackError) {
          preserveRollback = true;
          throw PlatformDriverException(
            'Driver installation failed ($installError); the previous package '
            'was preserved at ${rollback.path} because rollback also failed '
            '($rollbackError)',
          );
        }
        rethrow;
      }
      if (refreshAfter) await refresh();
      return sourceManifest.id;
    } finally {
      if (await staging.exists()) await staging.delete(recursive: true);
      if (!preserveRollback && await rollback.exists()) {
        await rollback.delete(recursive: true);
      }
    }
  }

  Future<void> _refresh() async {
    await paths.ensureLayout();
    if (_bundled != null) {
      await (_bundleInstallation ??= _bundled.install(
        installDirectory: (path) =>
            _installFromDirectory(path, refreshAfter: false),
        trust: _trustStore,
      ));
    }
    final selection = await _readSelection();
    _selectionMode = selection.$1;
    _selectedDriverId = selection.$2;
    _activeDriverId = null;
    _detectionError = null;
    final records = <PlatformDriverRecord>[];
    final packages = await Directory(paths.drivers)
        .list(followLinks: false)
        .where((entry) => entry is Directory)
        .cast<Directory>()
        .toList();
    packages.sort((a, b) => a.path.compareTo(b.path));
    for (final package in packages) {
      final manifestFile = File(
        '${package.path}${Platform.pathSeparator}driver.json',
      );
      if (!await manifestFile.exists()) continue;
      try {
        final manifest = await PlatformDriverManifest.load(manifestFile);
        final supported = manifest.supportsCurrentPlatform;
        final authorized = await _trustStore.isAuthorized(manifest);
        final bundled =
            _bundled?.fingerprints[manifest.id] == await manifest.fingerprint();
        final selected = _selectionMode == 'manual'
            ? manifest.id == _selectedDriverId
            : _selectionMode == 'automatic' && bundled;
        WallpaperPlatformCapabilities? runtime;
        String? error = supported
            ? null
            : 'unsupported_platform:${Platform.operatingSystem}/${PlatformDriverManifest.currentArchitecture}';
        if (supported && authorized && selected) {
          try {
            runtime =
                (manifest.id == nativeBundledDriverId &&
                    _nativePlatform != null)
                ? await _nativePlatform.capabilities()
                : await ScriptWallpaperPlatform(
                    manifest: manifest,
                    trustStore: _trustStore,
                  ).capabilities();
            if ((runtime.desktop ||
                    runtime.lockScreen ||
                    manifest.apiVersion == 1) &&
                _activeDriverId == null) {
              _activeDriverId = manifest.id;
            } else if (!runtime.desktop && !runtime.lockScreen) {
              _detectionError ??= runtime.limitation;
            }
          } on Object catch (failure) {
            error = failure.toString();
            _detectionError = error;
          }
        }
        records.add(
          PlatformDriverRecord(
            packagePath: package.absolute.path,
            manifest: manifest,
            authorized: authorized,
            active: manifest.id == _activeDriverId,
            error: error,
            bundled: bundled,
            runtimeCapabilities: runtime,
          ),
        );
      } on Object catch (error) {
        records.add(
          PlatformDriverRecord(
            packagePath: package.absolute.path,
            manifest: null,
            authorized: false,
            active: false,
            error: error.toString(),
          ),
        );
      }
    }
    _drivers = List.unmodifiable(records);
  }

  Future<void> authorizeAndSelect(
    String id, {
    String? expectedFingerprint,
  }) async {
    await initialize();
    final record = _record(id);
    final manifest = record.manifest;
    if (manifest == null || record.error != null) {
      throw PlatformDriverException(record.error ?? 'driver_unavailable');
    }
    await _trustStore.remember(
      manifest,
      expectedFingerprint: expectedFingerprint,
    );
    await _writeSelection(id);
    await refresh();
  }

  Future<void> select(String id) async {
    await initialize();
    final record = _record(id);
    final manifest = record.manifest;
    if (manifest == null || record.error != null) {
      throw PlatformDriverException(record.error ?? 'driver_unavailable');
    }
    if (!await _trustStore.isAuthorized(manifest)) {
      throw PlatformDriverAuthorizationRequired(
        manifest.id,
        await manifest.fingerprint(),
      );
    }
    await _writeSelection(id);
    await refresh();
  }

  Future<void> useNative() async {
    await _writeSelection(null);
    await refresh();
  }

  Future<void> disable() async {
    await _writeSelection(null, mode: 'disabled');
    await refresh();
  }

  Future<void> revoke(String id) async {
    await initialize();
    await _trustStore.revoke(id);
    if (_activeDriverId == id || _selectedDriverId == id) {
      await _writeSelection(null, mode: 'disabled');
    }
    await refresh();
  }

  Future<String> fingerprint(String id) async {
    await initialize();
    final manifest = _record(id).manifest;
    if (manifest == null) {
      throw const PlatformDriverException('driver_unavailable');
    }
    return manifest.fingerprint();
  }

  PlatformDriverRecord _record(String id) {
    for (final record in _drivers) {
      if (record.id == id) return record;
    }
    throw PlatformDriverException('driver_not_found:$id');
  }

  CommandDriverConfigurationService? commandConfiguration(String id) {
    final manifest = _record(id).manifest;
    final descriptor = manifest?.configuration;
    if (manifest == null ||
        descriptor == null ||
        descriptor.kind != 'command') {
      return null;
    }
    return CommandDriverConfigurationService(
      dataDirectory: Directory(
        '${paths.driverData}${Platform.pathSeparator}$id',
      ),
      schemaFile: File(
        '${manifest.directory}${Platform.pathSeparator}${descriptor.schemaFile}',
      ),
      templatesFile: File(
        '${manifest.directory}${Platform.pathSeparator}${descriptor.templatesFile}',
      ),
      fileName: descriptor.file,
    );
  }

  /// The draft is private and temporary. Testing never overwrites the saved
  /// configuration or changes the selected driver.
  Future<T> withCommandDraft<T>(
    String id,
    Map<String, Object?> draft,
    Future<T> Function(ScriptWallpaperPlatform driver) action,
  ) async {
    CommandDriverConfigurationService.validate(draft);
    final manifest = await _configurationManifest(id);
    await ensurePrivateDirectory(paths.temporary);
    final directory = await Directory(paths.temporary)
        .createTemp('driver-test-');
    try {
      await ensurePrivateDirectory(directory.path);
      final file = File(
        '${directory.path}${Platform.pathSeparator}configuration.json',
      );
      await writePrivateText(file.path, jsonEncode(draft));
      return await action(
        ScriptWallpaperPlatform(
          manifest: manifest,
          trustStore: _trustStore,
          configurationFile: file,
        ),
      );
    } finally {
      await directory.delete(recursive: true);
    }
  }

  Future<PlatformDriverManifest> _configurationManifest(String id) async {
    final manifest = _record(id).manifest;
    if (manifest == null ||
        manifest.configuration?.kind != 'command' ||
        !manifest.supportsCurrentPlatform ||
        !await _trustStore.isAuthorized(manifest)) {
      throw const PlatformDriverException(
        'Review and authorize this driver first',
      );
    }
    return manifest;
  }

  Future<void> saveCommandConfiguration(
    String id,
    CommandDriverConfigurationService service,
    Map<String, Object?> configuration,
  ) async {
    await _configurationManifest(id);
    final expected = commandConfiguration(id)!;
    if (service.configurationFile.absolute.path !=
            expected.configurationFile.absolute.path ||
        service.schemaFile.absolute.path != expected.schemaFile.absolute.path ||
        service.templatesFile.absolute.path !=
            expected.templatesFile.absolute.path) {
      throw const PlatformDriverException(
        'Driver configuration does not belong to this package',
      );
    }
    await service.save(configuration);
    await refresh();
  }

  ScriptWallpaperPlatform? get _script {
    final manifest = _activeManifest;
    return manifest == null
        ? null
        : ScriptWallpaperPlatform(manifest: manifest, trustStore: _trustStore);
  }

  @override
  Future<WallpaperPlatformCapabilities> capabilities() async {
    await initialize();
    if (_useNativeInProcess) {
      return _nativePlatform!.capabilities();
    }
    final native = await _fallbackNativePlatform?.capabilities();
    final manifest = _activeManifest;
    if (manifest == null) {
      return native ??
          WallpaperPlatformCapabilities(
            adapter: 'unavailable',
            desktop: false,
            lockScreen: false,
            perDisplay: false,
            placements: const {},
            limitation:
                _detectionError ??
                (_selectionMode == 'disabled'
                    ? 'driver_disabled'
                    : 'driver_unavailable'),
          );
    }
    final record = _record(manifest.id);
    if (!record.authorized) {
      return const WallpaperPlatformCapabilities(
        adapter: 'unavailable',
        desktop: false,
        lockScreen: false,
        perDisplay: false,
        placements: {},
        limitation: 'driver_changed_reauthorization_required',
      );
    }
    final actual = record.runtimeCapabilities ?? await _script!.capabilities();
    if (native == null) return actual;
    return WallpaperPlatformCapabilities(
      adapter: manifest.id,
      desktop: actual.desktop || native.desktop,
      lockScreen: actual.lockScreen || native.lockScreen,
      perDisplay: actual.desktop ? actual.perDisplay : native.perDisplay,
      placements: actual.desktop ? actual.placements : native.placements,
      limitation: actual.limitation,
    );
  }

  @override
  Future<List<DisplayDescriptor>> listDisplays() async {
    await initialize();
    if (_useNativeInProcess) {
      return await _nativePlatform?.listDisplays() ?? const [];
    }
    final manifest = _activeManifest;
    if (manifest != null &&
        manifest.commands.containsKey(PlatformDriverOperation.listDisplays)) {
      return _script!.listDisplays();
    }
    return await _fallbackNativePlatform?.listDisplays() ?? const [];
  }

  @override
  Future<Map<String, String>> currentDesktopWallpapers() async {
    await initialize();
    if (_useNativeInProcess) {
      return await _nativePlatform?.currentDesktopWallpapers() ?? const {};
    }
    final manifest = _activeManifest;
    if (manifest != null &&
        manifest.commands.containsKey(
          PlatformDriverOperation.currentDesktopWallpapers,
        )) {
      return _script!.currentDesktopWallpapers();
    }
    return await _fallbackNativePlatform?.currentDesktopWallpapers() ??
        const {};
  }

  @override
  Future<DesktopWallpaperSnapshot?> captureDesktopState() async {
    await initialize();
    if (_useNativeInProcess) {
      final native = _nativePlatform;
      return native is DesktopStatePlatform
          ? (native as DesktopStatePlatform).captureDesktopState()
          : null;
    }
    if (_activeManifest?.desktop == true) return _script!.captureDesktopState();
    final native = _fallbackNativePlatform;
    return native is DesktopStatePlatform
        ? (native as DesktopStatePlatform).captureDesktopState()
        : null;
  }

  @override
  Future<String> executionIdentity() async {
    await initialize();
    if (_useNativeInProcess) {
      final native = _nativePlatform;
      if (native is WallpaperExecutionIdentity) {
        return (native as WallpaperExecutionIdentity).executionIdentity();
      }
      return 'adapter:${(await capabilities()).adapter}';
    }
    if (_activeManifest != null) return _script!.executionIdentity();
    final native = _fallbackNativePlatform;
    if (native is WallpaperExecutionIdentity) {
      return (native as WallpaperExecutionIdentity).executionIdentity();
    }
    return 'adapter:${(await capabilities()).adapter}';
  }

  @override
  Future<void> restoreDesktopState(DesktopWallpaperSnapshot snapshot) async {
    await initialize();
    if (_useNativeInProcess) {
      final native = _nativePlatform;
      if (native is DesktopStatePlatform) {
        return (native as DesktopStatePlatform).restoreDesktopState(snapshot);
      }
      throw const PlatformDriverException(
        'The active adapter cannot restore native desktop state',
      );
    }
    if (_activeManifest?.desktop == true)
      return _script!.restoreDesktopState(snapshot);
    final native = _fallbackNativePlatform;
    if (native is DesktopStatePlatform)
      return (native as DesktopStatePlatform).restoreDesktopState(snapshot);
    throw const PlatformDriverException(
      'The active adapter cannot restore native desktop state',
    );
  }

  @override
  Future<String?> currentLockScreenWallpaper() async {
    await initialize();
    if (_useNativeInProcess) {
      return _nativePlatform?.currentLockScreenWallpaper();
    }
    final manifest = _activeManifest;
    if (manifest != null &&
        manifest.commands.containsKey(
          PlatformDriverOperation.currentLockScreenWallpaper,
        )) {
      return _script!.currentLockScreenWallpaper();
    }
    return _fallbackNativePlatform?.currentLockScreenWallpaper();
  }

  @override
  Future<void> setDesktop({
    required String imagePath,
    required WallpaperPlacement placement,
    String? displayId,
  }) async {
    await initialize();
    if (_useNativeInProcess) {
      return _nativePlatform!.setDesktop(
        imagePath: imagePath,
        placement: placement,
        displayId: displayId,
      );
    }
    final manifest = _activeManifest;
    if (manifest?.desktop == true) {
      return _script!.setDesktop(
        imagePath: imagePath,
        placement: placement,
        displayId: displayId,
      );
    }
    final fallback = _fallbackNativePlatform;
    if (fallback == null) {
      throw PlatformDriverException(
        _detectionError ??
            (_selectionMode == 'disabled'
                ? 'driver_disabled'
                : 'driver_unavailable'),
      );
    }
    return fallback.setDesktop(
      imagePath: imagePath,
      placement: placement,
      displayId: displayId,
    );
  }

  @override
  Future<void> setLockScreen({required String imagePath}) async {
    await initialize();
    if (_useNativeInProcess) {
      if (_nativePlatform != null) {
        return _nativePlatform.setLockScreen(imagePath: imagePath);
      }
      throw const PlatformDriverException('lock_screen_unavailable');
    }
    final manifest = _activeManifest;
    if (manifest?.lockScreen == true) {
      return _script!.setLockScreen(imagePath: imagePath);
    }
    final fallback = _fallbackNativePlatform;
    if (fallback == null) {
      throw const PlatformDriverException('lock_screen_unavailable');
    }
    return fallback.setLockScreen(imagePath: imagePath);
  }

  Future<(String, String?)> _readSelection() async {
    final file = File(paths.platformDriverSelectionFile);
    final backup = File('${file.path}.bak');
    final primary = await _readSelectionCandidate(file);
    if (primary != null) return primary;
    final recovered = await _readSelectionCandidate(backup);
    if (recovered == null) return ('automatic', null);
    await _restoreSelectionFile(file, backup);
    return recovered;
  }

  Future<(String, String?)?> _readSelectionCandidate(File file) async {
    if (!await file.exists()) return null;
    try {
      final value = jsonDecode(await file.readAsString());
      if (value is! Map ||
          (value['schemaVersion'] != 1 && value['schemaVersion'] != 2))
        return null;
      final id = value['activeDriverId'];
      if (id != null && (id is! String || id.isEmpty)) return null;
      final mode = value['schemaVersion'] == 1
          ? (id == null ? 'automatic' : 'manual')
          : value['mode'];
      if (!const ['automatic', 'manual', 'disabled'].contains(mode) ||
          (mode == 'manual' && id == null))
        return null;
      return (mode as String, id as String?);
    } on Object {
      return null;
    }
  }

  Future<void> _writeSelection(String? id, {String? mode}) async {
    await paths.ensureLayout();
    final file = File(paths.platformDriverSelectionFile);
    final temporary = File('${file.path}.tmp');
    final backup = File('${file.path}.bak');
    await temporary.writeAsString(
      jsonEncode({
        'schemaVersion': 2,
        'mode': mode ?? (id == null ? 'automatic' : 'manual'),
        'activeDriverId': id,
      }),
      flush: true,
    );
    await _commitSelectionFile(file, temporary, backup);
  }
}

Future<void> _commitSelectionFile(
  File target,
  File temporary,
  File backup,
) async {
  if (await backup.exists()) await backup.delete();
  var movedTarget = false;
  try {
    if (await target.exists()) {
      await target.rename(backup.path);
      movedTarget = true;
    }
    await temporary.rename(target.path);
    if (await backup.exists()) await backup.delete();
  } on Object {
    if (await target.exists()) await target.delete();
    if (movedTarget && await backup.exists()) {
      await backup.rename(target.path);
    }
    rethrow;
  } finally {
    if (await temporary.exists()) await temporary.delete();
  }
}

Future<void> _restoreSelectionFile(File target, File backup) async {
  if (!await backup.exists()) return;
  final temporary = File('${target.path}.recovering');
  await backup.copy(temporary.path);
  if (await target.exists()) await target.delete();
  await temporary.rename(target.path);
}

Future<void> _copyDriverPackage(Directory source, Directory target) async {
  final sourceRoot = source.absolute.path;
  final prefix = sourceRoot.endsWith(Platform.pathSeparator)
      ? sourceRoot
      : '$sourceRoot${Platform.pathSeparator}';
  var fileCount = 0;
  var totalBytes = 0;
  await for (final entity in source.list(recursive: true, followLinks: false)) {
    if (entity is Link) {
      throw const PlatformDriverException(
        'Driver packages cannot contain symbolic links',
      );
    }
    final absolute = entity.absolute.path;
    if (!absolute.startsWith(prefix)) {
      throw const PlatformDriverException(
        'Driver package file escapes its directory',
      );
    }
    final relative = absolute.substring(prefix.length);
    final destination = '${target.path}${Platform.pathSeparator}$relative';
    if (entity is Directory) {
      await Directory(destination).create(recursive: true);
      continue;
    }
    if (entity is! File) continue;
    fileCount++;
    totalBytes += await entity.length();
    if (fileCount > 512 || totalBytes > 64 * 1024 * 1024) {
      throw const PlatformDriverException(
        'Driver package exceeds the 512 file or 64 MB safety limit',
      );
    }
    await File(destination).parent.create(recursive: true);
    await entity.copy(destination);
  }
}

String _directoryName(String path) => path.split(RegExp(r'[/\\]')).last;
