import 'dart:convert';
import 'dart:io';

import '../portable_paths.dart';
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
    final file = File(paths.driverTrustFile);
    final backup = File('${file.path}.bak');
    final primary = await _readTrustCandidate(file);
    if (primary != null) return primary;
    final recovered = await _readTrustCandidate(backup);
    if (recovered == null) return {};
    await _restorePortableFile(file, backup);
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
    } on Object {
      return null;
    }
  }

  Future<void> _write(Map<String, String> value) async {
    await paths.ensureLayout();
    final target = File(paths.driverTrustFile);
    final temporary = File('${target.path}.tmp');
    final backup = File('${target.path}.bak');
    await temporary.writeAsString(jsonEncode(value), flush: true);
    await _commitPortableFile(target, temporary, backup);
  }
}

Future<void> _commitPortableFile(
  File target,
  File temporary,
  File backup,
) async {
  if (await backup.exists()) await backup.delete();
  var movedTarget = false;
  try {
    if (await target.exists()) {
      await target.rename(backup.path);
      movedTarget = true;
    }
    await temporary.rename(target.path);
    if (await backup.exists()) await backup.delete();
  } on Object {
    if (await target.exists()) await target.delete();
    if (movedTarget && await backup.exists()) {
      await backup.rename(target.path);
    }
    rethrow;
  } finally {
    if (await temporary.exists()) await temporary.delete();
  }
}

Future<void> _restorePortableFile(File target, File backup) async {
  if (!await backup.exists()) return;
  final temporary = File('${target.path}.recovering');
  await backup.copy(temporary.path);
  if (await target.exists()) await target.delete();
  await temporary.rename(target.path);
}
