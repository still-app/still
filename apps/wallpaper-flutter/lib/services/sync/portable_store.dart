import 'dart:convert';
import 'dart:io';

import '../../platform/portable_paths.dart';
import '../../platform/private_storage.dart';
import 'machine_identity.dart';
import 'models.dart';

class SyncEndpointConfiguration {
  const SyncEndpointConfiguration({
    required this.cloudBaseUrl,
    this.authMode = SyncAuthMode.oidc,
    this.issuer,
    this.clientId = '',
    this.scopes = const ['openid', 'email', 'offline_access'],
    this.allowInsecurePrivateNetwork = false,
  });

  factory SyncEndpointConfiguration.fromJson(Map<String, Object?> json) {
    final rawMode = json['authMode'] as String?;
    final authMode = switch (rawMode) {
      null || '' || 'oidc' => SyncAuthMode.oidc,
      'password' => SyncAuthMode.password,
      _ => throw const SyncServiceException('invalid_service_configuration'),
    };
    final allowPrivate = json['allowInsecurePrivateNetwork'] == true;
    final scopes = json['scopes'];
    final scopeValues = scopes is List
        ? scopes.whereType<String>().where((value) => value.isNotEmpty).toList()
        : <String>['openid', 'email', 'offline_access'];
    if (authMode == SyncAuthMode.oidc && scopeValues.isEmpty) {
      throw const SyncServiceException('invalid_service_configuration');
    }
    final rawIssuer = (json['issuer'] as String?)?.trim() ?? '';
    final rawClientId = (json['clientId'] as String?)?.trim() ?? '';
    if (authMode == SyncAuthMode.oidc &&
        (rawIssuer.isEmpty || rawClientId.isEmpty)) {
      throw const SyncServiceException('invalid_service_configuration');
    }
    return SyncEndpointConfiguration(
      cloudBaseUrl: Uri.parse(requiredSyncString(json, 'cloudBaseUrl')),
      authMode: authMode,
      issuer: rawIssuer.isEmpty ? null : Uri.parse(rawIssuer),
      clientId: rawClientId,
      scopes: List.unmodifiable(
        scopeValues.isEmpty
            ? const ['openid', 'email', 'offline_access']
            : scopeValues,
      ),
      allowInsecurePrivateNetwork: allowPrivate,
    );
  }

  final Uri cloudBaseUrl;
  final SyncAuthMode authMode;
  final Uri? issuer;
  final String clientId;
  final List<String> scopes;
  final bool allowInsecurePrivateNetwork;

  SyncServiceConfiguration toServiceConfiguration() => SyncServiceConfiguration(
    cloudBaseUrl: cloudBaseUrl.toString(),
    authMode: authMode,
    issuer: issuer?.toString() ?? '',
    clientId: clientId,
    allowInsecurePrivateNetwork: allowInsecurePrivateNetwork,
  );
}

class StoredSyncSession {
  const StoredSyncSession({
    required this.accessToken,
    required this.refreshToken,
    required this.expiresAt,
    required this.account,
  });

  factory StoredSyncSession.fromJson(Map<String, Object?> json) {
    final account = requiredSyncMap(json['account'], fieldName: 'account');
    return StoredSyncSession(
      accessToken: requiredSyncString(json, 'accessToken'),
      refreshToken: json['refreshToken'] as String?,
      expiresAt: DateTime.parse(requiredSyncString(json, 'expiresAt')).toUtc(),
      account: SyncAccountSession(
        accountId: requiredSyncString(account, 'accountId'),
        displayName: requiredSyncString(account, 'displayName'),
        planName: account['planName'] as String?,
      ),
    );
  }

  final String accessToken;
  final String? refreshToken;
  final DateTime expiresAt;
  final SyncAccountSession account;

  StoredSyncSession copyWith({SyncAccountSession? account}) =>
      StoredSyncSession(
        accessToken: accessToken,
        refreshToken: refreshToken,
        expiresAt: expiresAt,
        account: account ?? this.account,
      );

  Map<String, Object?> toJson() => {
    'accessToken': accessToken,
    'refreshToken': refreshToken,
    'expiresAt': expiresAt.toUtc().toIso8601String(),
    'account': {
      'accountId': account.accountId,
      'displayName': account.displayName,
      'planName': account.planName,
    },
  };
}

bool isLoopbackSyncHost(String host) {
  final lower = host.trim().toLowerCase();
  return lower == '127.0.0.1' || lower == '::1' || lower == 'localhost';
}

