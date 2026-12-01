import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:still_desktop/platform/portable_paths.dart';
import 'package:still_desktop/services/core_cache_service.dart';

void main() {
  late Directory root;
  late PortablePaths paths;
  late PortableCoreCacheStore cache;

  setUp(() async {
    root = Directory.systemTemp.createTempSync('still-core-cache-');
    paths = PortablePaths.discover(root: root.path);
    cache = PortableCoreCacheStore(paths: paths);
    await paths.ensureLayout();
  });

  tearDown(() {
    if (root.existsSync()) root.deleteSync(recursive: true);
  });

  test('reports usage and evicts oldest core-owned files first', () async {
    final oldest = File(
      '${paths.thumbnails}${Platform.pathSeparator}oldest.bin',
    )..writeAsBytesSync([1, 2, 3, 4]);
    final middle = File(
      '${paths.thumbnails}${Platform.pathSeparator}middle.bin',
    )..writeAsBytesSync([5, 6, 7, 8]);
    final newest = File(
      '${paths.thumbnails}${Platform.pathSeparator}newest.bin',
    )..writeAsBytesSync([9, 10, 11, 12]);
    oldest.setLastModifiedSync(DateTime.utc(2026, 1, 1));
    middle.setLastModifiedSync(DateTime.utc(2026, 1, 2));
    newest.setLastModifiedSync(DateTime.utc(2026, 1, 3));

    expect((await cache.inspect()).bytes, 12);
    final result = await cache.enforceLimit(8);

    expect(result.usage.bytes, 8);
    expect(result.usage.fileCount, 2);
    expect(result.removedPaths, {oldest.path});
    expect(oldest.existsSync(), isFalse);
    expect(middle.existsSync(), isTrue);
    expect(newest.existsSync(), isTrue);
  });

  test('clear reports locked or otherwise remaining files honestly', () async {
    final first = File('${paths.thumbnails}${Platform.pathSeparator}first.bin')
      ..writeAsBytesSync([1, 2]);
    final second = File(
      '${paths.thumbnails}${Platform.pathSeparator}second.bin',
    )..writeAsBytesSync([3, 4, 5]);

    final result = await cache.clear();

    expect(result.usage.bytes, 0);
    expect(result.usage.fileCount, 0);
    expect(result.removedPaths, {first.path, second.path});
  });

  test('preview cache can be cleared without removing an in-progress render or desktop image', () async {
    final preview = File(
      '${paths.thumbnails}${Platform.pathSeparator}image-preview-complete.png',
    )..writeAsBytesSync([1, 2, 3]);
    final pending = File(
      '${paths.thumbnails}${Platform.pathSeparator}.render.tmp',
    )..writeAsBytesSync([4, 5]);
    final desktop = File(
      '${paths.library}${Platform.pathSeparator}processed${Platform.pathSeparator}desktop.png',
    );
    await desktop.parent.create(recursive: true);
    await desktop.writeAsBytes([6, 7]);
    expect((await cache.inspect()).bytes, 3);
    final result = await cache.clear();
    expect(result.removedPaths, {preview.path});
    expect(await pending.readAsBytes(), [4, 5]);
    expect(await desktop.readAsBytes(), [6, 7]);
    expect(result.usage.bytes, 0);
  });
}
