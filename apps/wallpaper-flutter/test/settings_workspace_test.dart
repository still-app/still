import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:still_desktop/features/settings_workspace/controller.dart';
import 'package:still_desktop/features/settings_workspace/views/workspace_page.dart';
import 'package:still_desktop/l10n/l10n.dart';
import 'package:still_desktop/models/persisted_app_data.dart';
import 'package:still_desktop/platform/portable_paths.dart';
import 'package:still_desktop/services/application_data_session.dart';
import 'package:still_desktop/services/core_bridge.dart';
import 'package:still_desktop/services/core_cache_service.dart';
import 'package:still_desktop/services/portable_data_service.dart';
import 'package:still_desktop/services/portable_log_service.dart';
import 'package:still_desktop/services/startup_service.dart';

class _Startup implements StartupService {
  bool enabled = false;
  Completer<void>? hold;
  @override
  Future<bool> isEnabled() async => enabled;
  @override
  Future<void> setEnabled(bool value) async {
    await hold?.future;
    enabled = value;
  }
}

class _Cache implements CoreCacheStore {
  Completer<void>? hold;
  final limits = <int>[];
  int clears = 0;
  @override
  Future<CoreCacheUsage> inspect() async {
    await hold?.future;
    return const CoreCacheUsage(bytes: 2, fileCount: 1);
  }

  @override
  Future<CoreCacheMutation> enforceLimit(int bytes) async {
    limits.add(bytes);
    return const CoreCacheMutation(
      usage: CoreCacheUsage(bytes: 1, fileCount: 1),
      removedPaths: {'/old-thumbnail'},
    );
  }

  @override
  Future<CoreCacheMutation> clear() async {
    clears++;
    return const CoreCacheMutation(
      usage: CoreCacheUsage.empty,
      removedPaths: {'/old-thumbnail'},
    );
  }
}

class _Data implements PortableDataStore {
  final started = Completer<void>();
  Completer<void>? hold;
  bool failRestore = false;
  Completer<void>? holdList, listStarted;
  Map<String, Object?>? diagnostic;
  List<PortableBackupInfo> backups = [];
  @override
  Future<List<PortableBackupInfo>> listBackups() async {
    if (listStarted?.isCompleted == false) listStarted!.complete();
    await holdList?.future;
    return backups;
  }

  @override
  Future<PortableBackupInfo> createBackup({
    bool includeCredentials = false,
    String? password,
  }) async {
    started.complete();
    await hold?.future;
    final item = PortableBackupInfo(
      path: '/backup.stillbackup',
      createdAt: DateTime.utc(2026),
      bytes: 30,
      fileCount: 2,
    );
    backups = [item];
    return item;
  }

  @override
  Future<void> restoreBackup(String path, {String? password}) async {
    if (failRestore) throw const FormatException('Invalid backup checksum');
  }

  @override
  Future<void> deleteBackup(String path) async {
    backups = [];
  }

  @override
  Future<PortableDiagnosticsInfo> writeDiagnostics(
    Map<String, Object?> report,
  ) async {
    diagnostic = report;
    return PortableDiagnosticsInfo(
      path: '/diagnostics.json',
      createdAt: DateTime.utc(2026),
      bytes: 10,
    );
  }
}

class _Logs implements StillLogSink {
  @override
  Future<List<Map<String, Object?>>> recent({int limit = 100}) async => [];
  @override
  Future<void> write({
    required StillLogLevel level,
    required String component,
    required String event,
    String? message,
    Map<String, Object?> data = const {},
  }) async {}
}

