import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../models/app_state_models.dart';
import '../../platform/portable_paths.dart';
import '../../services/cloud_billing.dart';
import '../../services/sync_coordinator.dart';
import '../../services/sync_service.dart';
import 'cloud_tools.dart';
import 'preferences.dart';
import 'replication.dart';
import 'session.dart';
import 'sync_data.dart';

export 'preferences.dart';

final class AccountWorkspaceController extends ChangeNotifier {
  AccountWorkspaceController({
    required PortablePaths paths,
    required SyncService service,
    required AccountSyncData data,
    required this.onPreferencesChanged,
    required void Function(String, Object) onError,
    void Function(String, Map<String, Object?>)? onNotice,
  }) {
    final coordinator = service is SyncDataService
        ? PortableSyncCoordinator(paths: paths, transport: service)
        : null;
    _session = AccountSession(
      service: service,
      paths: paths,
      coordinator: coordinator,
      onError: onError,
    );
    _replication = AccountReplication(
      session: _session,
      data: data,
      preferences: () => _preferences,
    );
    _tools = AccountCloudTools(session: _session, onNotice: onNotice);
    _session.addListener(_changed);
    _replication.addListener(_changed);
    _tools.addListener(_changed);
  }
  late final AccountSession _session;
  late final AccountReplication _replication;
  late final AccountCloudTools _tools;
  final void Function(AccountSyncPreferences) onPreferencesChanged;
  final configurationDraft = AccountConfigurationDraft();
  AccountSyncPreferences _preferences = AccountSyncPreferences();
  bool _disposed = false;
  final Set<Future<void>> _pending = {};
  Timer? _checkoutPollTimer;
  int _checkoutPollTicks = 0;
  DateTime? _lastResumeBillingRefreshAt;
  bool get checkoutPolling => _checkoutPollTimer != null;
  Future<T> _track<T>(Future<T> operation) {
    final settled = operation.then<void>(
      (_) {},
      onError: (Object _, StackTrace __) {},
    );
    _pending.add(settled);
    unawaited(settled.whenComplete(() => _pending.remove(settled)));
    return operation;
  }

  AccountSyncPreferences get preferences => _preferences;
  bool get accepting => _session.accepting;
  bool get signedIn => _session.signedIn;
  bool get syncEnabled => signedIn && _preferences.enabled;
  bool get syncAvailable => _session.service.available;
  bool get syncConfigurable => _session.service is ConfigurableSyncService;
  bool get supportsServerProbe => _session.service is PasswordAuthSyncService;
  SyncAuthMode get configuredAuthMode => switch (_session.service) {
    final PasswordAuthSyncService service => service.configuredAuthMode,
    _ => SyncAuthMode.oidc,
  };
  SyncServiceConfiguration? get currentConfiguration =>
      switch (_session.service) {
        final PasswordAuthSyncService service => service.currentConfiguration,
        _ => null,
      };
  SyncServerInfo? get serverInfo => switch (_session.service) {
    final PasswordAuthSyncService service => service.serverInfo,
    _ => null,
  };
  List<String> get socialLoginProviders =>
      serverInfo?.socialProviders ?? const <String>[];
  bool get isOfficialCloud =>
      currentConfiguration?.isOfficialCloud == true && !isSelfHostedMode;
  bool get isSelfHostedMode =>
      configuredAuthMode == SyncAuthMode.password ||
      serverInfo?.isSelfHosted == true ||
      syncPlanName == 'self_hosted';
  bool get hasSyncEntitlement {
    if (!signedIn) return false;
    if (isSelfHostedMode) return true;
    final billing = _tools.billing;
    if (billing?.hasActiveSubscription == true || billing?.lifetime == true) {
      return true;
    }
    final plan = syncPlanName?.toLowerCase();
    if (plan == 'lifetime' || plan == 'preview' || plan == 'self_hosted') {
      return true;
    }
    if (plan == 'free') return false;
    return billing == null || !billing.available;
  }

  bool get authBusy => _session.busy || !accepting;
  bool get syncing => _replication.syncing;
  bool get syncBusy => _session.busy || _replication.syncing || !accepting;
  bool get syncApplyingRemote => _replication.applyingRemote;
  String? get syncError => _session.error ?? _replication.error;
  String? get syncAccountDisplayName => _session.account?.displayName;
  String? get syncAccountId => _session.account?.accountId;
  String? get syncPlanName => _session.account?.planName;
  DateTime? get lastSyncAt => _replication.lastSyncAt;
  int get syncDeviceCount => syncDevices.length;
  List<SyncDevice> get allSyncDevices => signedIn ? _tools.allDevices : const [];
  List<SyncDevice> get syncDevices => signedIn ? _tools.devices : const [];
  bool get syncDevicesBusy => _tools.devicesBusy;
  String? get syncDevicesError => _tools.devicesError;
  String? get currentSyncDeviceId => _tools.currentDeviceId;
  bool isCurrentSyncDevice(String id) => id == currentSyncDeviceId;
  bool isRevokingSyncDevice(String id) => _tools.revoking(id);
  bool get billingSupported =>
      signedIn &&
      _session.service is CloudBilling &&
      !isSelfHostedMode &&
      _tools.billing?.available == true;
  CloudBillingStatus? get billingStatus => _tools.billing;
  String? get billingError => _tools.billingError;
  bool get accountDataAvailable =>
      signedIn && _session.service is AccountDataSyncService;
  bool get accountDataBusy => _tools.accountBusy;
  String? get accountDataError => _tools.accountError;
  String? get accountDataNotice => _tools.accountNotice;

