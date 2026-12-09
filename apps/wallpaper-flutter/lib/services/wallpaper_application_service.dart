import 'dart:io';

import 'package:flutter/services.dart';

import '../models/image_processor.dart';
import '../models/wallpaper_asset.dart';
import '../platform/desktop_wallpaper_snapshot.dart';
import '../platform/platform_driver_manager.dart';
import '../platform/portable_paths.dart';
import '../platform/wallpaper_platform.dart';
import 'image_processing_service.dart';
import 'wallpaper_execution_queue.dart';

class WallpaperApplicationService {
  WallpaperApplicationService({
    PortablePaths? paths,
    WallpaperPlatform? platform,
  }) {
    this.paths = paths ?? PortablePaths.discover();
    this.platform = platform ?? PlatformDriverManager(paths: this.paths);
  }

  late final PortablePaths paths;
  late final WallpaperPlatform platform;
  ImageProcessingService? imageProcessing;
  Future<String?> Function(String assetId)? ensureOriginal;

  PlatformDriverManager? get driverManager => platform is PlatformDriverManager
      ? platform as PlatformDriverManager
      : null;

  Future<void> initializePlatformAdapters() async {
    await driverManager?.initialize();
  }

  Future<WallpaperPlatformCapabilities> capabilities() =>
      platform.capabilities();

  Future<List<DisplayDescriptor>> listDisplays() => platform.listDisplays();

  Future<Map<String, String>> currentDesktopWallpapers() =>
      platform.currentDesktopWallpapers();

  Future<String> executionIdentity() async {
    final adapter = platform;
    if (adapter is WallpaperExecutionIdentity) {
      return (adapter as WallpaperExecutionIdentity).executionIdentity();
    }
    return 'adapter:${(await capabilities()).adapter}';
  }

  Future<DesktopWallpaperSnapshot> captureDesktopState() async {
    final adapter = platform;
    if (adapter is DesktopStatePlatform) {
      final snapshot = await (adapter as DesktopStatePlatform)
          .captureDesktopState();
      if (snapshot != null && snapshot.exact) return snapshot;
    }
    return DesktopWallpaperSnapshot.images(await currentDesktopWallpapers());
  }

  Future<void> restoreDesktopState(DesktopWallpaperSnapshot snapshot) {
    final adapter = platform;
    if (snapshot.exact && adapter is DesktopStatePlatform) {
      return (adapter as DesktopStatePlatform).restoreDesktopState(snapshot);
    }
    throw StateError('The active adapter cannot restore native desktop state');
  }

  Future<String?> currentLockScreenWallpaper() =>
      platform.currentLockScreenWallpaper();

  Future<String> setDesktop({
    required WallpaperAsset asset,
    required WallpaperPlacement placement,
    String? displayId,
    ImageProcessingChoice? processingChoice,
    WallpaperExecutionLease? execution,
    bool useImageProcessing = true,
  }) async {
    execution?.checkpoint();
    final image = await materializeOriginal(asset);
    execution?.checkpoint();
    await applyDesktopPath(
      imagePath: image,
      placement: placement,
      displayId: displayId,
      processingChoice: processingChoice,
      execution: execution,
      useImageProcessing: useImageProcessing,
    );
    return image;
  }

  Future<Map<String?, String>> applyDesktopPath({
    required String imagePath,
    required WallpaperPlacement placement,
    String? displayId,
    ImageProcessingChoice? processingChoice,
    WallpaperExecutionLease? execution,
    bool useImageProcessing = true,
    void Function(String? displayId)? onNativeMutation,
    WallpaperPlatform? targetPlatform,
  }) async {
    final plan = await prepareDesktopPath(
      imagePath: imagePath,
      placement: placement,
      displayId: displayId,
      processingChoice: processingChoice,
      execution: execution,
      useImageProcessing: useImageProcessing,
      targetPlatform: targetPlatform,
    );
    return applyDesktopPlan(
      plan,
      execution: execution,
      onNativeMutation: onNativeMutation,
    );
  }

