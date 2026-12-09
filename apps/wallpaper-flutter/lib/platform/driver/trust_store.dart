import 'dart:convert';
import 'dart:io';

import '../portable_paths.dart';
import '../private_storage.dart';
import 'exceptions.dart';
import 'manifest.dart';

export 'exceptions.dart';

class PlatformDriverTrustStore {
  PlatformDriverTrustStore(this.paths);

  final PortablePaths paths;

  Future<bool> isAuthorized(PlatformDriverManifest manifest) async {
    final trusted = await _read();
    return trusted[manifest.id] == await manifest.fingerprint();
  }

  Future<void> remember(
    PlatformDriverManifest manifest, {
    String? expectedFingerprint,
  }) async {
    await paths.ensureLayout();
    final trusted = await _read();
    final fingerprint = await manifest.fingerprint();
    if (expectedFingerprint != null && fingerprint != expectedFingerprint) {
      throw const PlatformDriverException(
        'Driver changed before authorization',
      );
    }
    trusted[manifest.id] = fingerprint;
    await _write(trusted);
  }

  Future<void> revoke(String id) async {
    final trusted = await _read();
    trusted.remove(id);
    await _write(trusted);
  }

  Future<Map<String, String>> _read() async {
    await recoverAtomicFileBackup(paths.driverTrustFile);
    final file = File(paths.driverTrustFile);
    final primary = await _readTrustCandidate(file);
    if (primary != null) return primary;
    final backup = File('${file.path}.bak');
    final recovered = await _readTrustCandidate(backup);
    if (recovered == null) return {};
    await writeAtomicPrivateText(file.path, jsonEncode(recovered));
    return recovered;
  }

  Future<Map<String, String>?> _readTrustCandidate(File file) async {
    if (!await file.exists()) return null;
    try {
      final value = jsonDecode(await file.readAsString());
      if (value is! Map) return null;
      return {
        for (final entry in value.entries)
          if (entry.value is String)
            entry.key.toString(): entry.value as String,
      };
    } on FormatException {
      return null;
    }
  }

  Future<void> _write(Map<String, String> value) async {
    await paths.ensureLayout();
    await writeAtomicPrivateText(paths.driverTrustFile, jsonEncode(value));
  }
}
