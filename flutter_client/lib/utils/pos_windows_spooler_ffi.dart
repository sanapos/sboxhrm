import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';

import 'package:ffi/ffi.dart';
import 'package:flutter/foundation.dart';
import 'package:win32/win32.dart';

import 'pos_windows_spooler_types.dart';

/// Hàng đợi in Windows (winspool.drv). Chỉ gọi khi [isSupported] — Android / iOS không có winspool.
/// Mọi lệnh chạy trong isolate riêng: mở máy in mạng / máy đang treo có thể chặn vài giây.
class PosWindowsSpooler {
  PosWindowsSpooler._();

  static bool get isSupported => Platform.isWindows;

  /// Lý do lần in gần nhất không xong (hết giấy, ngoại tuyến…) — để màn hình báo rõ.
  static String? lastError;

  /// Máy in lỗi kéo dài quá mức này thì gỡ lệnh. Đủ cho máy vừa bật / cổng USB vừa thức.
  static const blockedLimit = Duration(seconds: 5);

  /// Tổng thời gian chờ lệnh rời hàng đợi khi Windows không báo lỗi gì (đang chờ phiếu trước).
  static const totalLimit = Duration(seconds: 25);

  /// Bài thử: danh sách máy in giả — không để màn máy in tự nhận máy in thật của máy đang chạy bài thử.
  @visibleForTesting
  static List<PosWinPrinter>? debugPrinterInfos;

  static Future<List<PosWinPrinter>> listPrinterInfos() async {
    final fake = debugPrinterInfos;
    if (fake != null) return fake;
    if (!isSupported) return const [];
    try {
      return await Isolate.run(_listPrinters);
    } catch (e) {
      debugPrint('PosWindowsSpooler.listPrinters: $e');
      return const [];
    }
  }

  /// Tên các máy in đã cài (máy cục bộ + máy chia sẻ qua mạng), kể cả máy in ảo.
  static Future<List<String>> listPrinters() async => [for (final p in await listPrinterInfos()) p.name];

  static Future<String?> defaultPrinter() async {
    if (!isSupported) return null;
    try {
      return await Isolate.run(_defaultPrinter);
    } catch (e) {
      debugPrint('PosWindowsSpooler.defaultPrinter: $e');
      return null;
    }
  }

  /// Máy in còn cài và không ngoại tuyến / tạm dừng. (OpenPrinter vẫn mở được máy in đã rút cáp.)
  static Future<bool> canOpen(String printerName) async {
    if (!isSupported || printerName.trim().isEmpty) return false;
    try {
      final reason = await Isolate.run(() => _probe(printerName));
      if (reason != null) lastError = reason;
      return reason == null;
    } catch (e) {
      debugPrint('PosWindowsSpooler.canOpen: $e');
      return false;
    }
  }

  /// Gửi byte ESC/POS thô và chờ lệnh rời hàng đợi. Tự có giới hạn thời gian — bên gọi KHÔNG đặt timeout riêng
  /// (bỏ chờ giữa chừng thì lệnh vẫn nằm trong Windows và in ra sau).
  /// [outputFile] chỉ dùng cho test: máy in ảo ghi ra tệp thay vì hỏi nơi lưu.
  static Future<PosWinPrintResult> printRaw(
    String printerName,
    List<int> bytes, {
    String docName = 'SBOX POS',
    @visibleForTesting String? outputFile,
  }) async {
    if (!isSupported || printerName.trim().isEmpty || bytes.isEmpty) {
      return const PosWinPrintResult(PosWinPrintOutcome.notSent);
    }
    final data = Uint8List.fromList(bytes);
    return _settle(printerName, () => _printRaw(printerName, data, docName, outputFile));
  }

  /// In chứng từ khổ trang (A4 / A5) ra máy in văn phòng. Khác [printRaw]: đi qua driver của máy in.
  static Future<PosWinPrintResult> printPages(
    String printerName,
    List<PosWinPageImage> pages, {
    int copies = 1,
    bool a5 = false,
    String docName = 'SBOX POS',
    @visibleForTesting String? outputFile,
  }) async {
    if (!isSupported || printerName.trim().isEmpty || pages.isEmpty) {
      return const PosWinPrintResult(PosWinPrintOutcome.notSent);
    }
    return _settle(printerName, () => _printPages(printerName, pages, copies, a5, docName, outputFile));
  }

