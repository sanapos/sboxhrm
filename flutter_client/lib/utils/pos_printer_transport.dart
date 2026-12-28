import 'dart:async';
import 'dart:io' show Platform, Socket, SocketException;
import 'dart:math' show Random;

import 'package:device_info_plus/device_info_plus.dart';
import 'package:flutter/foundation.dart';
import 'package:print_bluetooth_thermal/print_bluetooth_thermal.dart';
import 'package:sunmi_printer_plus/sunmi_printer_plus.dart';

import 'pos_imin_printer.dart';
import 'pos_thermal_printer_settings.dart';
import 'pos_thermal_bitmap.dart';
import 'pos_usb_printer.dart';
import 'pos_print_trace.dart';
import 'pos_windows_spooler.dart';
import 'pos_printer_auto_detect.dart';

/// Kết quả gửi byte tới máy in — tách lỗi TRƯỚC khi gửi (được chuyển máy khác / đẩy cloud) với lỗi
/// SAU khi đã gửi một phần (máy có thể đã ra giấy: in lại chỗ khác là bếp nhận 2 phiếu).
enum PosPrintSendResult {
  /// Gửi xong.
  printed,

  /// Chưa gửi byte nào (không kết nối được, hết giấy…).
  notSent,

  /// Đứt / hết giờ khi đang gửi — CÓ THỂ đã in: không tự in lại, để thu ngân xác nhận.
  maybePrinted;

  bool get ok => this == printed;
}

/// Gửi byte thô tới máy in qua Bluetooth / LAN / USB / Sunmi.
class PosPrinterTransport {
  static const _btChunkSize = 512;
  static const _btChunkSizeLarge = 256;
  static const _btLargePayloadBytes = 8 * 1024;
  static const _btChunkDelay = Duration(milliseconds: 40);
  static const _btChunkDelayLarge = Duration(milliseconds: 70);
  static const _btSettleDelay = Duration(milliseconds: 600);
  // Plugin BT / Sunmi treo (máy tắt giữa chừng, dịch vụ in đứng) thì cả hàng
  // đợi cổng đứng theo — giới hạn từng bước để lệnh sau còn chạy.
  // Sunmi (AIDL) KHÔNG giới hạn: timeout không hủy được lời gọi đang in — trả «lỗi» sớm làm bên
  // gọi in dự phòng (2 phiếu) và nhả hàng đợi khi phiếu cũ chưa xong.
  static const _btConnectTimeout = Duration(seconds: 20);
  static const _btWriteTimeout = Duration(seconds: 10);
  /// Lần gửi BT gần nhất bị hết giờ giữa chừng (đã có thể ra một phần phiếu) → không gửi lại cả phiếu.
  static bool _btWriteTimedOut = false;

  /// Khóa hàng đợi dùng chung cho mọi lệnh in ra máy in Sunmi tích hợp
  /// (ESC/POS thô và in gốc PosSunmiNativePrint) — tránh hai phiếu trộn nhau.
  static const sunmiPortKey = 'sunmi';

  static bool? _isSunmiCache;
  static bool? _sunmiCutterCache;

  /// Hàng đợi tuần tự theo cổng: hai lệnh in cùng lúc (hóa đơn + tem ly / báo bếp)
  /// không giành nhau một kết nối. Bluetooth dùng chung 1 hàng vì plugin chỉ giữ
  /// 1 kết nối toàn app — máy BT thứ hai mở kết nối sẽ cắt ngang máy đang in.
  static final Map<String, Future<void>> _portTails = {};

  /// Chạy [task] tuần tự trên cổng [key] (cùng hàng với [send]).
  /// KHÔNG gọi [send] tới cùng cổng từ bên trong [task] — sẽ tự chờ chính mình.
  static Future<T> runOnPort<T>(String key, Future<T> Function() task) =>
      _serialized(key, task);

  static Future<T> _serialized<T>(String key, Future<T> Function() task) {
    final prev = _portTails[key] ?? Future<void>.value();
    final run = prev.catchError((_) {}).then((_) => task());
    final tail = run.then<void>((_) {}, onError: (_) {});
    _portTails[key] = tail;
    tail.whenComplete(() {
      if (identical(_portTails[key], tail)) _portTails.remove(key);
    });
    return run;
  }

  static String _portKey(
    PosThermalConnectionType type, {
    String? lanHost,
    int lanPort = 9100,
    String? usbDeviceName,
    String? usbStableId,
  }) {
    switch (type) {
      case PosThermalConnectionType.bluetooth:
        return 'bt';
      case PosThermalConnectionType.sunmi:
        return sunmiPortKey;
      case PosThermalConnectionType.imin:
        return 'imin';
      case PosThermalConnectionType.lan:
        return 'lan:${(lanHost ?? '').trim().toLowerCase()}:$lanPort';
      case PosThermalConnectionType.usb:
        final id = (usbStableId ?? '').trim().isNotEmpty
            ? usbStableId!.trim()
            : (usbDeviceName ?? '').split('|').first.trim();
        return 'usb:$id';
    }
  }

  /// Máy POS iMin (D1/D4/Swan/M2/Falcon…): hãng / thuộc tính `ro.neostra.imin_model` /
  /// có dịch vụ in `com.imin.printerservice` (xem IminPrinterBridge.kt).
  static Future<bool> isIminDevice() async =>
      (await PosIminPrinter.info()).isImin;

  static Future<bool> isSunmiDevice() async {
    if (kIsWeb || !Platform.isAndroid) return false;
    final cached = _isSunmiCache;
    if (cached != null) return cached;
    final v = await _detectSunmi();
    _isSunmiCache = v;
    return v;
  }

  static Future<bool> _detectSunmi() async {
    try {
      final info = await DeviceInfoPlugin().androidInfo;
      final brand = info.brand.toLowerCase();
      final man = info.manufacturer.toLowerCase();
      if (brand.contains('sunmi') || man.contains('sunmi')) return true;
    } catch (_) {}
    // Fallback: SDK đã bind được máy in nội bộ (OEM rebrand).
    try {
      final status = await SunmiConfig.getStatus();
      return status != null && status.trim().isNotEmpty;
    } catch (_) {
      return false;
    }
  }

