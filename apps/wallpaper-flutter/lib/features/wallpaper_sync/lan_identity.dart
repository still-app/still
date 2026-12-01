import 'dart:convert';
import 'dart:io';

import '../../services/core_bridge.dart';
import 'lan_auth.dart';

String certificateFingerprint(String pem) {
  final match = RegExp(
    r'^\s*-----BEGIN CERTIFICATE-----([A-Za-z0-9+/=\s]+)-----END CERTIFICATE-----\s*$',
  ).firstMatch(pem);
  if (match == null || pem.length > 16384) {
    throw const FormatException('Invalid device certificate');
  }
  return sha256Hex(
    base64.decode(match.group(1)!.replaceAll(RegExp(r'\s'), '')),
  );
}

class LanTlsIdentity {
  LanTlsIdentity({required this.certificatePem, required this.privateKeyPath})
    : fingerprint = certificateFingerprint(certificatePem);

  static Future<LanTlsIdentity> load(CoreBridge core) async {
    final raw = await core.request('local_tls_identity');
    if (raw is! Map ||
        raw['certificate_pem'] is! String ||
        raw['private_key_path'] is! String) {
      throw const FormatException('Local TLS identity unavailable');
    }
    final identity = LanTlsIdentity(
      certificatePem: raw['certificate_pem'] as String,
      privateKeyPath: raw['private_key_path'] as String,
    );
    if (raw['certificate_sha256'] != identity.fingerprint) {
      throw const FormatException('Local TLS identity fingerprint mismatch');
    }
    return identity;
  }

  final String certificatePem, privateKeyPath, fingerprint;

  SecurityContext context({Iterable<String> trustedCertificates = const []}) {
    final context = SecurityContext(withTrustedRoots: false)
      ..minimumTlsProtocolVersion = TlsProtocolVersion.tls1_3
      ..useCertificateChainBytes(utf8.encode(certificatePem))
      ..usePrivateKey(privateKeyPath);
    final peers = trustedCertificates.toList();
    if (peers.isNotEmpty) {
      final bytes = utf8.encode(peers.join('\n'));
      context
        ..setTrustedCertificatesBytes(bytes)
        ..setClientAuthoritiesBytes(bytes);
    }
    return context;
  }
}