bool isPrivateNetworkSyncHost(String host) {
  final lower = host.trim().toLowerCase();
  if (lower.isEmpty) return false;
  if (isLoopbackSyncHost(lower)) return true;
  if (lower.endsWith('.local') && lower.length > '.local'.length) {
    final prefix = lower.substring(0, lower.length - '.local'.length);
    if (!prefix.startsWith('.') && !prefix.endsWith('.')) return true;
  }
  final parsed = InternetAddress.tryParse(lower);
  if (parsed == null) return false;
  final bytes = parsed.rawAddress;
  if (parsed.type == InternetAddressType.IPv4 && bytes.length == 4) {
    final a = bytes[0];
    final b = bytes[1];
    if (a == 10) return true; // RFC1918 10.0.0.0/8
    if (a == 172 && b >= 16 && b <= 31) return true; // RFC1918 172.16.0.0/12
    if (a == 192 && b == 168) return true; // RFC1918 192.168.0.0/16
    if (a == 100 && b >= 64 && b <= 127) return true; // Tailscale 100.64.0.0/10
    if (a == 169 && b == 254) return true; // Link-local 169.254.0.0/16
    return false;
  }
  if (parsed.type == InternetAddressType.IPv6 && bytes.length == 16) {
    // Unique local fc00::/7 or link-local fe80::/10
    if ((bytes[0] & 0xfe) == 0xfc) return true;
    if (bytes[0] == 0xfe && (bytes[1] & 0xc0) == 0x80) return true;
  }
  return false;
}

void validateSyncRemoteUri(Uri uri, {bool allowPrivateNetwork = false}) {
  if (!uri.hasAuthority || uri.host.isEmpty) {
    throw const SyncServiceException('invalid_service_configuration');
  }
  if (uri.scheme == 'https') return;
  if (uri.scheme == 'http') {
    if (isLoopbackSyncHost(uri.host)) return;
    if (allowPrivateNetwork && isPrivateNetworkSyncHost(uri.host)) return;
  }
  throw const SyncServiceException('insecure_service_configuration');
}

/// Portable disk persistence for sync configuration, refreshable session
/// grants, and the stable device identifier.
class SyncPortableStore {
  SyncPortableStore({
    required this.paths,
    required DateTime Function() clock,
    String Function()? hardwareDeviceIdProvider,
  }) : _clock = clock,
       _hardwareDeviceIdProvider =
           hardwareDeviceIdProvider ?? resolveHardwareDeviceIdSync;

  static const configurationSchemaVersion = 1;
  static const sessionSchemaVersion = 1;
  static const officialCloudBaseUrl = 'https://still.numolen.com';
  static const officialOidcIssuer = 'https://id.numolen.com/realms/still';
  static const officialOidcClientId = 'still-desktop';
  static const _bundledCloudBaseUrl = String.fromEnvironment(
    'STILL_CLOUD_BASE_URL',
  );
  static const _bundledOidcIssuer = String.fromEnvironment('STILL_OIDC_ISSUER');
  static const _bundledOidcClientId = String.fromEnvironment(
    'STILL_OIDC_CLIENT_ID',
  );

  final PortablePaths paths;
  final DateTime Function() _clock;
  final String Function() _hardwareDeviceIdProvider;
  SyncEndpointConfiguration? _configuration;
  String? _supersededDeviceId;

  String? get supersededDeviceId => _supersededDeviceId;

  bool get available =>
      File(paths.syncConfigurationFile).existsSync() ||
      (_bundledCloudBaseUrl.isNotEmpty &&
          _bundledOidcIssuer.isNotEmpty &&
          _bundledOidcClientId.isNotEmpty);

  SyncEndpointConfiguration? get cachedConfiguration => _configuration;

  SyncEndpointConfiguration? readConfigurationSync() {
    if (_configuration != null) return _configuration;
    final file = File(paths.syncConfigurationFile);
    if (!file.existsSync()) return null;
    try {
      final decoded = jsonDecode(file.readAsStringSync());
      final json = requiredSyncMap(decoded, fieldName: 'configuration');
      if (json['schemaVersion'] != configurationSchemaVersion) return null;
      final value = SyncEndpointConfiguration.fromJson(json);
      _validateConfiguration(value);
      return _configuration = value;
    } on Object {
      return null;
    }
  }

