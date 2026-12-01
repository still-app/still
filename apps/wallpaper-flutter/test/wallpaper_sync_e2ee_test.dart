import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:still_desktop/features/wallpaper_sync/e2ee.dart';

Uint8List _hex(String input) {
  final clean = input.replaceAll(RegExp(r'\s+'), '');
  final out = Uint8List(clean.length ~/ 2);
  for (var i = 0; i < out.length; i++) {
    out[i] = int.parse(clean.substring(i * 2, i * 2 + 2), radix: 16);
  }
  return out;
}

String _toHex(Uint8List bytes) =>
    bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();

void main() {
  test('ChaCha20-Poly1305 matches RFC 8439 section 2.8.2 test vector', () {
    final key = _hex(
      '808182838485868788898a8b8c8d8e8f909192939495969798999a9b9c9d9e9f',
    );
    final nonce = _hex('070000004041424344454647');
    final aad = _hex('50515253c0c1c2c3c4c5c6c7');
    final plaintext = Uint8List.fromList(
      utf8.encode(
        "Ladies and Gentlemen of the class of '99: If I could offer you only one tip for the future, sunscreen would be it.",
      ),
    );
    const expectedCipher =
        'd31a8d34648e60db7b86afbc53ef7ec2a4aded51296e08fea9e2b5a736ee62d6'
        '3dbea45e8ca9671282fafb69da92728b1a71de0a9e060b2905d6a5b67ecd3b36'
        '92ddbd7f2d778b8c9803aee328091b58fab324e4fad675945585808b4831d7bc'
        '3ff4def08e4b7a9de576d26586cec64b6116';
    const expectedTag = '1ae10b594f09e26a7e902ecbd0600691';

    final sealed = chacha20Poly1305Encrypt(
      key: key,
      nonce: nonce,
      plaintext: plaintext,
      aad: aad,
    );
    expect(_toHex(sealed), expectedCipher + expectedTag);

    final decrypted = chacha20Poly1305Decrypt(
      key: key,
      nonce: nonce,
      sealed: sealed,
      aad: aad,
    );
    expect(decrypted, plaintext);

    // Flipping a single bit in ciphertext or tag must fail authentication.
    final tampered = Uint8List.fromList(sealed);
    tampered[0] ^= 0x01;
    expect(
      () => chacha20Poly1305Decrypt(
        key: key,
        nonce: nonce,
        sealed: tampered,
        aad: aad,
      ),
      throwsA(isA<SyncE2eeException>()),
    );
  });

  test('PBKDF2-HMAC-SHA256 matches RFC 6070 / test vector', () {
    final derived = pbkdf2HmacSha256(
      password: utf8.encode('password'),
      salt: utf8.encode('salt'),
      iterations: 2,
      keyLength: 32,
    );
    expect(
      _toHex(derived),
      'ae4d0c95af6b46d32d0adff928f06dd02a303f8ef3c251dfd6e2d85a95474c43',
    );
  });

  test('file E2EE supports zero-config and passphrase-wrapped zero-knowledge modes', () async {
    final dir = await Directory.systemTemp.createTemp('still-e2ee-test-');
    addTearDown(() => dir.delete(recursive: true));
    final plainBytes = Uint8List.fromList(
      List<int>.generate(128 * 1024 + 17, (i) => (i * 31) & 0xFF),
    );
    final plainSha = sha256.convert(plainBytes).toString();
    final src = File('${dir.path}/plain.png')..writeAsBytesSync(plainBytes);
    final enc = File('${dir.path}/cipher.bin');

    // 1. Zero-config mode (R2 sees only ciphertext, envelope carries per-blob key)
    final directEnv = await encryptFileForRelay(
      source: src,
      target: enc,
      plaintextSha256: plainSha,
    );
    expect(directEnv.alg, e2eeAlgDirect);
    expect(directEnv.requiresPassphrase, isFalse);
    expect(directEnv.cipherSha256, isNot(plainSha));
    final directDecrypted = decryptBytesFromRelay(
      encryptedBytes: await enc.readAsBytes(),
      plaintextSha256: plainSha,
      envelope: directEnv,
    );
    expect(directDecrypted, plainBytes);

    // 2. Passphrase-wrapped zero-knowledge mode (neither R2 nor server sees key)
    final zkEnv = await encryptFileForRelay(
      source: src,
      target: enc,
      plaintextSha256: plainSha,
      passphrase: 'correct-horse-battery-staple',
    );
    expect(zkEnv.alg, e2eeAlgPassphraseWrapped);
    expect(zkEnv.requiresPassphrase, isTrue);
    expect(zkEnv.keyB64, isNull);
    final cipherBytes = await enc.readAsBytes();

    expect(
      () => decryptBytesFromRelay(
        encryptedBytes: cipherBytes,
        plaintextSha256: plainSha,
        envelope: zkEnv,
      ),
      throwsA(
        isA<SyncE2eeException>().having(
          (e) => e.code,
          'code',
          'e2ee_passphrase_required',
        ),
      ),
    );
    expect(
      () => decryptBytesFromRelay(
        encryptedBytes: cipherBytes,
        plaintextSha256: plainSha,
        envelope: zkEnv,
        passphrase: 'wrong-passphrase',
      ),
      throwsA(
        isA<SyncE2eeException>().having(
          (e) => e.code,
          'code',
          'e2ee_passphrase_invalid',
        ),
      ),
    );
    final zkDecrypted = decryptBytesFromRelay(
      encryptedBytes: cipherBytes,
      plaintextSha256: plainSha,
      envelope: zkEnv,
      passphrase: 'correct-horse-battery-staple',
    );
    expect(zkDecrypted, plainBytes);
  });
}
