import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

// Uncompressed pixels keep differently colored fixtures equal in byte count.
Uint8List solidPng(int red, int green, int blue) {
  List<int> u32(int value) =>
      (ByteData(4)..setUint32(0, value)).buffer.asUint8List();
  List<int> chunk(String name, List<int> bytes) {
    final body = [...ascii.encode(name), ...bytes];
    var crc = 0xffffffff;
    for (final byte in body) {
      crc ^= byte;
      for (var bit = 0; bit < 8; bit++) {
        crc = (crc >> 1) ^ ((crc & 1) != 0 ? 0xedb88320 : 0);
      }
    }
    return [...u32(bytes.length), ...body, ...u32(crc ^ 0xffffffff)];
  }

  return Uint8List.fromList([
    137,
    80,
    78,
    71,
    13,
    10,
    26,
    10,
    ...chunk('IHDR', [...u32(2), ...u32(2), 8, 6, 0, 0, 0]),
    ...chunk(
      'IDAT',
      ZLibEncoder(level: 0).convert([
        for (var y = 0; y < 2; y++) ...[
          0,
          for (var x = 0; x < 2; x++) ...[red, green, blue, 255],
        ],
      ]),
    ),
    ...chunk('IEND', []),
  ]);
}
