import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:zkteco_flutter_client/utils/pos_print_trace.dart';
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

  /// Máy in ESC/POS giả trả lời DLE EOT 4 bằng 0x12 (còn giấy). [answers] = số lần trả lời;
  /// [dropAfterBytes] > 0 ⇒ đọc đủ chừng đó byte rồi cắt kết nối (máy đứt giữa phiếu).
  /// [late] = lần trả lời đầu tới muộn chừng này (Wi-Fi vừa thức, máy in đang bận).
  Future<ServerSocket> statusPrinter(
      {int answers = 1 << 30, int dropAfterBytes = 0, Duration late = Duration.zero}) async {
    final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    final held = <Socket>[];
    server.listen((c) {
      held.add(c);
      var seen = <int>[];
      var answered = 0;
      var total = 0;
      c.listen((d) {
        total += d.length;
        // Máy bận thì cả phiếu lẫn câu hỏi sau phiếu tới trong một lần đọc: đứt giữa phiếu là không trả lời gì nữa.
        if (dropAfterBytes > 0 && total >= dropAfterBytes) {
          c.destroy();
          return;
        }
        seen.addAll(d);
        for (var i = 0; i + 2 < seen.length; i++) {
          if (seen[i] == 0x10 && seen[i + 1] == 0x04 && seen[i + 2] == 0x04) {
            if (answered < answers) {
              answered++;
              if (answered == 1 && late > Duration.zero) {
                Timer(late, () => c.add(const [0x12]));
              } else {
                c.add(const [0x12]);
              }
            }
            seen = seen.sublist(i + 3);
            i = -1;
          }
        }
        if (seen.length > 4) seen = seen.sublist(seen.length - 2);
      }, onError: (_) {});
    });
    addTearDown(() async {
      for (final c in held) {
        c.destroy();
      }
      await server.close();
    });
    return server;
  }

  test('LAN máy có trạng thái đọc hết phiếu, trả lời lần 2 → printed', () async {
    final server = await statusPrinter();
    final bytes = Uint8List(40 * 1024)
      ..[0] = 0x1B
      ..[1] = 0x40;
    expect(await sendLan(server.port, bytes), PosPrintSendResult.printed);
  });

  test('LAN máy trả lời lúc đầu rồi im (kẹt giữa phiếu) → có thể đã in', () async {
    final saved = PosPrinterTransport.lanDrainTimeout;
    PosPrinterTransport.lanDrainTimeout = const Duration(milliseconds: 300);
    addTearDown(() => PosPrinterTransport.lanDrainTimeout = saved);
    final server = await statusPrinter(answers: 1);
    expect(await sendLan(server.port, const [0x1B, 0x40, 0x41, 0x0A]), PosPrintSendResult.maybePrinted);
  });

  test('LAN máy trả lời muộn vẫn là máy biết báo trạng thái: kẹt giữa phiếu → có thể đã in', () async {
    final saved = PosPrinterTransport.lanDrainTimeout;
    PosPrinterTransport.lanDrainTimeout = const Duration(milliseconds: 300);
    addTearDown(() => PosPrinterTransport.lanDrainTimeout = saved);
    const late = Duration(milliseconds: 700);
    const slip = [0x1B, 0x40, 0x41, 0x0A];
    final stuck = await statusPrinter(answers: 1, late: late);
    expect(await sendLan(stuck.port, slip), PosPrintSendResult.maybePrinted);
    final fine = await statusPrinter(late: late);
    expect(await sendLan(fine.port, slip), PosPrintSendResult.printed);
  });

  test('LAN máy cắt kết nối giữa phiếu → có thể đã in, không phải đã in', () async {
    final server = await statusPrinter(dropAfterBytes: 600);
    final bytes = Uint8List(40 * 1024)
      ..[0] = 0x1B
      ..[1] = 0x40;
    expect(await sendLan(server.port, bytes), PosPrintSendResult.maybePrinted);
  });

  /// Máy in LAN chỉ nhận một kết nối: [cut] kết nối đầu bị nhận rồi cắt ngay (máy khác đang in), sau đó phục vụ bình
  /// thường. Trả về số phiếu (byte ngoài lệnh hỏi trạng thái) máy in thật sự nhận được.
  Future<({ServerSocket server, List<List<int>> slips, int Function() connections})> busyPrinter(int cut) async {
    final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    final held = <Socket>[];
    final slips = <List<int>>[];
    var n = 0;
    server.listen((c) {
      if (n++ < cut) {
        c.destroy();
        return;
      }
      held.add(c);
      final got = <int>[];
      slips.add(got);
      c.listen((d) {
        got.addAll(d);
        for (var i = 0; i + 2 < d.length; i++) {
          if (d[i] == 0x10 && d[i + 1] == 0x04 && d[i + 2] == 0x04) c.add(const [0x12]);
        }
      }, onError: (_) {});
    });
    addTearDown(() async {
      for (final c in held) {
        c.destroy();
      }
      await server.close();
    });
    return (server: server, slips: slips, connections: () => n);
  }

  test('LAN máy in đang phục vụ máy khác (cắt kết nối ngay) → chờ rồi nối lại, ra đúng một phiếu', () async {
    final p = await busyPrinter(3);
    expect(await sendLan(p.server.port, const [0x1B, 0x40, 0x41, 0x42, 0x0A]), PosPrintSendResult.printed);
    expect(p.connections(), 4);
    final bodies = p.slips.where((s) => s.contains(0x42)).toList();
    expect(bodies.length, 1, reason: 'không được ra hai phiếu');
  });

  test('LAN máy tem đang bận → tem không bị nuốt: nối lại rồi mới gửi, đúng một tem', () async {
    final p = await busyPrinter(2);
    final tem = 'SIZE 50 mm,30 mm\r\nCLS\r\nPRINT 1,1\r\n'.codeUnits;
    expect(await sendLan(p.server.port, tem), PosPrintSendResult.printed);
    expect(p.connections(), 3);
    expect(p.slips.single, tem);
  });

  test('LAN máy in bận mãi → chưa gửi (được in ở máy khác), nêu rõ đang bận', () async {
    final saved = PosPrinterTransport.lanBusyWait;
    PosPrinterTransport.lanBusyWait = const Duration(milliseconds: 700);
    addTearDown(() => PosPrinterTransport.lanBusyWait = saved);
    final p = await busyPrinter(1 << 30);
    final trace = PosPrintTrace();
    expect(await trace.run(() => sendLan(p.server.port, const [0x1B, 0x40, 0x41, 0x0A])), PosPrintSendResult.notSent);
    expect(p.connections(), greaterThan(1));
    expect(trace.mayHavePaper, isFalse);
    expect(trace.failure(onSunmi: false).code, 'PRINT_FAILED');
    expect(trace.failure(onSunmi: false).message, contains('đang bận'));
    expect(PosPrinterTransport.isLanMarkedDown('127.0.0.1', p.server.port), isFalse, reason: 'bận không phải mất kết nối');
  });

  test('Trạm in: đứt giữa phiếu báo «có thể đã in», không phải «chưa in»', () async {
    final server = await statusPrinter(dropAfterBytes: 600);
    final trace = PosPrintTrace();
    final bytes = Uint8List(40 * 1024)
      ..[0] = 0x1B
      ..[1] = 0x40;
    expect((await trace.run(() => sendLan(server.port, bytes))).ok, isFalse);
    expect(trace.failure(onSunmi: false).code, 'PRINT_TIMEOUT');
    expect(trace.failure(onSunmi: false).message, contains('CÓ THỂ ĐÃ IN'));
    // Bản đầu đã ra giấy, bản sau hỏng: cũng là có thể đã in.
    expect((PosPrintTrace()..printed = 1).failure(onSunmi: false).code, 'PRINT_TIMEOUT');
    expect(PosPrintTrace().failure(onSunmi: true).message, 'Không in được trên Sunmi');
  });

  test('LAN bị từ chối / cắt kết nối là máy in bận; hết giờ, không có đường tới là mất kết nối', () {
    SocketException e(int code) => SocketException('x', osError: OSError('', code));
    for (final code in [111, 104, 61, 54, 10061, 10054, 1225]) {
      expect(PosPrinterTransport.lanConnectionRefused(e(code)), isTrue, reason: '$code');
    }
    for (final code in [110, 113, 101, 10060, 10065, 121]) {
      expect(PosPrinterTransport.lanConnectionRefused(e(code)), isFalse, reason: '$code');
    }
    expect(PosPrinterTransport.lanConnectionRefused(const SocketException('hết giờ')), isFalse);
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
      'NO_PRINTER_DETECTED',
    ]) {
      expect(PosPrinterTransport.sunmiPostPrintStatusFailed(s), isTrue, reason: s);
    }
    for (final s in [null, '', 'null', 'READY', 'UNKNOWN', 'COMM', 'OFFLINE', 'PrinterStatus.UNKNOWN', 'WARN_THERMAL_PAPER', 'ABNORMAL_COMMUNICATION', 'PAPER_CUTTER_RECOVERED']) {
      expect(PosPrinterTransport.sunmiPostPrintStatusFailed(s), isFalse, reason: '$s');
    }
  });

  test('Sunmi: mã trạng thái đổi sang tiếng Việt cho thu ngân, cả tên enum 4.x lẫn chuỗi 2.x', () {
    const want = {
      'ERR_PAPER_OUT': 'hết giấy',
      'OUT_OF_PAPER': 'hết giấy',
      'ERR_PAPER_JAM': 'kẹt giấy',
      'ERR_COVER': 'nắp máy đang mở',
      'ERR_COVER_INCOMPLETE': 'nắp máy đang mở',
      'OPEN_THE_LID': 'nắp máy đang mở',
      'ERR_PRINTER_HOT': 'đầu in quá nóng',
      'OVERHEATED': 'đầu in quá nóng',
      'ERR_CUTTER': 'lỗi dao cắt',
      'NO_PRINTER_DETECTED': 'không thấy máy in',
      '': 'không rõ trạng thái',
    };
    want.forEach((k, v) => expect(PosPrinterTransport.sunmiStatusLabel(k), v, reason: k));
  });
}
