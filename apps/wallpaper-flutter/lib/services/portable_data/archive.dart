import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';

import 'layout.dart';
import 'models.dart';

const _backupFormat = 'still-portable-backup';
const _backupVersion = 2;
const _maximumHeaderBytes = 64 * 1024;
const _copyBlockSize = 256 * 1024;

/// Streaming v1/v2 codec. Extraction verifies every byte before restore.
final class PortableArchive {
  const PortableArchive();

  static const extension = '.stillbackup';

  Future<void> write(
    File archive,
    List<(File, String)> entries,
    DateTime createdAt,
    bool includeCredentials,
  ) async {
    final output = await archive.open(mode: FileMode.write);
    try {
      await _writeHeader(output, {
        'format': _backupFormat,
        'version': _backupVersion,
        'createdAt': createdAt.toIso8601String(),
        'fileCount': entries.length,
        'includesCredentials': includeCredentials,
      });
      for (final entry in entries) {
        if (!isSafeArchivePath(entry.$2))
          throw PortableBackupException(
            'File path is not portable: ${entry.$2}',
          );
        await _writeHeader(output, {
          'path': entry.$2,
          'size': await entry.$1.length(),
          'sha256': await hashBackupFile(entry.$1),
        });
        await for (final block in entry.$1.openRead()) {
          await output.writeFrom(block);
        }
      }
      await _writeHeader(output, {'end': true});
      await output.flush();
    } finally {
      await output.close();
    }
  }

  Future<PortableBackupInfo> inspect(File file) async {
    final input = await file.open();
    try {
      final prefix = await input.read(22);
      if (String.fromCharCodes(prefix).startsWith('age-encryption.org/v1')) {
        return PortableBackupInfo(
          path: file.absolute.path,
          createdAt: (await file.lastModified()).toUtc(),
          bytes: await file.length(),
          fileCount: 0,
          encrypted: true,
        );
      }
      await input.setPosition(0);
      final header = await _readHeader(input);
      _validateArchiveHeader(header);
      final createdAt = DateTime.parse(header['createdAt'] as String).toUtc();
      final fileCount = header['fileCount'];
      if (fileCount is! int || fileCount < 0) {
        throw const PortableBackupException('Invalid backup file count');
      }
      return PortableBackupInfo(
        path: file.absolute.path,
        createdAt: createdAt,
        bytes: await file.length(),
        fileCount: fileCount,
      );
    } finally {
      await input.close();
    }
  }

  Future<void> extractAndVerify(File source, Directory staging) async {
    final input = await source.open();
    var extractedCount = 0;
    try {
      final archiveHeader = await _readHeader(input);
      _validateArchiveHeader(archiveHeader);
      final declaredCount = archiveHeader['fileCount'] as int;
      final seen = <String>{};
      while (true) {
        final header = await _readHeader(input);
        if (header['end'] == true) break;
        final relativePath = header['path'];
        final size = header['size'];
        final expectedHash = header['sha256'];
        if (relativePath is! String ||
            size is! int ||
            size < 0 ||
            expectedHash is! String ||
            !isSafeArchivePath(relativePath) ||
            (isDatabaseArtifact(
                  relativePath.startsWith('data/')
                      ? relativePath.substring(5)
                      : relativePath,
                ) &&
                !const {
                  'wallpaper.db',
                  'data/wallpaper.db',
                }.contains(relativePath.toLowerCase())) ||
            !seen.add(
              Platform.isWindows ? relativePath.toLowerCase() : relativePath,
            )) {
          throw const PortableBackupException('Invalid backup entry');
        }
        final parts = relativePath.split('/');
        final classified = archiveHeader['version'] == 1
            ? '${legacyStorageClass(parts.first)}/$relativePath'
            : relativePath;
        final classifiedParts = classified.split('/');
        if (classifiedParts.length < 2 ||
            !const {
              'config',
              'data',
              'state',
            }.contains(classifiedParts.first) ||
            isEphemeralBackupEntry(classifiedParts[1]) ||
            (classifiedParts[1].toLowerCase() == 'wallpaper.db' &&
                classifiedParts.first != 'data')) {
          throw const PortableBackupException(
            'Invalid classified backup entry',
          );
        }
        final target = File(joinRelative(staging.path, classified));
        await target.parent.create(recursive: true);
        final output = await target.open(mode: FileMode.write);
        final digestOutput = _DigestOutput();
        final digestInput = sha256.startChunkedConversion(digestOutput);
        var remaining = size;
        try {
          while (remaining > 0) {
            final block = await input.read(min(_copyBlockSize, remaining));
            if (block.isEmpty) {
              throw const PortableBackupException('Backup is truncated');
            }
            remaining -= block.length;
            digestInput.add(block);
            await output.writeFrom(block);
          }
          await output.flush();
        } finally {
          digestInput.close();
          await output.close();
        }
        if (digestOutput.value?.toString() != expectedHash) {
          throw PortableBackupException('Checksum mismatch for $relativePath');
        }
        extractedCount++;
        if (extractedCount > declaredCount) {
          throw const PortableBackupException('Backup contains extra files');
        }
      }
      if (extractedCount != declaredCount ||
          await input.position() != await input.length()) {
        throw const PortableBackupException('Backup manifest is incomplete');
      }
    } finally {
      await input.close();
    }
  }

  static void _validateArchiveHeader(Map<String, Object?> header) {
    if (header['format'] != _backupFormat ||
        !const {1, _backupVersion}.contains(header['version']) ||
        header['createdAt'] is! String ||
        header['fileCount'] is! int) {
      throw const PortableBackupException('Unsupported backup format');
    }
  }

  static Future<void> _writeHeader(
    RandomAccessFile output,
    Map<String, Object?> value,
  ) => output.writeString('${jsonEncode(value)}\n');

  static Future<Map<String, Object?>> _readHeader(
    RandomAccessFile input,
  ) async {
    final bytes = <int>[];
    while (bytes.length <= _maximumHeaderBytes) {
      final value = await input.readByte();
      if (value == -1) {
        throw const PortableBackupException('Backup is truncated');
      }
      if (value == 0x0a) break;
      bytes.add(value);
    }
    if (bytes.length > _maximumHeaderBytes) {
      throw const PortableBackupException('Backup header is too large');
    }
    Object? value;
    try {
      value = jsonDecode(utf8.decode(bytes));
    } on FormatException {
      throw const PortableBackupException('Invalid backup header');
    }
    if (value is! Map<String, Object?>) {
      throw const PortableBackupException('Invalid backup header');
    }
    return value;
  }
}

Future<String> hashBackupFile(File file) async {
  final output = _DigestOutput();
  final input = sha256.startChunkedConversion(output);
  await for (final block in file.openRead()) {
    input.add(block);
  }
  input.close();
  return output.value!.toString();
}

class _DigestOutput implements Sink<Digest> {
  Digest? value;

  @override
  void add(Digest data) => value = data;

  @override
  void close() {}
}
