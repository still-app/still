import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:still_desktop/features/wallpaper_sync/controller.dart';
import 'package:still_desktop/features/wallpaper_sync/views/lan_pairing_dialog.dart';
import 'package:still_desktop/platform/portable_paths.dart';

void main() {
  testWidgets(
    'narrow HiDPI pairing offers one request/confirmation flow without credential fields',
    (tester) async {
      tester.view.devicePixelRatio = 1.5;
      tester.view.physicalSize = const Size(540, 1080);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final controller = WallpaperSyncController(
        paths: PortablePaths.discover(root: 'C:/still-unopened-widget-fixture'),
        deviceId: 'ui-device',
        assets: () => const [],
        currentDesktopAsset: () => null,
        importFile: ({
          required filePath,
          required sha256,
          required metadata,
          required favorite,
        }) async => throw StateError('Unused'),
        applySyncedDesktop: (
          a, {
          required eventId,
          required sentAtUtc,
          required checkAdmission,
        }) async {},
        setFavorite: (a, f) async {},
        enableLanDiscovery: false,
      );
      addTearDown(controller.dispose);
      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('en'),
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () => showLanPairingDialog(context, controller),
                child: const Text('Open pairing'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Open pairing'));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('lan-pairing-dialog')), findsOneWidget);
      expect(find.byKey(const ValueKey('lan-pair-create')), findsOneWidget);
      expect(find.byKey(const ValueKey('lan-pair-invitation')), findsOneWidget);
      expect(find.byKey(const ValueKey('lan-pair-paste')), findsOneWidget);
      expect(find.byKey(const ValueKey('lan-pair-code-field')), findsNothing);
      expect(find.byKey(const ValueKey('lan-pair-host-field')), findsNothing);
      expect(find.byKey(const ValueKey('lan-pair-port-field')), findsNothing);
      expect(find.textContaining('CERTIFICATE'), findsNothing);
      expect(tester.takeException(), isNull);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('lan-pairing-dialog')), findsNothing);
    },
  );
}