  /// Handheld (V2s/V2/V1…) in trong máy — không có dao cắt, chỉ xé tay.
  static Future<bool> sunmiHasAutoCutter() async {
    if (kIsWeb || !Platform.isAndroid) return false;
    final cached = _sunmiCutterCache;
    if (cached != null) return cached;
    final v = await _detectSunmiCutter();
    _sunmiCutterCache = v;
    return v;
  }

  static Future<bool> _detectSunmiCutter() async {
    try {
      final info = await DeviceInfoPlugin().androidInfo;
      final m =
          '${info.model} ${info.device} ${info.product}'.toLowerCase();
      if (m.contains('v2s') ||
          m.contains('v2_') ||
          m.contains('v1s') ||
          RegExp(r'\bv1\b').hasMatch(m) ||
          m.contains('p2mini') ||
          m.contains('l2s') ||
          m.contains('l2k')) {
        return false;
      }
      if (m.contains('t1') ||
          m.contains('t2') ||
          m.contains('nt3') ||
          m.contains('d2')) {
        return true;
      }
    } catch (_) {}
    return false;
  }

  /// Đẩy giấy đúng số dòng đã chỉnh. 0 = không đẩy thêm.
  /// Máy không dao cắt: không gọi cutPaper (trên V2s lệnh cắt nuốt feed).
  static Future<void> finishSunmiSlip({required int feedLines}) async {
    final n = feedLines.clamp(0, 40);
    final hasCutter = await sunmiHasAutoCutter();
    // V2s (không dao): KHÔNG đẩy giấy ở đây. Lệnh feed gửi rời sau raster bị
    // firmware nuốt ⇒ giấy kẹt đầu in. Feed được nhồi hàng trắng vào GS v 0
    // (xem _printImageLines / _sendSunmi). Chỉ máy có dao mới đẩy + cắt tại đây.
    if (!hasCutter) return;
    if (n > 0) {
      try {
        await SunmiPrinter.lineWrap(n);
      } catch (e) {
        debugPrint('Sunmi lineWrap: $e');
      }
    }
    try {
      await SunmiPrinter.cutPaper();
    } catch (e) {
      debugPrint('Sunmi cutPaper: $e');
    }
  }

  /// Feed n dòng: nhồi hàng trắng vào GS v 0 (LF sau raster bị V2s bỏ qua).
  static List<int> _escFeedBytes(List<int> payload, int n, {int paperDots = 384}) {
    return PosThermalBitmapEncoder.appendHandheldFeed(
      payload,
      n,
      paperDots: paperDots,
    );
  }

  /// Chuẩn hóa brand Sunmi khi cổng đã chọn là Sunmi.
  /// Không ghi đè USB / Bluetooth / LAN đã cấu hình trên thiết bị Sunmi.
  static Future<PosThermalPrinterSettings> prepareLocalSettings(
    PosThermalPrinterSettings settings,
  ) async {
    if (settings.connectionType == PosThermalConnectionType.sunmi) {
      return settings.copyWith(printerBrand: PosThermalPrinterBrand.sunmi);
    }
    return settings;
  }

  static Future<bool> send({
    required PosThermalConnectionType connectionType,
    String? bluetoothAddress,
    String? lanHost,
    int lanPort = 9100,
    String? usbDeviceName,
    String? usbStableId,
    int? usbVendorId,
    int? usbProductId,
    String? usbSerial,
    required List<int> bytes,
    int sunmiFeedLines = 0,
  }) async =>
      (await sendWithResult(
        connectionType: connectionType,
        bluetoothAddress: bluetoothAddress,
        lanHost: lanHost,
        lanPort: lanPort,
        usbDeviceName: usbDeviceName,
        usbStableId: usbStableId,
        usbVendorId: usbVendorId,
        usbProductId: usbProductId,
        usbSerial: usbSerial,
        bytes: bytes,
        sunmiFeedLines: sunmiFeedLines,
      ))
          .ok;

  /// Như [send] nhưng phân biệt lỗi trước khi gửi với «có thể đã in» ([PosPrintSendResult]).
  static Future<PosPrintSendResult> sendWithResult({
    required PosThermalConnectionType connectionType,
    String? bluetoothAddress,
    String? lanHost,
    int lanPort = 9100,
    String? usbDeviceName,
    String? usbStableId,
    int? usbVendorId,
    int? usbProductId,
    String? usbSerial,
    required List<int> bytes,
    int sunmiFeedLines = 0,
  }) async {
    if (kIsWeb) return PosPrintSendResult.notSent;
    final key = _portKey(
      connectionType,
      lanHost: lanHost,
      lanPort: lanPort,
      usbDeviceName: usbDeviceName,
      usbStableId: usbStableId,
    );
    final r = await _serialized(key, () => _sendNow(
          connectionType: connectionType,
          bluetoothAddress: bluetoothAddress,
          lanHost: lanHost,
          lanPort: lanPort,
          usbDeviceName: usbDeviceName,
          usbStableId: usbStableId,
          usbVendorId: usbVendorId,
          usbProductId: usbProductId,
          usbSerial: usbSerial,
          bytes: bytes,
          sunmiFeedLines: sunmiFeedLines,
        ));
    final trace = PosPrintTrace.current;
    if (trace != null) {
      if (r == PosPrintSendResult.printed) trace.printed++;
      if (r == PosPrintSendResult.maybePrinted) trace.maybePrinted = true;
      if (!r.ok && connectionType == PosThermalConnectionType.usb) trace.reason ??= lastWindowsError;
    }
    return r;
  }

  static Future<PosPrintSendResult> _sendNow({
    required PosThermalConnectionType connectionType,
    String? bluetoothAddress,
    String? lanHost,
    int lanPort = 9100,
    String? usbDeviceName,
    String? usbStableId,
    int? usbVendorId,
    int? usbProductId,
    String? usbSerial,
    required List<int> bytes,
    int sunmiFeedLines = 0,
  }) async {
    PosPrintSendResult of(bool ok) =>
        ok ? PosPrintSendResult.printed : PosPrintSendResult.notSent;
    switch (connectionType) {
      case PosThermalConnectionType.lan:
        return _sendLan(lanHost, lanPort, bytes);
      case PosThermalConnectionType.sunmi:
        return of(await _sendSunmi(bytes, sunmiFeedLines));
      case PosThermalConnectionType.imin:
        return of(await _sendImin(bytes));
      case PosThermalConnectionType.bluetooth:
        final ok = await _sendBluetooth(bluetoothAddress, bytes);
        // Đứt / hết giờ sau khi đã ghi một phần phiếu → có thể đã ra giấy.
        if (!ok && _btWriteTimedOut) return PosPrintSendResult.maybePrinted;
        return of(ok);
      case PosThermalConnectionType.usb:
        return _sendUsb(
          bytes: bytes,
          usbDeviceName: usbDeviceName,
          usbStableId: usbStableId,
          usbVendorId: usbVendorId,
          usbProductId: usbProductId,
          usbSerial: usbSerial,
          sunmiFeedLines: sunmiFeedLines,
        );
    }
  }