  static Future<PosWinPrintResult> _settle(String printerName, PosWinPrintResult Function() job) async {
    try {
      final r = await Isolate.run(job);
      lastError = r.outcome == PosWinPrintOutcome.printed ? null : r.reason;
      if (r.outcome != PosWinPrintOutcome.printed) {
        debugPrint('PosWindowsSpooler: «$printerName» ${r.outcome.name} — ${r.reason}');
      }
      return r;
    } catch (e) {
      debugPrint('PosWindowsSpooler.printRaw: $e');
      lastError = 'Máy in báo lỗi trong Windows';
      return PosWinPrintResult(PosWinPrintOutcome.maybePrinted, lastError);
    }
  }
}

/// In các trang ảnh qua driver (GDI) — máy in văn phòng không hiểu ESC/POS.
PosWinPrintResult _printPages(
    String printerName, List<PosWinPageImage> pages, int copies, bool a5, String docName, String? outputFile) {
  final r = _withPrinter<PosWinPrintResult>(printerName, (h) {
    final before = _printerState(h);
    if (before != null) {
      final blocked = PosWinSpoolRules.precheckReason(status: before.status, attributes: before.attributes);
      if (blocked != null) return PosWinPrintResult(PosWinPrintOutcome.notSent, blocked);
    }
    final name = printerName.toNativeUtf16();
    final driver = 'WINSPOOL'.toNativeUtf16();
    final devMode = _devMode(h, name, a5: a5, landscape: pages.first.landscape);
    final dc = CreateDC(driver, name, nullptr, devMode);
    calloc.free(driver);
    calloc.free(name);
    if (devMode != nullptr) calloc.free(devMode);
    if (dc == 0) return const PosWinPrintResult(PosWinPrintOutcome.notSent, 'Windows không nhận lệnh in');
    try {
      final (jobId, partial) = _drawDocument(dc, pages, copies, docName, outputFile);
      if (jobId == null) {
        return PosWinPrintResult(
          partial ? PosWinPrintOutcome.maybePrinted : PosWinPrintOutcome.notSent,
          'Windows không nhận lệnh in',
        );
      }
      return _follow(h, jobId);
    } finally {
      DeleteDC(dc);
    }
  });
  return r ??
      PosWinPrintResult(PosWinPrintOutcome.notSent, 'Không mở được máy in «$printerName» trong Windows');
}

/// Thiết lập mặc định của driver, đổi khổ giấy A4 / A5 và chiều giấy theo trang. Lỗi → nullptr (dùng mặc định).
Pointer<DEVMODE> _devMode(int h, Pointer<Utf16> name, {required bool a5, required bool landscape}) {
  const outBuffer = 2, inBuffer = 8, idOk = 1;
  final size = DocumentProperties(0, h, name, nullptr, nullptr, 0);
  if (size <= 0) return nullptr;
  final buf = calloc<Uint8>(size + 64);
  final dm = buf.cast<DEVMODE>();
  if (DocumentProperties(0, h, name, dm, nullptr, outBuffer) != idOk) {
    calloc.free(buf);
    return nullptr;
  }
  // DEVMODEW: dmFields ở byte 72, dmOrientation 76, dmPaperSize 78.
  final fields = (buf + 72).cast<Uint32>();
  fields.value |= 0x1 | 0x2;
  (buf + 76).cast<Int16>().value = landscape ? 2 : 1;
  (buf + 78).cast<Int16>().value = a5 ? 11 : 9;
  DocumentProperties(0, h, name, dm, dm, outBuffer | inBuffer);
  return dm;
}

final class _DocInfo extends Struct {
  @Int32()
  external int cbSize;
  external Pointer<Utf16> docName;
  external Pointer<Utf16> output;
  external Pointer<Utf16> dataType;
  @Uint32()
  external int type;
}

