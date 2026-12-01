import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:still_desktop/platform/launch_options.dart';

void main() {
  test('relative images resolve at the sender while URI and flag semantics stay intact', () {
    final base = Directory.systemTemp.absolute.path;
    final parsed = LaunchOptions.parse([
      '--portable-root=some-root',
      '--',
      'photo.png',
      '--portable-root=literal.png',
      'https://example.com/image.png',
      '--future-flag',
    ]);
    final content = parsed.resolveContentArguments(workingDirectory: base);
    expect(content, [
      File('$base${Platform.pathSeparator}photo.png').absolute.path,
      File('$base${Platform.pathSeparator}--portable-root=literal.png')
          .absolute
          .path,
      'https://example.com/image.png',
      '--future-flag',
    ]);
    final forwarded = LaunchOptions.parse(['--', ...content]);
    expect(forwarded.dataRoot, isNull);
    expect(forwarded.background, isFalse);
    expect(forwarded.contentArguments, content);
  });
  test('root and background options are separated from image arguments', () {
    final options = LaunchOptions.parse([
      '--background',
      '--portable-root',
      '/a folder/data.jpg',
      '/pictures/wallpaper.png',
    ]);
    expect(options.dataRoot, '/a folder/data.jpg');
    expect(options.background, isTrue);
    expect(options.contentArguments, ['/pictures/wallpaper.png']);
    expect(
      LaunchOptions.parse(['--portable-root=/other', '/image.jpg']).dataRoot,
      '/other',
    );
  });
  test('invalid or duplicate roots fail before importing any content', () {
    for (final arguments in [
      <String>['--portable-root'],
      ['--portable-root='],
      ['--portable-root', '--background'],
      ['--portable-root=a', '--portable-root=b'],
      ['--portable-root', 'a\u0000b'],
    ]) {
      expect(() => LaunchOptions.parse(arguments), throwsFormatException);
    }
  });
  test('an option terminator preserves following literal arguments', () {
    final options = LaunchOptions.parse(['--', '--portable-root=picture.png']);
    expect(options.dataRoot, isNull);
    expect(LaunchOptions.parse(['--', '--background']).background, isFalse);
    expect(options.contentArguments, ['--portable-root=picture.png']);
  });
}