  /// Lý do máy in Windows không in được lần gần nhất (hết giấy, ngoại tuyến…).
  static String? get lastWindowsError => PosWindowsSpooler.lastError;

  /// Android: ghi thẳng cổng USB, quá 25 giây coi như lỗi. Windows: hàng đợi tự giới hạn thời gian và tự gỡ
  /// lệnh kẹt — KHÔNG đặt timeout ngoài, bỏ chờ là lệnh vẫn nằm trong Windows rồi in ra lần hai.
  static Future<PosPrintSendResult> _writeUsb(PosUsbDevice d, List<int> bytes) async {
    if (PosUsbPrinter.usesWindowsSpooler) {
      final r = await PosUsbPrinter.writeWindows(bytes: bytes, stableId: d.stableId, deviceName: d.deviceName);
      return switch (r.outcome) {
        PosWinPrintOutcome.printed => PosPrintSendResult.printed,
        PosWinPrintOutcome.notSent => PosPrintSendResult.notSent,
        PosWinPrintOutcome.maybePrinted => PosPrintSendResult.maybePrinted,
      };
    }
    final ok = await PosUsbPrinter.writeBytes(
      bytes: bytes,
      stableId: d.stableId,
      deviceName: d.deviceName,
      vendorId: d.vendorId,
      productId: d.productId,
      serialNumber: d.serialNumber,
    ).timeout(
      const Duration(seconds: 25),
      onTimeout: () {
        debugPrint('USB print timeout 25s on ${d.displayName}');
        return false;
      },
    );
    return ok ? PosPrintSendResult.printed : PosPrintSendResult.notSent;
  }

  /// USB OTG: mở→ghi→đóng theo máy (stableId). Nhiều máy USB không dùng chung 1 kết nối.
  static Future<PosPrintSendResult> _sendUsb({
    required List<int> bytes,
    String? usbDeviceName,
    String? usbStableId,
    int? usbVendorId,
    int? usbProductId,
    String? usbSerial,
    int sunmiFeedLines = 0,
  }) async {
    // Lý do cũ không được dính sang lần in này (vd. máy đã gỡ khỏi Windows, chưa kịp gửi).
    PosWindowsSpooler.lastError = null;
    final name = (usbDeviceName ?? '').trim();
    var stable = (usbStableId ?? '').trim();
    if (stable.isEmpty && RegExp(r'^\d+:\d+:').hasMatch(name) && !name.contains('|')) {
      stable = name;
    }

    // Ưu tiên savedRaw (stableId|deviceName) — tránh lấy nhầm máy cùng VID/PID.
    final saved = await PosUsbPrinter.resolveSaved(
      savedRaw: name.isNotEmpty ? name : null,
      stableId: stable.isEmpty ? null : stable,
      deviceName: name.contains('|')
          ? null
          : (name.isEmpty || stable == name ? null : name),
      vendorId: usbVendorId,
      productId: usbProductId,
      serialNumber: usbSerial,
    );
    // Cắm sang cổng USB khác: cổng cũ không còn → khớp lại theo VID/PID, lưu cổng mới.
    final resolved =
        saved ?? await PosPrinterAutoDetect.resolveMovedUsb(name.isNotEmpty ? name : stable);

    if (resolved != null) {
      if (!resolved.hasPermission) {
        final granted = await PosUsbPrinter.requestPermission(resolved);
        if (!granted) {
          debugPrint('USB print: user denied permission ${resolved.displayName}');
          return PosPrintSendResult.notSent;
        }
      }
      final r = await _writeUsb(resolved, bytes);
      if (!r.ok) debugPrint('USB print ${r.name} on ${resolved.displayName}');
      return r;
    }

    final list = await PosUsbPrinter.listDevices();
    if (list.isEmpty) {
      debugPrint('USB print failed: không có thiết bị USB');
      return PosPrintSendResult.notSent;
    }
    // Đã cấu hình máy cụ thể nhưng không thấy → fail (không gửi nhầm máy còn lại).
    final hadTarget = stable.isNotEmpty ||
        name.isNotEmpty ||
        usbVendorId != null ||
        usbProductId != null;
    if (hadTarget) {
      debugPrint(
        'USB print failed: không tìm thấy máy đã cấu hình '
        '(stable=$stable name=$name) — list=${list.length}',
      );
      if (PosUsbPrinter.usesWindowsSpooler) {
        PosWindowsSpooler.lastError = 'Không thấy máy in đã chọn trong Windows (đã gỡ hoặc đổi tên)';
      }
      return PosPrintSendResult.notSent;
    }
    // Chỉ 1 thiết bị in được (bỏ máy quét mã / bàn phím USB) — trước đây máy quét cắm cùng là
    // «thiết bị duy nhất» nên lệnh in gửi nhầm vào máy quét.
    final printable = list.where((d) => d.canPrint).toList();
    if (printable.length == 1) {
      final only = printable.first;
      if (!only.hasPermission) {
        final granted = await PosUsbPrinter.requestPermission(only);
        if (!granted) return PosPrintSendResult.notSent;
      }
      return _writeUsb(only, bytes);
    }
    debugPrint(
      'USB print failed: có ${list.length} máy USB — chọn cổng trong Thiết lập máy in',
    );
    return PosPrintSendResult.notSent;
  }

  /// Lỗi gần nhất của máy LAN (vd. hết giấy) — để màn hình báo rõ lý do.
  static String? lastLanError;

  /// Trạm in chạy nhiều máy in cùng lúc: lý do ghi thẳng vào dấu vết của lệnh đang chạy, không lẫn máy in khác.
  static void _noteLanError(String message) {
    lastLanError = message;
    PosPrintTrace.current?.reason ??= message;
  }

