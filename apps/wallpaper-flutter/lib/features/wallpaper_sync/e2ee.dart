import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import 'models.dart';

const e2eeAlgDirect = 'chacha20-poly1305';
const e2eeAlgPassphraseWrapped = 'chacha20-poly1305+pbkdf2';
const _pbkdf2Iterations = 100000;
const _aeadTagBytes = 16;

/// End-to-end encryption metadata accompanying an ephemeral R2 or BYOS blob.
///
/// - `chacha20-poly1305`: zero-config mode. Every blob is encrypted client-side
///   with a fresh random 256-bit key before upload so object storage (R2) never
///   sees plaintext image bytes or plaintext hashes.
/// - `chacha20-poly1305+pbkdf2`: optional zero-knowledge passphrase mode. The
///   per-blob key is itself AEAD-wrapped using a PBKDF2-HMAC-SHA256 key derived
///   from the user's local passphrase, so neither R2 nor Still Cloud can unwrap
///   the blob key.
class SyncBlobE2eeEnvelope {
  const SyncBlobE2eeEnvelope({
    required this.alg,
    required this.nonceB64,
    required this.cipherSha256,
    required this.cipherBytes,
    this.keyB64,
    this.wrappedKeyB64,
    this.wrapSaltB64,
    this.wrapNonceB64,
  });

  factory SyncBlobE2eeEnvelope.fromJson(Map<String, Object?> json) {
    final alg = requireSyncString(json, 'alg');
    if (alg != e2eeAlgDirect && alg != e2eeAlgPassphraseWrapped) {
      throw FormatException('Unsupported E2EE algorithm: $alg');
    }
    final cipherSha = requireSyncString(json, 'cipherSha256').toLowerCase();
    if (!isValidSha256Hex(cipherSha)) {
      throw const FormatException('Invalid E2EE cipherSha256');
    }
    final cipherBytes = requireSyncInt(json, 'cipherBytes');
    if (cipherBytes <= _aeadTagBytes ||
        cipherBytes > maxSyncedWallpaperBytes + _aeadTagBytes) {
      throw const FormatException('Invalid E2EE cipherBytes');
    }
    return SyncBlobE2eeEnvelope(
      alg: alg,
      nonceB64: requireSyncString(json, 'nonce'),
      cipherSha256: cipherSha,
      cipherBytes: cipherBytes,
      keyB64: optionalSyncString(json['key']),
      wrappedKeyB64: optionalSyncString(json['wrappedKey']),
      wrapSaltB64: optionalSyncString(json['wrapSalt']),
      wrapNonceB64: optionalSyncString(json['wrapNonce']),
    );
  }

  final String alg;
  final String nonceB64;
  final String cipherSha256;
  final int cipherBytes;
  final String? keyB64;
  final String? wrappedKeyB64;
  final String? wrapSaltB64;
  final String? wrapNonceB64;

  bool get requiresPassphrase => alg == e2eeAlgPassphraseWrapped;

  Map<String, Object?> toJson() => {
    'alg': alg,
    'nonce': nonceB64,
    'cipherSha256': cipherSha256.toLowerCase(),
    'cipherBytes': cipherBytes,
    if (keyB64 != null) 'key': keyB64,
    if (wrappedKeyB64 != null) 'wrappedKey': wrappedKeyB64,
    if (wrapSaltB64 != null) 'wrapSalt': wrapSaltB64,
    if (wrapNonceB64 != null) 'wrapNonce': wrapNonceB64,
  };
}

class SyncE2eeException implements Exception {
  const SyncE2eeException(this.code, [this.message]);

  final String code;
  final String? message;

  @override
  String toString() =>
      message == null ? 'SyncE2eeException($code)' : '$code: $message';
}

