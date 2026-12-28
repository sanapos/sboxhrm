import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:zkteco_flutter_client/utils/pos_lan_printer_scan.dart';

/// Quét máy in LAN: máy hóa đơn trả lời lệnh hỏi trạng thái, máy tem im lặng → không ghi nhầm «ESC/POS».
void main() {
  Future<PosLanPrinterHit?> probe(List<int> Function(List<int> got) reply) async {
    final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((s) => s.listen((d) {
          final r = reply(d);
          if (r.isNotEmpty) s.add(r);
        }, onError: (_) {}));
    try {
      return await PosLanPrinterScan.probeHost('127.0.0.1', server.port);
    } finally {
      await server.close();
    }
  }

  test('Máy hóa đơn chỉ trả trạng thái (XP-80C): ESC/POS, không có tên', () async {
    final h = await probe((_) => [0x16]);
    expect(h!.escPos, isTrue);
    expect(h.model, isNull);
  });

  test('Máy hóa đơn trả cả tên model', () async {
    final h = await probe((_) => [0x12, ...'_XP-80C'.codeUnits, 0]);
    expect(h!.escPos, isTrue);
    expect(h.model, contains('XP-80C'));
  });

  test('Máy tem im lặng hoặc trả byte không phải trạng thái: không ghi ESC/POS', () async {
    expect((await probe((_) => const []))!.escPos, isFalse);
    expect((await probe((_) => [0x00]))!.escPos, isFalse);
  });

  test('Không mở được cổng: không phải máy in', () async {
    final s = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    final port = s.port;
    await s.close();
    expect(await PosLanPrinterScan.probeHost('127.0.0.1', port), isNull);
  });
}
