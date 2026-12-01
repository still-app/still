import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart';

String generateRandomToken({int bytes = 32, Random? random}) {
  final rng = random ?? Random.secure();
  return base64Url
      .encode(List<int>.generate(bytes, (_) => rng.nextInt(256)))
      .replaceAll('=', '');
}

String sha256Hex(List<int> bytes) => sha256.convert(bytes).toString();

bool constantTimeEqualsString(String a, String b) {
  final left = utf8.encode(a), right = utf8.encode(b);
  var diff = left.length ^ right.length;
  for (var i = 0; i < left.length || i < right.length; i++) {
    diff |= (i < left.length ? left[i] : 0) ^ (i < right.length ? right[i] : 0);
  }
  return diff == 0;
}
