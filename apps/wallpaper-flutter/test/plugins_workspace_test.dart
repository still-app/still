import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:still_desktop/features/plugins_workspace/controller.dart';
import 'package:still_desktop/features/plugins_workspace/entries.dart';
import 'package:still_desktop/features/plugins_workspace/slots.dart';
import 'package:still_desktop/features/plugins_workspace/views/plugin_detail_card.dart';
import 'package:still_desktop/features/plugins_workspace/views/workspace_page.dart';
import 'package:still_desktop/features/sources_workspace/controller.dart';
import 'package:still_desktop/l10n/l10n.dart';
import 'package:still_desktop/platform/application_resources.dart';
import 'package:still_desktop/platform/portable_paths.dart';
import 'package:still_desktop/services/content_policy_controller.dart';
import 'package:still_desktop/services/image_processing_service.dart';
import 'package:still_desktop/services/plugin_ui_service.dart';
import 'package:still_desktop/services/source_manager.dart';
import 'package:still_desktop/services/story_translation_service.dart';

import 'support/ui_test_core.dart';

class _WorkspaceCore extends MemoryCoreBridge {
  String version = '1.0.0';
  int installs = 0, uninstalls = 0, discoveries = 0;
  bool installed = true;
  bool failInstall = false;
  bool failDiscovery = false, pluginEnabled = true;
  Completer<void>? heldInstall, heldMaster;
  final installStarted = Completer<void>(), masterStarted = Completer<void>();
  Completer<Object?>? heldDiscovery;
  final discoveryStarted = Completer<void>();
  final installCommitted = Completer<void>();

  Map<String, Object?> get discovery => {
    'plugins': [
      if (installed)
        {
          ...testPluginDescriptor('community.source', 'A source'),
          'manifest': {
            ...(testPluginDescriptor(
                  'community.source',
                  'A source',
                )['manifest']!
                as Map<String, Object?>),
            'id': 'community.source',
            'name': 'A source',
            'version': version,
          },
          'activation': {'enabled': pluginEnabled},
        },
    ],
    'issues': <Object?>[],
  };

  @override
  Future<Object?> request(
    String operation, [
    Map<String, Object?> arguments = const {},
  ]) async {
    if (operation == 'list_source_plugins') {
      discoveries++;
      if (failDiscovery) throw StateError('catalog hydration unavailable');
      final held = heldDiscovery;
      if (held != null) {
        heldDiscovery = null;
        if (!discoveryStarted.isCompleted) discoveryStarted.complete();
        return held.future;
      }
      return discovery;
    }
    if (operation == 'sources' && arguments['command'] == 'install_plugin') {
      installs++;
      if (!installStarted.isCompleted) installStarted.complete();
      await heldInstall?.future;
      if (failInstall) throw StateError('package verification failed');
      version = '2.0.0';
      installed = true;
      if (!installCommitted.isCompleted) installCommitted.complete();
      return {'installed': true};
    }
    if (operation == 'sources' && arguments['command'] == 'uninstall_plugin') {
      uninstalls++;
      installed = false;
      return {'uninstalled': true, 'id': arguments['id'], 'version': version};
    }
    if (operation == 'sources' &&
        arguments['command'] == 'set_plugin_enabled') {
      if (!masterStarted.isCompleted) masterStarted.complete();
      await heldMaster?.future;
      pluginEnabled = arguments['enabled']! as bool;
      return {'enabled': pluginEnabled};
    }
    if (operation == 'sources' && arguments['command'] == 'list_instances') {
      return [
        {
          'instance': {
            'id': 'instance',
            'plugin_id': 'community.source',
            'name': 'A source instance',
            'enabled': true,
            'use_proxy': false,
            'config': <String, Object?>{},
          },
          'pluginEnabled': pluginEnabled,
          'contents': [
            {
              'id': 'paused',
              'name': 'Paused child',
              'enabled': false,
              'config': <String, Object?>{},
            },
            {
              'id': 'selected',
              'name': 'Selected child',
              'enabled': true,
              'config': <String, Object?>{},
            },
          ],
          'configuredSecrets': <String>[],
          'folders': <Object?>[],
        },
      ];
    }
    return super.request(operation, arguments);
  }
}

