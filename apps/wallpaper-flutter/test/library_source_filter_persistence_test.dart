import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:still_desktop/models/persisted_app_data.dart';
import 'package:still_desktop/models/wallpaper_asset.dart';
import 'package:still_desktop/platform/portable_paths.dart';
import 'package:still_desktop/services/app_state_repository.dart';

import 'support/state_fixture_actions.dart';
import 'support/ui_test_persistence.dart';
import 'support/wallpaper_presentation_fixture.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('missing and null source filters retain legacy all, while an empty list means none', () {
    expect(PersistedAppState.fromJson({}).librarySourceFilters, isNull);
    expect(
      PersistedAppState.fromJson({'librarySourceFilters': null})
          .librarySourceFilters,
      isNull,
    );
    expect(
      PersistedAppState.fromJson({'librarySourceFilters': []})
          .librarySourceFilters,
      isEmpty,
    );
    expect(
      const PersistedAppState().toJson().containsKey('librarySourceFilters'),
      isFalse,
    );
    expect(
      const PersistedAppState(librarySourceFilters: {})
          .toJson()['librarySourceFilters'],
      isEmpty,
    );
  });
  for (final raw in <Map<String, Object?>>[
    {},
    {'librarySourceFilters': null},
    {'librarySourceFilters': []},
  ]) {
    test(
      'real State restores filters ${raw.isEmpty ? 'missing' : raw['librarySourceFilters']}',
      () async {
        final fixture = await WallpaperPresentationFixture.create(
          selectA: false,
          repository: MemoryAppStateRepository(
            state: PersistedAppState.fromJson(raw),
          ),
        );
        final all = raw['librarySourceFilters'] is! List;
        expect(
          fixture.state.librarySourceFilters,
          all ? fixture.state.library.sourceChoices.toSet() : isEmpty,
        );
        expect(fixture.state.allLibrarySourcesSelected, all);
      },
    );
  }
  test('two State startups persist a specific source set using the existing on-disk writer', () async {
    final root = await Directory.systemTemp.createTemp(
      'still-library-filter-roundtrip-',
    );
    addTearDown(() => root.delete(recursive: true));
    final paths = PortablePaths.discover(root: root.path);
    final first = await WallpaperPresentationFixture.create(
      selectA: false,
      root: root,
      repository: PortableAppStateRepository(paths: paths),
    );
    first.state.setAllLibrarySources(false);
    first.state.toggleLibrarySource(WallpaperSource.local);
    await first.close();
    final saved = jsonDecode(await File(paths.stateFile).readAsString()) as Map;
    expect((saved['data'] as Map)['librarySourceFilters'], ['local']);
    final second = await WallpaperPresentationFixture.create(
      selectA: false,
      root: root,
      repository: PortableAppStateRepository(paths: paths),
    );
    expect(second.state.librarySourceFilters, {WallpaperSource.local});
    second.state.setAllLibrarySources(false);
    await second.close();
    final third = await WallpaperPresentationFixture.create(
      selectA: false,
      root: root,
      repository: PortableAppStateRepository(paths: paths),
    );
    expect(third.state.librarySourceFilters, isEmpty);
    third.state.setAllLibrarySources(true);
    await third.close();
    final fourth = await WallpaperPresentationFixture.create(
      selectA: false,
      root: root,
      repository: PortableAppStateRepository(paths: paths),
    );
    expect(fourth.state.allLibrarySourcesSelected, isTrue);
    expect(fourth.state.library.savedState.sourceFilters, isNull);
  });
}
