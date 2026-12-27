import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';
import 'package:fl_clash/common/path.dart';
import 'package:fl_clash/common/snowflake.dart';
import 'package:flutter/services.dart';

class CapturedQrSource {
  final File? imageFile;
  final bool deleteAfterRead;
  final String? text;

  const CapturedQrSource({
    this.imageFile,
    this.deleteAfterRead = true,
    this.text,
  });
}

const _supportedImageExtensions = <String>{
  '.png',
  '.jpg',
  '.jpeg',
  '.bmp',
  '.gif',
  '.webp',
};

Uint8List buildBmpFromDib(Uint8List dibBytes) {
  if (dibBytes.length < 40) {
    throw const FormatException('DIB payload is shorter than BITMAPINFOHEADER');
  }
  final header = ByteData.sublistView(dibBytes);
  final biSize = header.getUint32(0, Endian.little);
  if (biSize < 40 || biSize > dibBytes.length) {
    throw FormatException('Invalid DIB header size: $biSize');
  }
  final biBitCount = header.getUint16(14, Endian.little);
  final biCompression = header.getUint32(16, Endian.little);
  final biClrUsed = header.getUint32(32, Endian.little);

  var colorTableBytes = 0;
  if (biClrUsed > 0) {
    colorTableBytes = biClrUsed * 4;
  } else if (biBitCount <= 8) {
    colorTableBytes = (1 << biBitCount) * 4;
  } else if (biSize == 40 && biCompression == 3) {
    colorTableBytes = 12;
  } else if (biSize == 40 && biCompression == 6) {
    colorTableBytes = 16;
  }

  final fileSize = 14 + dibBytes.length;
  final offBits = 14 + biSize + colorTableBytes;
  final result = Uint8List(fileSize);
  final fileHeader = ByteData.sublistView(result, 0, 14);
  fileHeader.setUint8(0, 0x42);
  fileHeader.setUint8(1, 0x4D);
  fileHeader.setUint32(2, fileSize, Endian.little);
  fileHeader.setUint32(6, 0, Endian.little);
  fileHeader.setUint32(10, offBits, Endian.little);
  result.setRange(14, fileSize, dibBytes);
  return result;
}

Uint8List buildBmpFromBgra32(Uint8List bgraBytes, int width, int height) {
  if (width <= 0 || height <= 0) {
    throw FormatException('Invalid bitmap dimensions: ${width}x$height');
  }
  final pixelByteCount = width * height * 4;
  if (bgraBytes.length < pixelByteCount) {
    throw FormatException(
      'BGRA buffer too small: ${bgraBytes.length} < $pixelByteCount',
    );
  }

  const headerSize = 54;
  final fileSize = headerSize + pixelByteCount;
  final result = Uint8List(fileSize);
  final data = ByteData.sublistView(result, 0, headerSize);
  data.setUint8(0, 0x42);
  data.setUint8(1, 0x4D);
  data.setUint32(2, fileSize, Endian.little);
  data.setUint32(6, 0, Endian.little);
  data.setUint32(10, headerSize, Endian.little);
  data.setUint32(14, 40, Endian.little);
  data.setInt32(18, width, Endian.little);
  data.setInt32(22, -height, Endian.little);
  data.setUint16(26, 1, Endian.little);
  data.setUint16(28, 32, Endian.little);
  data.setUint32(30, 0, Endian.little);
  data.setUint32(34, pixelByteCount, Endian.little);
  result.setRange(headerSize, fileSize, bgraBytes, 0);
  return result;
}

Future<File?> captureDesktopScreenImage() async {
  if (Platform.isWindows) {
    return _Win32Capture.captureScreen();
  }
  if (Platform.isMacOS) {
    final tempDir = await appPath.tempPath;
    final path = '$tempDir/qr_screen_$uniqueId.png';
    final result = await Process.run('screencapture', ['-x', '-t', 'png', path]);
    if (result.exitCode != 0) {
      return null;
    }
    final file = File(path);
    if (await file.exists() && await file.length() > 0) {
      return file;
    }
    return null;
  }
  return null;
}