class _Fixture {
  _Fixture(
    this.root,
    this.core,
    this.sources,
    this.processing,
    this.policy,
    this.translation,
    this.ui,
    this.owner,
    this.sourceWorkspace,
  );
  final Directory root;
  final _WorkspaceCore core;
  final SourceManager sources;
  final ImageProcessingService processing;
  final ContentPolicyController policy;
  final StoryTranslationService translation;
  final PluginUiService ui;
  final PluginsWorkspaceController owner;
  final SourcesWorkspaceController sourceWorkspace;

  static Future<_Fixture> create() async {
    final root = await Directory.systemTemp.createTemp(
      'still-plugin-workspace-',
    );
    final core = _WorkspaceCore();
    final paths = PortablePaths.discover(root: root.path);
    final sources = SourceManager(core);
    final processing = ImageProcessingService(core, paths);
    final policy = ContentPolicyController(core);
    final translation = StoryTranslationService(core);
    final ui = PluginUiService(core);
    final owner = PluginsWorkspaceController(
      bridge: core,
      paths: paths,
      sources: sources,
      processing: processing,
      policy: policy,
      translation: translation,
      ui: ui,
      resources: ApplicationResources.discover(
        executablePath: '${root.path}/still.exe',
        operatingSystem: 'windows',
      ),
      onCatalogChanged: () {},
      onError: (_, __) {},
    );
    await owner.initialize(installBundled: false);
    final sourceWorkspace = SourcesWorkspaceController(
      manager: sources,
      catalogChanges: owner,
      plugins: () => owner.sourcePlugins,
      reloadCatalog: owner.reloadAfterCommit,
    );
    return _Fixture(
      root,
      core,
      sources,
      processing,
      policy,
      translation,
      ui,
      owner,
      sourceWorkspace,
    );
  }

  Future<void> close() async {
    final pluginDrain = owner.suspend();
    final sourceDrain = sourceWorkspace.suspend();
    await Future.wait([
      pluginDrain,
      sourceDrain,
      ui.suspend(),
      processing.suspend(),
      policy.suspend(),
      translation.suspend(),
    ]);
    owner.dispose();
    sourceWorkspace.dispose();
    ui.dispose();
    processing.enhancements.dispose();
    policy.dispose();
    translation.dispose();
    await root.delete(recursive: true);
  }
}