  static const _labelLanguagePrefixes = [
    'SIZE', 'GAP', 'CLS', 'DIRECTION', 'REFERENCE', 'DENSITY', 'SPEED', 'SET ', 'CODEPAGE',
    'BLINE', 'OFFSET', 'SHIFT', '^XA', '~', '^',
  ];

  /// Byte gửi máy tem bằng ngôn ngữ TSPL / ZPL (không phải ESC/POS). Máy tem không hiểu DLE EOT 4: không
  /// trả lời (mỗi tem chờ đủ 600 ms) và có máy in luôn 3 byte đó thành rác trên tem.
  static bool lanPayloadIsLabelLanguage(List<int> bytes) {
    var i = 0;
    while (i < bytes.length && (bytes[i] == 0x20 || bytes[i] == 0x0D || bytes[i] == 0x0A || bytes[i] == 0x09)) {
      i++;
    }
    if (i >= bytes.length) return false;
    // ESC / GS / DLE / FS… mở đầu = ESC/POS.
    if (bytes[i] < 0x20) return false;
    final head = String.fromCharCodes(bytes.sublist(i, (i + 12).clamp(0, bytes.length))).toUpperCase();
    return _labelLanguagePrefixes.any(head.startsWith);
  }

  /// DLE EOT 4 (trạng thái cảm biến giấy). Máy trả 1 byte dạng 0b0xx1xx10:
  /// bit 5–6 = hết giấy. Máy không trả lời trong 600ms ⇒ coi như không rõ, vẫn in.
  /// [supportsStatus] = máy trả byte hợp lệ ⇒ sau khi gửi phiếu hỏi lại để biết máy đã đọc hết.
  /// [dead] = máy in đã cắt kết nối (đang phục vụ máy bán khác) — chưa gửi phiếu, được nối lại.
  static Future<({bool paperOut, bool supportsStatus, bool dead, _LanReplyReader? reader})>
      _lanPaperStatus(Socket socket) async {
    _LanReplyReader? reader;
    try {
      reader = _LanReplyReader(socket);
      socket.add(const [0x10, 0x04, 0x04]);
      await socket.flush();
      final b = await reader.firstByte(const Duration(milliseconds: 600));
      return (
        paperOut: _lanPaperOut(b),
        supportsStatus: _lanStatusByte(b),
        dead: reader.broken,
        reader: reader,
      );
    } catch (e) {
      debugPrint('LAN status query: $e');
      return (paperOut: false, supportsStatus: false, dead: true, reader: reader);
    }
  }

  /// Byte trạng thái hợp lệ: bit1=1, bit4=1, bit0=0, bit7=0.
  static bool _lanStatusByte(int? b) => b != null && (b & 0x93) == 0x12;
  static bool _lanPaperOut(int? b) => _lanStatusByte(b) && (b! & 0x60) == 0x60;

  /// Sau khi đẩy phiếu: flush xong chỉ nghĩa là dữ liệu đã vào bộ đệm của máy bán hàng — máy in đứt
  /// giữa chừng (kẹt, mất nguồn, rút cáp) vẫn «xong». Máy trả lời DLE EOT: hỏi lại — TCP đi theo thứ tự
  /// nên máy chỉ trả lời khi đã đọc hết phiếu phía trước. Không trả lời / đứt kết nối ⇒ «có thể đã in».
  static Future<bool> _confirmLanDrained(
      Socket socket, _LanReplyReader? reader, bool statusCapable, int length, {bool label = false}) async {
    if (reader == null) {
      await Future<void>.delayed(const Duration(milliseconds: 200));
      return true;
    }
    if (!statusCapable) {
      await Future<void>.delayed(const Duration(milliseconds: 200));
      // Máy tem tự đóng sau khi nhận đủ vẫn là đã in; chỉ bị cắt ngang mới đáng ngờ.
      if (label) return !reader.reset;
      if (reader.broken) return false;
      // Câu trả lời lần đầu tới muộn (Wi-Fi vừa thức, máy in bận) vẫn là máy biết báo trạng thái: hỏi lại như
      // thường, kẻo kẹt giữa phiếu mà báo «đã in».
      final late = reader.last;
      if (!_lanStatusByte(late)) return true;
      if (_lanPaperOut(late)) return false;
    }
    reader.clear();
    socket.add(const [0x10, 0x04, 0x04]);
    await socket.flush().timeout(lanSendTimeout);
    var wait = lanDrainTimeout + Duration(milliseconds: length ~/ 10);
    if (wait > const Duration(seconds: 20)) wait = const Duration(seconds: 20);
    return await reader.firstByte(wait) != null;
  }

  /// Chờ máy in xác nhận đã đọc hết phiếu (cộng thêm theo độ dài phiếu; test được rút ngắn).
  @visibleForTesting
  static Duration lanDrainTimeout = const Duration(seconds: 4);

  /// Máy LAN vừa không kết nối được → «mất kết nối» tạm thời: lệnh in sau trả lỗi ngay
  /// (chuyển hàng đợi / Agent) thay vì mỗi phiếu chờ vài giây. Thăm dò nền, nối lại được thì gỡ.
  static final Map<String, DateTime> _lanDownSince = {};
  static final Set<String> _lanProbing = {};
  static const _lanDownHold = Duration(seconds: 60);
  static const _lanConnectTimeout = Duration(milliseconds: 1500);

  static bool isLanMarkedDown(String host, int port) {
    final at = _lanDownSince['$host:$port'];
    if (at == null) return false;
    if (DateTime.now().difference(at) >= _lanDownHold) {
      _lanDownSince.remove('$host:$port');
      return false;
    }
    return true;
  }

  static void _markLanDown(String host, int port) {
    final key = '$host:$port';
    _lanDownSince[key] = DateTime.now();
    if (!_lanProbing.add(key)) return;
    Future<void> probe() async {
      for (var i = 0; i < 6 && _lanDownSince.containsKey(key); i++) {
        await Future<void>.delayed(const Duration(seconds: 10));
        try {
          // Đóng ngay: giữ kết nối thì máy bán khác không in được.
          (await Socket.connect(host, port, timeout: _lanConnectTimeout)).destroy();
          _lanDownSince.remove(key);
          debugPrint('LAN printer $key kết nối lại');
          break;
        } catch (_) {}
      }
      _lanProbing.remove(key);
    }

    unawaited(probe());
  }

