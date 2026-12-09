import 'dart:io';

const sensitiveUrlQueryKeys = <String>{
  'api_key',
  'apikey',
  'token',
  'access_token',
  'auth',
  'authorization',
  'key',
  'secret',
  'password',
  'pass',
  'sig',
  'signature',
  'client_secret',
};

/// Returns `true` when [uri] carries any query parameter whose key matches a
/// known credential or signature field.
bool hasSensitiveUrlQueryKeys(Uri uri) => uri.queryParameters.keys.any(
  (key) => sensitiveUrlQueryKeys.contains(key.toLowerCase()),
);

/// Sanitizes an external HTTP/HTTPS URI before persistence or cross-device sync:
/// rejects non-HTTP schemes and embedded credentials, and strips sensitive
/// query parameters.
String? sanitizeSyncHttpUri(String? raw) {
  final trimmed = raw?.trim();
  if (trimmed == null || trimmed.isEmpty) return null;
  final parsed = Uri.tryParse(trimmed);
  if (parsed == null) return null;
  final scheme = parsed.scheme.toLowerCase();
  if (scheme != 'http' && scheme != 'https') return null;
  if (!parsed.hasAuthority ||
      parsed.host.isEmpty ||
      parsed.userInfo.isNotEmpty) {
    return null;
  }
  if (!parsed.hasQuery) return parsed.toString();
  final filtered = <String, List<String>>{};
  for (final entry in parsed.queryParametersAll.entries) {
    if (sensitiveUrlQueryKeys.contains(entry.key.toLowerCase())) continue;
    filtered[entry.key] = entry.value;
  }
  return Uri(
    scheme: parsed.scheme,
    host: parsed.host,
    port: parsed.hasPort ? parsed.port : null,
    path: parsed.path,
    queryParameters: filtered.isNotEmpty ? filtered : null,
  ).toString();
}

bool _isPrivateOrReservedIpv4(int a, int b) =>
    a == 0 ||
    a == 10 ||
    a == 127 ||
    (a == 100 && b >= 64 && b <= 127) ||
    (a == 169 && b == 254) ||
    (a == 172 && b >= 16 && b <= 31) ||
    (a == 192 && b == 168) ||
    (a == 198 && (b == 18 || b == 19)) ||
    a >= 224;

/// Returns `true` when [address] targets loopback, link-local, multicast,
/// private/CGNAT IPv4, unique-local IPv6, or IPv4-mapped/compatible IPv6
/// equivalents of private/reserved IPv4 ranges.
bool isBlockedPrivateIpAddress(InternetAddress address) {
  if (address.isLoopback || address.isLinkLocal || address.isMulticast) {
    return true;
  }
  final raw = address.rawAddress;
  if (address.type == InternetAddressType.IPv4 && raw.length == 4) {
    return _isPrivateOrReservedIpv4(raw[0], raw[1]);
  }
  if (address.type == InternetAddressType.IPv6 && raw.length == 16) {
    // Reject all-zero ::
    if (raw.every((byte) => byte == 0)) return true;
    // Reject unique-local fc00::/7
    if ((raw[0] & 0xFE) == 0xFC) return true;
    // Reject link-local fe80::/10
    if (raw[0] == 0xFE && (raw[1] & 0xC0) == 0x80) return true;
    // Reject IPv4-mapped ::ffff:a.b.c.d
    final isIpv4Mapped =
        raw.sublist(0, 10).every((b) => b == 0) &&
        raw[10] == 0xFF &&
        raw[11] == 0xFF;
    if (isIpv4Mapped) {
      return _isPrivateOrReservedIpv4(raw[12], raw[13]);
    }
    // Reject deprecated IPv4-compatible ::a.b.c.d (excluding :: and ::1 caught above)
    final isIpv4Compatible = raw.sublist(0, 12).every((b) => b == 0);
    if (isIpv4Compatible) {
      return _isPrivateOrReservedIpv4(raw[12], raw[13]);
    }
  }
  return false;
}
