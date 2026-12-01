import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:still_desktop/features/library_workspace/controller.dart';
import 'package:still_desktop/features/library_workspace/views/library_workspace_page.dart';
import 'package:still_desktop/l10n/app_localizations.dart';
import 'package:still_desktop/models/wallpaper_asset.dart';

import 'support/library_presentation_fixture.dart';
import 'support/ui_test_core.dart';

class MetadataBridge extends MemoryCoreBridge {
  final overrides = <String, String>{};
  final calls = <String>[];
  int revision = 0;
  bool conflict = false;
  @override
  bool get available => true;
  Map<String, Object?> document() => {
    'assetId': 'photo',
    'revision': '$revision',
    'original': {
      'title': 'Coast',
      'description': 'An original source story',
      'author': 'Photographer',
      'license': '',
      'sourceUri': 'https://example.com/coast',
      'attributionText': '漏 Photographer',
    },
    'overrides': Map<String, String>.from(overrides),
  };
  @override
  Future<Object?> request(
    String operation, [
    Map<String, Object?> args = const {},
  ]) async {
    calls.add(operation);
    if (operation == 'library_metadata') {
      if (args['command'] == 'list')
        return overrides.isEmpty ? [] : [document()];
      if (args['command'] == 'read') return document();
      if (conflict || args['expected_revision'] != '$revision') {
        throw StateError('metadata_conflict: Image changed in another editor');
      }
      if (args['command'] == 'clear') {
        overrides.clear();
      } else {
        for (final entry in (args['patch'] as Map).entries) {
          if (entry.value == null) {
            overrides.remove(entry.key);
          } else {
            overrides[entry.key as String] = entry.value as String;
          }
        }
      }
      revision++;
      return document();
    }
    return super.request(operation, args);
  }
}

const photo = WallpaperAsset(
  id: 'photo',
  title: 'Coast',
  assetPath: 'test/fixtures/images/iceland-coast.png',
  sourceUri: 'https://example.com/coast',
  source: WallpaperSource('remote.source', 'Coastal archive'),
  sourcePluginId: 'remote.source',
  sourceDetail: '',
  width: 1920,
  height: 1080,
  fileSize: '1 MB',
  author: 'Photographer',
  license: '',
  palette: [],
  description: 'An original source story',
);

Future<({LibraryWorkspaceController controller, MetadataBridge bridge})> mount(
  WidgetTester tester,
) async {
  tester.view.physicalSize = const Size(1180, 900);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  final bridge = MetadataBridge();
  final fixture = (await tester.runAsync(
    () => LibraryPresentationFixture.create(core: bridge, assets: [photo]),
  ))!;
  final controller = fixture.controller;
  controller.setView(LibraryView.saved);
  controller.select(photo.id);
  await tester.pumpWidget(
    MaterialApp(
      locale: const Locale('zh'),
      localizationsDelegates: const [
        AppLocalizations.delegate,
        ...GlobalMaterialLocalizations.delegates,
      ],
      supportedLocales: AppLocalizations.supportedLocales,
      home: Scaffold(
        body: LibraryWorkspacePage(
          controller: controller,
          actions: fixture.actions,
          preview: fixture.preview,
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return (controller: controller, bridge: bridge);
}

void main() {
  testWidgets(
    'downloaded photos belong to local library; dock edits and restores text in place',
    (tester) async {
      final fixture = await mount(tester);
      expect(find.byKey(const ValueKey('wallpaper-photo')), findsOneWidget);
      expect(
        find.byKey(const ValueKey('local-library-search')),
        findsOneWidget,
      );
      expect(fixture.bridge.calls.where((op) => op == 'sources'), isEmpty);
      await tester.tap(find.byKey(const ValueKey('edit-image-information')));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('dock-metadata-editor')),
        findsOneWidget,
      );
      expect(find.byType(Dialog), findsNothing);
      await tester.enterText(
        find.byKey(const ValueKey('metadata-title')),
        'My coastal memory',
      );
      await tester.tap(find.byKey(const ValueKey('metadata-save')));
      await tester.pumpAndSettle();
      expect(fixture.controller.view.selected!.title, 'My coastal memory');
      expect(
        fixture.controller.view.selected!.sourcePluginId,
        photo.sourcePluginId,
      );
      expect(fixture.controller.view.selected!.width, photo.width);
      expect(find.byKey(const ValueKey('dock-metadata-editor')), findsNothing);
      await tester.tap(find.byKey(const ValueKey('edit-image-information')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('metadata-restore')));
      await tester.pumpAndSettle();
      expect(fixture.controller.view.selected!.title, 'Coast');
      expect(fixture.bridge.overrides, isEmpty);
    },
  );

  testWidgets('revision conflict retains the dock draft; search stays local', (
    tester,
  ) async {
    final fixture = await mount(tester);
    await tester.tap(find.byKey(const ValueKey('edit-image-information')));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const ValueKey('metadata-title')),
      'Keep this draft',
    );
    fixture.bridge.conflict = true;
    await tester.tap(find.byKey(const ValueKey('metadata-save')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('metadata-error')), findsOneWidget);
    expect(find.text('Keep this draft'), findsOneWidget);
    expect(fixture.controller.view.selected!.title, 'Coast');
    fixture.bridge.conflict = false;
    fixture.bridge.revision++;
    await tester.tap(find.byKey(const ValueKey('metadata-reload')));
    await tester.pumpAndSettle();
    expect(find.text('Keep this draft'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('metadata-save')));
    await tester.pumpAndSettle();
    expect(fixture.controller.view.selected!.title, 'Keep this draft');
    await tester.enterText(
      find.byKey(const ValueKey('local-library-search')),
      'no matching photo',
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('wallpaper-photo')), findsNothing);
    expect(fixture.bridge.calls.where((op) => op == 'sources'), isEmpty);
  });
}