  /// Máy in LAN thường chỉ nhận MỘT kết nối: máy bán khác đang in / đang dò thì kết nối đến sau được nhận rồi
  /// cắt ngay, hoặc bị từ chối. Trước đây phiếu của máy đến sau hỏng luôn dù máy in vẫn tốt. Chưa gửi byte phiếu
  /// nào nên chờ nhịp ngắn rồi nối lại là an toàn (không ra hai phiếu).
  @visibleForTesting
  static Duration lanBusyWait = const Duration(seconds: 8);

  /// Bị TỪ CHỐI kết nối: máy in một cổng đang bận, hoặc sai IP → chờ ngắn hơn để không treo thu ngân.
  @visibleForTesting
  static Duration lanRefusedWait = const Duration(seconds: 3);

  /// Máy tem không hỏi trạng thái được — nghe một nhịp xem máy in có cắt ngay kết nối vừa nhận không.
  static const _lanCutCheck = Duration(milliseconds: 80);
  static final _lanRetryJitter = Random();

  /// Máy in còn sống nhưng không nhận thêm kết nối: ECONNREFUSED / ECONNRESET của Linux, Apple, Windows.
  @visibleForTesting
  static bool lanConnectionRefused(SocketException e) =>
      const {111, 104, 61, 54, 10061, 10054, 1225}.contains(e.osError?.errorCode);

  static Future<PosPrintSendResult> _sendLan(String? host, int port, List<int> bytes) async {
    final h = host?.trim();
    if (h == null || h.isEmpty) return PosPrintSendResult.notSent;
    if (isLanMarkedDown(h, port)) {
      debugPrint('LAN print skipped: $h:$port đang mất kết nối');
      return PosPrintSendResult.notSent;
    }
    lastLanError = null;
    final clock = Stopwatch()..start();
    while (true) {
      try {
        return await _sendLanOnce(h, port, bytes);
      } on _LanBusy catch (e) {
        if (clock.elapsed >= (e.refused ? lanRefusedWait : lanBusyWait)) {
          debugPrint('LAN print: máy in $h không nhận kết nối suốt ${clock.elapsedMilliseconds}ms');
          if (e.refused) _markLanDown(h, port);
          _noteLanError(e.refused ? 'Máy in $h từ chối kết nối' : 'Máy in $h đang bận phục vụ máy khác');
          return PosPrintSendResult.notSent;
        }
        await Future<void>.delayed(Duration(milliseconds: 250 + _lanRetryJitter.nextInt(150)));
      }
    }
  }

  /// Một lần nối + gửi. Ném [_LanBusy] khi máy in không nhận kết nối mà CHƯA gửi byte phiếu nào.
  static Future<PosPrintSendResult> _sendLanOnce(String h, int port, List<int> bytes) async {
    Socket? socket;
    _LanReplyReader? reader;
    var statusCapable = false;
    var busy = false;
    final label = lanPayloadIsLabelLanguage(bytes);
    // Đã đẩy dữ liệu phiếu vào kết nối: lỗi từ đây là «có thể đã in» (máy in nhận một phần / đủ
    // nhưng flush hết giờ) — không cho bên gọi in lại ở máy khác / cloud.
    var payloadSent = false;
    try {
      try {
        socket = await Socket.connect(h, port, timeout: _lanConnectTimeout);
      } on SocketException catch (e) {
        if (lanConnectionRefused(e)) throw const _LanBusy(refused: true);
        _markLanDown(h, port);
        _noteLanError('Không kết nối được máy in $h');
        rethrow;
      }
      _lanDownSince.remove('$h:$port');
      // Hỏi giấy kiểu ESC/POS chỉ với máy ESC/POS — máy tem TSPL/ZPL bỏ qua (không trả lời, in rác).
      if (!label) {
        final status = await _lanPaperStatus(socket);
        reader = status.reader;
        statusCapable = status.supportsStatus;
        if (status.paperOut) {
          debugPrint('LAN print blocked: máy in $h báo HẾT GIẤY');
          _noteLanError('Máy in $h hết giấy');
          return PosPrintSendResult.notSent;
        }
        if (status.dead) throw const _LanBusy();
      } else {
        reader = _LanReplyReader(socket);
        await reader.firstByte(_lanCutCheck);
        if (reader.broken) throw const _LanBusy();
      }
      socket.add(bytes);
      payloadSent = true;
      // Máy in bận / không đọc → flush chờ mãi: giới hạn để báo lỗi, chuyển hàng chờ.
      await socket.flush().timeout(lanSendTimeout);
      if (!await _confirmLanDrained(socket, reader, statusCapable, bytes.length, label: label)) {
        debugPrint('LAN print: máy in $h không xác nhận đã nhận hết phiếu (có thể đã in)');
        _noteLanError('Máy in $h không xác nhận đã nhận hết phiếu');
        return PosPrintSendResult.maybePrinted;
      }
      lastLanError = null;
      return PosPrintSendResult.printed;
    } on _LanBusy {
      busy = true;
      rethrow;
    } catch (e) {
      debugPrint('LAN print failed (payloadSent=$payloadSent): $e');
      if (payloadSent) _noteLanError('Máy in $h ngắt kết nối khi đang nhận phiếu');
      return payloadSent ? PosPrintSendResult.maybePrinted : PosPrintSendResult.notSent;
    } finally {
      // Trước: `await socket.close()` khi còn nghe trạng thái giấy — nhiều máy LAN giữ kết nối nên close
      // chờ mãi; phiếu bếp «đứng» không báo gì và mọi lần in sau xếp hàng sau nó (C20 → LAN .89).
      await reader?.cancel();
      if (!busy) {
        try {
          await socket?.close().timeout(const Duration(seconds: 2));
        } catch (_) {}
      }
      socket?.destroy();
    }
  }

  /// Giới hạn chờ đẩy hết dữ liệu phiếu sang máy LAN (test được rút ngắn).
  @visibleForTesting
  static Duration lanSendTimeout = const Duration(seconds: 10);