  void restorePreferences(AccountSyncPreferences value) {
    _preferences = value;
    _changed();
  }

  void _savePreferences(AccountSyncPreferences value) {
    _preferences = value;
    onPreferencesChanged(value);
    _changed();
  }

  void setSyncEnabled(bool value) {
    if (!accepting || !signedIn) return;
    _savePreferences(_preferences.copyWith(enabled: value));
    if (value)
      _replication.schedule(Duration.zero);
    else
      _replication.cancel();
  }

  bool syncCategoryEnabled(SyncCategory category) =>
      _preferences.categories[category] == true;
  void setSyncCategory(SyncCategory category, bool value) {
    if (!accepting || !syncEnabled) return;
    _savePreferences(
      _preferences.copyWith(
        categories: {..._preferences.categories, category: value},
      ),
    );
    if (value) _replication.schedule(Duration.zero);
  }

  Future<void> initialize() =>
      !accepting ? Future.value() : _track(_initialize());
  Future<void> _initialize() async {
    await _session.restore();
    if (syncAvailable && !_disposed) {
      unawaited(_session.refreshServerInfo());
    }
    try {
      await _replication.initialize();
    } catch (failure) {
      _session.error = failure.toString();
      _session.onError('journal_restore_failed', failure);
    }
    await _tools.initialize();
    _changed();
  }

  void startBackground() => _replication.start();
  void notifyLocalChange() => _replication.schedule();
  void notifyRoutineLocalChange() => _replication.scheduleRoutine();
  Future<void> signIn({bool register = false, String? idpHint}) =>
      _track(_signIn(register: register, idpHint: idpHint));
  Future<void> _signIn({bool register = false, String? idpHint}) async {
    if (!syncAvailable) return;
    if (await _session.signIn(register: register, idpHint: idpHint)) {
      await _afterSignIn();
    }
  }

  Future<bool> signInWithPassword({
    required String email,
    required String password,
  }) => _track(_signInWithPassword(email: email, password: password));

  Future<bool> _signInWithPassword({
    required String email,
    required String password,
  }) async {
    if (!syncAvailable) return false;
    final ok = await _session.signInWithPassword(
      email: email,
      password: password,
    );
    if (ok) await _afterSignIn();
    return ok;
  }

  Future<bool> registerWithPassword({
    required String email,
    required String password,
    String? inviteCode,
    String? displayName,
  }) => _track(
    _registerWithPassword(
      email: email,
      password: password,
      inviteCode: inviteCode,
      displayName: displayName,
    ),
  );

  Future<bool> _registerWithPassword({
    required String email,
    required String password,
    String? inviteCode,
    String? displayName,
  }) async {
    if (!syncAvailable) return false;
    final ok = await _session.registerWithPassword(
      email: email,
      password: password,
      inviteCode: inviteCode,
      displayName: displayName,
    );
    if (ok) await _afterSignIn();
    return ok;
  }

  Future<void> _afterSignIn() async {
    _stopCheckoutPolling();
    _lastResumeBillingRefreshAt = null;
    _replication.reset();
    _tools.clear();
    await _tools.initialize();
    if (hasSyncEntitlement) {
      _savePreferences(_preferences.copyWith(enabled: true));
      _replication.schedule(Duration.zero);
    } else {
      _savePreferences(_preferences.copyWith(enabled: false));
      if (_tools.billing?.checkoutPending == true) {
        _startCheckoutPolling();
      }
    }
  }

  Future<SyncServerInfo> probeSyncServer(
    String cloudBaseUrl, {
    bool allowInsecurePrivateNetwork = false,
  }) => _session.probeServer(
    cloudBaseUrl,
    allowInsecurePrivateNetwork: allowInsecurePrivateNetwork,
  );

  Future<void> signOut() => _track(_signOut());
  Future<void> _signOut() async {
    if (!accepting || _session.busy) return;
    _stopCheckoutPolling();
    _lastResumeBillingRefreshAt = null;
    _replication.cancel();
    await _replication.pending;
    if (await _session.signOut()) {
      _replication.reset();
      _tools.clear();
      _savePreferences(_preferences.copyWith(enabled: false));
    }
  }