/// Trả mã lệnh in; null = không nhận ([partial] = có thể đã ra vài trang).
(int?, bool partial) _drawDocument(
    int dc, List<PosWinPageImage> pages, int copies, String docName, String? outputFile) {
  final gdi = DynamicLibrary.open('gdi32.dll');
  final startDoc = gdi.lookupFunction<Int32 Function(IntPtr, Pointer<_DocInfo>), int Function(int, Pointer<_DocInfo>)>(
      'StartDocW');
  int Function(int) call(String fn) => gdi.lookupFunction<Int32 Function(IntPtr), int Function(int)>(fn);
  final startPage = call('StartPage'), endPage = call('EndPage'), endDoc = call('EndDoc'), abortDoc = call('AbortDoc');

  final namePtr = docName.toNativeUtf16();
  final outPtr = outputFile?.toNativeUtf16() ?? nullptr;
  final doc = calloc<_DocInfo>();
  doc.ref
    ..cbSize = sizeOf<_DocInfo>()
    ..docName = namePtr
    ..output = outPtr;
  try {
    final jobId = startDoc(dc, doc);
    if (jobId <= 0) return (null, false);
    var ok = true;
    for (var c = 0; c < copies && ok; c++) {
      for (final page in pages) {
        ok = startPage(dc) > 0 && _drawPage(dc, page) && endPage(dc) > 0;
        if (!ok) break;
      }
    }
    if (ok) ok = endDoc(dc) > 0;
    if (!ok) abortDoc(dc);
    return (ok ? jobId : null, !ok);
  } finally {
    calloc.free(doc);
    calloc.free(namePtr);
    if (outPtr != nullptr) calloc.free(outPtr);
  }
}

bool _drawPage(int dc, PosWinPageImage page) {
  // PHYSICALWIDTH 110, PHYSICALHEIGHT 111, PHYSICALOFFSETX 112, PHYSICALOFFSETY 113.
  final pageW = GetDeviceCaps(dc, 110), pageH = GetDeviceCaps(dc, 111);
  // Gốc tọa độ ở mép vùng in được → lùi lại lề cứng để khớp mép giấy.
  final left = GetDeviceCaps(dc, 112), top = GetDeviceCaps(dc, 113);
  if (pageW <= 0 || pageH <= 0) return false;
  final sx = pageW / page.width, sy = pageH / page.height;
  final scale = sx < sy ? sx : sy;
  final w = (page.width * scale).round(), h = (page.height * scale).round();
  final bits = calloc<Uint8>(page.bgra.length);
  final info = calloc<BITMAPINFO>();
  try {
    bits.asTypedList(page.bgra.length).setAll(0, page.bgra);
    info.ref.bmiHeader
      ..biSize = sizeOf<BITMAPINFOHEADER>()
      ..biWidth = page.width
      ..biHeight = -page.height
      ..biPlanes = 1
      ..biBitCount = 32;
    SetStretchBltMode(dc, 4); // HALFTONE
    return StretchDIBits(dc, (pageW - w) ~/ 2 - left, -top, w, h, 0, 0, page.width, page.height, bits, info, 0,
            0x00CC0020 /* SRCCOPY */) >
        0;
  } finally {
    calloc.free(bits);
    calloc.free(info);
  }
}

String _str(Pointer<Utf16> p) => p == nullptr ? '' : p.toDartString();

List<PosWinPrinter> _listPrinters() {
  final out = <PosWinPrinter>[];
  // Máy cục bộ: mức 2 có driver, cổng, trạng thái. Máy chia sẻ: mức 4 (mức 2 phải hỏi máy chủ in, chờ lâu).
  _enumPrinters(PRINTER_ENUM_LOCAL, 2, (buf, n) {
    final infos = buf.cast<PRINTER_INFO_2>();
    for (var i = 0; i < n; i++) {
      final p = infos[i];
      final name = _str(p.pPrinterName);
      if (name.isEmpty) continue;
      out.add(PosWinPrinter(
        name: name,
        driver: _str(p.pDriverName),
        port: _str(p.pPortName),
        attributes: p.Attributes,
        status: p.Status,
      ));
    }
  });
  _enumPrinters(PRINTER_ENUM_CONNECTIONS, 4, (buf, n) {
    final infos = buf.cast<PRINTER_INFO_4>();
    for (var i = 0; i < n; i++) {
      final name = _str(infos[i].pPrinterName);
      if (name.isEmpty || out.any((x) => x.name == name)) continue;
      out.add(PosWinPrinter(name: name, attributes: infos[i].Attributes));
    }
  });
  return out;
}

void _enumPrinters(int flags, int level, void Function(Pointer<Uint8> buf, int count) read) {
  final needed = calloc<Uint32>();
  final returned = calloc<Uint32>();
  try {
    EnumPrinters(flags, nullptr, level, nullptr, 0, needed, returned);
    if (needed.value == 0) return;
    final size = needed.value;
    final buf = calloc<Uint8>(size);
    try {
      if (EnumPrinters(flags, nullptr, level, buf, size, needed, returned) == 0) return;
      read(buf, returned.value);
    } finally {
      calloc.free(buf);
    }
  } finally {
    calloc.free(needed);
    calloc.free(returned);
  }
}