  SyncEndpointConfiguration parseConfiguration(
    SyncServiceConfiguration configuration,
  ) {
    final trimmedCloud = configuration.cloudBaseUrl.trim();
    final trimmedIssuer = configuration.issuer.trim();
    final trimmedClient = configuration.clientId.trim();
    if (trimmedCloud.isEmpty) {
      throw const SyncServiceException('invalid_service_configuration');
    }
    final Uri cloudUri;
    Uri? issuerUri;
    try {
      cloudUri = Uri.parse(trimmedCloud);
      if (trimmedIssuer.isNotEmpty) {
        issuerUri = Uri.parse(trimmedIssuer);
      }
    } on FormatException {
      throw const SyncServiceException('invalid_service_configuration');
    }
    final value = SyncEndpointConfiguration(
      cloudBaseUrl: cloudUri,
      authMode: configuration.authMode,
      issuer: issuerUri,
      clientId: trimmedClient,
      scopes: const ['openid', 'email', 'offline_access'],
      allowInsecurePrivateNetwork: configuration.allowInsecurePrivateNetwork,
    );
    _validateConfiguration(value);
    return value;
  }

  void _validateConfiguration(SyncEndpointConfiguration value) {
    validateSyncRemoteUri(
      value.cloudBaseUrl,
      allowPrivateNetwork: value.allowInsecurePrivateNetwork,
    );
    if (value.authMode == SyncAuthMode.oidc) {
      if (value.issuer == null || value.clientId.isEmpty) {
        throw const SyncServiceException('invalid_service_configuration');
      }
      validateSyncRemoteUri(
        value.issuer!,
        allowPrivateNetwork: value.allowInsecurePrivateNetwork,
      );
    }
  }

  Future<void> writeConfiguration(SyncEndpointConfiguration value) async {
    await _atomicWrite(File(paths.syncConfigurationFile), {
      'schemaVersion': configurationSchemaVersion,
      'authMode': value.authMode.name,
      'cloudBaseUrl': value.cloudBaseUrl.toString(),
      if (value.issuer != null) 'issuer': value.issuer.toString(),
      if (value.clientId.isNotEmpty) 'clientId': value.clientId,
      'scopes': value.scopes,
      if (value.allowInsecurePrivateNetwork)
        'allowInsecurePrivateNetwork': true,
    });
    _configuration = value;
  }

  Future<SyncEndpointConfiguration> loadConfiguration() async {
    final cached = _configuration;
    if (cached != null) return cached;
    final file = File(paths.syncConfigurationFile);
    await _recoverInterruptedWrite(file);
    if (!await file.exists()) {
      if (_bundledCloudBaseUrl.isEmpty ||
          _bundledOidcIssuer.isEmpty ||
          _bundledOidcClientId.isEmpty) {
        throw const SyncServiceException('service_not_configured');
      }
      await _atomicWrite(file, {
        'schemaVersion': configurationSchemaVersion,
        'authMode': SyncAuthMode.oidc.name,
        'cloudBaseUrl': _bundledCloudBaseUrl,
        'issuer': _bundledOidcIssuer,
        'clientId': _bundledOidcClientId,
        'scopes': ['openid', 'email', 'offline_access'],
      });
    }
    Object? decoded;
    try {
      decoded = jsonDecode(await file.readAsString());
    } on Object {
      throw const SyncServiceException('invalid_service_configuration');
    }
    final json = requiredSyncMap(decoded, fieldName: 'configuration');
    if (json['schemaVersion'] != configurationSchemaVersion) {
      throw const SyncServiceException('invalid_service_configuration');
    }
    final value = SyncEndpointConfiguration.fromJson(json);
    _validateConfiguration(value);
    return _configuration = value;
  }

  Future<StoredSyncSession?> readSession() async {
    final file = File(paths.syncSessionFile);
    await _recoverInterruptedWrite(file);
    if (!await file.exists()) return null;
    try {
      final decoded = jsonDecode(await file.readAsString());
      final root = requiredSyncMap(decoded, fieldName: 'session');
      if (root['schemaVersion'] != sessionSchemaVersion) return null;
      return StoredSyncSession.fromJson(
        requiredSyncMap(root['data'], fieldName: 'session data'),
      );
    } on Object {
      await _quarantine(file);
      return null;
    }
  }

  Future<void> writeSession(StoredSyncSession session) async {
    await paths.ensureLayout();
    await _atomicWrite(File(paths.syncSessionFile), {
      'schemaVersion': sessionSchemaVersion,
      'data': session.toJson(),
    });
  }

  Future<void> deleteSession() async {
    final file = File(paths.syncSessionFile);
    if (await file.exists()) await file.delete();
    for (final suffix in const ['.tmp', '.bak']) {
      final sibling = File('${file.path}$suffix');
      if (await sibling.exists()) await sibling.delete();
    }
  }

