import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:still_desktop/application/bootstrap.dart';

void main() {
  test('resolveExternalImportImages accepts dropped image files, skips directories and unsupported files, and deduplicates', () {
    final temp = Directory.systemTemp.createTempSync('still_drop_import_');
    addTearDown(() => temp.deleteSync(recursive: true));

    final jpg = File('${temp.path}${Platform.pathSeparator}photo.JPG')
      ..writeAsBytesSync(const [1, 2, 3]);
    final png = File('${temp.path}${Platform.pathSeparator}-leading-dash.png')
      ..writeAsBytesSync(const [4, 5, 6]);
    final webp = File('${temp.path}${Platform.pathSeparator}cover.webp')
      ..writeAsBytesSync(const [7, 8, 9]);
    final txt = File('${temp.path}${Platform.pathSeparator}notes.txt')
      ..writeAsStringSync('ignore');
    final fakeImgDir = Directory(
      '${temp.path}${Platform.pathSeparator}folder.png',
    )..createSync();

    final resolved = resolveExternalImportImages([
      '--',
      jpg.path,
      png.path,
      jpg.path,
      webp.path,
      txt.path,
      fakeImgDir.path,
      '${temp.path}${Platform.pathSeparator}missing.png',
    ]);

    expect(resolved, [
      jpg.absolute.path,
      png.absolute.path,
      webp.absolute.path,
    ]);
  });
}