Future<CapturedQrSource?> readClipboardQrSource() async {
  if (Platform.isWindows) {
    final imageSource = await _Win32Capture.readClipboardImage();
    if (imageSource != null) {
      return imageSource;
    }
  } else if (Platform.isMacOS) {
    final imageSource = await _readMacClipboardImage();
    if (imageSource != null) {
      return imageSource;
    }
  }

  final textData = await Clipboard.getData(Clipboard.kTextPlain);
  final text = textData?.text?.trim();
  if (text != null && text.isNotEmpty) {
    return CapturedQrSource(text: text);
  }
  return null;
}

Future<CapturedQrSource?> _readMacClipboardImage() async {
  final tempDir = await appPath.tempPath;
  final pngPath = '$tempDir/qr_clip_$uniqueId.png';
  final escapedPng = pngPath.replaceAll('"', r'\"');
  final pngScript =
      'set f to open for access POSIX file "$escapedPng" with write permission\n'
      'try\n'
      '  set eof f to 0\n'
      '  write (the clipboard as «class PNGf») to f\n'
      '  close access f\n'
      'on error errMsg\n'
      '  try\n'
      '    close access f\n'
      '  end try\n'
      '  error errMsg\n'
      'end try';
  final pngResult = await Process.run('osascript', ['-e', pngScript]);
  final pngFile = File(pngPath);
  if (pngResult.exitCode == 0 &&
      await pngFile.exists() &&
      await pngFile.length() > 0) {
    return CapturedQrSource(imageFile: pngFile);
  }
  if (await pngFile.exists()) {
    await pngFile.delete();
  }

  final tiffPath = '$tempDir/qr_clip_$uniqueId.tiff';
  final escapedTiff = tiffPath.replaceAll('"', r'\"');
  final tiffScript =
      'set f to open for access POSIX file "$escapedTiff" with write permission\n'
      'try\n'
      '  set eof f to 0\n'
      '  write (the clipboard as TIFF picture) to f\n'
      '  close access f\n'
      'on error errMsg\n'
      '  try\n'
      '    close access f\n'
      '  end try\n'
      '  error errMsg\n'
      'end try';
  final tiffResult = await Process.run('osascript', ['-e', tiffScript]);
  final tiffFile = File(tiffPath);
  try {
    if (tiffResult.exitCode != 0 ||
        !await tiffFile.exists() ||
        await tiffFile.length() == 0) {
      return null;
    }
    final sipsResult = await Process.run('sips', [
      '-s',
      'format',
      'png',
      tiffPath,
      '--out',
      pngPath,
    ]);
    if (sipsResult.exitCode == 0 &&
        await pngFile.exists() &&
        await pngFile.length() > 0) {
      return CapturedQrSource(imageFile: pngFile);
    }
    if (await pngFile.exists()) {
      await pngFile.delete();
    }
    return null;
  } finally {
    if (await tiffFile.exists()) {
      await tiffFile.delete();
    }
  }
}

typedef _GetSystemMetricsNative = Int32 Function(Int32 nIndex);
typedef _GetSystemMetricsDart = int Function(int nIndex);
typedef _GetDCNative = IntPtr Function(IntPtr hWnd);
typedef _GetDCDart = int Function(int hWnd);
typedef _ReleaseDCNative = Int32 Function(IntPtr hWnd, IntPtr hDC);
typedef _ReleaseDCDart = int Function(int hWnd, int hDC);
typedef _OpenClipboardNative = Int32 Function(IntPtr hWndNewOwner);
typedef _OpenClipboardDart = int Function(int hWndNewOwner);
typedef _CloseClipboardNative = Int32 Function();
typedef _CloseClipboardDart = int Function();
typedef _IsClipboardFormatAvailableNative = Int32 Function(Uint32 format);
typedef _IsClipboardFormatAvailableDart = int Function(int format);
typedef _GetClipboardDataNative = IntPtr Function(Uint32 uFormat);
typedef _GetClipboardDataDart = int Function(int uFormat);
typedef _RegisterClipboardFormatWNative = Uint32 Function(Pointer<Utf16> name);
typedef _RegisterClipboardFormatWDart = int Function(Pointer<Utf16> name);

