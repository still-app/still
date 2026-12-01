import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';

import 'http_transport.dart';
import 'models.dart';
import 'portable_store.dart';

class OidcMetadata {
  const OidcMetadata({
    required this.authorizationEndpoint,
    required this.tokenEndpoint,
  });

  factory OidcMetadata.fromJson(Map<String, Object?> json) => OidcMetadata(
    authorizationEndpoint: Uri.parse(
      requiredSyncString(json, 'authorization_endpoint'),
    ),
    tokenEndpoint: Uri.parse(requiredSyncString(json, 'token_endpoint')),
  );

  final Uri authorizationEndpoint;
  final Uri tokenEndpoint;
}

/// OIDC discovery, PKCE loopback authorization flow, token exchange, and
/// silent refresh-token renewal.
class OidcAuthClient {
  OidcAuthClient({
    required SyncHttpTransport transport,
    required ExternalUriLauncher openExternal,
    required DateTime Function() clock,
  }) : _transport = transport,
       _openExternal = openExternal,
       _clock = clock;

  final SyncHttpTransport _transport;
  final ExternalUriLauncher _openExternal;
  final DateTime Function() _clock;
  OidcMetadata? _metadata;

  void clearMetadataCache() => _metadata = null;

  bool tokenNeedsRefresh(StoredSyncSession session) => !session.expiresAt
      .isAfter(_clock().toUtc().add(const Duration(minutes: 1)));

  static Uri buildAuthorizationUri({
    required Uri authorizationEndpoint,
    required SyncEndpointConfiguration configuration,
    required Uri redirectUri,
    required String state,
    required String challenge,
    bool register = false,
    String? idpHint,
  }) {
    final normalizedHint = idpHint?.trim();
    return authorizationEndpoint.replace(
      queryParameters: {
        ...authorizationEndpoint.queryParameters,
        'response_type': 'code',
        'client_id': configuration.clientId,
        'redirect_uri': redirectUri.toString(),
        'scope': configuration.scopes.join(' '),
        'state': state,
        'code_challenge': challenge,
        'code_challenge_method': 'S256',
        if (register) 'prompt': 'create',
        if (normalizedHint != null && normalizedHint.isNotEmpty)
          'kc_idp_hint': normalizedHint,
      },
    );
  }

  Future<StoredSyncSession> authorize(
    SyncEndpointConfiguration configuration, {
    bool register = false,
    String? idpHint,
  }) async {
    final metadata = await _loadMetadata(configuration);
    final callbackServer = await HttpServer.bind(
      InternetAddress.loopbackIPv4,
      0,
      shared: false,
    );
    final redirectUri = Uri(
      scheme: 'http',
      host: InternetAddress.loopbackIPv4.address,
      port: callbackServer.port,
      path: '/callback',
    );
    final verifier = _randomToken(48);
    final state = _randomToken(32);
    final challenge = base64Url
        .encode(sha256.convert(utf8.encode(verifier)).bytes)
        .replaceAll('=', '');
    final authorizationUri = buildAuthorizationUri(
      authorizationEndpoint: metadata.authorizationEndpoint,
      configuration: configuration,
      redirectUri: redirectUri,
      state: state,
      challenge: challenge,
      register: register,
      idpHint: idpHint,
    );

    try {
      if (!await _openExternal(authorizationUri.toString())) {
        throw const SyncServiceException('browser_open_failed');
      }
      final request = await callbackServer.first.timeout(
        const Duration(minutes: 3),
        onTimeout: () => throw const SyncServiceException('sign_in_timeout'),
      );
      final query = request.uri.queryParameters;
      final callbackState = query['state'];
      final authorizationError = query['error'];
      final code = query['code'];
      if (callbackState != state) {
        await _writeCallbackResponse(request.response, success: false);
        throw const SyncServiceException('invalid_authorization_state');
      }
      if (authorizationError != null || code == null || code.isEmpty) {
        await _writeCallbackResponse(request.response, success: false);
        throw SyncServiceException(
          authorizationError ?? 'authorization_code_missing',
        );
      }
      await _writeCallbackResponse(request.response, success: true);
      return await _exchangeAuthorizationCode(
        configuration: configuration,
        metadata: metadata,
        code: code,
        verifier: verifier,
        redirectUri: redirectUri,
      );
    } finally {
      await callbackServer.close(force: true);
    }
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
    final metadata = await _loadMetadata(configuration);
    final token = await _transport.requestForm(metadata.tokenEndpoint, {
      'grant_type': 'refresh_token',
      'client_id': configuration.clientId,
      'refresh_token': refreshToken,
      'scope': configuration.scopes.join(' '),
    });
    return _sessionFromTokenResponse(token, previous: previous);
  }

