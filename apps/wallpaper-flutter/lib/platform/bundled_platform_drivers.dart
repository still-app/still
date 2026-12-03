import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';

import 'platform_driver.dart';
import 'portable_paths.dart';

/// Only bytes matching this application's bundled catalog can be trusted here.
/// A package name, publisher string or previously granted trust is insufficient.
class BundledPlatformDrivers {
  BundledPlatformDrivers({required this.paths, required this.assets});

  final PortablePaths paths;
  final AssetBundle assets;
  final Map<String, String> fingerprints = {};

  Future<void> install({
    required Future<String> Function(String directory) installDirectory,
    required PlatformDriverTrustStore trust,
  }) async {
    final catalog = jsonDecode(
      await assets.loadString('assets/bundled-drivers/catalog.json'),
    ) as Map<String, Object?>;
    if (catalog['schemaVersion'] != 1) {
      throw const PlatformDriverException('Unsupported bundled driver catalog');
    }
    final receipt = File('${paths.permissions}/bundled-drivers.json');
    var previous = <String, Object?>{};
    if (await receipt.exists()) {
      try {
        previous =
            jsonDecode(await receipt.readAsString()) as Map<String, Object?>;
      } on Object {
        // An unreadable receipt cannot authorize an update over existing code.
      }
    }
    final next = {...previous};
    for (final entry
        in (catalog['drivers'] as List).cast<Map<String, Object?>>()) {
      final id = entry['id'] as String;
      if (!RegExp(r'^[a-z0-9]+(?:[.-][a-z0-9]+)+$').hasMatch(id)) {
        throw const PlatformDriverException('Invalid bundled driver ID');
      }
      final expected = entry['fingerprint'] as String;
      fingerprints[id] = expected;
      final installed = File('${paths.drivers}/$id/driver.json');
      if (await installed.exists()) {
        try {
          final old = await PlatformDriverManifest.load(installed);
          final oldHash = await old.fingerprint();
          if (oldHash == expected) continue;
          if (oldHash != previous[id] || !await trust.isAuthorized(old))
            continue;
        } on Object {
          // A broken or user-replaced package must not stop other adapters.
          // Preserve it for explicit review rather than granting new trust.
          continue;
        }
      }
      final stage = await Directory(paths.temporary)
          .createTemp('bundled-driver-');
      try {
        final files = entry['files'] as Map<String, Object?>;
        final assetPrefix = entry['assetPrefix'] as String? ?? '$id/';
        if (!RegExp(r'^[A-Za-z0-9_./-]+$').hasMatch(assetPrefix) ||
            assetPrefix.contains('..')) {
          throw const PlatformDriverException(
            'Invalid bundled driver asset prefix',
          );
        }
        for (final file in files.entries) {
          if (!RegExp(r'^[A-Za-z0-9_.-]+$').hasMatch(file.key)) {
            throw const PlatformDriverException(
              'Invalid bundled driver resource path',
            );
          }
          final data = await assets.load(
            'assets/bundled-drivers/$assetPrefix${file.key}',
          );
          final bytes = data.buffer.asUint8List(
            data.offsetInBytes,
            data.lengthInBytes,
          );
          if (sha256.convert(bytes).toString() != file.value) {
            throw const PlatformDriverException(
              'Bundled driver resource hash mismatch',
            );
          }
          await File('${stage.path}/${file.key}')
              .writeAsBytes(bytes, flush: true);
        }
        final manifest = await PlatformDriverManifest.load(
          File('${stage.path}/driver.json'),
        );
        if (manifest.id != id || await manifest.fingerprint() != expected) {
          throw const PlatformDriverException(
            'Bundled driver package hash mismatch',
          );
        }
        final executable = entry['executable'] as String;
        if (!files.containsKey(executable)) {
          throw const PlatformDriverException(
            'Bundled driver executable missing',
          );
        }
        if (!Platform.isWindows) {
          final result = await Process.run('/bin/chmod', [
            '755',
            '${stage.path}/$executable',
          ]);
          if (result.exitCode != 0) {
            throw const PlatformDriverException(
              'Cannot prepare bundled driver executable',
            );
          }
        }
        await installDirectory(stage.path);
        final active = await PlatformDriverManifest.load(installed);
        if (await active.fingerprint() != expected) {
          throw const PlatformDriverException(
            'Installed bundled driver hash mismatch',
          );
        }
        await trust.remember(active, expectedFingerprint: expected);
        next[id] = expected;
      } finally {
        await stage.delete(recursive: true);
      }
    }
    final pending = File('${receipt.path}.tmp');
    final encodedPrevious = jsonEncode(previous);
    final encodedNext = jsonEncode(next);
    if (encodedNext != encodedPrevious || !await receipt.exists()) {
      await pending.writeAsString(encodedNext, flush: true);
      // Receipts only permit updating an already authorized, unchanged package.
      // Losing one on interruption preserves the package for manual review.
      if (await receipt.exists()) await receipt.delete();
      await pending.rename(receipt.path);
    }
  }
}