typedef _CreateCompatibleDCNative = IntPtr Function(IntPtr hdc);
typedef _CreateCompatibleDCDart = int Function(int hdc);
typedef _DeleteDCNative = Int32 Function(IntPtr hdc);
typedef _DeleteDCDart = int Function(int hdc);
typedef _CreateCompatibleBitmapNative =
    IntPtr Function(IntPtr hdc, Int32 cx, Int32 cy);
typedef _CreateCompatibleBitmapDart = int Function(int hdc, int cx, int cy);
typedef _SelectObjectNative = IntPtr Function(IntPtr hdc, IntPtr h);
typedef _SelectObjectDart = int Function(int hdc, int h);
typedef _DeleteObjectNative = Int32 Function(IntPtr ho);
typedef _DeleteObjectDart = int Function(int ho);
typedef _BitBltNative =
    Int32 Function(
      IntPtr hdc,
      Int32 x,
      Int32 y,
      Int32 cx,
      Int32 cy,
      IntPtr hdcSrc,
      Int32 x1,
      Int32 y1,
      Uint32 rop,
    );
typedef _BitBltDart =
    int Function(
      int hdc,
      int x,
      int y,
      int cx,
      int cy,
      int hdcSrc,
      int x1,
      int y1,
      int rop,
    );
typedef _GetDIBitsNative =
    Int32 Function(
      IntPtr hdc,
      IntPtr hbm,
      Uint32 start,
      Uint32 cLines,
      Pointer<Void> lpvBits,
      Pointer<Uint8> lpbmi,
      Uint32 usage,
    );
typedef _GetDIBitsDart =
    int Function(
      int hdc,
      int hbm,
      int start,
      int cLines,
      Pointer<Void> lpvBits,
      Pointer<Uint8> lpbmi,
      int usage,
    );

typedef _GlobalLockNative = Pointer<Uint8> Function(IntPtr hMem);
typedef _GlobalLockDart = Pointer<Uint8> Function(int hMem);
typedef _GlobalUnlockNative = Int32 Function(IntPtr hMem);
typedef _GlobalUnlockDart = int Function(int hMem);
typedef _GlobalSizeNative = IntPtr Function(IntPtr hMem);
typedef _GlobalSizeDart = int Function(int hMem);

typedef _DragQueryFileWNative =
    Uint32 Function(
      IntPtr hDrop,
      Uint32 iFile,
      Pointer<Utf16> lpszFile,
      Uint32 cch,
    );
typedef _DragQueryFileWDart =
    int Function(int hDrop, int iFile, Pointer<Utf16> lpszFile, int cch);

class _Win32Capture {
  static const int _smXVirtualScreen = 76;
  static const int _smYVirtualScreen = 77;
  static const int _smCxVirtualScreen = 78;
  static const int _smCyVirtualScreen = 79;
  static const int _srcCopy = 0x00CC0020;
  static const int _captureBlt = 0x40000000;
  static const int _dibRgbColors = 0;
  static const int _cfDib = 8;
  static const int _cfHDrop = 15;
  static const int _cfDibV5 = 17;

  static final DynamicLibrary _user32 = DynamicLibrary.open('user32.dll');
  static final DynamicLibrary _gdi32 = DynamicLibrary.open('gdi32.dll');
  static final DynamicLibrary _kernel32 = DynamicLibrary.open('kernel32.dll');
  static final DynamicLibrary _shell32 = DynamicLibrary.open('shell32.dll');

  static final _GetSystemMetricsDart _getSystemMetrics = _user32
      .lookupFunction<_GetSystemMetricsNative, _GetSystemMetricsDart>(
        'GetSystemMetrics',
      );
  static final _GetDCDart _getDC = _user32
      .lookupFunction<_GetDCNative, _GetDCDart>('GetDC');
  static final _ReleaseDCDart _releaseDC = _user32
      .lookupFunction<_ReleaseDCNative, _ReleaseDCDart>('ReleaseDC');
  static final _OpenClipboardDart _openClipboard = _user32
      .lookupFunction<_OpenClipboardNative, _OpenClipboardDart>(
        'OpenClipboard',
      );
  static final _CloseClipboardDart _closeClipboard = _user32
      .lookupFunction<_CloseClipboardNative, _CloseClipboardDart>(
        'CloseClipboard',
      );
  static final _IsClipboardFormatAvailableDart _isFormatAvailable = _user32
      .lookupFunction<
        _IsClipboardFormatAvailableNative,
        _IsClipboardFormatAvailableDart
      >('IsClipboardFormatAvailable');
  static final _GetClipboardDataDart _getClipboardData = _user32
      .lookupFunction<_GetClipboardDataNative, _GetClipboardDataDart>(
        'GetClipboardData',
      );
  static final _RegisterClipboardFormatWDart _registerFormat = _user32
      .lookupFunction<
        _RegisterClipboardFormatWNative,
        _RegisterClipboardFormatWDart
      >('RegisterClipboardFormatW');

