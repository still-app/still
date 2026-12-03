enum SyncAuthMode { oidc, password }

class SyncServerOidcInfo {
  const SyncServerOidcInfo({required this.issuer, required this.clientId});

  factory SyncServerOidcInfo.fromJson(Map<String, Object?> json) =>
      SyncServerOidcInfo(
        issuer: requiredSyncString(json, 'issuer'),
        clientId: requiredSyncString(json, 'clientId'),
      );

  final String issuer;
  final String clientId;
}

class SyncServerInfo {
  const SyncServerInfo({
    required this.service,
    required this.version,
    required this.mode,
    required this.authModes,
    required this.registrationEnabled,
    required this.inviteCodeRequired,
    required this.billingEnabled,
    required this.syncEntities,
    this.oidc,
    this.socialProviders = const [],
    this.maxBlobBytes,
    this.maxUserBlobQuotaBytes,
    this.blobRelayMode,
    this.blobTtlHours,
  });

  factory SyncServerInfo.fromJson(Map<String, Object?> json) {
    final rawModes = json['authModes'];
    final authModes = rawModes is List
        ? rawModes.whereType<String>().where((v) => v.isNotEmpty).toList()
        : const <String>[];
    final rawEntities = json['syncEntities'];
    final syncEntities = rawEntities is List
        ? rawEntities.whereType<String>().where((v) => v.isNotEmpty).toList()
        : const <String>[];
    final oidcRaw = json['oidc'];
    final oidc = oidcRaw is Map
        ? SyncServerOidcInfo.fromJson(
            requiredSyncMap(oidcRaw, fieldName: 'oidc'),
          )
        : null;
    final rawSocial = json['socialProviders'];
    final socialProviders = rawSocial is List
        ? rawSocial
              .whereType<String>()
              .map((v) => v.trim().toLowerCase())
              .where((v) => v.isNotEmpty)
              .toList()
        : const <String>[];
    final limits = json['limits'] is Map
        ? requiredSyncMap(json['limits'], fieldName: 'limits')
        : null;
    return SyncServerInfo(
      service: requiredSyncString(json, 'service'),
      version: json['version'] as String? ?? '',
      mode: requiredSyncString(json, 'mode'),
      authModes: List.unmodifiable(authModes),
      registrationEnabled: json['registrationEnabled'] == true,
      inviteCodeRequired: json['inviteCodeRequired'] == true,
      billingEnabled: json['billingEnabled'] == true,
      syncEntities: List.unmodifiable(syncEntities),
      oidc: oidc,
      socialProviders: List.unmodifiable(socialProviders),
      maxBlobBytes: limits?['maxBlobBytes'] is num
          ? (limits!['maxBlobBytes']! as num).toInt()
          : null,
      maxUserBlobQuotaBytes: limits?['maxUserBlobQuotaBytes'] is num
          ? (limits!['maxUserBlobQuotaBytes']! as num).toInt()
          : null,
      blobRelayMode: limits?['blobRelayMode'] as String?,
      blobTtlHours: limits?['blobTtlHours'] is num
          ? (limits!['blobTtlHours']! as num).toInt()
          : null,
    );
  }

  final String service;
  final String version;
  final String mode;
  final List<String> authModes;
  final bool registrationEnabled;
  final bool inviteCodeRequired;
  final bool billingEnabled;
  final List<String> syncEntities;
  final SyncServerOidcInfo? oidc;
  final List<String> socialProviders;
  final int? maxBlobBytes;
  final int? maxUserBlobQuotaBytes;
  final String? blobRelayMode;
  final int? blobTtlHours;

  bool get isSelfHosted => mode == 'self_hosted';
  bool get supportsPassword => authModes.contains('password');
  bool get supportsOidc => authModes.contains('oidc');
  SyncAuthMode get preferredAuthMode =>
      supportsPassword ? SyncAuthMode.password : SyncAuthMode.oidc;
}

class SyncAccountSession {
  const SyncAccountSession({
    required this.accountId,
    required this.displayName,
    this.planName,
  });

  final String accountId;
  final String displayName;
  final String? planName;
}

class SyncChange {
  const SyncChange({
    required this.clientChangeId,
    required this.entityType,
    required this.entityId,
    required this.operation,
    required this.changedAt,
    this.payload,
  });

