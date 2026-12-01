import 'dart:math';

import 'http_transport.dart';
import 'models.dart';
import 'portable_store.dart';

/// Built-in email/password authentication and capability discovery client for
/// self-hosted Still Cloud instances.
class PasswordAuthClient {
  PasswordAuthClient({
    required SyncHttpTransport transport,
    required DateTime Function() clock,
  }) : _transport = transport,
       _clock = clock;

  final SyncHttpTransport _transport;
  final DateTime Function() _clock;

  Future<SyncServerInfo> probeServer(
    String cloudBaseUrl, {
    bool allowInsecurePrivateNetwork = false,
  }) async {
    final trimmed = cloudBaseUrl.trim();
    if (trimmed.isEmpty) {
      throw const SyncServiceException('invalid_service_configuration');
    }
    final Uri baseUri;
    try {
      baseUri = Uri.parse(trimmed);
    } on FormatException {
      throw const SyncServiceException('invalid_service_configuration');
    }
    validateSyncRemoteUri(
      baseUri,
      allowPrivateNetwork: allowInsecurePrivateNetwork,
    );
    final infoUri = baseUri.replace(
      path: '${baseUri.path.replaceFirst(RegExp(r'/$'), '')}/v1/server-info',
    );
    final response = requiredSyncMap(
      await _transport.requestJson('GET', infoUri),
      fieldName: 'server info response',
    );
    return SyncServerInfo.fromJson(response);
  }

  Future<StoredSyncSession> register(
    SyncEndpointConfiguration configuration, {
    required String email,
    required String password,
    String? inviteCode,
    String? displayName,
  }) async {
    final response = requiredSyncMap(
      await _transport.requestJson(
        'POST',
        _transport.cloudUri(configuration, '/v1/auth/register'),
        body: {
          'email': email.trim(),
          'password': password,
          if (inviteCode != null && inviteCode.trim().isNotEmpty)
            'inviteCode': inviteCode.trim(),
          if (displayName != null && displayName.trim().isNotEmpty)
            'displayName': displayName.trim(),
        },
      ),
      fieldName: 'register response',
    );
    return _sessionFromResponse(response, previous: null);
  }

  Future<StoredSyncSession> login(
    SyncEndpointConfiguration configuration, {
    required String email,
    required String password,
  }) async {
    final response = requiredSyncMap(
      await _transport.requestJson(
        'POST',
        _transport.cloudUri(configuration, '/v1/auth/login'),
        body: {'email': email.trim(), 'password': password},
      ),
      fieldName: 'login response',
    );
    return _sessionFromResponse(response, previous: null);
  }

  Future<StoredSyncSession> refresh(
    SyncEndpointConfiguration configuration,
    StoredSyncSession previous,
  ) async {
    final refreshToken = previous.refreshToken;
    if (refreshToken == null || refreshToken.isEmpty) {
      throw const SyncServiceException(
        'reauthorization_required',
        reauthorizationRequired: true,
      );
    }
    final response = requiredSyncMap(
      await _transport.requestJson(
        'POST',
        _transport.cloudUri(configuration, '/v1/auth/refresh'),
        body: {'refreshToken': refreshToken},
      ),
      fieldName: 'refresh response',
    );
    return _sessionFromResponse(response, previous: previous);
  }

  Future<void> logout(
    SyncEndpointConfiguration configuration,
    String refreshToken,
  ) async {
    if (refreshToken.isEmpty) return;
    await _transport.requestJson(
      'POST',
      _transport.cloudUri(configuration, '/v1/auth/logout'),
      body: {'refreshToken': refreshToken},
      allowEmpty: true,
    );
  }

  StoredSyncSession _sessionFromResponse(
    Map<String, Object?> payload, {
    required StoredSyncSession? previous,
  }) {
    final accessToken = requiredSyncString(payload, 'accessToken');
    final refreshToken = payload['refreshToken'] as String?;
    final expiresIn = payload['expiresIn'];
    final lifetime = expiresIn is num ? expiresIn.toInt() : 3600;
    final userRaw = payload['user'];
    SyncAccountSession account =
        previous?.account ??
        const SyncAccountSession(accountId: '', displayName: '');
    if (userRaw is Map) {
      final user = requiredSyncMap(userRaw, fieldName: 'user');
      final id = user['id'] as String?;
      final email = user['email'] as String?;
      final displayName = user['displayName'] as String?;
      if (id != null && id.isNotEmpty) {
        final label = (displayName != null && displayName.isNotEmpty)
            ? displayName
            : (email != null && email.isNotEmpty ? email : id);
        account = SyncAccountSession(
          accountId: id,
          displayName: label,
          planName: previous?.account.planName,
        );
      }
    }
    return StoredSyncSession(
      accessToken: accessToken,
      refreshToken: refreshToken ?? previous?.refreshToken,
      expiresAt: _clock().toUtc().add(Duration(seconds: max(30, lifetime))),
      account: account,
    );
  }
}
