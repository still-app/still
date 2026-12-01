import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:still_desktop/features/wallpaper_sync/lan_auth.dart';
import 'package:still_desktop/features/wallpaper_sync/lan_identity.dart';
import 'package:still_desktop/platform/portable_paths.dart';
import 'package:still_desktop/services/core_bridge.dart';

void main() {
  final library = Platform.environment['STILL_TEST_CORE_LIBRARY'];
  test(
    'native device identities perform mutually authenticated TLS 1.3',
    () async {
      final root = await Directory.systemTemp.createTemp('still-native-tls-');
      final bridges = <NativeCoreBridge>[];
      SecureServerSocket? listener;
      SecureSocket? client, accepted;
      try {
        final identities = <LanTlsIdentity>[];
        for (final name in ['sender', 'receiver']) {
          final paths = PortablePaths.discover(root: '${root.path}/$name');
          await paths.ensureLayout();
          final bridge = NativeCoreBridge.discover(
            paths: paths,
            libraryPath: library,
          );
          bridges.add(bridge);
          identities.add(await LanTlsIdentity.load(bridge));
        }
        final sender = identities[0], receiver = identities[1];
        expect(sender.fingerprint, isNot(receiver.fingerprint));
        expect(
          (await LanTlsIdentity.load(bridges.first)).fingerprint,
          sender.fingerprint,
        );
        listener = await SecureServerSocket.bind(
          InternetAddress.loopbackIPv4,
          0,
          receiver.context(trustedCertificates: [sender.certificatePem]),
          requestClientCertificate: true,
          requireClientCertificate: true,
        );
        final incoming = listener.first.timeout(const Duration(seconds: 10));
        client = await SecureSocket.connect(
          InternetAddress.loopbackIPv4,
          listener.port,
          context: sender.context(),
          onBadCertificate: (certificate) =>
              sha256Hex(certificate.der) == receiver.fingerprint,
          timeout: const Duration(seconds: 10),
        );
        accepted = await incoming;
        expect(sha256Hex(accepted.peerCertificate!.der), sender.fingerprint);
        expect(sha256Hex(client.peerCertificate!.der), receiver.fingerprint);
      } finally {
        client?.destroy();
        accepted?.destroy();
        await listener?.close();
        for (final bridge in bridges) {
          await bridge.sealProfile();
        }
        await root.delete(recursive: true);
      }
    },
    skip: library == null
        ? 'Set STILL_TEST_CORE_LIBRARY to the current native bridge'
        : false,
  );
}
