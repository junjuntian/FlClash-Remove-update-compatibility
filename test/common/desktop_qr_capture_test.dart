import 'dart:typed_data';

import 'package:fl_clash/common/desktop_qr_capture.dart';
import 'package:test/test.dart';

Uint8List _makeDib({
  required int biSize,
  required int biBitCount,
  required int biCompression,
  required int biClrUsed,
  int pixelBytes = 16,
}) {
  final dib = Uint8List(biSize + pixelBytes);
  final data = ByteData.sublistView(dib);
  data.setUint32(0, biSize, Endian.little);
  data.setInt32(4, 2, Endian.little);
  data.setInt32(8, 2, Endian.little);
  data.setUint16(12, 1, Endian.little);
  data.setUint16(14, biBitCount, Endian.little);
  data.setUint32(16, biCompression, Endian.little);
  data.setUint32(32, biClrUsed, Endian.little);
  return dib;
}

void main() {
  group('buildBmpFromDib', () {
    test('wraps 40-byte 32-bit DIB header with BMP file header', () {
      final dib = _makeDib(
        biSize: 40,
        biBitCount: 32,
        biCompression: 0,
        biClrUsed: 0,
      );
      final bmp = buildBmpFromDib(dib);
      final header = ByteData.sublistView(bmp, 0, 14);
      expect(bmp.sublist(0, 2), [0x42, 0x4D]);
      expect(header.getUint32(2, Endian.little), 14 + dib.length);
      expect(header.getUint32(10, Endian.little), 54);
    });

    test('accounts for BI_BITFIELDS masks on 40-byte header', () {
      final dib = _makeDib(
        biSize: 40,
        biBitCount: 32,
        biCompression: 3,
        biClrUsed: 0,
        pixelBytes: 28,
      );
      final bmp = buildBmpFromDib(dib);
      final header = ByteData.sublistView(bmp, 0, 14);
      expect(header.getUint32(10, Endian.little), 66);
    });

    test('accounts for BITMAPV5HEADER size', () {
      final dib = _makeDib(
        biSize: 124,
        biBitCount: 32,
        biCompression: 0,
        biClrUsed: 0,
      );
      final bmp = buildBmpFromDib(dib);
      final header = ByteData.sublistView(bmp, 0, 14);
      expect(header.getUint32(10, Endian.little), 138);
    });

    test('accounts for 8-bit color table', () {
      final dib = _makeDib(
        biSize: 40,
        biBitCount: 8,
        biCompression: 0,
        biClrUsed: 0,
        pixelBytes: 1024 + 4,
      );
      final bmp = buildBmpFromDib(dib);
      final header = ByteData.sublistView(bmp, 0, 14);
      expect(header.getUint32(10, Endian.little), 54 + 1024);
    });

    test('throws FormatException for short buffer', () {
      expect(
        () => buildBmpFromDib(Uint8List(20)),
        throwsA(isA<FormatException>()),
      );
    });
  });

  group('buildBmpFromBgra32', () {
    test('builds top-down 32-bit BMP from BGRA pixels', () {
      final pixels = Uint8List.fromList(List<int>.filled(2 * 2 * 4, 0xFF));
      final bmp = buildBmpFromBgra32(pixels, 2, 2);
      final data = ByteData.sublistView(bmp, 0, 54);
      expect(bmp.length, 54 + 16);
      expect(bmp.sublist(0, 2), [0x42, 0x4D]);
      expect(data.getUint32(10, Endian.little), 54);
      expect(data.getInt32(18, Endian.little), 2);
      expect(data.getInt32(22, Endian.little), -2);
      expect(data.getUint16(28, Endian.little), 32);
    });
  });
}