  /// Resolve and render every target before any native mutation. This boundary
  /// lets the execution coordinator persist the exact intended files first.
  Future<DesktopApplicationPlan> prepareDesktopPath({
    required String imagePath,
    required WallpaperPlacement placement,
    String? displayId,
    ImageProcessingChoice? processingChoice,
    WallpaperExecutionLease? execution,
    bool useImageProcessing = true,
    WallpaperPlatform? targetPlatform,
  }) async {
    execution?.checkpoint();
    final adapter = targetPlatform ?? platform;
    final identity = adapter is WallpaperExecutionIdentity
        ? await (adapter as WallpaperExecutionIdentity).executionIdentity()
        : 'adapter:${(await adapter.capabilities()).adapter}';
    final processor = imageProcessing;
    if (!useImageProcessing || processor == null || processor.options.isEmpty) {
      return DesktopApplicationPlan._(adapter, [
        DesktopApplicationTarget(
          imagePath: imagePath,
          placement: placement,
          displayId: displayId,
        ),
      ], identity);
    }
    final displays = await adapter.listDisplays();
    final capabilities = await adapter.capabilities();
    execution?.checkpoint();
    if (displays.isEmpty) throw StateError('No screen is available');
    if (displays.any((d) => d.id.isEmpty) ||
        displays.map((d) => d.id).toSet().length != displays.length) {
      throw StateError('Invalid or duplicate display identity');
    }
    if (displayId != null &&
        !displays.any((display) => display.id == displayId)) {
      throw StateError('The target screen is no longer available');
    }
    final targets = displayId == null && capabilities.perDisplay
        ? displays
        : [
            displays.where((display) => display.id == displayId).firstOrNull ??
                displays.where((display) => display.isPrimary).firstOrNull ??
                displays.first,
          ];
    final rendered = <DesktopApplicationTarget>[];
    for (final display in targets) {
      execution?.checkpoint();
      final image =
          await processor.render(
            imagePath,
            display,
            choice: processingChoice,
          ) ??
          imagePath;
      execution?.checkpoint();
      rendered.add(
        DesktopApplicationTarget(
          imagePath: image,
          placement: WallpaperPlacement.fill,
          displayId: capabilities.perDisplay ? display.id : null,
        ),
      );
    }
    return DesktopApplicationPlan._(adapter, rendered, identity);
  }

  Future<Map<String?, String>> applyDesktopPlan(
    DesktopApplicationPlan plan, {
    WallpaperExecutionLease? execution,
    void Function(String? displayId)? onNativeMutation,
  }) async {
    for (final target in plan.targets) {
      execution?.beginNativeMutation();
      onNativeMutation?.call(target.displayId);
      await plan._adapter.setDesktop(
        imagePath: target.imagePath,
        placement: target.placement,
        displayId: target.displayId,
      );
      execution?.checkpoint();
    }
    return {
      for (final target in plan.targets) target.displayId: target.imagePath,
    };
  }

  Future<String> setLockScreen(
    WallpaperAsset asset, {
    ImageProcessingChoice? processingChoice,
    WallpaperExecutionLease? execution,
  }) async {
    final image = await prepareLockScreen(
      asset,
      processingChoice: processingChoice,
      execution: execution,
    );
    execution?.beginNativeMutation();
    await restoreLockScreen(image);
    execution?.checkpoint();
    return image;
  }

  Future<String> prepareLockScreen(
    WallpaperAsset asset, {
    ImageProcessingChoice? processingChoice,
    WallpaperExecutionLease? execution,
  }) async {
    execution?.checkpoint();
    var image = await materializeOriginal(asset);
    execution?.checkpoint();
    if (imageProcessing?.options.isNotEmpty ?? false) {
      final displays = await platform.listDisplays();
      final display =
          displays.where((display) => display.isPrimary).firstOrNull ??
          displays.firstOrNull;
      if (display != null)
        image =
            await imageProcessing!.render(
              image,
              display,
              choice: processingChoice,
            ) ??
            image;
    }
    execution?.checkpoint();
    return image;
  }

  Future<void> restoreDesktop({
    required String imagePath,
    required WallpaperPlacement placement,
    String? displayId,
  }) {
    return platform.setDesktop(
      imagePath: imagePath,
      placement: placement,
      displayId: displayId,
    );
  }

  Future<void> restoreLockScreen(String imagePath) {
    return platform.setLockScreen(imagePath: imagePath);
  }

