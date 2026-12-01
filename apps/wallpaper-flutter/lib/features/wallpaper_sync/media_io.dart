import 'dart:io';

import 'package:crypto/crypto.dart';

import '../../models/wallpaper_asset.dart';
import 'models.dart';

Future<String> computeFileSha256(File file) async {
  final digest = await sha256.bind(file.openRead()).first;
  return digest.toString().toLowerCase();
}

Future<List<int>> readHeaderBytes(File file, {int count = 16}) async {
  final raf = await file.open();
  try {
    return await raf.read(count);
  } finally {
    await raf.close();
  }
}

/// Validates common desktop wallpaper image magic headers.
String? detectImageMimeType(List<int> header) {
  if (header.length >= 8 &&
      header[0] == 0x89 &&
      header[1] == 0x50 &&
      header[2] == 0x4E &&
      header[3] == 0x47 &&
      header[4] == 0x0D &&
      header[5] == 0x0A &&
      header[6] == 0x1A &&
      header[7] == 0x0A) {
    return 'image/png';
  }
  if (header.length >= 3 &&
      header[0] == 0xFF &&
      header[1] == 0xD8 &&
      header[2] == 0xFF) {
    return 'image/jpeg';
  }
  if (header.length >= 12 &&
      header[0] == 0x52 &&
      header[1] == 0x49 &&
      header[2] == 0x46 &&
      header[3] == 0x46 &&
      header[8] == 0x57 &&
      header[9] == 0x45 &&
      header[10] == 0x42 &&
      header[11] == 0x50) {
    return 'image/webp';
  }
  if (header.length >= 2 && header[0] == 0x42 && header[1] == 0x4D) {
    return 'image/bmp';
  }
  if (header.length >= 4 &&
      header[0] == 0x47 &&
      header[1] == 0x49 &&
      header[2] == 0x46 &&
      header[3] == 0x38) {
    return 'image/gif';
  }
  if (header.length >= 12 &&
      header[4] == 0x66 &&
      header[5] == 0x74 &&
      header[6] == 0x79 &&
      header[7] == 0x70) {
    return 'image/avif';
  }
  return null;
}

Future<SyncWallpaperItem> buildSyncItemFromAsset(
  WallpaperAsset asset, {
  required bool favorite,
}) async {
  final file = File(asset.assetPath);
  if (!await file.exists()) {
    throw FileSystemException('Wallpaper file missing', asset.assetPath);
  }
  final length = await file.length();
  if (length <= 0 || length > maxSyncedWallpaperBytes) {
    throw FormatException('Wallpaper exceeds 25 MiB sync limit ($length B)');
  }
  final header = await readHeaderBytes(file);
  final mime = detectImageMimeType(header);
  if (mime == null) {
    throw const FormatException('Unsupported wallpaper image format');
  }
  final hash = await computeFileSha256(file);
  return SyncWallpaperItem(
    sha256: hash,
    bytes: length,
    mimeType: mime,
    width: asset.width,
    height: asset.height,
    favorite: favorite,
    metadata: SyncWallpaperMetadata.fromAsset(asset),
  );
}

/// Streams a blob into a temporary `.part` file, verifies size, image magic
/// bytes, and SHA-256 (when [verifyExactSha256] is true), invokes [onVerified],
/// and always removes the `.part` file.
Future<T> withVerifiedDownloadedWallpaper<T>({
  required String tempDirectory,
  required String eventId,
  required int itemIndex,
  required String expectedSha256,
  bool verifyExactSha256 = true,
  required SyncCancelToken cancelToken,
  required Future<void> Function(IOSink sink) writeBlob,
  required Future<T> Function(String filePath, String verifiedSha256)
  onVerified,
}) async {
  final safeId = eventId.replaceAll(RegExp(r'[^a-zA-Z0-9_-]'), '_');
  final temp = File(
    '$tempDirectory${Platform.pathSeparator}sync-$safeId-$itemIndex.part',
  );
  if (await temp.exists()) await temp.delete();
  final sink = temp.openWrite();
  var closed = false;
  try {
    await writeBlob(sink);
    await sink.flush();
    await sink.close();
    closed = true;
    cancelToken.throwIfCancelled();

    final size = await temp.length();
    if (size <= 0 || size > maxSyncedWallpaperBytes) {
      throw const FormatException('Downloaded wallpaper exceeds size limit');
    }
    if (detectImageMimeType(await readHeaderBytes(temp)) == null) {
      throw const FormatException('Downloaded file is not a valid image');
    }
    final actualHash = await computeFileSha256(temp);
    if (verifyExactSha256 && actualHash != expectedSha256.toLowerCase()) {
      throw const FormatException('Downloaded wallpaper SHA-256 mismatch');
    }
    return await onVerified(temp.path, actualHash);
  } finally {
    if (!closed) {
      try {
        await sink.close();
      } on Object {
        // Ignore close error on abort.
      }
    }
    if (await temp.exists()) {
      try {
        await temp.delete();
      } on Object {
        // Ignore if already moved.
      }
    }
  }
}