  static final _CreateCompatibleDCDart _createCompatibleDC = _gdi32
      .lookupFunction<_CreateCompatibleDCNative, _CreateCompatibleDCDart>(
        'CreateCompatibleDC',
      );
  static final _DeleteDCDart _deleteDC = _gdi32
      .lookupFunction<_DeleteDCNative, _DeleteDCDart>('DeleteDC');
  static final _CreateCompatibleBitmapDart _createCompatibleBitmap = _gdi32
      .lookupFunction<
        _CreateCompatibleBitmapNative,
        _CreateCompatibleBitmapDart
      >('CreateCompatibleBitmap');
  static final _SelectObjectDart _selectObject = _gdi32
      .lookupFunction<_SelectObjectNative, _SelectObjectDart>('SelectObject');
  static final _DeleteObjectDart _deleteObject = _gdi32
      .lookupFunction<_DeleteObjectNative, _DeleteObjectDart>('DeleteObject');
  static final _BitBltDart _bitBlt = _gdi32
      .lookupFunction<_BitBltNative, _BitBltDart>('BitBlt');
  static final _GetDIBitsDart _getDIBits = _gdi32
      .lookupFunction<_GetDIBitsNative, _GetDIBitsDart>('GetDIBits');

  static final _GlobalLockDart _globalLock = _kernel32
      .lookupFunction<_GlobalLockNative, _GlobalLockDart>('GlobalLock');
  static final _GlobalUnlockDart _globalUnlock = _kernel32
      .lookupFunction<_GlobalUnlockNative, _GlobalUnlockDart>('GlobalUnlock');
  static final _GlobalSizeDart _globalSize = _kernel32
      .lookupFunction<_GlobalSizeNative, _GlobalSizeDart>('GlobalSize');

  static final _DragQueryFileWDart _dragQueryFile = _shell32
      .lookupFunction<_DragQueryFileWNative, _DragQueryFileWDart>(
        'DragQueryFileW',
      );

  static Future<File?> captureScreen() async {
    final x = _getSystemMetrics(_smXVirtualScreen);
    final y = _getSystemMetrics(_smYVirtualScreen);
    final width = _getSystemMetrics(_smCxVirtualScreen);
    final height = _getSystemMetrics(_smCyVirtualScreen);
    if (width <= 0 || height <= 0) {
      return null;
    }

    final screenDc = _getDC(0);
    if (screenDc == 0) {
      return null;
    }
    var memDc = 0;
    var bitmap = 0;
    var oldObj = 0;
    Pointer<Uint8>? bmi;
    Pointer<Uint8>? pixels;
    try {
      memDc = _createCompatibleDC(screenDc);
      if (memDc == 0) {
        return null;
      }
      bitmap = _createCompatibleBitmap(screenDc, width, height);
      if (bitmap == 0) {
        return null;
      }
      oldObj = _selectObject(memDc, bitmap);
      final bltOk = _bitBlt(
        memDc,
        0,
        0,
        width,
        height,
        screenDc,
        x,
        y,
        _srcCopy | _captureBlt,
      );
      if (bltOk == 0) {
        return null;
      }

      bmi = calloc<Uint8>(40);
      final bmiData = ByteData.sublistView(bmi.asTypedList(40));
      bmiData.setUint32(0, 40, Endian.little);
      bmiData.setInt32(4, width, Endian.little);
      bmiData.setInt32(8, -height, Endian.little);
      bmiData.setUint16(12, 1, Endian.little);
      bmiData.setUint16(14, 32, Endian.little);
      bmiData.setUint32(16, 0, Endian.little);

      final byteCount = width * height * 4;
      pixels = calloc<Uint8>(byteCount);
      final lines = _getDIBits(
        memDc,
        bitmap,
        0,
        height,
        pixels.cast<Void>(),
        bmi,
        _dibRgbColors,
      );
      if (lines == 0) {
        return null;
      }

      final bgra = Uint8List.fromList(pixels.asTypedList(byteCount));
      final bmp = buildBmpFromBgra32(bgra, width, height);
      final tempDir = await appPath.tempPath;
      final file = File(
        '$tempDir${Platform.pathSeparator}qr_screen_$uniqueId.bmp',
      );
      await file.writeAsBytes(bmp, flush: true);
      return file;
    } finally {
      if (pixels != null) {
        calloc.free(pixels);
      }
      if (bmi != null) {
        calloc.free(bmi);
      }
      if (memDc != 0 && oldObj != 0) {
        _selectObject(memDc, oldObj);
      }
      if (bitmap != 0) {
        _deleteObject(bitmap);
      }
      if (memDc != 0) {
        _deleteDC(memDc);
      }
      _releaseDC(0, screenDc);
    }
  }