/// Encrypts [source] into [target] using RFC 8439 ChaCha20-Poly1305 AEAD.
/// When [passphrase] is non-empty, wraps the random per-blob key with PBKDF2.
/// Offloads CPU-intensive AEAD + 100k PBKDF2 derivation onto a background isolate
/// when [random] is omitted.
Future<SyncBlobE2eeEnvelope> encryptFileForRelay({
  required File source,
  required File target,
  required String plaintextSha256,
  String? passphrase,
  Random? random,
}) async {
  final plaintext = await source.readAsBytes();
  if (plaintext.isEmpty || plaintext.length > maxSyncedWallpaperBytes) {
    throw const SyncE2eeException('invalid_plaintext_size');
  }
  final encrypted = random != null
      ? _encryptPlaintextBytes(
          plaintext: plaintext,
          plaintextSha256: plaintextSha256,
          passphrase: passphrase,
          random: random,
        )
      : await Isolate.run(
          () => _encryptPlaintextBytes(
            plaintext: plaintext,
            plaintextSha256: plaintextSha256,
            passphrase: passphrase,
          ),
        );
  await target.writeAsBytes(encrypted.sealed, flush: true);
  return encrypted.envelope;
}

({Uint8List sealed, SyncBlobE2eeEnvelope envelope}) _encryptPlaintextBytes({
  required Uint8List plaintext,
  required String plaintextSha256,
  String? passphrase,
  Random? random,
}) {
  final rng = random ?? Random.secure();
  final blobKey = _randomBytes(32, rng);
  final nonce = _randomBytes(12, rng);
  final aad = utf8.encode(
    'still-wallpaper-blob-v1:${plaintextSha256.toLowerCase()}',
  );
  final sealed = chacha20Poly1305Encrypt(
    key: blobKey,
    nonce: nonce,
    plaintext: plaintext,
    aad: aad,
  );
  final cipherSha = sha256.convert(sealed).toString().toLowerCase();

  final trimmedPass = passphrase?.trim();
  if (trimmedPass != null && trimmedPass.isNotEmpty) {
    final salt = _randomBytes(16, rng);
    final wrapNonce = _randomBytes(12, rng);
    final wrapKey = pbkdf2HmacSha256(
      password: utf8.encode(trimmedPass),
      salt: salt,
      iterations: _pbkdf2Iterations,
      keyLength: 32,
    );
    final wrapped = chacha20Poly1305Encrypt(
      key: wrapKey,
      nonce: wrapNonce,
      plaintext: blobKey,
      aad: utf8.encode('still-e2ee-keywrap-v1'),
    );
    return (
      sealed: sealed,
      envelope: SyncBlobE2eeEnvelope(
        alg: e2eeAlgPassphraseWrapped,
        nonceB64: _b64Encode(nonce),
        cipherSha256: cipherSha,
        cipherBytes: sealed.length,
        wrappedKeyB64: _b64Encode(wrapped),
        wrapSaltB64: _b64Encode(salt),
        wrapNonceB64: _b64Encode(wrapNonce),
      ),
    );
  }

  return (
    sealed: sealed,
    envelope: SyncBlobE2eeEnvelope(
      alg: e2eeAlgDirect,
      nonceB64: _b64Encode(nonce),
      cipherSha256: cipherSha,
      cipherBytes: sealed.length,
      keyB64: _b64Encode(blobKey),
    ),
  );
}

/// Isolate-offloaded counterpart to [decryptBytesFromRelay].
Future<Uint8List> decryptBytesFromRelayAsync({
  required Uint8List encryptedBytes,
  required String plaintextSha256,
  required SyncBlobE2eeEnvelope envelope,
  String? passphrase,
}) => Isolate.run(
  () => decryptBytesFromRelay(
    encryptedBytes: encryptedBytes,
    plaintextSha256: plaintextSha256,
    envelope: envelope,
    passphrase: passphrase,
  ),
);