  /// Bỏ lệnh cắt GS V + feed thừa cuối payload — tránh giấy trắng dài khi
  /// Sunmi còn lineWrap/cutPaper sau printEscPos.
  /// Beep (ESC B) / mở két (ESC p) đứng sau cắt nên phải bỏ qua, không break.
  static List<int> stripTrailingCut(List<int> bytes) {
    final out = List<int>.from(bytes);
    final kept = <int>[];
    var guard = 0;
    while (out.length >= 2 && guard++ < 96) {
      final n = out.length;
      // GS V m
      if (n >= 3 && out[n - 3] == 0x1D && out[n - 2] == 0x56) {
        out.removeRange(n - 3, n);
        continue;
      }
      // GS V m n
      if (n >= 4 && out[n - 4] == 0x1D && out[n - 3] == 0x56) {
        out.removeRange(n - 4, n);
        continue;
      }
      // ESC d n — feed n dòng
      if (n >= 3 && out[n - 3] == 0x1B && out[n - 2] == 0x64) {
        out.removeRange(n - 3, n);
        continue;
      }
      // ESC B n t — bip (giữ lại, gắn lại sau khi strip cắt/feed)
      if (n >= 4 && out[n - 4] == 0x1B && out[n - 3] == 0x42) {
        kept.insertAll(0, out.sublist(n - 4));
        out.removeRange(n - 4, n);
        continue;
      }
      // ESC p m t1 t2 — mở két
      if (n >= 5 && out[n - 5] == 0x1B && out[n - 4] == 0x70) {
        kept.insertAll(0, out.sublist(n - 5));
        out.removeRange(n - 5, n);
        continue;
      }
      // LF / CR thừa
      if (out[n - 1] == 0x0A || out[n - 1] == 0x0D) {
        out.removeLast();
        continue;
      }
      break;
    }
    out.addAll(kept);
    return out;
  }

  static bool _isDrawerKickAt(List<int> b, int i) =>
      i >= 0 &&
      i + 5 <= b.length &&
      b[i] == 0x1B &&
      b[i + 1] == 0x70 &&
      (b[i + 2] == 0x00 || b[i + 2] == 0x01 || b[i + 2] == 0x30 || b[i + 2] == 0x31);

  /// Có lệnh mở két ESC p trong 24 byte cuối (sau cắt / bip).
  static bool hasTrailingDrawerKick(List<int> bytes) {
    final start = bytes.length > 24 ? bytes.length - 24 : 0;
    for (var i = start; i + 5 <= bytes.length; i++) {
      if (_isDrawerKickAt(bytes, i)) return true;
    }
    return false;
  }

  static List<int> removeTrailingDrawerKick(List<int> bytes) {
    final out = List<int>.from(bytes);
    final start = out.length > 24 ? out.length - 24 : 0;
    for (var i = out.length - 5; i >= start; i--) {
      if (_isDrawerKickAt(out, i)) out.removeRange(i, i + 5);
    }
    return out;
  }

  static Future<bool> ensureSunmiBound() async {
    try {
      final ok = await SunmiPrinterPlus().rebindPrinter();
      if (ok) return true;
    } catch (e) {
      debugPrint('Sunmi rebindPrinter: $e');
    }
    try {
      final status = await SunmiConfig.getStatus();
      return sunmiStatusLooksOk(status);
    } catch (e) {
      debugPrint('Sunmi getStatus: $e');
      return false;
    }
  }

  /// Máy Sunmi này CÓ máy in trong thật không (tên hãng SUNMI chưa đủ: có dòng không gắn máy in,
  /// và dịch vụ in có thể chưa chạy ngay sau khi cài app). Hết giấy / mở nắp vẫn là có máy in.
  static Future<bool> sunmiBuiltinPrinterPresent() async {
    if (!await isSunmiDevice()) return false;
    try {
      // SDK 4.x không gọi lại khi máy không có máy in → phải có hạn chờ.
      final bound = await SunmiPrinterPlus()
          .rebindPrinter()
          .timeout(const Duration(seconds: 8), onTimeout: () => false);
      if (!bound) return false;
    } catch (e) {
      debugPrint('Sunmi present/rebind: $e');
      return false;
    }
    String? status;
    try {
      status = (await SunmiConfig.getStatus().timeout(const Duration(seconds: 3)))
          ?.toString();
    } catch (e) {
      debugPrint('Sunmi present/status: $e');
    }
    final verdict = sunmiStatusMeansPrinter(status);
    debugPrint('Sunmi present: status=$status verdict=$verdict');
    if (verdict != null) return verdict;
    // Firmware không trả trạng thái rõ ràng → có số seri máy in là có máy in.
    try {
      final id = (await SunmiConfig.getId().timeout(const Duration(seconds: 3)))
          ?.toString();
      return sunmiPrinterIdLooksReal(id);
    } catch (e) {
      debugPrint('Sunmi present/id: $e');
      return false;
    }
  }

  /// true = có máy in; false = SDK báo không có; null = trạng thái không nói lên gì.
  static bool? sunmiStatusMeansPrinter(String? status) {
    final s = (status ?? '').trim().toLowerCase();
    if (s.contains('no_printer') || s.contains('noprinter')) return false;
    if (s.isEmpty ||
        s == 'null' ||
        s == 'error' ||
        s == 'exception' ||
        s.contains('offline') ||
        s.contains('unknown') ||
        s.contains('comm')) {
      return null;
    }
    return true;
  }

  static bool sunmiPrinterIdLooksReal(String? id) {
    final s = (id ?? '').trim().toLowerCase();
    return s.isNotEmpty &&
        s != 'null' &&
        s != 'unknown' &&
        !s.contains('not found') &&
        s.replaceAll('0', '').isNotEmpty;
  }

  /// `printEscPos` thường trả `"ok"`; null / fail / error → không tin.
  static bool sunmiEscPosResultOk(String? result) {
    if (result == null) return false;
    final s = result.trim().toLowerCase();
    if (s.isEmpty) return false;
    if (s.contains('fail') ||
        s.contains('error') ||
        s.contains('exception') ||
        s.contains('null')) {
      return false;
    }
    return true;
  }

