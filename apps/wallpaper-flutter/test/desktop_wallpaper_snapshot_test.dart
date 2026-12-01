import 'package:flutter_test/flutter_test.dart';
import 'package:still_desktop/platform/desktop_wallpaper_snapshot.dart';

Map<String, Object?> state({bool global = false}) => {
  'schemaVersion': 1,
  'adapter': 'test',
  'restoration': 'exact',
  'scope': global ? 'all' : 'per_display',
  'sharedOptions': global ? {'position': 2} : <String, Object?>{},
  'displays': [
    for (final id in ['A', 'B'])
      {
        'id': id,
        'imagePath': '/$id.png',
        'options': {'clipping': false},
      },
  ],
};

void main() {
  test('native mementos own immutable data and bind the exact driver', () {
    final raw = state();
    final snapshot = DesktopWallpaperSnapshot.native(
      raw,
      driverIdentity: 'driver:hash',
    );
    (raw['displays'] as List).clear();
    final exported = snapshot.toNativeJson();
    (exported['displays'] as List).clear();
    expect(snapshot.images.keys, ['A', 'B']);
    expect(
      snapshot.matches(
        DesktopWallpaperSnapshot.native(
          state(),
          driverIdentity: 'driver:other',
        ),
      ),
      isFalse,
    );
  });

  test('scoped appearance preserves unrelated screens and global state keeps its full scope', () {
    final snapshot = DesktopWallpaperSnapshot.native(
      state(),
      driverIdentity: 'driver:hash',
    );
    expect(snapshot.forTargets(['B']).images, {'B': '/B.png'});
    expect(snapshot.forTargets(['B']).covers(['A']), isFalse);
    final global = DesktopWallpaperSnapshot.native(
      state(global: true),
      driverIdentity: 'driver:hash',
    );
    expect(global.forTargets(['B']).images.keys, ['A', 'B']);
    final reordered = state(global: true);
    reordered['displays'] = (reordered['displays'] as List).reversed.toList();
    expect(
      global.matches(
        DesktopWallpaperSnapshot.native(
          reordered,
          driverIdentity: 'driver:hash',
        ),
      ),
      isTrue,
    );
    (reordered['sharedOptions'] as Map)['position'] = 4;
    expect(
      global.matches(
        DesktopWallpaperSnapshot.native(
          reordered,
          driverIdentity: 'driver:hash',
        ),
      ),
      isFalse,
    );
  });

  test(
    'legacy image-only snapshots and malformed native documents are explicit',
    () {
      final legacy = DesktopWallpaperSnapshot.images({'all': '/image.png'});
      expect(legacy.exact, isFalse);
      expect(legacy.forTargets(['B']).images, {'B': '/image.png'});
      expect(legacy.covers(['A', 'B']), isTrue);
      final duplicate = state();
      (duplicate['displays'] as List).add(
        (duplicate['displays'] as List).first,
      );
      expect(
        () => DesktopWallpaperSnapshot.native(
          duplicate,
          driverIdentity: 'driver:hash',
        ),
        throwsFormatException,
      );
    },
  );
}
