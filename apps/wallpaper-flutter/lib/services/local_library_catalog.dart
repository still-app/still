import 'dart:convert';
import 'dart:io';

/// Cached image metadata stored in `library-catalog.json` (schema v2).
class LocalImageMetadata {
  const LocalImageMetadata({
    required this.size,
    required this.modifiedMilliseconds,
    required this.width,
    required this.height,
    required this.contentHash,
    this.palette = const [],
  });

  factory LocalImageMetadata.fromJson(Map<String, Object?> json) {
    final size = json['size'];
    final modified = json['modifiedMilliseconds'];
    final width = json['width'];
    final height = json['height'];
    final contentHash = json['contentHash'];
    final rawPalette = json['palette'];
    if (size is! int ||
        modified is! int ||
        width is! int ||
        height is! int ||
        contentHash is! String ||
        !RegExp(r'^[0-9a-f]{64}$').hasMatch(contentHash) ||
        size < 0 ||
        width <= 0 ||
        height <= 0) {
      throw const FormatException('Invalid local image metadata');
    }
    final palette = rawPalette is List
        ? [
            for (final entry in rawPalette)
              if (entry is String && entry.isNotEmpty) entry,
          ]
        : const <String>[];
    return LocalImageMetadata(
      size: size,
      modifiedMilliseconds: modified,
      width: width,
      height: height,
      contentHash: contentHash,
      palette: palette,
    );
  }

  final int size;
  final int modifiedMilliseconds;
  final int width;
  final int height;
  final String contentHash;
  final List<String> palette;

  Map<String, Object?> toJson() => {
    'size': size,
    'modifiedMilliseconds': modifiedMilliseconds,
    'width': width,
    'height': height,
    'contentHash': contentHash,
    if (palette.isNotEmpty) 'palette': palette,
  };

  @override
  bool operator ==(Object other) =>
      other is LocalImageMetadata &&
      size == other.size &&
      modifiedMilliseconds == other.modifiedMilliseconds &&
      width == other.width &&
      height == other.height &&
      contentHash == other.contentHash &&
      palette.length == other.palette.length &&
      [for (var i = 0; i < palette.length; i++) palette[i] == other.palette[i]]
          .every((matched) => matched);

  @override
  int get hashCode => Object.hash(
    size,
    modifiedMilliseconds,
    width,
    height,
    contentHash,
    Object.hashAll(palette),
  );
}

Future<Map<String, LocalImageMetadata>> readLocalLibraryCatalog(
  String catalogPath,
) async {
  final file = File(catalogPath);
  if (!await file.exists()) return {};
  try {
    final root = jsonDecode(await file.readAsString());
    if (root is! Map || root['schemaVersion'] != 2 || root['items'] is! Map) {
      return {};
    }
    return {
      for (final entry in (root['items'] as Map).entries)
        if (entry.value is Map)
          entry.key.toString(): LocalImageMetadata.fromJson(
            (entry.value as Map).cast<String, Object?>(),
          ),
    };
  } on Object {
    return {};
  }
}

Future<void> writeLocalLibraryCatalog(
  String catalogPath,
  Map<String, LocalImageMetadata> catalog,
) async {
  final target = File(catalogPath);
  final temporary = File('${target.path}.tmp');
  final document = const JsonEncoder.withIndent('  ').convert({
    'schemaVersion': 2,
    'items': {
      for (final entry in catalog.entries) entry.key: entry.value.toJson(),
    },
  });
  await temporary.writeAsString('$document\n', flush: true);
  if (await target.exists()) await target.delete();
  await temporary.rename(target.path);
}

bool localLibraryCatalogEquals(
  Map<String, LocalImageMetadata> left,
  Map<String, LocalImageMetadata> right,
) {
  if (left.length != right.length) return false;
  for (final entry in left.entries) {
    if (right[entry.key] != entry.value) return false;
  }
  return true;
}
