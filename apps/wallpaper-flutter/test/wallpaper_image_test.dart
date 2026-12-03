import 'dart:async';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:still_desktop/widgets/wallpaper_image.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('overwriting a watched path decodes new content instead of its cached image', () async {
    final directory = Directory.systemTemp.createTempSync('still-image-cache-');
    addTearDown(() {
      PaintingBinding.instance.imageCache.clear();
      directory.deleteSync(recursive: true);
    });
    final first = File('test/fixtures/images/alpine-stillness.png');
    final second = File('test/fixtures/images/concrete-winter.png');
    final watched = first.copySync('${directory.path}/watched.png');
    final original = await _pixels(
      ResizeImage.resizeIfNeeded(
        64,
        null,
        ContentFileImage(watched, 'original-content'),
      ),
    );
    second.copySync(watched.path);
    final updated = await _pixels(
      ResizeImage.resizeIfNeeded(
        64,
        null,
        ContentFileImage(watched, 'replacement-content'),
      ),
    );
    final expected = await _pixels(
      ResizeImage.resizeIfNeeded(64, null, FileImage(second)),
    );
    expect(updated, orderedEquals(expected));
    expect(updated, isNot(orderedEquals(original)));
  });

  testWidgets(
    'WallpaperImage paints placeholder color and falls back on missing thumbnail',
    (tester) async {
      final directory = Directory.systemTemp.createTempSync(
        'still-image-fallback-',
      );
      addTearDown(() {
        PaintingBinding.instance.imageCache.clear();
        if (directory.existsSync()) directory.deleteSync(recursive: true);
      });
      final original = File('test/fixtures/images/alpine-stillness.png');
      final brokenThumb = File('${directory.path}/missing-thumb.jpg');
      const placeholder = Color(0xFF1E242B);

      await tester.pumpWidget(
        MaterialApp(
          home: SizedBox.square(
            dimension: 120,
            child: WallpaperImage(
              path: brokenThumb.path,
              fallbackPath: original.path,
              cacheWidth: 120,
              placeholderColor: placeholder,
              fit: BoxFit.cover,
            ),
          ),
        ),
      );

      expect(
        find.byWidgetPredicate(
          (widget) => widget is ColoredBox && widget.color == placeholder,
        ),
        findsWidgets,
      );
      await tester.pumpAndSettle();
      expect(find.byIcon(Icons.broken_image_outlined), findsNothing);
      expect(find.byType(Image), findsWidgets);
    },
  );
}

Future<Uint8List> _pixels(ImageProvider provider) async {
  final completer = Completer<ui.Image>();
  final stream = provider.resolve(ImageConfiguration.empty);
  final listener = ImageStreamListener(
    (info, _) {
      if (!completer.isCompleted) completer.complete(info.image.clone());
    },
    onError: (Object error, StackTrace? stack) {
      if (!completer.isCompleted) completer.completeError(error, stack);
    },
  );
  stream.addListener(listener);
  ui.Image? image;
  try {
    image = await completer.future.timeout(const Duration(seconds: 10));
    final bytes = await image.toByteData();
    return bytes!.buffer.asUint8List();
  } finally {
    image?.dispose();
    stream.removeListener(listener);
  }
}
