import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';

import 'desktop_wallpaper_snapshot.dart';
import 'driver/manifest.dart';
import 'driver/process_runner.dart';
import 'driver/trust_store.dart';
import 'private_storage.dart';
import 'wallpaper_platform.dart';

export 'driver/manifest.dart';
export 'driver/trust_store.dart';

class ScriptWallpaperPlatform
    implements
        WallpaperPlatform,
        DesktopStatePlatform,
        WallpaperExecutionIdentity {
  ScriptWallpaperPlatform({
    required this.manifest,
    required this.trustStore,
    this.configurationFile,
  }) : _runner = PlatformDriverProcessRunner(
         manifest: manifest,
         paths: trustStore.paths,
         configurationFile: configurationFile,
       );

  final PlatformDriverManifest manifest;
  final PlatformDriverTrustStore trustStore;
  final File? configurationFile;
  final PlatformDriverProcessRunner _runner;

  @override
  Future<String> executionIdentity() async {
    await _authorize();
    final identity = '${manifest.id}:${await manifest.fingerprint()}';
    final configuration = manifest.configuration;
    if (configuration == null) return identity;
    final file =
        configurationFile ??
        File(
          '${trustStore.paths.driverData}${Platform.pathSeparator}${manifest.id}${Platform.pathSeparator}${configuration.file}',
        );
    final type = await FileSystemEntity.type(file.path, followLinks: false);
    if (type == FileSystemEntityType.notFound) return '$identity:config:absent';
    if (type != FileSystemEntityType.file || await file.length() > 64 * 1024) {
      throw const PlatformDriverException('Invalid driver configuration file');
    }
    return '$identity:config:${sha256.convert(await file.readAsBytes())}';
  }

  @override
  Future<DesktopWallpaperSnapshot?> captureDesktopState() async {
    final identity = await executionIdentity();
    if (!manifest.commands.containsKey(
      PlatformDriverOperation.currentDesktopState,
    )) {
      return null;
    }
    final value = jsonDecode(
      await _runner.run(PlatformDriverOperation.currentDesktopState, const {}),
    );
    if (value is! Map<String, Object?>) {
      throw const PlatformDriverException('Invalid native desktop snapshot');
    }
    if (value['restoration'] == 'image_only') return null;
    if (await executionIdentity() != identity) {
      throw const PlatformDriverException(
        'Driver configuration changed while capturing desktop state',
      );
    }
    return DesktopWallpaperSnapshot.native(value, driverIdentity: identity);
  }

  @override
  Future<void> restoreDesktopState(DesktopWallpaperSnapshot snapshot) async {
    await _authorize();
    if (!snapshot.exact ||
        snapshot.driverIdentity != await executionIdentity()) {
      throw const PlatformDriverException(
        'Desktop snapshot belongs to another driver or version',
      );
    }
    await trustStore.paths.ensureLayout();
    final directory = await Directory(trustStore.paths.temporary)
        .createTemp('desktop-snapshot-');
    try {
      final file = File('${directory.path}${Platform.pathSeparator}state.json');
      await writePrivateText(file.path, jsonEncode(snapshot.toNativeJson()));
      await _runner.run(PlatformDriverOperation.restoreDesktopState, {
        'snapshot': file.path,
      });
    } finally {
      await directory.delete(recursive: true);
    }
  }

  Future<void> _authorize() async {
    if (!manifest.supportsCurrentPlatform) {
      throw PlatformDriverException(
        'Driver does not support ${Platform.operatingSystem}',
      );
    }
    if (!await trustStore.isAuthorized(manifest)) {
      throw PlatformDriverAuthorizationRequired(
        manifest.id,
        await manifest.fingerprint(),
      );
    }
  }

  @override
  Future<WallpaperPlatformCapabilities> capabilities() async {
    await _authorize();
    if (manifest.apiVersion >= 2) {
      final result = WallpaperPlatformCapabilities.fromMap(
        jsonDecode(await _runner.run(PlatformDriverOperation.probe, const {}))
            as Map<String, Object?>,
      );
      if ((result.desktop && !manifest.desktop) ||
          (result.lockScreen && !manifest.lockScreen) ||
          (result.perDisplay && (!manifest.perDisplay || !result.desktop)) ||
          !manifest.placements.containsAll(result.placements)) {
        throw const PlatformDriverException(
          'Probe exceeds declared driver capabilities',
        );
      }
      return result;
    }
    return WallpaperPlatformCapabilities(
      adapter: manifest.id,
      desktop: manifest.desktop,
      lockScreen: manifest.lockScreen,
      perDisplay: manifest.perDisplay,
      placements: manifest.placements,
    );
  }

  @override
  Future<List<DisplayDescriptor>> listDisplays() async {
    await _authorize();
    final output = await _runner.run(
      PlatformDriverOperation.listDisplays,
      const {},
    );
    final values = jsonDecode(output) as List<Object?>;
    return values
        .whereType<Map<String, Object?>>()
        .map(DisplayDescriptor.fromMap)
        .toList(growable: false);
  }

  @override
  Future<Map<String, String>> currentDesktopWallpapers() async {
    await _authorize();
    if (!manifest.commands.containsKey(
      PlatformDriverOperation.currentDesktopWallpapers,
    )) {
      return {};
    }
    final output = await _runner.run(
      PlatformDriverOperation.currentDesktopWallpapers,
      const {},
    );
    final value = jsonDecode(output) as Map<String, Object?>;
    return value.map((key, value) => MapEntry(key, value as String));
  }

  @override
  Future<String?> currentLockScreenWallpaper() async {
    await _authorize();
    if (!manifest.commands.containsKey(
      PlatformDriverOperation.currentLockScreenWallpaper,
    )) {
      return null;
    }
    final output = await _runner.run(
      PlatformDriverOperation.currentLockScreenWallpaper,
      const {},
    );
    final value = output.trim();
    if (manifest.apiVersion >= 2) {
      final decoded = jsonDecode(value);
      if (decoded != null && decoded is! String) {
        throw const PlatformDriverException(
          'Lock-screen result must be a JSON string or null',
        );
      }
      return decoded as String?;
    }
    return value.isEmpty ? null : value;
  }

  @override
  Future<void> setDesktop({
    required String imagePath,
    required WallpaperPlacement placement,
    String? displayId,
  }) async {
    await _authorize();
    final actual = await capabilities();
    if (!actual.desktop) {
      throw const PlatformDriverException(
        'Driver does not provide desktop wallpaper control',
      );
    }
    if (!actual.placements.contains(placement)) {
      throw PlatformDriverException(
        'Driver does not support placement: ${placement.wireName}',
      );
    }
    if (displayId != null && displayId.isNotEmpty && !actual.perDisplay) {
      throw const PlatformDriverException(
        'Driver does not support per-display wallpaper control',
      );
    }
    await _runner.run(PlatformDriverOperation.setDesktop, {
      'image': File(imagePath).absolute.path,
      'placement': placement.wireName,
      'display': displayId ?? '',
    });
  }

  @override
  Future<void> setLockScreen({required String imagePath}) async {
    await _authorize();
    if (!(await capabilities()).lockScreen) {
      throw const PlatformDriverException(
        'Driver does not provide lock-screen wallpaper control',
      );
    }
    await _runner.run(PlatformDriverOperation.setLockScreen, {
      'image': File(imagePath).absolute.path,
    });
  }
}
