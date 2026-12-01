/// Binds a prepared operation to the authorized executable and its settings.
abstract interface class WallpaperExecutionIdentity {
  Future<String> executionIdentity();
}

enum WallpaperPlacement {
  fill,
  fit,
  stretch,
  center,
  tile;

  String get wireName => name;
}

class DisplayDescriptor {
  const DisplayDescriptor({
    required this.id,
    required this.name,
    required this.width,
    required this.height,
    required this.scale,
    required this.isPrimary,
    this.legacyIds = const [],
  });

  factory DisplayDescriptor.fromMap(Map<Object?, Object?> value) {
    return DisplayDescriptor(
      id: value['id']! as String,
      name: value['name']! as String,
      width: value['width'] as int?,
      height: value['height'] as int?,
      scale: (value['scale'] as num?)?.toDouble() ?? 1,
      isPrimary: value['isPrimary'] as bool? ?? false,
      legacyIds: (value['legacyIds'] as List<Object?>? ?? const [])
          .cast<String>(),
    );
  }

  final String id;
  final String name;
  final int? width;
  final int? height;
  final double scale;
  final bool isPrimary;
  final List<String> legacyIds;
}

class WallpaperPlatformCapabilities {
  const WallpaperPlatformCapabilities({
    required this.adapter,
    required this.desktop,
    required this.lockScreen,
    required this.perDisplay,
    required this.placements,
    this.limitation,
  });

  factory WallpaperPlatformCapabilities.fromMap(Map<Object?, Object?> value) {
    return WallpaperPlatformCapabilities(
      adapter: value['adapter']! as String,
      desktop: value['desktop'] as bool? ?? false,
      lockScreen: value['lockScreen'] as bool? ?? false,
      perDisplay: value['perDisplay'] as bool? ?? false,
      placements: (value['placements'] as List<Object?>? ?? const [])
          .whereType<String>()
          .map(WallpaperPlacement.values.byName)
          .toSet(),
      limitation: value['limitation'] as String?,
    );
  }

  final String adapter;
  final bool desktop;
  final bool lockScreen;
  final bool perDisplay;
  final Set<WallpaperPlacement> placements;
  final String? limitation;
}

abstract interface class WallpaperPlatform {
  Future<WallpaperPlatformCapabilities> capabilities();
  Future<List<DisplayDescriptor>> listDisplays();
  Future<Map<String, String>> currentDesktopWallpapers();
  Future<String?> currentLockScreenWallpaper();
  Future<void> setDesktop({
    required String imagePath,
    required WallpaperPlacement placement,
    String? displayId,
  });
  Future<void> setLockScreen({required String imagePath});
}
