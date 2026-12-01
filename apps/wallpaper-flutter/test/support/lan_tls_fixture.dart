import 'dart:io';

import 'package:still_desktop/features/wallpaper_sync/lan_identity.dart';
import 'package:still_desktop/platform/portable_paths.dart';

// These committed keys are public test fixtures and must never be used by an app.
Future<LanTlsIdentity> testLanIdentity(PortablePaths paths, String name) async {
  final file = File('${paths.permissions}/public-test-$name.key');
  await file.parent.create(recursive: true);
  await File('test/fixtures/lan-tls/$name.key').copy(file.path);
  final certificate = File(
    '${paths.permissions}/wallpaper-sync-identity-v2/certificate.pem',
  );
  await certificate.parent.create(recursive: true);
  await File('test/fixtures/lan-tls/$name.pem').copy(certificate.path);
  return LanTlsIdentity(
    certificatePem: await File('test/fixtures/lan-tls/$name.pem')
        .readAsString(),
    privateKeyPath: file.path,
  );
}