/// Verifies [envelope.cipherSha256], decrypts [encryptedBytes], and returns the
/// authenticated plaintext bytes.
Uint8List decryptBytesFromRelay({
  required Uint8List encryptedBytes,
  required String plaintextSha256,
  required SyncBlobE2eeEnvelope envelope,
  String? passphrase,
}) {
  if (encryptedBytes.length != envelope.cipherBytes) {
    throw const SyncE2eeException('cipher_size_mismatch');
  }
  final actualCipherSha = sha256
      .convert(encryptedBytes)
      .toString()
      .toLowerCase();
  if (actualCipherSha != envelope.cipherSha256.toLowerCase()) {
    throw const SyncE2eeException('cipher_sha256_mismatch');
  }

  final Uint8List blobKey;
  if (envelope.alg == e2eeAlgPassphraseWrapped) {
    final trimmedPass = passphrase?.trim();
    if (trimmedPass == null || trimmedPass.isEmpty) {
      throw const SyncE2eeException(
        'e2ee_passphrase_required',
        'A sync encryption passphrase is required to decrypt this wallpaper.',
      );
    }
    if (envelope.wrappedKeyB64 == null ||
        envelope.wrapSaltB64 == null ||
        envelope.wrapNonceB64 == null) {
      throw const SyncE2eeException('invalid_e2ee_envelope');
    }
    final wrapKey = pbkdf2HmacSha256(
      password: utf8.encode(trimmedPass),
      salt: _b64Decode(envelope.wrapSaltB64!),
      iterations: _pbkdf2Iterations,
      keyLength: 32,
    );
    try {
      blobKey = chacha20Poly1305Decrypt(
        key: wrapKey,
        nonce: _b64Decode(envelope.wrapNonceB64!),
        sealed: _b64Decode(envelope.wrappedKeyB64!),
        aad: utf8.encode('still-e2ee-keywrap-v1'),
      );
    } on SyncE2eeException {
      throw const SyncE2eeException(
        'e2ee_passphrase_invalid',
        'Sync encryption passphrase does not match.',
      );
    }
  } else {
    if (envelope.keyB64 == null) {
      throw const SyncE2eeException('invalid_e2ee_envelope');
    }
    blobKey = _b64Decode(envelope.keyB64!);
  }

  final nonce = _b64Decode(envelope.nonceB64);
  final aad = utf8.encode(
    'still-wallpaper-blob-v1:${plaintextSha256.toLowerCase()}',
  );
  return chacha20Poly1305Decrypt(
    key: blobKey,
    nonce: nonce,
    sealed: encryptedBytes,
    aad: aad,
  );
}

/// RFC 8439 §2.8 ChaCha20-Poly1305 AEAD encryption. Returns `ciphertext || tag16`.
Uint8List chacha20Poly1305Encrypt({
  required Uint8List key,
  required Uint8List nonce,
  required Uint8List plaintext,
  Uint8List? aad,
}) {
  if (key.length != 32) throw ArgumentError('Key must be 32 bytes');
  if (nonce.length != 12) throw ArgumentError('Nonce must be 12 bytes');
  final effectiveAad = aad ?? Uint8List(0);
  final polyKey = _chacha20Block(key, 0, nonce).sublist(0, 32);
  final out = Uint8List(plaintext.length + _aeadTagBytes);
  _chacha20Xor(key, 1, nonce, plaintext, out);
  final ciphertextView = Uint8List.sublistView(out, 0, plaintext.length);
  final tag = _poly1305AeadTag(polyKey, effectiveAad, ciphertextView);
  out.setRange(plaintext.length, out.length, tag);
  return out;
}

/// RFC 8439 §2.8 ChaCha20-Poly1305 AEAD decryption for `ciphertext || tag16`.
Uint8List chacha20Poly1305Decrypt({
  required Uint8List key,
  required Uint8List nonce,
  required Uint8List sealed,
  Uint8List? aad,
}) {
  if (key.length != 32) throw ArgumentError('Key must be 32 bytes');
  if (nonce.length != 12) throw ArgumentError('Nonce must be 12 bytes');
  if (sealed.length < _aeadTagBytes) {
    throw const SyncE2eeException('aead_auth_failed');
  }
  final effectiveAad = aad ?? Uint8List(0);
  final cipherLen = sealed.length - _aeadTagBytes;
  final ciphertextView = Uint8List.sublistView(sealed, 0, cipherLen);
  final receivedTag = Uint8List.sublistView(sealed, cipherLen, sealed.length);
  final polyKey = _chacha20Block(key, 0, nonce).sublist(0, 32);
  final expectedTag = _poly1305AeadTag(polyKey, effectiveAad, ciphertextView);
  if (!_constantTimeEquals(expectedTag, receivedTag)) {
    throw const SyncE2eeException('aead_auth_failed');
  }
  final plaintext = Uint8List(cipherLen);
  _chacha20Xor(key, 1, nonce, ciphertextView, plaintext);
  return plaintext;
}