  static Future<CapturedQrSource?> readClipboardImage() async {
    if (_openClipboard(0) == 0) {
      return null;
    }
    try {
      final pngName = 'PNG'.toNativeUtf16();
      final int pngFormat;
      try {
        pngFormat = _registerFormat(pngName);
      } finally {
        calloc.free(pngName);
      }

      if (pngFormat != 0 && _isFormatAvailable(pngFormat) != 0) {
        final pngBytes = _copyClipboardBytes(pngFormat);
        if (pngBytes != null && pngBytes.isNotEmpty) {
          final tempDir = await appPath.tempPath;
          final file = File(
            '$tempDir${Platform.pathSeparator}qr_clip_$uniqueId.png',
          );
          await file.writeAsBytes(pngBytes, flush: true);
          return CapturedQrSource(imageFile: file);
        }
      }

      for (final format in const [_cfDibV5, _cfDib]) {
        if (_isFormatAvailable(format) == 0) {
          continue;
        }
        final dibBytes = _copyClipboardBytes(format);
        if (dibBytes == null || dibBytes.length < 40) {
          continue;
        }
        final bmpBytes = buildBmpFromDib(dibBytes);
        final tempDir = await appPath.tempPath;
        final file = File(
          '$tempDir${Platform.pathSeparator}qr_clip_$uniqueId.bmp',
        );
        await file.writeAsBytes(bmpBytes, flush: true);
        return CapturedQrSource(imageFile: file);
      }

      if (_isFormatAvailable(_cfHDrop) != 0) {
        final filePath = _readDroppedFilePath();
        if (filePath != null && _isSupportedImagePath(filePath)) {
          final file = File(filePath);
          if (await file.exists()) {
            return CapturedQrSource(imageFile: file, deleteAfterRead: false);
          }
        }
      }
      return null;
    } finally {
      _closeClipboard();
    }
  }

  static Uint8List? _copyClipboardBytes(int format) {
    final handle = _getClipboardData(format);
    if (handle == 0) {
      return null;
    }
    final size = _globalSize(handle);
    if (size <= 0) {
      return null;
    }
    final ptr = _globalLock(handle);
    if (ptr == nullptr) {
      return null;
    }
    try {
      return Uint8List.fromList(ptr.asTypedList(size));
    } finally {
      _globalUnlock(handle);
    }
  }

  static String? _readDroppedFilePath() {
    final handle = _getClipboardData(_cfHDrop);
    if (handle == 0) {
      return null;
    }
    final length = _dragQueryFile(handle, 0, nullptr, 0);
    if (length == 0) {
      return null;
    }
    final buffer = calloc<Uint16>(length + 1);
    try {
      final copied = _dragQueryFile(handle, 0, buffer.cast<Utf16>(), length + 1);
      if (copied == 0) {
        return null;
      }
      return buffer.cast<Utf16>().toDartString(length: copied);
    } finally {
      calloc.free(buffer);
    }
  }

  static bool _isSupportedImagePath(String path) {
    final dot = path.lastIndexOf('.');
    if (dot == -1) {
      return false;
    }
    return _supportedImageExtensions.contains(
      path.substring(dot).toLowerCase(),
    );
  }
}
