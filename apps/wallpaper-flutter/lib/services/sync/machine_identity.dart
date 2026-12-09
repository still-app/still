import 'dart:convert';
import 'dart:ffi';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:ffi/ffi.dart';

/// Fixed application namespace for deriving stable per-machine sync device IDs
/// without exposing raw OS hardware identifiers to Still Cloud or peers.
const _stillDeviceNamespace = <int>[
  0x8f,
  0x3b,
  0x2c,
  0x1a,
  0x4d,
  0x5e,
  0x4f,
  0x6a,
  0x9b,
  0x8c,
  0x7d,
  0x6e,
  0x5f,
  0x4a,
  0x3b,
  0x2c,
];

String? _cachedHardwareMachineId;

/// Derives a canonical lowercase RFC 4122 UUIDv5 device identifier from
/// [platform] and [machineId].
String deriveDeterministicDeviceId({
  required String platform,
  required String machineId,
}) {
  final normalizedPlatform = platform.trim().toLowerCase();
  final normalizedMachineId = machineId.trim().toLowerCase();
  if (normalizedPlatform.isEmpty || normalizedMachineId.isEmpty) {
    throw const FormatException('Platform and machine ID must be non-empty');
  }
  final nameBytes = utf8.encode(
    'still-device:v1:$normalizedPlatform:$normalizedMachineId',
  );
  final digest = sha1.convert(<int>[..._stillDeviceNamespace, ...nameBytes]);
  final bytes = digest.bytes.sublist(0, 16);
  bytes[6] = (bytes[6] & 0x0f) | 0x50;
  bytes[8] = (bytes[8] & 0x3f) | 0x80;
  final hex = bytes
      .map((value) => value.toRadixString(16).padLeft(2, '0'))
      .join();
  return '${hex.substring(0, 8)}-${hex.substring(8, 12)}-'
      '${hex.substring(12, 16)}-${hex.substring(16, 20)}-'
      '${hex.substring(20)}';
}

/// Resolves the deterministic OS-backed sync device identifier for this host.
String resolveHardwareDeviceIdSync({
  String? Function()? machineIdReader,
  String? platformOverride,
}) {
  final machineId = (machineIdReader ?? readHardwareMachineIdSync)()?.trim();
  if (machineId == null || machineId.isEmpty) {
    throw StateError('Unable to read OS machine identity');
  }
  return deriveDeterministicDeviceId(
    platform: platformOverride ?? Platform.operatingSystem,
    machineId: machineId,
  );
}

/// Reads the OS hardware/installation machine identifier synchronously and
/// caches it for the lifetime of the process.
String? readHardwareMachineIdSync() {
  final cached = _cachedHardwareMachineId;
  if (cached != null && cached.isNotEmpty) return cached;

  String? resolved;
  if (Platform.isWindows) {
    resolved = _readWindowsMachineGuid();
  } else if (Platform.isMacOS) {
    resolved = _readMacPlatformUuid();
  } else if (Platform.isLinux) {
    resolved = _readLinuxMachineId();
  }

  final trimmed = resolved?.trim();
  if (trimmed == null || trimmed.isEmpty) return null;
  _cachedHardwareMachineId = trimmed;
  return trimmed;
}

String? _readWindowsMachineGuid() {
  final advapi32 = DynamicLibrary.open('advapi32.dll');
  final regGetValueW = advapi32
      .lookupFunction<
        Int32 Function(
          IntPtr hkey,
          Pointer<Utf16> lpSubKey,
          Pointer<Utf16> lpValue,
          Uint32 dwFlags,
          Pointer<Uint32> pdwType,
          Pointer<Void> pvData,
          Pointer<Uint32> pcbData,
        ),
        int Function(
          int hkey,
          Pointer<Utf16> lpSubKey,
          Pointer<Utf16> lpValue,
          int dwFlags,
          Pointer<Uint32> pdwType,
          Pointer<Void> pvData,
          Pointer<Uint32> pcbData,
        )
      >('RegGetValueW');

  // HKEY_LOCAL_MACHINE sign-extended for 64-bit IntPtr ((LONG)0x80000002).
  const hkeyLocalMachine = -2147483646;
  // RRF_RT_REG_SZ (0x00000002) | RRF_SUBKEY_WOW6464KEY (0x00010000).
  const flags = 0x00010002;

  final subKey = r'SOFTWARE\Microsoft\Cryptography'.toNativeUtf16();
  final valueName = 'MachineGuid'.toNativeUtf16();
  final pcbData = calloc<Uint32>();
  Pointer<Uint8>? buffer;
  try {
    final sizeStatus = regGetValueW(
      hkeyLocalMachine,
      subKey,
      valueName,
      flags,
      nullptr,
      nullptr,
      pcbData,
    );
    if (sizeStatus != 0 || pcbData.value < 2) return null;
    final capacity = pcbData.value;
    buffer = calloc<Uint8>(capacity);
    pcbData.value = capacity;
    final readStatus = regGetValueW(
      hkeyLocalMachine,
      subKey,
      valueName,
      flags,
      nullptr,
      buffer.cast<Void>(),
      pcbData,
    );
    if (readStatus != 0 || pcbData.value < 2) return null;
    final guid = buffer.cast<Utf16>().toDartString().trim();
    return guid.isEmpty ? null : guid;
  } finally {
    if (buffer != null) calloc.free(buffer);
    calloc.free(pcbData);
    calloc.free(valueName);
    calloc.free(subKey);
  }
}

String? _readMacPlatformUuid() {
  final result = Process.runSync('/usr/sbin/ioreg', const [
    '-rd1',
    '-c',
    'IOPlatformExpertDevice',
  ]);
  if (result.exitCode != 0) return null;
  final stdout = result.stdout;
  if (stdout is! String) return null;
  final match = RegExp(r'"IOPlatformUUID"\s*=\s*"([^"]+)"').firstMatch(stdout);
  final value = match?.group(1)?.trim();
  return (value == null || value.isEmpty) ? null : value;
}

String? _readLinuxMachineId() {
  for (final path in const ['/etc/machine-id', '/var/lib/dbus/machine-id']) {
    final file = File(path);
    if (!file.existsSync()) continue;
    final value = file.readAsStringSync().trim();
    if (value.isNotEmpty) return value;
  }
  return null;
}