String? _defaultPrinter() {
  final size = calloc<Uint32>()..value = 0;
  try {
    GetDefaultPrinter(nullptr, size);
    if (size.value == 0) return null;
    final buf = calloc<Uint16>(size.value).cast<Utf16>();
    try {
      if (GetDefaultPrinter(buf, size) == 0) return null;
      return buf.toDartString();
    } finally {
      calloc.free(buf);
    }
  } finally {
    calloc.free(size);
  }
}

T? _withPrinter<T>(String printerName, T Function(int h) body) {
  final name = printerName.toNativeUtf16();
  final handle = calloc<IntPtr>();
  try {
    if (OpenPrinter(name, handle, nullptr) == 0) return null;
    try {
      return body(handle.value);
    } finally {
      ClosePrinter(handle.value);
    }
  } finally {
    calloc.free(name);
    calloc.free(handle);
  }
}

({int status, int attributes})? _printerState(int h) {
  final needed = calloc<Uint32>();
  try {
    GetPrinter(h, 2, nullptr, 0, needed);
    if (needed.value == 0) return null;
    final size = needed.value;
    final buf = calloc<Uint8>(size);
    try {
      if (GetPrinter(h, 2, buf, size, needed) == 0) return null;
      final p = buf.cast<PRINTER_INFO_2>().ref;
      return (status: p.Status, attributes: p.Attributes);
    } finally {
      calloc.free(buf);
    }
  } finally {
    calloc.free(needed);
  }
}

String? _probe(String printerName) {
  final r = _withPrinter<String>(printerName, (h) {
    final s = _printerState(h);
    // Máy chia sẻ không cho đọc trạng thái: mở được là đủ.
    if (s == null) return '';
    return PosWinSpoolRules.precheckReason(status: s.status, attributes: s.attributes) ?? '';
  });
  if (r == null) return 'Không mở được máy in «$printerName» trong Windows';
  return r.isEmpty ? null : r;
}

/// Trạng thái lệnh; null = không còn trong hàng đợi.
int? _jobStatus(int h, int jobId) {
  final needed = calloc<Uint32>();
  try {
    GetJob(h, jobId, 1, nullptr, 0, needed);
    if (needed.value == 0) return null;
    // Chừa thêm chỗ: chuỗi trạng thái có thể dài ra giữa hai lần gọi.
    final size = needed.value + 512;
    final buf = calloc<Uint8>(size);
    try {
      if (GetJob(h, jobId, 1, buf, size, needed) == 0) return null;
      return buf.cast<JOB_INFO_1>().ref.Status;
    } finally {
      calloc.free(buf);
    }
  } finally {
    calloc.free(needed);
  }
}

/// Phiên bản driver (3 = driver hãng kiểu cũ, 4 = driver kiểu mới của Windows 8+). Lỗi → 3.
int _driverVersion(int h) {
  final fn = DynamicLibrary.open('winspool.drv').lookupFunction<
      Int32 Function(IntPtr, Pointer<Utf16>, Uint32, Pointer<Uint8>, Uint32, Pointer<Uint32>),
      int Function(int, Pointer<Utf16>, int, Pointer<Uint8>, int, Pointer<Uint32>)>('GetPrinterDriverW');
  final needed = calloc<Uint32>();
  try {
    fn(h, nullptr, 2, nullptr, 0, needed);
    if (needed.value == 0) return 3;
    final size = needed.value;
    final buf = calloc<Uint8>(size);
    try {
      // DRIVER_INFO_2: DWORD cVersion ở đầu.
      if (fn(h, nullptr, 2, buf, size, needed) == 0) return 3;
      return buf.cast<Uint32>().value;
    } finally {
      calloc.free(buf);
    }
  } finally {
    calloc.free(needed);
  }
}

PosWinPrintResult _printRaw(String printerName, Uint8List data, String docName, String? outputFile) {
  final r = _withPrinter<PosWinPrintResult>(printerName, (h) {
    final before = _printerState(h);
    if (before != null) {
      final blocked = PosWinSpoolRules.precheckReason(status: before.status, attributes: before.attributes);
      if (blocked != null) return PosWinPrintResult(PosWinPrintOutcome.notSent, blocked);
    }
    // Driver v4 xử lý qua đường XPS: «RAW» bị từ chối hoặc in ra rác, phải ghi «XPS_PASS» để byte đi thẳng.
    final (jobId, partial) = _spool(h, data, docName, _driverVersion(h) >= 4 ? 'XPS_PASS' : 'RAW', outputFile);
    if (jobId == null) {
      return PosWinPrintResult(
        partial ? PosWinPrintOutcome.maybePrinted : PosWinPrintOutcome.notSent,
        'Windows không nhận lệnh in',
      );
    }
    return _follow(h, jobId);
  });
  return r ??
      PosWinPrintResult(PosWinPrintOutcome.notSent, 'Không mở được máy in «$printerName» trong Windows');
}