  factory SyncChange.fromJson(Map<String, Object?> json) {
    final payload = json['payload'];
    return SyncChange(
      clientChangeId: requiredSyncString(json, 'clientChangeId'),
      entityType: requiredSyncString(json, 'entityType'),
      entityId: requiredSyncString(json, 'entityId'),
      operation: requiredSyncString(json, 'operation'),
      payload: payload == null
          ? null
          : requiredSyncMap(payload, fieldName: 'sync change payload'),
      changedAt: DateTime.parse(requiredSyncString(json, 'changedAt')).toUtc(),
    );
  }

  final String clientChangeId;
  final String entityType;
  final String entityId;
  final String operation;
  final DateTime changedAt;
  final Map<String, Object?>? payload;

  Map<String, Object?> toJson() => {
    'clientChangeId': clientChangeId,
    'entityType': entityType,
    'entityId': entityId,
    'operation': operation,
    'payload': payload,
    'changedAt': changedAt.toUtc().toIso8601String(),
  };
}

class RemoteSyncChange {
  const RemoteSyncChange({
    required this.sequence,
    required this.deviceId,
    required this.clientChangeId,
    required this.entityType,
    required this.entityId,
    required this.operation,
    required this.changedAt,
    required this.receivedAt,
    this.payload,
  });

  factory RemoteSyncChange.fromJson(Map<String, Object?> json) {
    final payload = json['payload'];
    return RemoteSyncChange(
      sequence: requiredSyncInt(json, 'sequence'),
      deviceId: requiredSyncString(json, 'deviceId'),
      clientChangeId: requiredSyncString(json, 'clientChangeId'),
      entityType: requiredSyncString(json, 'entityType'),
      entityId: requiredSyncString(json, 'entityId'),
      operation: requiredSyncString(json, 'operation'),
      payload: payload == null
          ? null
          : requiredSyncMap(payload, fieldName: 'payload'),
      changedAt: DateTime.parse(requiredSyncString(json, 'changedAt')).toUtc(),
      receivedAt: DateTime.parse(requiredSyncString(json, 'receivedAt'))
          .toUtc(),
    );
  }

  final int sequence;
  final String deviceId;
  final String clientChangeId;
  final String entityType;
  final String entityId;
  final String operation;
  final Map<String, Object?>? payload;
  final DateTime changedAt;
  final DateTime receivedAt;
}

class SyncPushResult {
  const SyncPushResult({required this.cursor, required this.acceptedIds});

  final int cursor;
  final Set<String> acceptedIds;
}

class SyncPullResult {
  const SyncPullResult({
    required this.cursor,
    required this.hasMore,
    required this.changes,
  });

  final int cursor;
  final bool hasMore;
  final List<RemoteSyncChange> changes;
}

class SyncDevice {
  const SyncDevice({
    required this.id,
    required this.name,
    required this.platform,
    required this.clientVersion,
    required this.lastSeenAt,
    required this.revoked,
    this.p2pMetadata,
  });

  factory SyncDevice.fromJson(Map<String, Object?> json) {
    final rawMeta = json['p2pMetadata'];
    return SyncDevice(
      id: requiredSyncString(json, 'deviceId'),
      name: requiredSyncString(json, 'name'),
      platform: requiredSyncString(json, 'platform'),
      clientVersion: requiredSyncString(json, 'clientVersion'),
      lastSeenAt: DateTime.parse(requiredSyncString(json, 'lastSeenAt'))
          .toUtc(),
      revoked: json['revokedAt'] != null,
      p2pMetadata: rawMeta is Map
          ? Map<String, Object?>.unmodifiable(rawMeta.cast<String, Object?>())
          : null,
    );
  }

  final String id;
  final String name;
  final String platform;
  final String clientVersion;
  final DateTime lastSeenAt;
  final bool revoked;
  final Map<String, Object?>? p2pMetadata;
}

class SyncAccountExportInfo {
  const SyncAccountExportInfo({
    required this.path,
    required this.createdAt,
    required this.bytes,
    required this.changeCount,
  });

  final String path;
  final DateTime createdAt;
  final int bytes;
  final int changeCount;
}

class SyncServiceConfiguration {
  const SyncServiceConfiguration({
    required this.cloudBaseUrl,
    this.authMode = SyncAuthMode.oidc,
    this.issuer = '',
    this.clientId = '',
    this.allowInsecurePrivateNetwork = false,
  });

  final String cloudBaseUrl;
  final SyncAuthMode authMode;
  final String issuer;
  final String clientId;
  final bool allowInsecurePrivateNetwork;

  bool get isOfficialCloud {
    final uri = Uri.tryParse(cloudBaseUrl.trim());
    return uri != null &&
        uri.host.toLowerCase() == 'still.numolen.com' &&
        authMode == SyncAuthMode.oidc;
  }
}

