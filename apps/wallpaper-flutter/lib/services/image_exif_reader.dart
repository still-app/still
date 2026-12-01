import 'dart:io';
import 'dart:typed_data';

/// Lightweight zero-dependency EXIF header parser for local JPEG photographs.
/// Reads only the leading 64 KiB header and never decodes pixel data.
class LocalPhotoExif {
  const LocalPhotoExif({
    this.camera,
    this.dateTaken,
    this.focalLength,
    this.aperture,
    this.iso,
    this.exposure,
  });

  final String? camera;
  final String? dateTaken;
  final String? focalLength;
  final String? aperture;
  final String? iso;
  final String? exposure;

  bool get isEmpty =>
      camera == null &&
      dateTaken == null &&
      focalLength == null &&
      aperture == null &&
      iso == null &&
      exposure == null;

  List<String> get chips => [
    if (camera != null) camera!,
    if (focalLength != null) focalLength!,
    if (aperture != null) aperture!,
    if (exposure != null) exposure!,
    if (iso != null) iso!,
    if (dateTaken != null) dateTaken!,
  ];

  static const int _maxCacheEntries = 256;
  static final Map<String, LocalPhotoExif?> _cache = {};
  static final Map<String, LocalPhotoExif?> _byPath = {};

  /// Synchronous non-blocking lookup for previously parsed EXIF metadata so
  /// search filters can match camera/lens/ISO chips without touching disk.
  static LocalPhotoExif? peekCached(String path) => _byPath[path];

  static Future<LocalPhotoExif?> readFile(String path) async {
    try {
      final file = File(path);
      final stat = await file.stat();
      if (stat.type != FileSystemEntityType.file) return null;
      final cacheKey =
          '$path|${stat.modified.millisecondsSinceEpoch}|${stat.size}';
      if (_cache.containsKey(cacheKey)) {
        final hit = _cache.remove(cacheKey);
        _cache[cacheKey] = hit;
        _byPath[path] = hit;
        return hit;
      }
      final raf = await file.open();
      final Uint8List bytes;
      try {
        bytes = await raf.read(65536);
      } finally {
        await raf.close();
      }
      final parsed = parseBytes(bytes);
      if (_cache.length >= _maxCacheEntries) {
        final evicted = _cache.keys.first;
        _cache.remove(evicted);
        final sep = evicted.indexOf('|');
        if (sep > 0) _byPath.remove(evicted.substring(0, sep));
      }
      _cache[cacheKey] = parsed;
      _byPath[path] = parsed;
      return parsed;
    } catch (_) {
      return null;
    }
  }

  static LocalPhotoExif? parseBytes(Uint8List bytes) {
    if (bytes.length < 16 || bytes[0] != 0xFF || bytes[1] != 0xD8) return null;
    var offset = 2;
    while (offset + 4 < bytes.length) {
      if (bytes[offset] != 0xFF) break;
      final marker = bytes[offset + 1];
      if (marker == 0xDA || marker == 0xD9) break;
      final segLen = (bytes[offset + 2] << 8) | bytes[offset + 3];
      if (segLen < 2 || offset + 2 + segLen > bytes.length) break;
      if (marker == 0xE1 &&
          segLen >= 16 &&
          bytes[offset + 4] == 0x45 && // E
          bytes[offset + 5] == 0x78 && // x
          bytes[offset + 6] == 0x69 && // i
          bytes[offset + 7] == 0x66 && // f
          bytes[offset + 8] == 0x00 &&
          bytes[offset + 9] == 0x00) {
        return _parseTiff(bytes, offset + 10, segLen - 8);
      }
      offset += 2 + segLen;
    }
    return null;
  }

  static LocalPhotoExif? _parseTiff(Uint8List data, int base, int len) {
    if (len < 12 || base + len > data.length) return null;
    final little = data[base] == 0x49 && data[base + 1] == 0x49;
    final big = data[base] == 0x4D && data[base + 1] == 0x4D;
    if (!little && !big) return null;
    final endian = little ? Endian.little : Endian.big;
    final view = ByteData.sublistView(data, base, base + len);
    if (view.getUint16(2, endian) != 42) return null;
    final ifd0 = view.getUint32(4, endian);

    String? make, model, date;
    int? exifIfd;

    void readIfd(
      int start,
      void Function(int tag, int type, int count, int valOff) visit,
    ) {
      if (start + 2 > len) return;
      final entries = view.getUint16(start, endian);
      for (var i = 0; i < entries; i++) {
        final pos = start + 2 + i * 12;
        if (pos + 12 > len) break;
        final tag = view.getUint16(pos, endian);
        final type = view.getUint16(pos + 2, endian);
        final count = view.getUint32(pos + 4, endian);
        visit(tag, type, count, pos + 8);
      }
    }

    String? readAscii(int count, int valOff) {
      if (count <= 0 || count > 128) return null;
      final start = count <= 4 ? valOff : view.getUint32(valOff, endian);
      if (start + count > len) return null;
      final chars = <int>[];
      for (var i = 0; i < count; i++) {
        final b = view.getUint8(start + i);
        if (b == 0) break;
        if (b >= 32 && b < 127) chars.add(b);
      }
      final s = String.fromCharCodes(chars).trim();
      return s.isEmpty ? null : s;
    }

    double? readRational(int valOff) {
      final start = view.getUint32(valOff, endian);
      if (start + 8 > len) return null;
      final num = view.getUint32(start, endian);
      final den = view.getUint32(start + 4, endian);
      return den == 0 ? null : num / den;
    }

    readIfd(ifd0, (tag, type, count, valOff) {
      if (tag == 0x010F && type == 2) make = readAscii(count, valOff);
      if (tag == 0x0110 && type == 2) model = readAscii(count, valOff);
      if (tag == 0x0132 && type == 2) date = readAscii(count, valOff);
      if (tag == 0x8769 && type == 4) exifIfd = view.getUint32(valOff, endian);
    });

    String? focal, aperture, iso, exposure;
    if (exifIfd case final sub?) {
      readIfd(sub, (tag, type, count, valOff) {
        if (tag == 0x9003 && type == 2) {
          date = readAscii(count, valOff) ?? date;
        }
        if (tag == 0x829A && type == 5) {
          final v = readRational(valOff);
          if (v != null && v > 0) {
            exposure = v >= 1.0
                ? '${v.toStringAsFixed(1)}s'
                : '1/${(1.0 / v).round()}s';
          }
        }
        if (tag == 0x829D && type == 5) {
          final v = readRational(valOff);
          if (v != null && v > 0) {
            aperture = 'f/${v.toStringAsFixed(v >= 10 ? 0 : 1)}';
          }
        }
        if (tag == 0x8827 && type == 3) {
          final v = view.getUint16(valOff, endian);
          if (v > 0) iso = 'ISO $v';
        }
        if (tag == 0x920A && type == 5) {
          final v = readRational(valOff);
          if (v != null && v > 0) focal = '${v.round()}mm';
        }
      });
    }

    final cameraName = [
      if (make != null &&
          (model == null ||
              !model!.toLowerCase().contains(make!.toLowerCase())))
        make!,
      if (model != null) model!,
    ].join(' ').trim();

    final formattedDate = date != null && date!.length >= 10
        ? date!.substring(0, 10).replaceAll(':', '-')
        : null;

    final result = LocalPhotoExif(
      camera: cameraName.isEmpty ? null : cameraName,
      dateTaken: formattedDate,
      focalLength: focal,
      aperture: aperture,
      iso: iso,
      exposure: exposure,
    );
    return result.isEmpty ? null : result;
  }
}