  /// PrinterX status (READY / OUT_OF_PAPER / COVER_OPEN / …).
  static bool sunmiStatusLooksOk(String? status) {
    if (status == null) return false;
    final s = status.trim().toLowerCase();
    if (s.isEmpty || s == 'null') return false;
    const bad = [
      'out_of_paper',
      'outofpaper',
      'no_paper',
      'nopaper',
      'open_the_lid',
      'cover_open',
      'coveropen',
      'lid_open',
      'error',
      'exception',
      'abnormal',
      'offline',
      'no_printer',
      'noprinter',
      'overheat',
      'overheating',
      'unknown',
    ];
    for (final b in bad) {
      if (s.contains(b)) return false;
    }
    // Plugin Sunmi 4.x trả tên enum: READY / OFFLINE / COMM / ERR_PAPER_OUT / ERR_COVER / ERR_PRINTER_HOT…
    // Các từ khóa ở trên (out_of_paper, cover_open, error) không khớp «ERR_PAPER_OUT», «ERR_COVER» nên máy hết
    // giấy / mở nắp vẫn bị coi là in tốt. Mọi trạng thái ERR_* và COMM đều là chưa in được.
    if (s.contains('err_') || s == 'comm' || s.endsWith('.comm')) return false;
    return true;
  }

  /// Đọc trạng thái sau khi gửi lệnh in (hết giấy / nắp mở → fail).
  /// Trạng thái Sunmi lần in gần nhất khi báo lỗi (hiện trong phiếu «In treo»); null = in tốt.
  static String? lastSunmiError;

  /// Gọi SAU khi lệnh in đã được Sunmi nhận: trạng thái unknown / COMM / OFFLINE / đọc lỗi không có nghĩa
  /// là chưa in (thường giấy đã ra) — trước đây coi là lỗi nên phiếu in lại ở máy dự phòng (2 phiếu).
  /// Chỉ báo lỗi với trạng thái rõ ràng ([sunmiPostPrintStatusFailed]).
  static Future<bool> verifySunmiAfterPrint() async {
    try {
      final status = await SunmiConfig.getStatus();
      debugPrint('Sunmi post-print status: $status');
      final failed = sunmiPostPrintStatusFailed(status);
      lastSunmiError = failed ? sunmiStatusLabel(status) : null;
      return !failed;
    } catch (e) {
      debugPrint('Sunmi post-print getStatus: $e — treat as printed');
      lastSunmiError = null;
      return true;
    }
  }

  /// Trạng thái sau khi in chắc chắn là lỗi: hết giấy, kẹt giấy, mở nắp, quá nhiệt, lỗi dao cắt.
  /// Trạng thái không rõ (null / UNKNOWN / COMM / OFFLINE / mã khác) → không tính lỗi.
  static bool sunmiPostPrintStatusFailed(String? status) {
    final s = (status ?? '').trim().toLowerCase();
    if (s.isEmpty) return false;
    const definite = [
      // Plugin 4.x: tên enum PrinterStatus.
      'err_paper_out',
      'err_paper_jam',
      'err_cover',
      'err_printer_hot',
      'err_motor_hot',
      'err_cutter',
      // Bản cũ / OEM: chuỗi mô tả.
      'out_of_paper',
      'outofpaper',
      'no_paper',
      'nopaper',
      'paper_jam',
      'open_the_lid',
      'cover_open',
      'coveropen',
      'lid_open',
      'overheat',
      'cutter_err',
      // sunmi_printer_plus 2.x: PAPER_CUTTER_ABNORMAL.
      'cutter_abnormal',
      // Thiết bị Sunmi không gắn máy in (2.x: NO_PRINTER_DETECTED).
      'no_printer',
      'noprinter',
    ];
    return definite.any(s.contains);
  }

  /// Trạng thái Sunmi dễ hiểu cho thu ngân (tên enum 4.x: ERR_PAPER_OUT…, chuỗi 2.x: OUT_OF_PAPER…).
  static String sunmiStatusLabel(Object? status) {
    final s = '${status ?? ''}'.trim().toUpperCase();
    if (s.contains('PAPER_JAM')) return 'kẹt giấy';
    if (s.contains('OUT_OF_PAPER') || s.contains('PAPER_OUT') || s.contains('NO_PAPER')) return 'hết giấy';
    if (s.contains('OPEN_THE_LID') || s.contains('COVER') || s.contains('LID_OPEN')) return 'nắp máy đang mở';
    if (s.contains('OVERHEAT') || s.contains('_HOT')) return 'đầu in quá nóng';
    if (s.contains('ABNORMAL_COMMUNICATION')) return 'lỗi giao tiếp máy in';
    if (s.contains('CUTTER')) return 'lỗi dao cắt';
    if (s.contains('NO_PRINTER')) return 'không thấy máy in';
    if (s == 'ERROR') return 'chưa kết nối được dịch vụ in';
    return s.isEmpty ? 'không rõ trạng thái' : s;
  }

  static Future<bool> _sendSunmi(List<int> bytes, int feedLines) async {
    if (!await isSunmiDevice()) {
      debugPrint('Sunmi print skipped: not a Sunmi device');
      return false;
    }
    // Lệnh in đã được nhận: lỗi phía sau (cắt / két / đọc trạng thái) không phải «chưa in».
    var accepted = false;
    try {
      final bound = await ensureSunmiBound();
      if (!bound) {
        debugPrint('Sunmi print failed: printer not bound');
        return false;
      }

      // Shim map printEscPos → printRawData (sunmi_printer_plus 2.x AIDL).
      // Strip GS V — cắt bằng cutPaper sau khi đẩy giấy.
      // ESC p cuối payload → bỏ khỏi lệnh in, mở bằng SunmiDrawer (tránh bật két 2 lần).
      final openDrawer = hasTrailingDrawerKick(bytes);
      final payload = removeTrailingDrawerKick(stripTrailingCut(bytes));
      final feed = feedLines.clamp(0, 40);
      final hasCutter = await sunmiHasAutoCutter();

      // Máy KHÔNG dao (V2s): nhồi hàng trắng vào CÙNG GS v 0. LF / lineWrap
      // gửi rời (và cả LF nối sau raster) bị firmware nuốt ⇒ số dòng không đổi.
      final toSend = (!hasCutter && feed > 0)
          ? _escFeedBytes(payload, feed)
          : payload;
      final result = await SunmiPrinter.printEscPos(toSend);
      debugPrint('Sunmi printEscPos result: $result');
      if (!sunmiEscPosResultOk(result)) {
        debugPrint('Sunmi printEscPos rejected: $result');
        return false;
      }
      accepted = true;

      // Máy có dao: đẩy giấy + cắt (feed rời chạy ổn trên dòng máy có dao).
      // Máy không dao: feed đã nằm trong payload ở trên, không gọi lại.
      if (hasCutter) {
        await finishSunmiSlip(feedLines: feed);
      }
      // Mở két bằng API Sunmi nếu payload có ESC p (đã gỡ khỏi payload ở trên).
      if (openDrawer) {
        try {
          await SunmiDrawer.openDrawer();
        } catch (e) {
          debugPrint('SunmiDrawer after ESC print: $e');
        }
      }
      return verifySunmiAfterPrint();
    } catch (e) {
      debugPrint('Sunmi print failed (accepted=$accepted): $e');
      return accepted;
    }
  }