abstract interface class SyncService {
  bool get available;

  /// Restores a previously authorized session without prompting the user.
  /// Token storage and refresh belong to the service implementation and must
  /// remain inside Still's portable data directory.
  Future<SyncAccountSession?> restoreSession();

  /// Starts the service's real authorization flow. Implementations may open a
  /// browser or an embedded authorization surface, but must remember a
  /// refreshable grant so subsequent launches can use [restoreSession].
  Future<SyncAccountSession> signIn();

  Future<void> signOut();
}

abstract interface class OidcSignInWithOptionsSyncService
    implements SyncService {
  Future<SyncAccountSession> signInWithOptions({
    bool register = false,
    String? idpHint,
  });
}

abstract interface class ServerInfoRefreshableSyncService
    implements SyncService {
  Future<SyncServerInfo?> refreshConfiguredServerInfo();
}

/// The authenticated incremental sync transport used by the local-first
/// merge engine. Keeping this separate preserves small test and self-hosted
/// authentication implementations that only need [SyncService].
abstract interface class SyncDataService implements SyncService {
  String get deviceId;

  Future<SyncPushResult> pushChanges(List<SyncChange> changes);

  Future<SyncPullResult> pullChanges({required int cursor, int limit = 200});

  Future<List<SyncDevice>> listDevices();

  Future<void> revokeDevice(String id);
}

/// Optional long-poll extension for [SyncDataService] implementations.
/// Waits on the server for changes past [cursor] without holding the
/// interactive sync lock, returning `true` when changes are ready to pull.
abstract interface class LongPollSyncDataService implements SyncDataService {
  Future<bool> waitForRemoteChanges({
    required int cursor,
    int waitSeconds = 20,
    void Function(void Function())? registerAbort,
  });
}

abstract interface class ConfigurableSyncService implements SyncService {
  Future<void> configure(SyncServiceConfiguration configuration);
}

abstract interface class PasswordAuthSyncService implements SyncService {
  SyncAuthMode get configuredAuthMode;

  SyncServiceConfiguration? get currentConfiguration;

  SyncServerInfo? get serverInfo;

  Future<SyncServerInfo> probeServer(
    String cloudBaseUrl, {
    bool allowInsecurePrivateNetwork = false,
  });

  Future<SyncAccountSession> signInWithPassword({
    required String email,
    required String password,
  });

  Future<SyncAccountSession> registerWithPassword({
    required String email,
    required String password,
    String? inviteCode,
    String? displayName,
  });
}

abstract interface class AccountDataSyncService implements SyncService {
  Future<SyncAccountExportInfo> exportAccountData();

  Future<void> deleteCloudAccount();
}

final class UnavailableSyncService implements SyncService {
  const UnavailableSyncService();

  @override
  bool get available => false;

  @override
  Future<SyncAccountSession?> restoreSession() async => null;

  @override
  Future<SyncAccountSession> signIn() =>
      Future.error(const SyncServiceException('service_not_configured'));

  @override
  Future<void> signOut() async {}
}

typedef ExternalUriLauncher = Future<bool> Function(String uri);

class SyncServiceException implements Exception {
  const SyncServiceException(
    this.code, {
    this.statusCode,
    this.message,
    this.reauthorizationRequired = false,
  });

  final String code;
  final int? statusCode;
  final String? message;
  final bool reauthorizationRequired;

  @override
  String toString() => message == null ? code : '$code: $message';
}

String requiredSyncString(Map<String, Object?> json, String field) {
  final value = json[field];
  if (value is! String || value.isEmpty) {
    throw const SyncServiceException('invalid_server_response');
  }
  return value;
}

int requiredSyncInt(Map<String, Object?> json, String field) {
  final value = json[field];
  if (value is! num) {
    throw const SyncServiceException('invalid_server_response');
  }
  return value.toInt();
}

List<Object?> requiredSyncList(Map<String, Object?> json, String field) {
  final value = json[field];
  if (value is! List) {
    throw const SyncServiceException('invalid_server_response');
  }
  return value.cast<Object?>();
}

Map<String, Object?> requiredSyncMap(
  Object? value, {
  required String fieldName,
}) {
  if (value is! Map) {
    throw const SyncServiceException('invalid_server_response');
  }
  try {
    return value.cast<String, Object?>();
  } on Object {
    throw const SyncServiceException('invalid_server_response');
  }
}
