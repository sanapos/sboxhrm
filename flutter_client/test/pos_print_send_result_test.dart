import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:zkteco_flutter_client/utils/pos_printer_transport.dart';
import 'package:zkteco_flutter_client/utils/pos_thermal_printer_settings.dart';

/// Lỗi in TRƯỚC khi gửi byte (được chuyển máy / đẩy cloud) khác lỗi SAU khi đã gửi một phần
/// («có thể đã in» — không tự in lại chỗ khác, bếp nhận 2 phiếu).
void main() {
  Future<PosPrintSendResult> sendLan(int port, List<int> bytes) =>
      PosPrinterTransport.sendWithResult(
        connectionType: PosThermalConnectionType.lan,
        lanHost: '127.0.0.1',
        lanPort: port,
        bytes: bytes,
      ).timeout(const Duration(seconds: 20));

  test('LAN không kết nối được → chưa gửi (notSent)', () async {
    final s = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    final port = s.port;
    await s.close();
    expect(await sendLan(port, const [0x1B, 0x40, 0x41, 0x0A]), PosPrintSendResult.notSent);
  });

  test('LAN gửi xong → printed', () async {
    final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    final held = <Socket>[];
    server.listen((c) {
      held.add(c);
      c.listen((_) {}, onError: (_) {});
    });
    addTearDown(() async {
      for (final c in held) {
        c.destroy();
      }
      await server.close();
    });
    expect(await sendLan(server.port, const [0x1B, 0x40, 0x41, 0x0A]), PosPrintSendResult.printed);
  });

  test('LAN đã đẩy dữ liệu nhưng máy in không đọc (flush hết giờ) → có thể đã in', () async {
    final saved = PosPrinterTransport.lanSendTimeout;
    PosPrinterTransport.lanSendTimeout = const Duration(milliseconds: 300);
    final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    final held = <Socket>[];
    // Nhận kết nối nhưng không đọc: bộ đệm đầy, flush không xong.
    server.listen((c) {
      held.add(c);
      c.listen((_) {}, onError: (_) {}).pause();
    });
    addTearDown(() async {
      PosPrinterTransport.lanSendTimeout = saved;
      for (final c in held) {
        c.destroy();
      }
      await server.close();
    });
    // Mở đầu ESC/POS + 64 MB — vượt xa bộ đệm socket loopback.
    final big = Uint8List(64 * 1024 * 1024)
      ..[0] = 0x1B
      ..[1] = 0x40;
    expect(await sendLan(server.port, big), PosPrintSendResult.maybePrinted);
    expect(PosPrintSendResult.maybePrinted.ok, isFalse);
  });

  test('Sunmi sau khi in: chỉ trạng thái lỗi rõ ràng mới tính là chưa in', () {
    for (final s in [
      'ERR_PAPER_OUT',
      'PrinterStatus.ERR_COVER',
      'ERR_COVER_INCOMPLETE',
      'ERR_PRINTER_HOT',
      'ERR_MOTOR_HOT',
      'ERR_CUTTER',
      'ERR_PAPER_JAM',
      'OUT_OF_PAPER',
      'cover_open',
      'overheat',
      'OVERHEATED',
      'PAPER_CUTTER_ABNORMAL',
    ]) {
      expect(PosPrinterTransport.sunmiPostPrintStatusFailed(s), isTrue, reason: s);
    }
    for (final s in [null, '', 'null', 'READY', 'UNKNOWN', 'COMM', 'OFFLINE', 'PrinterStatus.UNKNOWN', 'WARN_THERMAL_PAPER', 'ABNORMAL_COMMUNICATION', 'PAPER_CUTTER_RECOVERED']) {
      expect(PosPrinterTransport.sunmiPostPrintStatusFailed(s), isFalse, reason: '$s');
    }
  });
}
