import 'dart:async';
import 'dart:io';
import 'dart:math';

import '../platform/portable_paths.dart';
import 'cloud_billing.dart';
import 'external_link.dart';
import 'sync/http_transport.dart';
import 'sync/models.dart';
import 'sync/oidc_client.dart';
import 'sync/password_auth_client.dart';
import 'sync/portable_store.dart';

export 'sync/models.dart'
    show
        AccountDataSyncService,
        ConfigurableSyncService,
        ExternalUriLauncher,
        LongPollSyncDataService,
        OidcSignInWithOptionsSyncService,
        PasswordAuthSyncService,
        RemoteSyncChange,
        ServerInfoRefreshableSyncService,
        SyncAccountExportInfo,
        SyncAccountSession,
        SyncAuthMode,
        SyncChange,
        SyncDataService,
        SyncDevice,
        SyncPullResult,
        SyncPushResult,
        SyncServerInfo,
        SyncServerOidcInfo,
        SyncService,
        SyncServiceConfiguration,
        SyncServiceException,
        UnavailableSyncService;

/// Dual-mode OIDC PKCE and self-hosted password client + Still Cloud transport.
///
/// Configuration lives in `data/sync/service.json`; refresh tokens and the
/// stable device ID live in `data/permissions`. No browser cookie, token, or
/// absolute wallpaper path is placed in the sync journal.
final class PortableOidcSyncService
    implements
        SyncDataService,
        LongPollSyncDataService,
        ConfigurableSyncService,
        PasswordAuthSyncService,
        OidcSignInWithOptionsSyncService,
        ServerInfoRefreshableSyncService,
        AccountDataSyncService,
        CloudBilling {
  PortableOidcSyncService({
    required this.paths,
    ExternalUriLauncher? openExternal,
    HttpClient Function()? httpClientFactory,
    DateTime Function()? clock,
    String Function()? hardwareDeviceIdProvider,
  }) : _openExternal = openExternal ?? ExternalLink.open {
    final resolvedClock = clock ?? DateTime.now;
    _store = SyncPortableStore(
      paths: paths,
      clock: resolvedClock,
      hardwareDeviceIdProvider: hardwareDeviceIdProvider,
    );
    _transport = SyncHttpTransport(
      httpClientFactory: httpClientFactory ?? HttpClient.new,
      clock: resolvedClock,
    );
    _oidc = OidcAuthClient(
      transport: _transport,
      openExternal: _openExternal,
      clock: resolvedClock,
    );
    _passwordAuth = PasswordAuthClient(
      transport: _transport,
      clock: resolvedClock,
    );
    _deviceId = _store.loadOrCreateDeviceIdSync();
  }

  static final _legacyUuidV4Pattern = RegExp(
    r'^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$',
    caseSensitive: false,
  );

  static bool _isGenericDeviceName(String name) =>
      name.isEmpty ||
      name == 'localhost' ||
      name == 'localhost.localdomain' ||
      name.startsWith('still ');

  static const configurationSchemaVersion =
      SyncPortableStore.configurationSchemaVersion;
  static const sessionSchemaVersion = SyncPortableStore.sessionSchemaVersion;
  static const _clientVersion = '0.1.5';

  final PortablePaths paths;
  final ExternalUriLauncher _openExternal;
  late final SyncPortableStore _store;
  late final SyncHttpTransport _transport;
  late final OidcAuthClient _oidc;
  late final PasswordAuthClient _passwordAuth;
  late String _deviceId;
  StoredSyncSession? _storedSession;
  Future<StoredSyncSession>? _inflightRefresh;
  Uri? _cachedCloudBaseUrl;
  SyncServerInfo? _serverInfo;

  @override
  bool get available => _store.available;

  Uri? get cachedCloudBaseUrl => _cachedCloudBaseUrl;

  @override
  String get deviceId => _deviceId;

  @override
  SyncAuthMode get configuredAuthMode =>
      _store.readConfigurationSync()?.authMode ?? SyncAuthMode.oidc;

  @override
  SyncServiceConfiguration? get currentConfiguration =>
      _store.readConfigurationSync()?.toServiceConfiguration();

  @override
  SyncServerInfo? get serverInfo => _serverInfo;

  Duration get serverClockOffset => _transport.serverClockOffset;

  void close({bool force = false}) => _transport.close(force: force);

  Future<({Uri baseUrl, String accessToken})> resolveAuthorizedEndpoint({
    bool forceRefresh = false,
  }) async {
    final configuration = await _store.loadConfiguration();
    _cachedCloudBaseUrl = configuration.cloudBaseUrl;
    var session = await _ensureActiveSession();
    if (forceRefresh) {
      session = await _refreshAndPersist(session);
    }
    return (
      baseUrl: configuration.cloudBaseUrl,
      accessToken: session.accessToken,
    );
  }

  @override
  Future<SyncServerInfo> probeServer(
    String cloudBaseUrl, {
    bool allowInsecurePrivateNetwork = false,
  }) async {
    final info = await _passwordAuth.probeServer(
      cloudBaseUrl,
      allowInsecurePrivateNetwork: allowInsecurePrivateNetwork,
    );
    _serverInfo = info;
    return info;
  }

  @override
  Future<SyncAccountSession?> restoreSession() async {
    if (!available) return null;
    try {
      final configuration = await _store.loadConfiguration();
      _cachedCloudBaseUrl = configuration.cloudBaseUrl;
      unawaited(
        _passwordAuth
            .probeServer(
              configuration.cloudBaseUrl.toString(),
              allowInsecurePrivateNetwork:
                  configuration.allowInsecurePrivateNetwork,
            )
            .then<void>((info) => _serverInfo = info)
            .catchError((Object _) {}),
      );
    } on Object {
      // Missing/invalid configuration is handled by signIn/configure.
    }
    final stored = await _store.readSession();
    if (stored == null) return null;
    _storedSession = stored;
    if (!_oidc.tokenNeedsRefresh(stored)) return stored.account;
    if (stored.refreshToken == null || stored.refreshToken!.isEmpty) {
      await _store.deleteSession();
      return null;
    }
    try {
      final refreshed = await _refreshAndPersist(stored);
      return refreshed.account;
    } on SyncServiceException catch (error) {
      if (error.code == 'invalid_grant' || error.reauthorizationRequired) {
        await _store.deleteSession();
        return null;
      }
      // A temporary network failure must not forget a remembered grant or
      // prompt the user again. The next authenticated request retries refresh.
      return stored.account;
    } on SocketException {
      return stored.account;
    }
  }

  @override
  Future<SyncServerInfo?> refreshConfiguredServerInfo() async {
    if (!available) return null;
    try {
      final configuration = await _store.loadConfiguration();
      _cachedCloudBaseUrl = configuration.cloudBaseUrl;
      return await probeServer(
        configuration.cloudBaseUrl.toString(),
        allowInsecurePrivateNetwork: configuration.allowInsecurePrivateNetwork,
      );
    } on Object {
      return _serverInfo;
    }
  }

  @override
  Future<SyncAccountSession> signIn() => signInWithOptions();

  @override
  Future<SyncAccountSession> signInWithOptions({
    bool register = false,
    String? idpHint,
  }) async {
    final configuration = await _store.loadConfiguration();
    _cachedCloudBaseUrl = configuration.cloudBaseUrl;
    if (configuration.authMode == SyncAuthMode.password) {
      throw const SyncServiceException('password_credentials_required');
    }
    final token = await _oidc.authorize(
      configuration,
      register: register,
      idpHint: idpHint,
    );
    return _completeInteractiveSignIn(configuration, token);
  }

  @override
  Future<SyncAccountSession> signInWithPassword({
    required String email,
    required String password,
  }) async {
    final configuration = await _store.loadConfiguration();
    _cachedCloudBaseUrl = configuration.cloudBaseUrl;
    final token = await _passwordAuth.login(
      configuration,
      email: email,
      password: password,
    );
    return _completeInteractiveSignIn(configuration, token);
  }

  @override
  Future<SyncAccountSession> registerWithPassword({
    required String email,
    required String password,
    String? inviteCode,
    String? displayName,
  }) async {
    final configuration = await _store.loadConfiguration();
    _cachedCloudBaseUrl = configuration.cloudBaseUrl;
    final token = await _passwordAuth.register(
      configuration,
      email: email,
      password: password,
      inviteCode: inviteCode,
      displayName: displayName,
    );
    return _completeInteractiveSignIn(configuration, token);
  }

  Future<SyncAccountSession> _completeInteractiveSignIn(
    SyncEndpointConfiguration configuration,
    StoredSyncSession token,
  ) async {
    _storedSession = token;
    final account = await _transport.fetchAccountSession(
      configuration,
      bearerToken: token.accessToken,
    );
    final hydrated = token.copyWith(account: account);
    _storedSession = hydrated;
    await _transport.registerDevice(
      configuration,
      bearerToken: hydrated.accessToken,
      deviceId: _deviceId,
      clientVersion: _clientVersion,
      reactivate: true,
    );
    await _store.writeSession(hydrated);
    await reconcileDevices().catchError((Object _) => const <SyncDevice>[]);
    return hydrated.account;
  }

  @override
  Future<void> signOut() async {
    final previous = _storedSession ?? await _store.readSession();
    _storedSession = null;
    if (previous?.refreshToken case final refreshToken?
        when refreshToken.isNotEmpty) {
      try {
        final configuration = await _store.loadConfiguration();
        if (configuration.authMode == SyncAuthMode.password) {
          await _passwordAuth.logout(configuration, refreshToken);
        }
      } on Object {
        // Best-effort remote logout must not block local sign-out.
      }
    }
    await _store.deleteSession();
    _transport.close(force: false);
  }

  @override
  Future<void> configure(SyncServiceConfiguration configuration) async {
    final value = _store.parseConfiguration(configuration);
    _cachedCloudBaseUrl = value.cloudBaseUrl;
    await signOut();
    await _store.writeConfiguration(value);
    _oidc.clearMetadataCache();
  }

  @override
  Future<SyncPushResult> pushChanges(List<SyncChange> changes) async {
    if (changes.isEmpty || changes.length > 100) {
      throw const SyncServiceException('invalid_push_batch');
    }
    final response = await _cloudJson(
      'POST',
      '/v1/sync/push',
      body: {
        'deviceId': _deviceId,
        'changes': changes.map((change) => change.toJson()).toList(),
      },
    );
    final accepted = requiredSyncList(response, 'accepted')
        .map((value) => requiredSyncMap(value, fieldName: 'accepted item'))
        .map((value) => requiredSyncString(value, 'clientChangeId'))
        .toSet();
    return SyncPushResult(
      cursor: requiredSyncInt(response, 'cursor'),
      acceptedIds: Set.unmodifiable(accepted),
    );
  }

  @override
  Future<SyncPullResult> pullChanges({
    required int cursor,
    int limit = 200,
  }) async {
    final response = await _cloudJson(
      'GET',
      '/v1/sync/pull',
      query: {
        'deviceId': _deviceId,
        'cursor': '${max(0, cursor)}',
        'limit': '${limit.clamp(1, 500)}',
      },
    );
    final changes = requiredSyncList(response, 'changes')
        .map((value) => requiredSyncMap(value, fieldName: 'change'))
        .map(RemoteSyncChange.fromJson)
        .toList(growable: false);
    return SyncPullResult(
      cursor: requiredSyncInt(response, 'cursor'),
      hasMore: response['hasMore'] == true,
      changes: changes,
    );
  }

  @override
  Future<bool> waitForRemoteChanges({
    required int cursor,
    int waitSeconds = 20,
    void Function(void Function())? registerAbort,
  }) async {
    final clampedWait = waitSeconds.clamp(1, 25);
    final response = await _cloudJson(
      'GET',
      '/v1/sync/pull',
      query: {
        'deviceId': _deviceId,
        'cursor': '${max(0, cursor)}',
        'limit': '1',
        'waitSeconds': '$clampedWait',
      },
      timeout: Duration(seconds: clampedWait + 15),
      registerAbort: registerAbort,
    );
    final changes = requiredSyncList(response, 'changes');
    return changes.isNotEmpty || response['hasMore'] == true;
  }

  @override
  Future<List<SyncDevice>> listDevices() async {
    final response = await _cloudJsonValue('GET', '/v1/devices');
    if (response is! List) {
      throw const SyncServiceException('invalid_server_response');
    }
    return response
        .map((value) => requiredSyncMap(value, fieldName: 'device'))
        .map(SyncDevice.fromJson)
        .toList(growable: false);
  }

  @override
  Future<void> revokeDevice(String id) async {
    if (id == _deviceId) {
      throw const SyncServiceException('cannot_revoke_current_device');
    }
    await _cloudJsonValue(
      'DELETE',
      '/v1/devices/${Uri.encodeComponent(id)}',
      allowEmpty: true,
    );
  }

  /// Reconciles cloud registration for the current deterministic device ID:
  /// refuses to silently revive a revoked device, ensures the canonical ID is
  /// registered when missing, and revokes legacy UUIDv4 self-duplicates left
  /// behind by older versions on this machine.
  Future<List<SyncDevice>> reconcileDevices() async {
    var devices = await listDevices();
    final current = devices.where((d) => d.id == _deviceId).firstOrNull;
    if (current != null && current.revoked) {
      throw const SyncServiceException(
        'device_revoked',
        statusCode: HttpStatus.forbidden,
        reauthorizationRequired: true,
      );
    }
    var mutated = false;
    if (current == null) {
      await _registerCurrentDevice(reactivate: false);
      mutated = true;
    }

    final superseded = _store.supersededDeviceId;
    final localCert = _store.readLocalLanCertificateSha256Sync();
    final localHost = _transport.deviceName().trim().toLowerCase();
    final localPlatform = Platform.operatingSystem.toLowerCase();

    for (final d in devices) {
      if (d.revoked || d.id == _deviceId) continue;
      final rawCertPin = d.p2pMetadata?['certificateSha256'];
      final certPin =
          rawCertPin is String && rawCertPin.trim().isNotEmpty
          ? rawCertPin.trim().toLowerCase()
          : null;
      final isLegacySelfDuplicate =
          (superseded != null && d.id == superseded) ||
          (_legacyUuidV4Pattern.hasMatch(d.id) &&
              d.platform.trim().toLowerCase() == localPlatform &&
              ((localCert != null && certPin == localCert) ||
                  (!_isGenericDeviceName(localHost) &&
                      d.name.trim().toLowerCase() == localHost)));
      if (!isLegacySelfDuplicate) continue;
      try {
        await revokeDevice(d.id);
        mutated = true;
      } on SyncServiceException catch (error) {
        if (error.statusCode != HttpStatus.notFound) rethrow;
      }
    }
    if (superseded != null) {
      await _store.clearSupersededDeviceId();
    }
    return mutated ? await listDevices() : devices;
  }

  Future<void> _registerCurrentDevice({
    Map<String, Object?>? p2pMetadata,
    bool reactivate = false,
  }) async {
    final configuration = await _store.loadConfiguration();
    _cachedCloudBaseUrl = configuration.cloudBaseUrl;
    final session = await _ensureActiveSession();
    try {
      await _transport.registerDevice(
        configuration,
        bearerToken: session.accessToken,
        deviceId: _deviceId,
        clientVersion: _clientVersion,
        p2pMetadata: p2pMetadata,
        reactivate: reactivate,
      );
    } on SyncServiceException catch (error) {
      if (error.statusCode != HttpStatus.unauthorized) rethrow;
      final refreshed = await _refreshAndPersist(session);
      await _transport.registerDevice(
        configuration,
        bearerToken: refreshed.accessToken,
        deviceId: _deviceId,
        clientVersion: _clientVersion,
        p2pMetadata: p2pMetadata,
        reactivate: reactivate,
      );
    }
  }

  Future<void> publishDeviceP2pMetadata(Map<String, Object?> metadata) async {
    if (!available) return;
    await _registerCurrentDevice(p2pMetadata: metadata, reactivate: false);
  }

  @override
  Future<SyncAccountExportInfo> exportAccountData() async =>
      _transport.exportAccountData(
        configuration: await _store.loadConfiguration(),
        paths: paths,
        resolveSession: _ensureActiveSession,
        refreshSession: _refreshAndPersist,
      );

  @override
  Future<void> deleteCloudAccount() async {
    await _cloudJsonValue(
      'DELETE',
      '/v1/account',
      query: const {'confirm': 'DELETE'},
      allowEmpty: true,
    );
    _storedSession = null;
    await _store.deleteSession();
    _transport.close(force: false);
  }

  @override
  Future<CloudBillingStatus> billingStatus() async =>
      CloudBillingStatus.fromJson(await _cloudJson('GET', '/v1/billing'));

  @override
  Future<void> openCheckout() => _openBilling('/v1/billing/checkout');

  @override
  Future<void> openBillingPortal() => _openBilling('/v1/billing/portal');

  Future<void> _openBilling(String path) async {
    final response = await _cloudJson('POST', path);
    final url = Uri.tryParse(requiredSyncString(response, 'url'));
    if (url == null ||
        url.scheme != 'https' ||
        url.host.isEmpty ||
        url.userInfo.isNotEmpty ||
        !await _openExternal(url.toString())) {
      throw const SyncServiceException('billing_unavailable');
    }
  }

  @override
  Future<void> refreshAccount() async {
    final account = await _cloudJson('GET', '/v1/account');
    final entitlement = await _cloudJson('GET', '/v1/entitlement');
    final current = _storedSession ?? await _store.readSession();
    if (current == null) {
      throw const SyncServiceException('reauthorization_required');
    }
    final updated = current.copyWith(
      account: _transport.parseAccountSession(account, entitlement),
    );
    _storedSession = updated;
    await _store.writeSession(updated);
  }

  Future<Map<String, Object?>> _cloudJson(
    String method,
    String path, {
    Map<String, String>? query,
    Map<String, Object?>? body,
    Duration timeout = const Duration(seconds: 15),
    void Function(void Function())? registerAbort,
  }) async {
    final uri = await _cloudEndpoint(path, query: query);
    return _transport.authorizedJson(
      method,
      uri,
      resolveSession: _ensureActiveSession,
      refreshSession: _refreshAndPersist,
      body: body,
      timeout: timeout,
      registerAbort: registerAbort,
    );
  }

  Future<Object?> _cloudJsonValue(
    String method,
    String path, {
    Map<String, String>? query,
    Map<String, Object?>? body,
    bool allowEmpty = false,
  }) async {
    final uri = await _cloudEndpoint(path, query: query);
    return _transport.authorizedJsonValue(
      method,
      uri,
      resolveSession: _ensureActiveSession,
      refreshSession: _refreshAndPersist,
      body: body,
      allowEmpty: allowEmpty,
    );
  }

  Future<Uri> _cloudEndpoint(String path, {Map<String, String>? query}) async {
    final uri = _transport.cloudUri(await _store.loadConfiguration(), path);
    return query == null ? uri : uri.replace(queryParameters: query);
  }

  Future<StoredSyncSession> _ensureActiveSession() async {
    var session = _storedSession ?? await _store.readSession();
    if (session == null) {
      throw const SyncServiceException(
        'reauthorization_required',
        reauthorizationRequired: true,
      );
    }
    if (_oidc.tokenNeedsRefresh(session)) {
      session = await _refreshAndPersist(session);
    }
    return session;
  }

  Future<StoredSyncSession> _refreshAndPersist(StoredSyncSession previous) {
    final inflight = _inflightRefresh;
    if (inflight != null) return inflight;
    final future = () async {
      final configuration = await _store.loadConfiguration();
      final refreshed = configuration.authMode == SyncAuthMode.password
          ? await _passwordAuth.refresh(configuration, previous)
          : await _oidc.refresh(configuration, previous);
      _storedSession = refreshed;
      await _store.writeSession(refreshed);
      return refreshed;
    }();
    _inflightRefresh = future;
    return future.whenComplete(() {
      if (identical(_inflightRefresh, future)) {
        _inflightRefresh = null;
      }
    });
  }
}