class _Fixture {
  _Fixture({this.upstream, bool installed = false}) {
    final root =
        '${Directory.systemTemp.path}${Platform.pathSeparator}still-settings-fixture';
    paths = installed
        ? PortablePaths.fromStorageLayout({
            'schemaVersion': 1,
            'mode': 'installed',
            'root': root,
            'data': root,
            'config': '$root-config',
            'cache': '$root-cache',
            'state': '$root-state',
            'temporary': '$root-temp',
          })
        : PortablePaths.discover(root: root);
    session = ApplicationDataSession(
      bridge: const UnavailableCoreBridge(),
      handoff: (_) async {},
      participants: [
        if (upstream != null)
          DataSessionParticipant(suspend: upstream!, resume: () {}),
        DataSessionParticipant(
          suspend: () => owner.suspend(),
          resume: () => owner.resume(),
        ),
      ],
      flush: () async {
        flushed.add(owner.preferences);
      },
      onChanged: () => owner.sessionChanged(),
    );
    owner = SettingsWorkspaceController(
      startup: startup,
      cache: cache,
      portableData: data,
      paths: paths,
      dataSession: () => session,
      persistPreferences: () => persisted.add(owner.preferences),
      downloadPreferencesChanged: () => downloadChanges++,
      invalidateThumbnails: removed.addAll,
      diagnostics: () async => const SettingsDiagnosticsSnapshot(
        coreAvailable: false,
        wallpapers: 2,
        favorites: 1,
        history: 0,
        rules: 1,
        signedIn: false,
        syncEnabled: false,
      ),
      logs: _Logs(),
    );
  }
  final Future<void> Function()? upstream;
  final startup = _Startup();
  final cache = _Cache();
  final data = _Data();
  late final PortablePaths paths;
  late final SettingsWorkspaceController owner;
  late final ApplicationDataSession session;
  final persisted = <SettingsPreferences>[], flushed = <SettingsPreferences>[];
  final removed = <String>{};
  int downloadChanges = 0;
  Future<void> close() async {
    await session.shutdown();
    owner.dispose();
  }
}

Widget _app(Widget child) => MaterialApp(
  locale: const Locale('en'),
  localizationsDelegates: const [
    AppLocalizations.delegate,
    ...GlobalMaterialLocalizations.delegates,
  ],
  supportedLocales: AppLocalizations.supportedLocales,
  home: Scaffold(body: child),
);