void main() {
  test(
    'an admitted install hydrates the newest catalog while maintenance drains',
    () async {
      final f = await _Fixture.create();
      addTearDown(f.close);
      final release = Completer<void>(), oldRead = Completer<Object?>();
      addTearDown(() {
        if (!release.isCompleted) release.complete();
        if (!oldRead.isCompleted) oldRead.complete(f.core.discovery);
      });
      final oldSnapshot = f.core.discovery;
      f.core.heldDiscovery = oldRead;
      final refreshing = f.owner.reload();
      await f.core.discoveryStarted.future;
      f.core.heldInstall = release;
      final installing = f.owner.installLocal('/chosen/package');
      await f.core.installStarted.future;
      final pluginDrain = f.owner.suspend();
      final sourceDrain = f.sourceWorkspace.suspend();
      expect(f.owner.accepting, isFalse);
      expect(f.sourceWorkspace.accepting, isFalse);
      release.complete();
      await f.core.installCommitted.future;
      oldRead.complete(oldSnapshot);
      expect(await installing, isTrue);
      await Future.wait([refreshing, pluginDrain, sourceDrain]);
      expect(f.owner.sourcePlugins.single.version, '2.0.0');
      expect(f.core.discoveries, 3);
      expect(
        f.sources.instances.single.contents.map((child) => child.enabled),
        [false, true],
      );
      f.sourceWorkspace.resume();
      f.owner.resume();
      expect(f.owner.sourcePlugins.single.version, f.core.version);
    },
  );

  test('an admitted master change hydrates package and instance projections before resume', () async {
    final f = await _Fixture.create();
    addTearDown(f.close);
    final release = Completer<void>();
    addTearDown(() {
      if (!release.isCompleted) release.complete();
    });
    f.core.heldMaster = release;
    final changing = f.sourceWorkspace.setPluginEnabled(
      'community.source',
      false,
    );
    await f.core.masterStarted.future;
    final pluginDrain = f.owner.suspend();
    final sourceDrain = f.sourceWorkspace.suspend();
    release.complete();
    await changing;
    await Future.wait([pluginDrain, sourceDrain]);
    expect(f.owner.sourcePlugins.single.enabled, isFalse);
    final source = f.sources.instances.single;
    expect(source.pluginEnabled, isFalse);
    expect(source.enabled, isTrue);
    expect(source.contents.map((child) => child.enabled), [false, true]);
    f.sourceWorkspace.resume();
    f.owner.resume();
    expect(f.sources.canUpdateLibrary({'community.source'}), isFalse);
    expect(f.owner.sourcePlugins.single.enabled, f.core.pluginEnabled);
  });

  test(
    'a committed hydrate failure is not acknowledged as a consistent catalog',
    () async {
      final f = await _Fixture.create();
      addTearDown(f.close);
      final release = Completer<void>();
      addTearDown(() {
        if (!release.isCompleted) release.complete();
      });
      f.core.heldMaster = release;
      final changing = f.sourceWorkspace.setPluginEnabled(
        'community.source',
        false,
      );
      await f.core.masterStarted.future;
      final pluginDrain = f.owner.suspend();
      final sourceDrain = f.sourceWorkspace.suspend();
      final reads = f.core.discoveries;
      await f.owner.reload();
      expect(
        f.core.discoveries,
        reads,
        reason: 'A new public refresh stays closed',
      );
      f.core.failDiscovery = true;
      release.complete();
      await expectLater(changing, throwsStateError);
      await Future.wait([pluginDrain, sourceDrain]);
      expect(
        f.core.pluginEnabled,
        isFalse,
        reason: 'The native commit already succeeded',
      );
      expect(f.owner.sourcePlugins, isEmpty);
      expect(f.owner.inventoryError, contains('catalog hydration unavailable'));
      expect(
        f.sourceWorkspace.errorFor('community.source'),
        contains('catalog hydration unavailable'),
      );
      f.core.failDiscovery = false;
      f.sourceWorkspace.resume();
      f.owner.resume();
      await f.owner.reload();
      expect(f.owner.sourcePlugins.single.enabled, isFalse);
      expect(f.sources.instances.single.pluginEnabled, isFalse);
    },
  );

  test(
    'a post-commit reload cannot reuse an older in-flight discovery',
    () async {
      final f = await _Fixture.create();
      addTearDown(f.close);
      final oldSnapshot = f.core.discovery;
      final held = Completer<Object?>();
      f.core.heldDiscovery = held;
      final oldRead = f.owner.reload();
      await f.core.discoveryStarted.future;
      final installing = f.owner.installLocal('/chosen/package');
      await f.core.installCommitted.future;
      final postCommitRead = f.owner.reload();
      held.complete(oldSnapshot);
      await oldRead;
      expect(await installing, isTrue);
      await postCommitRead;
      expect(f.owner.sourcePlugins.single.version, '2.0.0');
      expect(f.core.installs, 1);
      expect(
        f.core.discoveries,
        3,
      ); // Initial, held old read, coalesced new read.
    },
  );

  test(
    'explicit installation waits for source admission and owns its error',
    () async {
      final f = await _Fixture.create();
      addTearDown(f.close);
      final release = Completer<void>();
      addTearDown(() {
        if (!release.isCompleted) release.complete();
      });
      final feed = f.sources.run(() => release.future);
      f.core.failInstall = true;
      final installing = f.owner.installLocal('/chosen/invalid-package');
      await Future<void>.value();
      expect(f.core.installs, 0);
      expect(f.owner.installingId, 'local');
      release.complete();
      await feed;
      expect(await installing, isFalse);
      expect(f.core.installs, 1);
      expect(f.owner.error, contains('package verification failed'));
      expect(f.sources.error, isNull);
      expect(f.owner.sourcePlugins.single.version, '1.0.0');
    },
  );

  test('maintenance rejects a waiting install without a late commit', () async {
    final f = await _Fixture.create();
    addTearDown(f.close);
    final release = Completer<void>();
    addTearDown(() {
      if (!release.isCompleted) release.complete();
    });
    final feed = f.sources.run(() => release.future);
    final installing = f.owner.installLocal('/chosen/package');
    final pluginDrain = f.owner.suspend();
    final sourceDrain = f.sources.suspend();
    expect(f.owner.accepting, isFalse);
    expect(await f.owner.installLocal('/late/package'), isFalse);
    release.complete();
    await feed;
    expect(await installing, isFalse);
    await Future.wait([pluginDrain, sourceDrain]);
    expect(f.core.installs, 0);
    expect(f.sources.error, isNull);
  });

  testWidgets(
    'separated local/store tabs, square card expansion to large card, search and channel draft survive leaving the page',
    (tester) async {
      final f = (await tester.runAsync(_Fixture.create))!;
      addTearDown(() async {
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.runAsync(f.close);
      });
      await tester.runAsync(f.owner.browse);
      tester.view.physicalSize = const Size(1200, 1400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final slots = PluginsWorkspaceSlots(
        sourceConfiguration: (_, __) =>
            const Text('Shared source configuration'),
        setSourceEnabled: (_, __) async {},
        setProcessorEnabled: (_, __) async {},
        refreshEnhancement: (_) async {},
        processingChanges: f.ui,
      );
      Widget page() => MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        locale: const Locale('en'),
        home: Scaffold(
          body: PluginsWorkspacePage(controller: f.owner, slots: slots),
        ),
      );
      await tester.pumpWidget(page());
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('plugins-tab-local')), findsOneWidget);
      expect(find.byKey(const ValueKey('plugins-tab-store')), findsOneWidget);
      final cardSize = tester.getSize(
        find.byKey(const ValueKey('plugin-card-community.source')),
      );
      expect(cardSize.width, closeTo(cardSize.height, 0.5));
      await tester.enterText(
        find.byKey(const ValueKey('plugin-catalog-search')),
        'A source',
      );
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey('open-plugin-community.source')),
      );
      await tester.pumpAndSettle();
      final largeCard = find.byKey(
        const ValueKey('plugin-large-card-community.source'),
      );
      expect(largeCard, findsOneWidget);
      expect(tester.getSize(largeCard).width, greaterThan(cardSize.width));
      expect(find.text('Shared source configuration'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('close-plugin-large-card')));
      await tester.pumpAndSettle();
      expect(largeCard, findsNothing);

      // Switch to Plugin Store tab to verify separated channels & draft survival.
      await tester.tap(find.byKey(const ValueKey('plugins-tab-store')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('plugin-update-channels')));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const ValueKey('plugin-channel-url')),
        'https://example.test/draft/catalog.json',
      );
      await tester.tap(find.byKey(const ValueKey('plugins-tab-local')));
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey('open-plugin-community.source')),
      );
      await tester.pumpAndSettle();

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpWidget(page());
      await tester.pumpAndSettle();
      expect(f.owner.query, 'A source');
      expect(f.owner.filter, 'installed');
      expect(f.owner.expandedId, 'community.source');
      expect(find.text('Shared source configuration'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('close-plugin-large-card')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('plugins-tab-store')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('plugin-update-channels')));
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<TextField>(find.byKey(const ValueKey('plugin-channel-url')))
            .controller!
            .text,
        'https://example.test/draft/catalog.json',
      );
    },
  );

  test('whole-package uninstall removes optional plugin, persists bundled dismissal, closes card, and rejects built-in', () async {
    final f = await _Fixture.create();
    addTearDown(f.close);
    final entry = f.owner.localEntries.single;
    expect(entry.canUninstall, isTrue);
    f.owner.openCard(entry.id);
    expect(f.owner.expandedId, entry.id);

    final ok = await f.owner.uninstall(entry);
    expect(ok, isTrue);
    expect(f.owner.error, isNull);
    expect(f.core.uninstalls, 1);
    expect(f.owner.expandedId, isNull);
    expect(f.owner.localEntries, isEmpty);
    expect(
      f.core.settings['plugins.updates']?.toString(),
      contains('community.source'),
    );

    final builtin = PluginCenterEntry(
      id: 'org.wallpaper.source.local-folders',
      name: 'Local folders',
      version: '1.0.0',
      builtin: true,
      descriptor: testPluginDescriptor(
        'org.wallpaper.source.local-folders',
        'Local folders',
      ),
    );
    expect(builtin.canUninstall, isFalse);
    expect(await f.owner.uninstall(builtin), isFalse);
    expect(f.core.uninstalls, 1);
  });

  testWidgets(
    'optional plugin detail card confirms and executes whole-package uninstall',
    (tester) async {
      final root = Directory.systemTemp.createTempSync(
        'still-plugin-uninstall-ui-',
      );
      final core = _WorkspaceCore();
      final paths = PortablePaths.discover(root: root.path);
      final sources = SourceManager(core);
      final processing = ImageProcessingService(core, paths);
      final policy = ContentPolicyController(core);
      final translation = StoryTranslationService(core);
      final ui = PluginUiService(core);
      final owner = PluginsWorkspaceController(
        bridge: core,
        paths: paths,
        sources: sources,
        processing: processing,
        policy: policy,
        translation: translation,
        ui: ui,
        resources: ApplicationResources.discover(
          executablePath: '${root.path}/still.exe',
          operatingSystem: 'windows',
        ),
        onCatalogChanged: () {},
        onError: (_, __) {},
      );
      addTearDown(() {
        owner.dispose();
        ui.dispose();
        processing.enhancements.dispose();
        policy.dispose();
        translation.dispose();
        sources.dispose();
        if (root.existsSync()) root.deleteSync(recursive: true);
      });
      await owner.initialize(installBundled: false);
      final entry = owner.localEntries.single;
      owner.openCard(entry.id);
      tester.view.physicalSize = const Size(1280, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          locale: const Locale('en'),
          home: Scaffold(
            body: PluginDetailLargeCard(
              entry: entry,
              controller: owner,
              slots: PluginsWorkspaceSlots(
                processingChanges: ui,
                setSourceEnabled: (_, _) async {},
                setProcessorEnabled: (_, _) async {},
                refreshEnhancement: (_) async {},
                sourceConfiguration: (_, _) => const SizedBox.shrink(),
              ),
              localeTag: 'en',
              categoryLabel: 'Source',
              onClose: owner.closeCard,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final uninstallBtn = find.byKey(
        const ValueKey('uninstall-plugin-community.source'),
      );
      expect(uninstallBtn, findsOneWidget);
      await tester.tap(uninstallBtn);
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey('confirm-uninstall-plugin-community.source')),
      );
      await tester.pumpAndSettle();
      expect(owner.error, isNull);
      expect(core.uninstalls, 1);
      expect(owner.expandedId, isNull);
      expect(owner.localEntries, isEmpty);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
      await owner.suspend();
      await ui.suspend();
      await processing.suspend();
      await policy.suspend();
      await translation.suspend();
    },
  );
}
