import 'dart:typed_data';

import 'package:printing/printing.dart';

import 'pos_windows_spooler.dart';

/// Độ phân giải dựng trang — như Print Agent: chữ nhỏ vẫn rõ, mỗi trang A4 khoảng 15 MB.
const _renderDpi = 200.0;

/// In chứng từ PDF (A4 / A5) ra máy in văn phòng đã cài trong Windows.
Future<PosWinPrintResult> printPdfOnWindows(
  String printerName,
  Uint8List pdf, {
  int copies = 1,
  String docName = 'SBOX POS',
  String? outputFile,
}) async {
  if (pdf.length < 5 || String.fromCharCodes(pdf.take(4)) != '%PDF') {
    return const PosWinPrintResult(PosWinPrintOutcome.notSent, 'Dữ liệu in không phải PDF');
  }
  final pages = <PosWinPageImage>[];
  await for (final r in Printing.raster(pdf, dpi: _renderDpi)) {
    pages.add(PosWinPageImage(r.width, r.height, rgbaToBgraOnWhite(r.pixels)));
  }
  if (pages.isEmpty) return const PosWinPrintResult(PosWinPrintOutcome.notSent, 'PDF không có trang nào');
  final first = pages.first;
  final longInch = (first.height > first.width ? first.height : first.width) / _renderDpi;
  return PosWindowsSpooler.printPages(
    printerName,
    pages,
    copies: copies.clamp(1, 10),
    a5: longInch < 9.5, // A5 dài 8,3 inch, A4 dài 11,7 inch.
    docName: docName,
    outputFile: outputFile,
  );
}

/// Ảnh trang (RGBA) → BGRA cho Windows; chỗ trong suốt thành giấy trắng.
Uint8List rgbaToBgraOnWhite(Uint8List rgba) {
  final out = Uint8List(rgba.length);
  for (var i = 0; i + 3 < rgba.length; i += 4) {
    final a = rgba[i + 3];
    final white = 255 - a;
    out[i] = rgba[i + 2] * a ~/ 255 + white;
    out[i + 1] = rgba[i + 1] * a ~/ 255 + white;
    out[i + 2] = rgba[i] * a ~/ 255 + white;
    out[i + 3] = 255;
  }
  return out;
}