  Future<bool> configureSyncService({
    required String cloudBaseUrl,
    SyncAuthMode authMode = SyncAuthMode.oidc,
    String issuer = '',
    String clientId = '',
    bool allowInsecurePrivateNetwork = false,
  }) => _track(
    _configureSyncService(
      cloudBaseUrl: cloudBaseUrl,
      authMode: authMode,
      issuer: issuer,
      clientId: clientId,
      allowInsecurePrivateNetwork: allowInsecurePrivateNetwork,
    ),
  );
  Future<bool> _configureSyncService({
    required String cloudBaseUrl,
    required SyncAuthMode authMode,
    required String issuer,
    required String clientId,
    required bool allowInsecurePrivateNetwork,
  }) async {
    if (!accepting || _session.busy) return false;
    _replication.cancel();
    await _replication.pending;
    final success = await _session.configure(
      SyncServiceConfiguration(
        cloudBaseUrl: cloudBaseUrl,
        authMode: authMode,
        issuer: issuer,
        clientId: clientId,
        allowInsecurePrivateNetwork: allowInsecurePrivateNetwork,
      ),
    );
    if (success) {
      _replication.reset();
      _tools.clear();
      _savePreferences(_preferences.copyWith(enabled: false));
      unawaited(_session.refreshServerInfo());
    }
    return success;
  }

  Future<void> synchronizeNow() => _track(_synchronizeNow());
  Future<void> _synchronizeNow() async {
    if (!accepting) return;
    _session.error = null;
    await _replication.synchronize(manual: true);
  }

  Future<void> refreshSyncDevices() => _track(_tools.refreshDevices());
  Future<bool> revokeSyncDevice(String id) => _track(_tools.revoke(id));
  Future<void> exportCloudAccountData() => _track(_tools.export());
  Future<bool> deleteCloudAccount() => _track(_deleteCloudAccount());
  Future<bool> _deleteCloudAccount() async {
    if (!accepting || _session.busy) return false;
    _replication.cancel();
    await _replication.pending;
    final success = await _tools.delete();
    if (success) {
      _replication.reset();
      _savePreferences(_preferences.copyWith(enabled: false));
    }
    return success;
  }

  Future<void> refreshBilling({bool silent = false}) =>
      _track(_refreshBilling(silent: silent));

  Future<void> _refreshBilling({required bool silent}) async {
    final wasEntitled = hasSyncEntitlement;
    final ok = await _tools.billingOperation(refresh: true, silent: silent);
    if (!ok || _disposed) return;
    if (hasSyncEntitlement) {
      _stopCheckoutPolling();
      if (!wasEntitled || _replication.error == 'sync_entitlement_required') {
        _replication.error = null;
        if (!_preferences.enabled) {
          _savePreferences(_preferences.copyWith(enabled: true));
        }
        _replication.schedule(Duration.zero);
      }
    } else if (_tools.billing?.checkoutPending == true &&
        _checkoutPollTimer == null) {
      _startCheckoutPolling();
    }
  }

  Future<void> openSubscriptionCheckout() => _track(_openCheckout());

  Future<void> _openCheckout() async {
    final opened = await _tools.billingOperation();
    if (opened && !_disposed && !hasSyncEntitlement) {
      _startCheckoutPolling();
    }
  }

  Future<void> openSubscriptionPortal() =>
      _track(_tools.billingOperation(manage: true));

  void handleAppResumed() {
    if (_disposed || !accepting || !signedIn) return;
    if (!hasSyncEntitlement &&
        (_checkoutPollTimer != null ||
            _tools.billing?.checkoutPending == true ||
            billingSupported)) {
      final now = DateTime.now();
      if (_lastResumeBillingRefreshAt != null &&
          now.difference(_lastResumeBillingRefreshAt!) <
              const Duration(seconds: 15)) {
        return;
      }
      _lastResumeBillingRefreshAt = now;
      unawaited(refreshBilling(silent: true));
    }
  }

  void _startCheckoutPolling() {
    _checkoutPollTimer?.cancel();
    _checkoutPollTicks = 0;
    _checkoutPollTimer = Timer.periodic(const Duration(seconds: 3), (_) {
      _checkoutPollTicks++;
      if (_disposed ||
          !signedIn ||
          hasSyncEntitlement ||
          _checkoutPollTicks > 40) {
        _stopCheckoutPolling();
        return;
      }
      unawaited(refreshBilling(silent: true));
    });
    _changed();
  }

  void _stopCheckoutPolling() {
    if (_checkoutPollTimer == null) return;
    _checkoutPollTimer?.cancel();
    _checkoutPollTimer = null;
    _checkoutPollTicks = 0;
    _changed();
  }

  void abortNetworkForQuit() {
    _stopCheckoutPolling();
    _replication.cancel();
    if (_session.service case final PortableOidcSyncService service) {
      service.close(force: true);
    }
  }

  Future<void> suspend() async {
    _stopCheckoutPolling();
    _replication.cancel();
    final sessionDrain = _session.suspend();
    await Future.wait<void>([
      sessionDrain,
      _replication.pending,
      ..._pending.toList(),
    ]);
  }

  void resume() {
    _session.resume();
    _replication.schedule();
  }

  void _changed() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _checkoutPollTimer?.cancel();
    _checkoutPollTimer = null;
    _session.removeListener(_changed);
    _replication.removeListener(_changed);
    _tools.removeListener(_changed);
    _replication.dispose();
    _tools.dispose();
    _session.dispose();
    super.dispose();
  }
}
