import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:still_desktop/widgets/material_shell.dart';
import 'package:still_desktop/widgets/still_glass_switch.dart';

import 'support/ui_test_app.dart';

void main() {
  testWidgets('account sync is separated from local settings', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1440, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final syncService = FakeSyncService();
    await tester.pumpWidget(testApp(syncService: syncService));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('打开菜单'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('账户与同步'));
    await tester.pumpAndSettle();
    expect(find.text('尚未登录'), findsOneWidget);
    expect(
      tester
          .widget<StillGlassSwitchListTile>(
            find.widgetWithText(StillGlassSwitchListTile, '云同步'),
          )
          .onChanged,
      isNull,
    );

    await tester.tap(find.byKey(const ValueKey('account-sign-in-button')));
    await tester.pumpAndSettle();
    expect(find.text('Authorized account'), findsOneWidget);
    expect(find.text('still@example.com'), findsNothing);
    expect(find.text('收藏'), findsOneWidget);
    expect(find.text('来源配置'), findsOneWidget);
    expect(find.text('已授权设备'), findsOneWidget);
    expect(find.text('Workstation'), findsOneWidget);
    expect(find.text('Studio PC'), findsOneWidget);
    expect(find.text('此设备'), findsOneWidget);

    await tester.tap(
      find.byKey(const ValueKey('revoke-sync-device-widget-remote-device')),
    );
    await tester.pumpAndSettle();
    expect(find.text('撤销 Studio PC 的授权？'), findsOneWidget);
    await tester.tap(
      find.byKey(
        const ValueKey('confirm-revoke-sync-device-widget-remote-device'),
      ),
    );
    await tester.pumpAndSettle();
    expect(syncService.revokedDeviceIds, ['widget-remote-device']);
    expect(find.text('Studio PC'), findsNothing);

    await tester.tap(find.byTooltip('打开菜单'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('设置'));
    await tester.pumpAndSettle();
    expect(find.text('云同步'), findsNothing);
    expect(find.text('仅在 Wi-Fi 下下载'), findsOneWidget);
    expect(find.text('下载质量'), findsOneWidget);
    expect(find.textContaining('缓存上限'), findsOneWidget);
  });

  testWidgets('exports and permanently deletes only hosted account data', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(1440, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final syncService = FakeAccountDataSyncService();
    await tester.pumpWidget(testApp(syncService: syncService));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('打开菜单'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('账户与同步'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('account-sign-in-button')));
    await tester.pumpAndSettle();
    final appState = tester
        .widget<MaterialStillShell>(find.byType(MaterialStillShell))
        .state;
    final accountPageList = find.descendant(
      of: find.byKey(const ValueKey('page-account-sync')),
      matching: find.byType(ListView),
    );
    await tester.drag(accountPageList, const Offset(0, -700));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('export-account-data')));
    await tester.pumpAndSettle();
    expect(syncService.exportCalls, 1);
    expect(find.textContaining('still-cloud-account.json'), findsOneWidget);

    final deleteButton = find.byKey(const ValueKey('delete-cloud-account'));
    await tester.ensureVisible(deleteButton);
    await tester.pumpAndSettle();
    await tester.tap(deleteButton);
    await tester.pumpAndSettle();
    expect(find.text('永久删除托管账户？'), findsOneWidget);
    expect(
      tester
          .widget<FilledButton>(
            find.byKey(const ValueKey('confirm-delete-cloud-account')),
          )
          .onPressed,
      isNull,
    );
    await tester.enterText(
      find.byKey(const ValueKey('delete-cloud-account-confirmation')),
      'DELETE',
    );
    await tester.pump();
    await tester.tap(
      find.byKey(const ValueKey('confirm-delete-cloud-account')),
    );
    await tester.pumpAndSettle();

    expect(syncService.deleteCalls, 1);
    expect(appState.accountWorkspace.accountDataError, isNull);
    expect(appState.accountWorkspace.accountDataNotice, 'deleted');
    expect(find.text('已删除托管账户数据，本地数据已保留。'), findsOneWidget);
    expect(find.text('尚未登录'), findsOneWidget);
    expect(appState.library.assets, isNotEmpty);
  });

  testWidgets('production shell never simulates an unconfigured sync account', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(1440, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await tester.pumpWidget(testApp());
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('打开菜单'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('账户与同步'));
    await tester.pumpAndSettle();

    expect(find.text('同步服务未配置'), findsOneWidget);
    expect(find.text('still@example.com'), findsNothing);
    expect(
      tester
          .widget<FilledButton>(
            find.byKey(const ValueKey('account-sign-in-button')),
          )
          .onPressed,
      isNull,
    );
  });

  testWidgets('self-hosted sync can be configured entirely inside Still', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(1440, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await tester.pumpWidget(testApp());
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('打开菜单'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('账户与同步'));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('configure-sync-service')));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const ValueKey('sync-cloud-url')),
      'http://127.0.0.1:8080',
    );
    await tester.enterText(
      find.byKey(const ValueKey('sync-oidc-issuer')),
      'http://127.0.0.1:9090',
    );
    await tester.enterText(
      find.byKey(const ValueKey('sync-oidc-client-id')),
      'still-desktop',
    );
    expect(
      find.byKey(const ValueKey('save-sync-configuration')),
      findsOneWidget,
    );
    await tester.tap(find.widgetWithText(TextButton, '取消'));
    await tester.pump();
    final shell = tester.widget<MaterialStillShell>(
      find.byType(MaterialStillShell),
    );
    final configured = await tester.runAsync(
      () => shell.state.accountWorkspace.configureSyncService(
        cloudBaseUrl: 'http://127.0.0.1:8080',
        issuer: 'http://127.0.0.1:9090',
        clientId: 'still-desktop',
      ),
    );
    expect(configured, isTrue);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    expect(shell.state.accountWorkspace.syncBusy, isFalse);
    expect(shell.state.accountWorkspace.syncAvailable, isTrue);
    expect(find.text('尚未登录'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('configure-sync-service')),
      findsOneWidget,
    );
    expect(
      tester
          .widget<FilledButton>(
            find.byKey(const ValueKey('account-sign-in-button')),
          )
          .onPressed,
      isNotNull,
    );
    expect(
      find.byKey(const ValueKey('account-register-button')),
      findsOneWidget,
    );
  });
}