void main() {
  for (final limit in [1.0, 64.0]) {
    testWidgets('restored $limit GB remains valid in a narrow settings view', (
      tester,
    ) async {
      await tester.binding.setSurfaceSize(const Size(480, 1000));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final f = _Fixture();
      f.owner.restorePreferences(PersistedAppSettings(cacheLimitGb: limit));
      await tester.pumpWidget(_app(SettingsWorkspacePage(controller: f.owner)));
      expect(tester.widget<Slider>(find.byType(Slider)).value, limit);
      expect(f.owner.cacheLimitGb, limit);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      await f.close();
    });
  }
  test('accepted OS startup change commits before suspension flush', () async {
    final f = _Fixture();
    addTearDown(f.close);
    f.startup.hold = Completer();
    final accepted = f.owner.setLaunchAtStartup(true);
    final stopped = f.owner.suspend();
    expect(f.owner.accepting, isFalse);
    f.owner.setWifiOnly(true);
    expect(f.owner.wifiOnly, isFalse);
    f.startup.hold!.complete();
    await Future.wait([accepted, stopped]);
    expect(f.owner.launchAtStartup, isTrue);
    expect(f.persisted.last.launchAtStartup, isTrue);
    f.owner.resume();
  });
  test(
    'backup uses shared maintenance without awaiting its own envelope',
    () async {
      final f = _Fixture();
      addTearDown(f.close);
      f.data.hold = Completer();
      final backup = f.owner.createPortableBackup();
      await f.data.started.future;
      expect(f.session.phase, DataSessionPhase.maintenance);
      expect(f.owner.accepting, isFalse);
      f.data.hold!.complete();
      await backup.timeout(const Duration(seconds: 2));
      expect(f.session.phase, DataSessionPhase.running);
      expect(f.owner.accepting, isTrue);
      expect(f.owner.portableBackups.single.path, '/backup.stillbackup');
      expect(f.owner.portableDataNotice, '/backup.stillbackup');
    },
  );
  test(
    'restore failure resumes; successful restore keeps old preferences sealed',
    () async {
      final f = _Fixture();
      f.owner.setWifiOnly(true);
      f.data.failRestore = true;
      await f.owner.restorePortableBackup('/bad.stillbackup');
      expect(f.owner.accepting, isTrue);
      expect(f.owner.portableDataError, contains('checksum'));
      f.data.failRestore = false;
      await f.owner.restorePortableBackup('/good.stillbackup');
      expect(f.session.restartRequired, isTrue);
      expect(f.owner.accepting, isFalse);
      final flushes = f.flushed.length;
      f.owner.setWifiOnly(false);
      expect(f.owner.wifiOnly, isTrue);
      await f.close();
      expect(f.flushed.length, flushes);
    },
  );
  test(
    'cache task applies the latest limit after an accepted inspection',
    () async {
      final f = _Fixture();
      addTearDown(f.close);
      f.cache.hold = Completer();
      final inspect = f.owner.refreshCoreCache();
      await Future<void>.delayed(Duration.zero);
      f.owner.setCacheLimitGb(64);
      final enforced = f.owner.refreshCoreCache(enforceLimit: true);
      f.cache.hold!.complete();
      await Future.wait([inspect, enforced]);
      expect(f.cache.limits, [64 * 1024 * 1024 * 1024]);
      expect(f.removed, {'/old-thumbnail'});
      expect(f.owner.coreCacheUsage.bytes, 1);
    },
  );
  test(
    'accepted upstream shared preference commits during global quiescing',
    () async {
      final entered = Completer<void>(), release = Completer<void>();
      late _Fixture f;
      f = _Fixture(
        upstream: () async {
          if (!entered.isCompleted) entered.complete();
          await release.future;
          await f.owner.applySharedPreferences(wifiOnly: true, locale: 'en');
        },
      );
      addTearDown(f.close);
      final maintenance = f.session.maintain(() async {});
      await entered.future;
      expect(f.session.phase, DataSessionPhase.quiescing);
      expect(f.owner.accepting, isFalse);
      f.owner.setDownloadQuality('balanced');
      expect(f.owner.downloadQuality, 'original');
      release.complete();
      await maintenance;
      expect(f.owner.wifiOnly, isTrue);
      expect(f.owner.locale.value, const Locale('en'));
      expect(f.flushed.last.wifiOnly, isTrue);
    },
  );
  test(
    'shared preference is rejected after its own owner has suspended',
    () async {
      final f = _Fixture();
      addTearDown(f.close);
      await f.owner.suspend();
      await expectLater(
        f.owner.applySharedPreferences(wifiOnly: true),
        throwsStateError,
      );
      expect(f.owner.wifiOnly, isFalse);
      f.owner.resume();
    },
  );
  test('suspension drains the backup post-maintenance catalog read', () async {
    final f = _Fixture();
    addTearDown(f.close);
    f.data.holdList = Completer();
    f.data.listStarted = Completer();
    final backup = f.owner.createPortableBackup();
    await f.data.listStarted!.future;
    expect(f.session.phase, DataSessionPhase.running);
    var stopped = false;
    final stop = f.owner.suspend().then((_) => stopped = true);
    await Future<void>.delayed(Duration.zero);
    expect(stopped, isFalse);
    f.data.holdList!.complete();
    await Future.wait([backup, stop]);
    expect(f.owner.portableBackups.single.path, '/backup.stillbackup');
    f.owner.resume();
  });
  test('accepted cache command executes when maintenance closes ingress immediately', () async {
    final f = _Fixture();
    addTearDown(f.close);
    final clear = f.owner.clearCoreCache();
    final stop = f.owner.suspend();
    await Future.wait([clear, stop]);
    expect(f.cache.clears, 1);
    expect(f.removed, {'/old-thumbnail'});
    f.owner.resume();
  });
  testWidgets('maintenance preserves a debounced limit for resume', (
    tester,
  ) async {
    final f = _Fixture();
    f.owner.setCacheLimitGb(64);
    await f.session.maintain(() async {});
    expect(f.cache.limits, isEmpty);
    await tester.pump(const Duration(milliseconds: 400));
    expect(f.cache.limits, [64 * 1024 * 1024 * 1024]);
    await f.close();
  });

  test(
    'diagnostics report the actual installed storage mode without credentials',
    () async {
      final f = _Fixture(installed: true);
      addTearDown(f.close);
      await f.owner.createDiagnosticsReport();
      expect(
        (f.data.diagnostic!['application']! as Map)['dataMode'],
        'installed',
      );
      expect(
        (f.data.diagnostic!['privacy']! as Map)['credentialsIncluded'],
        isFalse,
      );
      expect(f.owner.latestDiagnostics?.path, '/diagnostics.json');
    },
  );

  testWidgets(
    'all 12 global locales load in AppLocalizations, settings selector, and RTL for ar',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(900, 1200));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      const cases = <(String, Locale, TextDirection)>[
        ('en', Locale('en'), TextDirection.ltr),
        ('zh', Locale('zh'), TextDirection.ltr),
        (
          'zh_Hant',
          Locale.fromSubtags(languageCode: 'zh', scriptCode: 'Hant'),
          TextDirection.ltr,
        ),
        ('ja', Locale('ja'), TextDirection.ltr),
        ('ko', Locale('ko'), TextDirection.ltr),
        ('de', Locale('de'), TextDirection.ltr),
        ('fr', Locale('fr'), TextDirection.ltr),
        ('es', Locale('es'), TextDirection.ltr),
        ('pt', Locale('pt'), TextDirection.ltr),
        ('it', Locale('it'), TextDirection.ltr),
        ('ru', Locale('ru'), TextDirection.ltr),
        ('ar', Locale('ar'), TextDirection.rtl),
      ];

      final f = _Fixture();
      for (final (pref, expectedLocale, expectedDirection) in cases) {
        f.owner.setLocalePreference(pref);
        expect(f.owner.localePreference, pref);
        expect(f.owner.locale.value, expectedLocale);

        late TextDirection observedDirection;
        late AppLocalizations observedL10n;
        await tester.pumpWidget(
          MaterialApp(
            locale: f.owner.locale.value,
            localizationsDelegates: const [
              AppLocalizations.delegate,
              ...GlobalMaterialLocalizations.delegates,
            ],
            supportedLocales: AppLocalizations.supportedLocales,
            home: Scaffold(
              body: Builder(
                builder: (context) {
                  observedDirection = Directionality.of(context);
                  observedL10n = context.l10n;
                  return SettingsWorkspacePage(controller: f.owner);
                },
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(observedDirection, expectedDirection, reason: 'locale=$pref');
        expect(observedL10n.navSettings, isNotEmpty, reason: 'locale=$pref');
        expect(observedL10n.pluginTabLocal, isNotEmpty, reason: 'locale=$pref');
        expect(observedL10n.pluginTabStore, isNotEmpty, reason: 'locale=$pref');
        expect(find.byKey(const ValueKey('language-selector')), findsOneWidget);
        expect(tester.takeException(), isNull);
      }

      // Restore persisted zh_Hant cleanly.
      f.owner.restorePreferences(const PersistedAppSettings(locale: 'zh_Hant'));
      expect(f.owner.localePreference, 'zh_Hant');
      expect(
        f.owner.locale.value,
        const Locale.fromSubtags(languageCode: 'zh', scriptCode: 'Hant'),
      );

      await tester.pumpWidget(const SizedBox());
      await f.close();
    },
  );

  testWidgets(
    'desktop resolution and orientation settings update controller and persist',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(900, 1200));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final f = _Fixture();

      expect(f.owner.importLandscapeOnly, isTrue);
      expect(f.owner.importMinResolution, 'matchDisplay');

      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: const [
            AppLocalizations.delegate,
            ...GlobalMaterialLocalizations.delegates,
          ],
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(body: SettingsWorkspacePage(controller: f.owner)),
        ),
      );
      await tester.pumpAndSettle();

      final resolutionDropdown = find.byKey(
        const ValueKey('import-min-resolution'),
      );
      final landscapeSwitch = find.byKey(
        const ValueKey('import-landscape-only'),
      );
      expect(resolutionDropdown, findsOneWidget);
      expect(landscapeSwitch, findsOneWidget);

      f.owner.setImportMinResolution('qhd');
      f.owner.setImportLandscapeOnly(false);
      await tester.pumpAndSettle();

      expect(f.owner.importMinResolution, 'qhd');
      expect(f.owner.importLandscapeOnly, isFalse);

      // Invalid resolution string is ignored.
      f.owner.setImportMinResolution('invalid');
      expect(f.owner.importMinResolution, 'qhd');

      final semantics = tester.ensureSemantics();
      final dedicationCard = find.byKey(
        const ValueKey('settings-dedication-card'),
      );
      await tester.ensureVisible(dedicationCard);
      expect(dedicationCard, findsOneWidget);
      expect(
        find.descendant(of: dedicationCard, matching: find.byType(CustomPaint)),
        findsWidgets,
      );
      expect(
        find.descendant(of: dedicationCard, matching: find.byType(Text)),
        findsNothing,
      );
      expect(find.bySemanticsLabel('For Vespera'), findsOneWidget);
      expect(tester.takeException(), isNull);

      // Tapping replays the one-shot MG choreography and settles cleanly.
      await tester.tap(dedicationCard);
      await tester.pump();
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);

      // Verify wide two-column layout balances left-column gap cleanly.
      await tester.binding.setSurfaceSize(const Size(1440, 900));
      await tester.pumpAndSettle();
      expect(dedicationCard, findsOneWidget);
      expect(tester.takeException(), isNull);

      // Verify narrow single-column fallback stacks cleanly without overflow.
      await tester.binding.setSurfaceSize(const Size(700, 1200));
      await tester.pumpAndSettle();
      expect(dedicationCard, findsOneWidget);
      expect(tester.takeException(), isNull);

      semantics.dispose();
      await tester.pumpWidget(const SizedBox());
      await f.close();
    },
  );
}
