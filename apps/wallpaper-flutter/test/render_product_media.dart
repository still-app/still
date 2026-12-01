// Explicit media generation: flutter test test/render_product_media.dart
// Renders the production StillApp widget tree. Only service boundaries and
// sample library data are isolated; no alternate product UI is introduced.
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:still_desktop/models/persisted_app_data.dart';
import 'package:still_desktop/models/wallpaper_asset.dart';
import 'package:still_desktop/widgets/material_shell.dart';

import 'support/ui_test_app.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('render current English desktop product media', (tester) async {
    final root = Directory('../..').absolute;
    final output = Directory('${root.path}/.tools/product-media');
    await tester.runAsync(() async {
      await output.create(recursive: true);
      // The test engine normally uses Ahem. Load the same Windows font family
      // used by the production theme; fonts themselves are never distributed.
      for (final entry in {
        'Ahem': 'C:/Windows/Fonts/segoeui.ttf',
        'Roboto': 'C:/Windows/Fonts/segoeui.ttf',
        'Segoe UI': 'C:/Windows/Fonts/segoeui.ttf',
        'Times New Roman': 'C:/Windows/Fonts/times.ttf',
        'MaterialIcons':
            '${root.path}/.tools/flutter/bin/cache/artifacts/material_fonts/materialicons-regular.otf',
      }.entries) {
        final loader = FontLoader(entry.key);
        loader.addFont(
          Future.value(
            ByteData.sublistView(await File(entry.value).readAsBytes()),
          ),
        );
        await loader.load();
      }
    });
    final metadata = jsonDecode(
      File('${root.path}/website/src/lib/artworks.json').readAsStringSync(),
    ) as List;
    final assets = <WallpaperAsset>[];
    for (final raw in metadata) {
      final item = raw as Map;
      final path = '${root.path}/website/public${item['image']}';
      final bytes = File(path).readAsBytesSync();
      final codec = await tester.runAsync(
        () => ui.instantiateImageCodec(bytes),
      );
      final frame = await tester.runAsync(() => codec!.getNextFrame());
      assets.add(
        WallpaperAsset(
          id: item['id'] as String,
          title: item['title'] as String,
          assetPath: path,
          thumbnailPath: path,
          sourceUri: item['source'] as String,
          source: WallpaperSource.local,
          sourceDetail: item['category'] as String,
          width: frame!.image.width,
          height: frame.image.height,
          fileSize: WallpaperAsset.formatFileSize(bytes.length),
          author: item['creator'] as String,
          license: item['license'] as String,
          description: item['alt'] as String,
          attributionText: '${item['creator']} · ${item['license']}',
          tileAspectRatio: frame.image.width / frame.image.height,
          palette: const [],
          favorite: ['water-lilies', 'forest', 'antibes'].contains(item['id']),
        ),
      );
      frame.image.dispose();
      codec!.dispose();
    }
    tester.view.devicePixelRatio = 2;
    tester.view.physicalSize = const Size(2560, 1664);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    final key = GlobalKey();
    await tester.pumpWidget(
      RepaintBoundary(
        key: key,
        child: testApp(
          initialWallpapers: assets,
          repository: MemoryAppStateRepository(
            settings: const PersistedAppSettings(locale: 'en'),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final state = tester
        .widget<MaterialStillShell>(find.byType(MaterialStillShell))
        .state;
    for (
      var i = 0;
      i < 150 && state.automationWorkspace.runtime.config == null;
      i++
    ) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump(const Duration(milliseconds: 40));
    }
    expect(state.automationWorkspace.runtime.config, isNotNull);
    debugPrint('Product media: application initialized');
    // Resolve real file images before taking a high-DPI render.
    await tester.runAsync(() async {
      for (final asset in assets) {
        await precacheImage(
          FileImage(File(asset.assetPath)),
          key.currentContext!,
        ).timeout(const Duration(seconds: 3));
      }
    });
    await tester.pumpAndSettle();
    final controlGeometry = <String, Object?>{};
    Future<void> save(String name) async {
      debugPrint('Product media: $name');
      for (var i = 0; i < 20; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 30)),
        );
        await tester.pump(const Duration(milliseconds: 40));
      }
      // Buttons with no explicit primary family use the native system font in
      // the real runner, but the test engine otherwise substitutes Ahem.
      for (final paragraph
          in tester.allRenderObjects.whereType<RenderParagraph>()) {
        final span = paragraph.text;
        if (span is TextSpan && span.style?.fontFamily == null) {
          paragraph.text = TextSpan(
            text: span.text,
            style: (span.style ?? const TextStyle()).copyWith(
              fontFamily: 'Segoe UI',
            ),
            children: span.children,
            recognizer: span.recognizer,
            semanticsLabel: span.semanticsLabel,
          );
        }
      }
      await tester.pump(const Duration(milliseconds: 400));
      expect(tester.takeException(), isNull);
      final controls = <Map<String, Object?>>[];
      for (final element in tester.allElements) {
        final widget = element.widget;
        if (widget.runtimeType.toString().startsWith('_')) continue;
        if (widget is! ButtonStyleButton &&
            widget is! IconButton &&
            widget is! ChoiceChip &&
            widget is! FilterChip)
          continue;
        final render = element.findRenderObject();
        if (render is! RenderBox || !render.hasSize || !render.attached)
          continue;
        final origin = render.localToGlobal(Offset.zero);
        final rect = origin & render.size;
        if (!rect.overlaps(const Rect.fromLTWH(0, 0, 1280, 832))) continue;
        controls.add({
          'type': widget.runtimeType.toString(),
          'key': widget.key?.toString(),
          'x': origin.dx,
          'y': origin.dy,
          'width': render.size.width,
          'height': render.size.height,
        });
      }
      controlGeometry[name] = controls;
      final image = await tester.runAsync(
        () => (key.currentContext!.findRenderObject()! as RenderRepaintBoundary)
            .toImage(pixelRatio: 2),
      );
      final png = await tester.runAsync(
        () => image!.toByteData(format: ui.ImageByteFormat.png),
      );
      await tester.runAsync(
        () =>
            File('${output.path}/$name.png')
                .writeAsBytes(png!.buffer.asUint8List()),
      );
      image!.dispose();
    }

    state.library.select(null);
    await tester.pumpAndSettle();
    await save('library');
    await tester.tap(find.byKey(const ValueKey('wallpaper-alpine-lake')));
    await tester.pumpAndSettle();
    await save('picture');
    await tester.tap(find.byKey(const ValueKey('display-target-button')));
    await tester.pumpAndSettle();
    await save('display-fit');
    state.library.select(null);
    state.selectSection(AppSection.displays);
    await tester.pumpAndSettle();
    await save('displays');
    state.selectSection(AppSection.rotation);
    await tester.pumpAndSettle();
    await save('automation');
    final press = await tester.startGesture(
      tester.getCenter(find.byKey(const ValueKey('rotation-preset-30'))),
    );
    await tester.pump(const Duration(milliseconds: 120));
    await save('audit-square-pressed');
    await press.up();
    await tester.pumpAndSettle();
    state.selectSection(AppSection.accountSync);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('configure-sync-service')));
    await tester.pumpAndSettle();
    final urlBox = InputDecorator.containerOf(
      tester.element(
        find.descendant(
          of: find.byKey(const ValueKey('sync-cloud-url')),
          matching: find.byType(EditableText),
        ),
      ),
    )!;
    final urlRect = urlBox.localToGlobal(Offset.zero) & urlBox.size;
    final detectRect = tester.getRect(
      find.byKey(const ValueKey('detect-sync-server')),
    );
    expect(detectRect.height, urlRect.height);
    expect(detectRect.top, urlRect.top);
    await save('connections');
    Navigator.of(
      tester.element(find.byKey(const ValueKey('detect-sync-server'))),
    ).pop();
    await tester.pumpAndSettle();
    for (final section in [
      AppSection.sources,
      AppSection.plugins,
      AppSection.settings,
      AppSection.history,
    ]) {
      state.selectSection(section);
      for (var i = 0; i < 30; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 25)),
        );
        await tester.pump(const Duration(milliseconds: 100));
      }
      await save('audit-${section.name}');
    }
    await tester.runAsync(
      () => File('${output.path}/control-geometry.json').writeAsString(
        const JsonEncoder.withIndent('  ').convert(controlGeometry),
      ),
    );
    await tester.pumpWidget(const SizedBox());
    await tester.pumpAndSettle();
  });
}
