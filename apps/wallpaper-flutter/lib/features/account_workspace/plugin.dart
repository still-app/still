import 'package:flutter/widgets.dart';

import '../../models/plugin_ui.dart';
import '../../plugins/plugin_contributions.dart';
import 'controller.dart';
import 'views/workspace_page.dart';

final class AccountWorkspacePlugin extends ChangeNotifier
    implements PluginContributionProvider {
  AccountWorkspacePlugin({required this.controller, this.extensions});
  static const id = 'org.still.core.account';
  final AccountWorkspaceController controller;
  final WidgetBuilder? extensions;
  @override
  String get ownerId => id;
  PluginUiRoute get route => const PluginUiRoute(
    pluginId: id,
    pageId: 'account-sync',
    title: {
      'en': 'Account & Sync',
      'zh': '账户与同步',
      'zh-Hant': '帳戶與同步',
      'ja': 'アカウントと同期',
      'ko': '계정 및 동기화',
      'de': 'Konto & Synchronisierung',
      'fr': 'Compte et synchronisation',
      'es': 'Cuenta y sincronización',
      'pt': 'Conta e sincronização',
      'it': 'Account e sincronizzazione',
      'ru': 'Аккаунт и синхронизация',
      'ar': 'الحساب والمزامنة',
    },
    icon: 'account_circle',
    placement: 'navigation',
  );
  @override
  Iterable<PluginPageContribution> get pages => [
    PluginPageContribution(
      route: route,
      order: 9,
      body: (_) =>
          AccountWorkspacePage(controller: controller, extensions: extensions),
    ),
  ];
}
