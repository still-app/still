import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:still_desktop/features/sources/source_badge.dart';
import 'package:still_desktop/l10n/l10n.dart';
import 'package:still_desktop/models/source_plugin.dart';
import 'package:still_desktop/models/wallpaper_asset.dart';

import 'support/ui_test_core.dart' show testPluginDescriptor;

WallpaperAsset _image({
  String uri = 'https://source.example/photos/real-image',
  WallpaperSource source = const WallpaperSource(
    'third.party.source',
    'Independent photographer',
  ),
}) => WallpaperAsset(
  id: 'image',
  title: 'Image',
  assetPath: '/photos/image.png',
  sourceUri: uri,
  source: source,
  sourceDetail: '',
  width: 1920,
  height: 1080,
  fileSize: '',
  author: '',
  license: '',
  palette: const [],
);

Widget _app(Widget child, {Locale locale = const Locale('zh')}) => MaterialApp(
  locale: locale,
  localizationsDelegates: const [
    AppLocalizations.delegate,
    ...GlobalMaterialLocalizations.delegates,
  ],
  supportedLocales: AppLocalizations.supportedLocales,
  home: Scaffold(body: SizedBox(width: 210, child: child)),
);

void main() {
  testWidgets(
    'supplied source logo retains dock geometry and opens the actual original page',
    (tester) async {
      const channel = MethodChannel('com.still.app/window');
      final calls = <MethodCall>[];
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (
        call,
      ) async {
        calls.add(call);
        return true;
      });
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          channel,
          null,
        ),
      );
      final asset = _image();
      final plugin = SourcePlugin.fromDescriptor(
        testPluginDescriptor('third.party.source', 'Example'),
      );
      await tester.pumpWidget(_app(SourceBadge(asset: asset, plugin: plugin)));
      await tester.pumpAndSettle();
      final image = tester.widget<Image>(find.byType(Image));
      expect(image.width, 20);
      expect(image.height, 20);
      expect(find.text('Independent photographer'), findsOneWidget);
      expect(find.byTooltip('前往来源'), findsOneWidget);
      expect(tester.widget<Icon>(find.byIcon(Icons.open_in_new)).size, 14);
      final row = tester.widget<Row>(find.byType(Row));
      expect((row.children[1] as SizedBox).width, 8);
      expect((row.children[3] as SizedBox).width, 6);
      await tester.tap(find.byKey(const ValueKey('go-to-source-button')));
      await tester.pump();
      expect(calls.single.method, 'openExternal');
      expect(calls.single.arguments, asset.sourceUri);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'installed source name replaces an unlabeled technical identifier',
    (tester) async {
      final plugin = SourcePlugin.fromDescriptor(
        testPluginDescriptor('third.party.source', 'Example source'),
      );
      await tester.pumpWidget(
        _app(
          SourceBadge(
            asset: _image(
              source: const WallpaperSource(
                'third.party.source',
                'third.party.source',
              ),
            ),
            plugin: plugin,
          ),
        ),
      );
      expect(find.text('Example source'), findsOneWidget);
      expect(find.text('third.party.source'), findsNothing);
    },
  );

  testWidgets(
    'unknown sources retain their label and original-page action without a registered plugin',
    (tester) async {
      await tester.pumpWidget(
        _app(
          SourceBadge(asset: _image(uri: 'http://archive.example/original')),
        ),
      );
      expect(find.byIcon(Icons.landscape_outlined), findsOneWidget);
      expect(find.text('Independent photographer'), findsOneWidget);
      expect(find.byKey(const ValueKey('go-to-source-button')), findsOneWidget);
      expect(find.byType(Image), findsNothing);
    },
  );

  testWidgets(
    'local files use the localized fallback without an external-page button',
    (tester) async {
      final asset = _image(
        uri: 'file:///photos/image.png',
        source: WallpaperSource.local,
      );
      await tester.pumpWidget(
        _app(SourceBadge(asset: asset), locale: const Locale('en')),
      );
      expect(find.text('Local'), findsOneWidget);
      expect(find.byIcon(Icons.landscape_outlined), findsOneWidget);
      expect(find.byKey(const ValueKey('go-to-source-button')), findsNothing);
      expect(find.byIcon(Icons.open_in_new), findsNothing);
    },
  );
}