  Future<OidcMetadata> _loadMetadata(
    SyncEndpointConfiguration configuration,
  ) async {
    final cached = _metadata;
    if (cached != null) return cached;
    final issuerUri = configuration.issuer;
    if (issuerUri == null) {
      throw const SyncServiceException('invalid_service_configuration');
    }
    final issuer = issuerUri.toString().replaceFirst(RegExp(r'/$'), '');
    final value = requiredSyncMap(
      await _transport.requestJson(
        'GET',
        Uri.parse('$issuer/.well-known/openid-configuration'),
      ),
      fieldName: 'OIDC metadata',
    );
    final metadata = OidcMetadata.fromJson(value);
    validateSyncRemoteUri(
      metadata.authorizationEndpoint,
      allowPrivateNetwork: configuration.allowInsecurePrivateNetwork,
    );
    validateSyncRemoteUri(
      metadata.tokenEndpoint,
      allowPrivateNetwork: configuration.allowInsecurePrivateNetwork,
    );
    return _metadata = metadata;
  }

  Future<StoredSyncSession> _exchangeAuthorizationCode({
    required SyncEndpointConfiguration configuration,
    required OidcMetadata metadata,
    required String code,
    required String verifier,
    required Uri redirectUri,
  }) async {
    final token = await _transport.requestForm(metadata.tokenEndpoint, {
      'grant_type': 'authorization_code',
      'client_id': configuration.clientId,
      'code': code,
      'redirect_uri': redirectUri.toString(),
      'code_verifier': verifier,
    });
    return _sessionFromTokenResponse(token, previous: null);
  }

  StoredSyncSession _sessionFromTokenResponse(
    Map<String, Object?> token, {
    required StoredSyncSession? previous,
  }) {
    final accessToken = requiredSyncString(token, 'access_token');
    final expiresIn = token['expires_in'];
    final lifetime = expiresIn is num ? expiresIn.toInt() : 3600;
    final refreshToken = token['refresh_token'] as String?;
    return StoredSyncSession(
      accessToken: accessToken,
      refreshToken: refreshToken ?? previous?.refreshToken,
      expiresAt: _clock().toUtc().add(Duration(seconds: max(30, lifetime))),
      account:
          previous?.account ??
          const SyncAccountSession(accountId: '', displayName: ''),
    );
  }

  String _randomToken(int byteCount) {
    final random = Random.secure();
    final bytes = List<int>.generate(byteCount, (_) => random.nextInt(256));
    return base64Url.encode(bytes).replaceAll('=', '');
  }

  Future<void> _writeCallbackResponse(
    HttpResponse response, {
    required bool success,
  }) async {
    response.statusCode = success ? HttpStatus.ok : HttpStatus.badRequest;
    response.headers.contentType = ContentType.html;
    response.write(
      '<!doctype html><meta charset="utf-8"><title>Still</title>'
      '<body style="font:16px system-ui;padding:48px;background:#20252a;'
      'color:#f4f6f8">${success ? 'Authorization complete. You can return to Still.' : 'Authorization could not be completed.'}</body>',
    );
    await response.close();
  }
}
