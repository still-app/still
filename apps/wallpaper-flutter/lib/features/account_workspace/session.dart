import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../../platform/portable_paths.dart';
import '../../services/sync_coordinator.dart';
import '../../services/sync_service.dart';

/// One admission boundary for all requests sharing an authenticated account.
/// It drains accepted work; it never queues a second transport or token writer.
final class AccountSession extends ChangeNotifier {
  AccountSession({
    required this.service,
    required this.paths,
    required this.coordinator,
    required this.onError,
  });
  final SyncService service;
  final PortablePaths paths;
  final PortableSyncCoordinator? coordinator;
  final void Function(String, Object) onError;
  SyncAccountSession? account;
  String? error;
  Completer<void>? _operation;
  bool _accepting = true, _disposed = false;
  bool get accepting => _accepting && !_disposed;
  bool get signedIn => account != null;
  bool get busy => _operation != null;
  Future<void> get pending => _operation?.future ?? Future.value();

  Future<T> run<T>(Future<T> Function() action) async {
    if (!accepting) throw StateError('account_workspace_suspended');
    if (busy) throw StateError('account_workspace_busy');
    final operation = Completer<void>();
    _operation = operation;
    changed();
    try {
      return await action();
    } finally {
      _operation = null;
      operation.complete();
      changed();
    }
  }

  Future<bool> authorize(String event, Future<void> Function() action) async {
    if (!accepting || busy) return false;
    error = null;
    try {
      await run(action);
      return true;
    } catch (failure) {
      error = failure is SyncServiceException
          ? failure.code
          : failure.toString();
      onError(event, failure);
      changed();
      return false;
    }
  }

  Future<void> restore() async {
    if (!service.available) return;
    await authorize('session_restore_failed', () async {
      account = await service.restoreSession();
    });
  }

  Future<bool> signIn({bool register = false, String? idpHint}) =>
      authorize('sign_in_failed', () async {
        final current = service;
        final accountSession = current is OidcSignInWithOptionsSyncService
            ? await current.signInWithOptions(
                register: register,
                idpHint: idpHint,
              )
            : await current.signIn();
        await _finishSignIn(accountSession);
      });

  Future<void> refreshServerInfo() async {
    final refreshable = service;
    if (!refreshable.available ||
        refreshable is! ServerInfoRefreshableSyncService) {
      return;
    }
    await refreshable.refreshConfiguredServerInfo();
    changed();
  }

  Future<bool> signInWithPassword({
    required String email,
    required String password,
  }) async {
    final passwordService = service;
    if (passwordService is! PasswordAuthSyncService) return false;
    return authorize(
      'sign_in_failed',
      () async => _finishSignIn(
        await passwordService.signInWithPassword(
          email: email,
          password: password,
        ),
      ),
    );
  }

  Future<bool> registerWithPassword({
    required String email,
    required String password,
    String? inviteCode,
    String? displayName,
  }) async {
    final passwordService = service;
    if (passwordService is! PasswordAuthSyncService) return false;
    return authorize(
      'register_failed',
      () async => _finishSignIn(
        await passwordService.registerWithPassword(
          email: email,
          password: password,
          inviteCode: inviteCode,
          displayName: displayName,
        ),
      ),
    );
  }

  Future<SyncServerInfo> probeServer(
    String cloudBaseUrl, {
    bool allowInsecurePrivateNetwork = false,
  }) async {
    final passwordService = service;
    if (passwordService is! PasswordAuthSyncService) {
      throw const SyncServiceException('service_not_configured');
    }
    final info = await passwordService.probeServer(
      cloudBaseUrl,
      allowInsecurePrivateNetwork: allowInsecurePrivateNetwork,
    );
    changed();
    return info;
  }

  Future<void> _finishSignIn(SyncAccountSession next) async {
    try {
      final file = paths.syncStateFile;
      if (File(file).existsSync() ||
          File('$file.tmp').existsSync() ||
          File('$file.bak').existsSync()) {
        await coordinator?.resetAccountState();
      }
    } catch (failure) {
      await service.signOut().onError((_, __) {});
      onError('account_journal_reset_failed', failure);
      throw const SyncServiceException('local_sync_journal_reset_failed');
    }
    account = next;
  }

  Future<bool> signOut() => authorize('sign_out_failed', () async {
    await service.signOut();
    account = null;
    await coordinator?.resetAccountState();
  });

  Future<bool> configure(SyncServiceConfiguration configuration) async {
    final configurable = service;
    if (configurable is! ConfigurableSyncService) return false;
    return authorize('configuration_failed', () async {
      await configurable.configure(configuration);
      account = null;
      await coordinator?.resetAccountState();
    });
  }

  void reauthorize(Object failure) {
    if (failure is SyncServiceException && failure.reauthorizationRequired)
      account = null;
  }

  void changed() {
    if (!_disposed) notifyListeners();
  }

  Future<void> suspend() {
    _accepting = false;
    changed();
    return pending;
  }

  void resume() {
    if (!_disposed) {
      _accepting = true;
      changed();
    }
  }

  @override
  void dispose() {
    _accepting = false;
    _disposed = true;
    super.dispose();
  }
}