/// RFC 2898 / RFC 8018 PBKDF2-HMAC-SHA256.
Uint8List pbkdf2HmacSha256({
  required List<int> password,
  required List<int> salt,
  required int iterations,
  required int keyLength,
}) {
  final hmac = Hmac(sha256, password);
  const hashLen = 32;
  final blockCount = (keyLength + hashLen - 1) ~/ hashLen;
  final output = Uint8List(blockCount * hashLen);
  final saltBlock = Uint8List(salt.length + 4)..setRange(0, salt.length, salt);
  final saltView = ByteData.sublistView(saltBlock);

  for (var block = 1; block <= blockCount; block++) {
    saltView.setUint32(salt.length, block, Endian.big);
    var u = hmac.convert(saltBlock).bytes;
    final t = Uint8List.fromList(u);
    for (var i = 1; i < iterations; i++) {
      u = hmac.convert(u).bytes;
      for (var j = 0; j < hashLen; j++) {
        t[j] ^= u[j];
      }
    }
    output.setRange((block - 1) * hashLen, block * hashLen, t);
  }
  return Uint8List.sublistView(output, 0, keyLength);
}

void _chacha20Xor(
  Uint8List key,
  int initialCounter,
  Uint8List nonce,
  Uint8List input,
  Uint8List output,
) {
  final state = Uint32List(16);
  final working = Uint32List(16);
  final keystream = Uint8List(64);
  final ksView = ByteData.sublistView(keystream);
  _initChaChaState(state, key, initialCounter, nonce);

  var offset = 0;
  var counter = initialCounter;
  while (offset < input.length) {
    state[12] = counter & 0xFFFFFFFF;
    _chacha20Core(state, working, ksView);
    final chunk = min(64, input.length - offset);
    for (var i = 0; i < chunk; i++) {
      output[offset + i] = input[offset + i] ^ keystream[i];
    }
    offset += chunk;
    counter = (counter + 1) & 0xFFFFFFFF;
  }
}

Uint8List _chacha20Block(Uint8List key, int counter, Uint8List nonce) {
  final state = Uint32List(16);
  final working = Uint32List(16);
  final out = Uint8List(64);
  _initChaChaState(state, key, counter, nonce);
  _chacha20Core(state, working, ByteData.sublistView(out));
  return out;
}

void _initChaChaState(
  Uint32List state,
  Uint8List key,
  int counter,
  Uint8List nonce,
) {
  state[0] = 0x61707865;
  state[1] = 0x3320646e;
  state[2] = 0x79622d32;
  state[3] = 0x6b206574;
  final keyData = ByteData.sublistView(key);
  for (var i = 0; i < 8; i++) {
    state[4 + i] = keyData.getUint32(i * 4, Endian.little);
  }
  state[12] = counter & 0xFFFFFFFF;
  final nonceData = ByteData.sublistView(nonce);
  state[13] = nonceData.getUint32(0, Endian.little);
  state[14] = nonceData.getUint32(4, Endian.little);
  state[15] = nonceData.getUint32(8, Endian.little);
}

void _chacha20Core(Uint32List state, Uint32List x, ByteData out) {
  for (var i = 0; i < 16; i++) {
    x[i] = state[i];
  }
  for (var round = 0; round < 10; round++) {
    _quarterRound(x, 0, 4, 8, 12);
    _quarterRound(x, 1, 5, 9, 13);
    _quarterRound(x, 2, 6, 10, 14);
    _quarterRound(x, 3, 7, 11, 15);
    _quarterRound(x, 0, 5, 10, 15);
    _quarterRound(x, 1, 6, 11, 12);
    _quarterRound(x, 2, 7, 8, 13);
    _quarterRound(x, 3, 4, 9, 14);
  }
  for (var i = 0; i < 16; i++) {
    out.setUint32(i * 4, (x[i] + state[i]) & 0xFFFFFFFF, Endian.little);
  }
}