  String loadOrCreateDeviceIdSync() {
    final canonical = _hardwareDeviceIdProvider().trim();
    if (canonical.isEmpty || canonical.length > 128) {
      throw StateError('Invalid deterministic device identity');
    }
    ensurePrivateDirectorySync(paths.root, restrictExisting: false);
    ensurePrivateDirectorySync(paths.permissions);
    protectPrivateTreeSync(paths.permissions);
    final file = File(paths.syncDeviceFile);
    final backup = File('${file.path}.bak');
    if (!file.existsSync() && backup.existsSync()) {
      backup.renameSync(file.path);
    }
    String? previousId;
    if (file.existsSync()) {
      try {
        final decoded = jsonDecode(file.readAsStringSync());
        if (decoded is Map) {
          final existingId = decoded['deviceId'];
          final existingSuperseded = decoded['supersededDeviceId'];
          if (existingId == canonical) {
            _supersededDeviceId =
                existingSuperseded is String &&
                    existingSuperseded.trim().isNotEmpty &&
                    existingSuperseded.trim() != canonical
                ? existingSuperseded.trim()
                : null;
            return canonical;
          }
          if (existingId is String && existingId.trim().isNotEmpty) {
            previousId = existingId.trim();
          }
        }
      } on Object {
        // Rewrite corrupt or legacy random device identity with canonical ID.
      }
    }
    _supersededDeviceId = previousId;
    final temporary = File('${file.path}.tmp');
    writePrivateTextSync(
      temporary.path,
      '${jsonEncode({'schemaVersion': 1, 'deviceId': canonical, if (previousId != null) 'supersededDeviceId': previousId})}\n',
    );
    var movedOriginal = false;
    try {
      if (backup.existsSync()) backup.deleteSync();
      if (file.existsSync()) {
        file.renameSync(backup.path);
        movedOriginal = true;
      }
      temporary.renameSync(file.path);
      if (backup.existsSync()) backup.deleteSync();
    } on Object {
      if (temporary.existsSync()) temporary.deleteSync();
      if (movedOriginal && !file.existsSync() && backup.existsSync()) {
        backup.renameSync(file.path);
      }
      rethrow;
    }
    return canonical;
  }

  Future<void> clearSupersededDeviceId() async {
    _supersededDeviceId = null;
    final canonical = loadOrCreateDeviceIdSync();
    await _atomicWrite(File(paths.syncDeviceFile), {
      'schemaVersion': 1,
      'deviceId': canonical,
    });
  }

  String? readLocalLanCertificateSha256Sync() {
    final file = File(
      '${paths.permissions}${Platform.pathSeparator}wallpaper-sync-peers.json',
    );
    if (!file.existsSync()) return null;
    try {
      final decoded = jsonDecode(file.readAsStringSync());
      if (decoded is! Map) return null;
      final raw = decoded['localCertificateSha256'];
      if (raw is! String) return null;
      final trimmed = raw.trim().toLowerCase();
      if (!RegExp(r'^[a-f0-9]{64}$').hasMatch(trimmed)) return null;
      return trimmed;
    } on Object {
      return null;
    }
  }

  Future<void> _atomicWrite(File file, Map<String, Object?> document) async {
    await ensurePrivateDirectory(file.parent.path);
    final temporary = File('${file.path}.tmp');
    final backup = File('${file.path}.bak');
    await writePrivateText(temporary.path, '${jsonEncode(document)}\n');
    var movedOriginal = false;
    try {
      if (await backup.exists()) await backup.delete();
      if (await file.exists()) {
        await file.rename(backup.path);
        movedOriginal = true;
      }
      await temporary.rename(file.path);
      if (await backup.exists()) await backup.delete();
    } on Object {
      if (await temporary.exists()) await temporary.delete();
      if (movedOriginal && !await file.exists() && await backup.exists()) {
        await backup.rename(file.path);
      }
      rethrow;
    }
  }

  Future<void> _recoverInterruptedWrite(File file) async {
    final backup = File('${file.path}.bak');
    if (!await file.exists() && await backup.exists()) {
      await backup.rename(file.path);
    } else if (await file.exists() && await backup.exists()) {
      await backup.delete();
    }
  }

  Future<void> _quarantine(File file) async {
    if (!await file.exists()) return;
    try {
      await file.rename(
        '${file.path}.corrupt-${_clock().toUtc().millisecondsSinceEpoch}',
      );
    } on FileSystemException {
      // Preserve unreadable data if the filesystem refuses the quarantine.
    }
  }
}