  Future<String> materializeOriginal(WallpaperAsset asset) async {
    if (ensureOriginal != null) {
      try {
        final upgradedPath = await ensureOriginal!(asset.id);
        if (upgradedPath != null && upgradedPath.isNotEmpty) {
          final upgraded = File(upgradedPath);
          if (upgraded.isAbsolute && await upgraded.exists()) {
            return await upgraded.resolveSymbolicLinks();
          }
        }
      } catch (_) {}
    }
    return materialize(asset);
  }

  Future<String> materializeOriginalPath({
    required String? assetId,
    required String fallbackPath,
  }) async {
    if (assetId != null && ensureOriginal != null) {
      try {
        final upgradedPath = await ensureOriginal!(assetId);
        if (upgradedPath != null && upgradedPath.isNotEmpty) {
          final upgraded = File(upgradedPath);
          if (upgraded.isAbsolute && await upgraded.exists()) {
            return await upgraded.resolveSymbolicLinks();
          }
        }
      } catch (_) {}
    }
    return fallbackPath;
  }

  Future<String> materialize(WallpaperAsset asset) async {
    final direct = File(asset.assetPath);
    if (direct.isAbsolute && await direct.exists()) {
      return direct.resolveSymbolicLinks();
    }

    await paths.ensureLayout();
    final managed = Directory(
      '${paths.library}${Platform.pathSeparator}managed',
    );
    await managed.create(recursive: true);
    final extension = _safeExtension(asset.assetPath);
    final safeId = asset.id.replaceAll(RegExp('[^a-zA-Z0-9._-]'), '_');
    final target = File(
      '${managed.path}${Platform.pathSeparator}$safeId$extension',
    );
    if (await target.exists() && await target.length() > 0) {
      return target.resolveSymbolicLinks();
    }
    final data = await rootBundle.load(asset.assetPath);
    final bytes = data.buffer.asUint8List(
      data.offsetInBytes,
      data.lengthInBytes,
    );
    await _writeAtomically(target, bytes);
    return target.resolveSymbolicLinks();
  }

  Future<void> _writeAtomically(File target, Uint8List bytes) async {
    final unique = '${DateTime.now().microsecondsSinceEpoch}';
    final temporary = File('${target.path}.tmp.$pid.$unique');
    try {
      await temporary.writeAsBytes(bytes, flush: true);
      await temporary.rename(target.path);
    } on FileSystemException {
      if (await target.exists()) {
        final backup = File('${target.path}.bak.$pid.$unique');
        var movedOriginal = false;
        try {
          await target.rename(backup.path);
          movedOriginal = true;
          await temporary.rename(target.path);
          if (await backup.exists()) await backup.delete();
          return;
        } catch (_) {
          if (movedOriginal &&
              !await target.exists() &&
              await backup.exists()) {
            try {
              await backup.rename(target.path);
            } catch (_) {}
          }
          rethrow;
        }
      }
      rethrow;
    } finally {
      if (await temporary.exists()) {
        try {
          await temporary.delete();
        } catch (_) {}
      }
    }
  }

  String _safeExtension(String path) {
    final name = path.split(RegExp(r'[/\\]')).last;
    final index = name.lastIndexOf('.');
    if (index < 0) return '.png';
    final extension = name.substring(index).toLowerCase();
    return const {'.jpg', '.jpeg', '.png', '.webp'}.contains(extension)
        ? extension
        : '.png';
  }
}

/// An immutable plan cannot render more files after the journal is prepared.
final class DesktopApplicationPlan {
  DesktopApplicationPlan._(
    this._adapter,
    List<DesktopApplicationTarget> targets,
    this.identity,
  ) : targets = List.unmodifiable(targets);
  final WallpaperPlatform _adapter;
  final List<DesktopApplicationTarget> targets;
  final String identity;

  Future<String> executionIdentity() async {
    final adapter = _adapter;
    if (adapter is WallpaperExecutionIdentity) {
      return (adapter as WallpaperExecutionIdentity).executionIdentity();
    }
    return 'adapter:${(await adapter.capabilities()).adapter}';
  }
}

final class DesktopApplicationTarget {
  const DesktopApplicationTarget({
    required this.imagePath,
    required this.placement,
    this.displayId,
  });
  final String imagePath;
  final WallpaperPlacement placement;
  final String? displayId;
}