void _quarterRound(Uint32List x, int a, int b, int c, int d) {
  x[a] = (x[a] + x[b]) & 0xFFFFFFFF;
  x[d] = _rotl32(x[d] ^ x[a], 16);
  x[c] = (x[c] + x[d]) & 0xFFFFFFFF;
  x[b] = _rotl32(x[b] ^ x[c], 12);
  x[a] = (x[a] + x[b]) & 0xFFFFFFFF;
  x[d] = _rotl32(x[d] ^ x[a], 8);
  x[c] = (x[c] + x[d]) & 0xFFFFFFFF;
  x[b] = _rotl32(x[b] ^ x[c], 7);
}

int _rotl32(int v, int bits) =>
    ((v << bits) & 0xFFFFFFFF) | ((v & 0xFFFFFFFF) >>> (32 - bits));

final BigInt _poly1305Prime = (BigInt.one << 130) - BigInt.from(5);
final BigInt _mask128 = (BigInt.one << 128) - BigInt.one;

Uint8List _poly1305AeadTag(
  Uint8List polyKey,
  Uint8List aad,
  Uint8List ciphertext,
) {
  final rBytes = Uint8List.fromList(polyKey.sublist(0, 16));
  rBytes[3] &= 15;
  rBytes[7] &= 15;
  rBytes[11] &= 15;
  rBytes[15] &= 15;
  rBytes[4] &= 252;
  rBytes[8] &= 252;
  rBytes[12] &= 252;

  final r = _leBytesToBigInt(rBytes);
  final s = _leBytesToBigInt(Uint8List.sublistView(polyKey, 16, 32));
  var acc = BigInt.zero;

  void feedBlocks(Uint8List data) {
    final fullLen = data.length & ~15;
    for (var i = 0; i < fullLen; i += 16) {
      final n =
          _leBytesToBigInt(Uint8List.sublistView(data, i, i + 16)) |
          (BigInt.one << 128);
      acc = ((acc + n) * r) % _poly1305Prime;
    }
    final rem = data.length - fullLen;
    if (rem > 0) {
      // RFC 8439 §2.8 pads AAD and ciphertext to 16-byte boundaries with zeroes,
      // so the final padded block is always 16 bytes with the high bit at 1 << 128.
      final block = Uint8List(16);
      block.setRange(0, rem, data, fullLen);
      final n = _leBytesToBigInt(block) | (BigInt.one << 128);
      acc = ((acc + n) * r) % _poly1305Prime;
    }
  }

  feedBlocks(aad);
  feedBlocks(ciphertext);

  final lengths = Uint8List(16);
  final lenView = ByteData.sublistView(lengths);
  lenView.setUint64(0, aad.length, Endian.little);
  lenView.setUint64(8, ciphertext.length, Endian.little);
  final lenBlock = _leBytesToBigInt(lengths) | (BigInt.one << 128);
  acc = ((acc + lenBlock) * r) % _poly1305Prime;

  final tagValue = (acc + s) & _mask128;
  final tag = Uint8List(16);
  var tmp = tagValue;
  for (var i = 0; i < 16; i++) {
    tag[i] = (tmp & BigInt.from(0xFF)).toInt();
    tmp = tmp >> 8;
  }
  return tag;
}

BigInt _leBytesToBigInt(Uint8List bytes) {
  var value = BigInt.zero;
  for (var i = bytes.length - 1; i >= 0; i--) {
    value = (value << 8) | BigInt.from(bytes[i]);
  }
  return value;
}

bool _constantTimeEquals(Uint8List a, Uint8List b) {
  if (a.length != b.length) return false;
  var diff = 0;
  for (var i = 0; i < a.length; i++) {
    diff |= a[i] ^ b[i];
  }
  return diff == 0;
}

Uint8List _randomBytes(int length, Random rng) =>
    Uint8List.fromList(List<int>.generate(length, (_) => rng.nextInt(256)));

String _b64Encode(Uint8List bytes) =>
    base64Url.encode(bytes).replaceAll('=', '');

Uint8List _b64Decode(String value) =>
    Uint8List.fromList(base64Url.decode(base64Url.normalize(value)));