  /// Mã trạng thái lần in iMin gần nhất (-1 = chưa rõ) — để báo «hết giấy / mở nắp».
  static int lastIminStatus = -1;

  /// Máy in tích hợp iMin: gửi nguyên ESC/POS (cắt GS V máy tự xử lý; máy 58mm không dao bỏ qua).
  /// ESC p cuối payload → gỡ ra, mở két bằng API iMin (SDK 1.0 mở két qua GPIO, không qua ESC p).
  static Future<bool> _sendImin(List<int> bytes) async {
    if (!await isIminDevice()) {
      debugPrint('iMin print skipped: not an iMin device');
      return false;
    }
    final openDrawer = hasTrailingDrawerKick(bytes);
    final payload = openDrawer ? removeTrailingDrawerKick(bytes) : bytes;
    final r = await PosIminPrinter.printBytes(payload, openDrawer: openDrawer);
    lastIminStatus = r.status;
    if (!r.ok) {
      debugPrint('iMin print failed: status=${r.status} '
          '${PosIminPrinter.statusMessage(r.status) ?? ''}');
    }
    return r.ok;
  }

  static Future<bool> _sendBluetooth(String? addr, List<int> bytes) async {
    final address = addr?.trim();
    if (address == null || address.isEmpty) return false;
    _btWriteTimedOut = false;
    var ok = await _sendBluetoothOnce(address, bytes);
    if (ok) return true;
    // Hết giờ khi đang ghi: phần đầu phiếu có thể đã ra giấy — gửi lại cả phiếu sẽ in trùng đầu phiếu.
    if (_btWriteTimedOut) return false;
    // Một lần reconnect — giảm mất bill do drop BT tạm thời.
    debugPrint('Bluetooth print retry after reconnect…');
    try {
      await PrintBluetoothThermal.disconnect;
    } catch (_) {}
    await Future<void>.delayed(const Duration(milliseconds: 400));
    return _sendBluetoothOnce(address, bytes);
  }

  static Future<bool> _sendBluetoothOnce(String address, List<int> bytes) async {
    var sentAny = false;
    try {
      final connected =
          await PrintBluetoothThermal.connect(macPrinterAddress: address)
              .timeout(_btConnectTimeout, onTimeout: () {
        debugPrint('Bluetooth connect timeout ${_btConnectTimeout.inSeconds}s');
        return false;
      });
      if (connected != true) return false;

      // Gửi theo chunk — ghi một cục lớn (ảnh GS v 0) dễ tràn buffer BT,
      // lần 2 thường in font/ký tự rác. Payload lớn → chunk nhỏ hơn + delay dài hơn.
      final large = bytes.length >= _btLargePayloadBytes;
      final chunk = large ? _btChunkSizeLarge : _btChunkSize;
      final delay = large ? _btChunkDelayLarge : _btChunkDelay;
      for (var i = 0; i < bytes.length; i += chunk) {
        final end = i + chunk < bytes.length ? i + chunk : bytes.length;
        final ok =
            await PrintBluetoothThermal.writeBytes(bytes.sublist(i, end))
                .timeout(_btWriteTimeout, onTimeout: () {
          debugPrint('Bluetooth write timeout ${_btWriteTimeout.inSeconds}s');
          _btWriteTimedOut = true;
          return false;
        });
        if (ok != true) {
          // Khối sau khối đầu lỗi: đầu phiếu đã ra giấy → không thử lại cả phiếu (in trùng).
          if (sentAny) _btWriteTimedOut = true;
          try {
            await PrintBluetoothThermal.disconnect;
          } catch (_) {}
          return false;
        }
        sentAny = true;
        if (end < bytes.length) {
          await Future<void>.delayed(delay);
        }
      }

      await Future<void>.delayed(_btSettleDelay);
      try {
        await PrintBluetoothThermal.disconnect;
      } catch (_) {}
      return true;
    } catch (e) {
      debugPrint('Bluetooth print failed: $e');
      if (sentAny) _btWriteTimedOut = true;
      try {
        await PrintBluetoothThermal.disconnect;
      } catch (_) {}
      return false;
    }
  }
}


/// Nghe kết nối máy in LAN: byte trả lời (trạng thái giấy) và việc máy đóng / đứt kết nối.
/// Máy in LAN không nhận kết nối này (đang phục vụ máy khác) và chưa nhận byte phiếu nào.
class _LanBusy implements Exception {
  const _LanBusy({this.refused = false});
  final bool refused;
}

class _LanReplyReader {
  _LanReplyReader(Socket socket) {
    _sub = socket.listen(
      (d) {
        _buf.addAll(d);
        _wake();
      },
      onError: (Object e) {
        _error = e;
        _wake();
      },
      onDone: () {
        _done = true;
        _wake();
      },
      cancelOnError: false,
    );
  }

  late final StreamSubscription<List<int>> _sub;
  final List<int> _buf = [];
  Object? _error;
  bool _done = false;
  Completer<void>? _waiter;

  bool get broken => _error != null || _done;

  /// Máy in cắt ngang (không phải tự đóng bình thường).
  bool get reset => _error != null;

  void _wake() {
    final w = _waiter;
    _waiter = null;
    if (w != null && !w.isCompleted) w.complete();
  }

  void clear() => _buf.clear();

  /// Byte mới nhất đã nhận (không chờ).
  int? get last => _buf.isEmpty ? null : _buf.last;

  /// Byte đầu tiên nhận được (sau [clear]); null khi hết giờ hoặc kết nối đứt.
  Future<int?> firstByte(Duration timeout) async {
    final end = DateTime.now().add(timeout);
    while (_buf.isEmpty && !broken) {
      final left = end.difference(DateTime.now());
      if (left <= Duration.zero) return null;
      final w = _waiter = Completer<void>();
      await w.future.timeout(left, onTimeout: () {});
    }
    return _buf.isEmpty ? null : _buf.first;
  }

  Future<void> cancel() => _sub.cancel();
}