/// Ghi lệnh vào hàng đợi, trả mã lệnh; null = không nhận ([partial] = đã ghi được một phần).
(int?, bool partial) _spool(int h, Uint8List data, String docName, String dataType, String? outputFile) {
  final doc = calloc<DOC_INFO_1>();
  final docNamePtr = docName.toNativeUtf16();
  final typePtr = dataType.toNativeUtf16();
  final outPtr = outputFile?.toNativeUtf16() ?? nullptr;
  final buf = calloc<Uint8>(data.length);
  final written = calloc<Uint32>();
  try {
    doc.ref
      ..pDocName = docNamePtr
      ..pOutputFile = outPtr
      ..pDatatype = typePtr;
    final jobId = StartDocPrinter(h, 1, doc);
    if (jobId == 0) return (null, false);
    var ok = StartPagePrinter(h) != 0;
    if (ok) {
      buf.asTypedList(data.length).setAll(0, data);
      ok = WritePrinter(h, buf, data.length, written) != 0 && written.value == data.length;
      EndPagePrinter(h);
    }
    // Ghi dở: gỡ lệnh trước khi đóng, không để nửa phiếu nằm lại rồi in ra.
    if (!ok) SetJob(h, jobId, 0, nullptr, PosWinSpool.jobControlDelete);
    EndDocPrinter(h);
    return (ok ? jobId : null, !ok && written.value > 0);
  } finally {
    calloc.free(doc);
    calloc.free(docNamePtr);
    calloc.free(typePtr);
    if (outPtr != nullptr) calloc.free(outPtr);
    calloc.free(buf);
    calloc.free(written);
  }
}

PosWinPrintResult _follow(int h, int jobId) {
  final clock = Stopwatch()..start();
  Duration? blockedAt;
  var started = false;
  String? reason;
  while (true) {
    final job = _jobStatus(h, jobId);
    if (job != null) {
      if (job & PosWinSpool.jobPrinting != 0) started = true;
      final p = _printerState(h);
      final now = PosWinSpoolRules.jobReason(
        jobStatus: job,
        printerStatus: p?.status ?? 0,
        attributes: p?.attributes ?? 0,
      );
      if (now == null) {
        blockedAt = null;
      } else {
        reason = now;
        blockedAt ??= clock.elapsed;
      }
    }
    switch (PosWinSpoolRules.nextStep(
      jobStatus: job,
      blockedFor: blockedAt == null ? Duration.zero : clock.elapsed - blockedAt,
      waited: clock.elapsed,
      blockedLimit: PosWindowsSpooler.blockedLimit,
      totalLimit: PosWindowsSpooler.totalLimit,
    )) {
      case PosWinJobStep.done:
        return const PosWinPrintResult(PosWinPrintOutcome.printed);
      case PosWinJobStep.deleted:
        return PosWinPrintResult(
          started ? PosWinPrintOutcome.maybePrinted : PosWinPrintOutcome.notSent,
          'Lệnh in bị xóa khỏi hàng đợi Windows',
        );
      case PosWinJobStep.cancel:
        SetJob(h, jobId, 0, nullptr, PosWinSpool.jobControlDelete);
        // Lệnh kẹt ở cổng có khi «đang xóa» mãi: chỉ coi là gỡ xong khi không còn thấy lệnh.
        var removed = false;
        for (var i = 0; i < 20 && !removed; i++) {
          removed = _jobStatus(h, jobId) == null;
          if (!removed) sleep(const Duration(milliseconds: 100));
        }
        return PosWinPrintResult(
          PosWinSpoolRules.afterCancel(removed: removed, startedPrinting: started),
          reason ?? 'Máy in không in trong ${PosWindowsSpooler.totalLimit.inSeconds} giây',
        );
      case PosWinJobStep.wait:
        sleep(Duration(milliseconds: clock.elapsedMilliseconds < 2000 ? 60 : 200));
    }
  }
}
