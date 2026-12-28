import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';

import 'pos_thermal_printer_settings.dart';

/// Máy in LAN (cổng raw 9100 — Zywell / Xprinter / HPRT / ESC/POS).
class PosLanPrinterHit {
  const PosLanPrinterHit({
    required this.host,
    required this.port,
    this.brand = PosThermalPrinterBrand.generic,
    this.model,
    this.escPos = true,
  });

  final String host;
  final int port;
  final PosThermalPrinterBrand brand;
  final String? model;

  /// Máy in hóa đơn (ESC/POS) trả lời lệnh hỏi trạng thái; máy in tem (TSPL / ZPL) im lặng.
  /// false = nhiều khả năng là máy in tem, không ghi «ESC/POS» để khỏi chọn nhầm.
  final bool escPos;

  String get title {
    final m = (model ?? '').trim();
    if (m.isNotEmpty) return '$m · $host:$port';
    if (brand != PosThermalPrinterBrand.generic) {
      return '${brand.label} · $host:$port';
    }
    return 'Máy in LAN · $host:$port';
  }
}

/// Quét subnet Wi‑Fi/Ethernet nội bộ, mở TCP 9100 (và 9101).
class PosLanPrinterScan {
  PosLanPrinterScan._();

  static const ports = [9100, 9101];
  // Trước 280ms: iPhone (Wi‑Fi tiết kiệm pin, chưa có ARP máy in) thường >280ms mới nối được
  // → quét bỏ sót máy tem 192.168.1.55 trong khi In thử (chờ 1,5s) vẫn in được.
  static const _connectTimeout = Duration(milliseconds: 1000);
  static const _identifyTimeout = Duration(milliseconds: 350);
  static const _parallel = 48;

  /// Giao diện không phải Wi‑Fi / LAN: di động (iPhone pdp_ip0 hay mang IP 10.x), VPN, chia sẻ mạng.
  /// Quét các dải đó chỉ tốn thời gian — máy in không nằm ở đó.
  static final _skipIface = RegExp(r'^(pdp_ip|rmnet|ccmni|utun|ipsec|tun|ppp|clat|v4-)', caseSensitive: false);

  /// DLE EOT 1 (máy hóa đơn nào cũng trả 1 byte trạng thái) rồi GS I n (nhiều máy Zywell/Xprinter/HPRT
  /// trả model). Máy tem bỏ qua cả hai.
  static final _idCmd = Uint8List.fromList(const [0x10, 0x04, 0x01, 0x1D, 0x49, 0x01]);

  /// Byte trạng thái DLE EOT: bit 1 và 4 luôn bật, bit 0 và 7 luôn tắt.
  static bool isEscPosStatus(int b) => (b & 0x93) == 0x12;

  static Future<List<InternetAddress>> localIpv4s() async {
    if (kIsWeb) return const [];
    try {
      final ifaces = await NetworkInterface.list(
        type: InternetAddressType.IPv4,
        includeLoopback: false,
        includeLinkLocal: false,
      );
      final out = <InternetAddress>[];
      for (final iface in ifaces) {
        if (_skipIface.hasMatch(iface.name)) continue;
        for (final a in iface.addresses) {
          if (_isPrivateLan(a)) out.add(a);
        }
      }
      return out;
    } catch (e) {
      debugPrint('PosLanPrinterScan.localIpv4s: $e');
      return const [];
    }
  }

  static bool _isPrivateLan(InternetAddress a) {
    if (a.type != InternetAddressType.IPv4) return false;
    final p = a.rawAddress;
    if (p.length != 4) return false;
    if (p[0] == 10) return true;
    if (p[0] == 192 && p[1] == 168) return true;
    if (p[0] == 172 && p[1] >= 16 && p[1] <= 31) return true;
    return false;
  }

  /// Dải sẽ quét, vd «192.168.1.1–254» — hiện cho người dùng biết điện thoại đang ở mạng nào.
  static String rangesLabel(List<InternetAddress> locals) => {
        for (final a in locals)
          if (a.rawAddress.length == 4)
            '${a.rawAddress[0]}.${a.rawAddress[1]}.${a.rawAddress[2]}.1–254',
      }.join(', ');

  /// [onProgress]: done/total + hit vừa thấy (nếu có).
  static Future<List<PosLanPrinterHit>> scan({
    void Function(int done, int total, PosLanPrinterHit? hit)? onProgress,
    bool Function()? isCancelled,
  }) async {
    if (kIsWeb) return const [];
    final locals = await localIpv4s();
    if (locals.isEmpty) return const [];

    final skip = {for (final a in locals) a.address};
    final hosts = <String>{};
    for (final a in locals) {
      final p = a.rawAddress;
      if (p.length != 4) continue;
      final prefix = '${p[0]}.${p[1]}.${p[2]}';
      for (var i = 1; i <= 254; i++) {
        final h = '$prefix.$i';
        if (!skip.contains(h)) hosts.add(h);
      }
    }
    final list = hosts.toList()..sort();
    final total = list.length;
    var done = 0;
    final hits = <PosLanPrinterHit>[];
    final seen = <String>{};

    // Thử 9100 và 9101 cùng lúc (trước lần lượt → mỗi IP chờ gấp đôi); ưu tiên 9100.
    Future<PosLanPrinterHit?> probe(String host) async {
      if (isCancelled?.call() == true) return null;
      final found = await Future.wait(ports.map((port) => _probeHost(host, port)));
      return found.firstWhere((h) => h != null, orElse: () => null);
    }

    var i = 0;
    while (i < list.length) {
      if (isCancelled?.call() == true) break;
      final chunk = list.skip(i).take(_parallel).toList();
      i += chunk.length;
      final found = await Future.wait(chunk.map(probe));
      for (final hit in found) {
        done++;
        if (hit != null && seen.add('${hit.host}:${hit.port}')) {
          hits.add(hit);
          onProgress?.call(done, total, hit);
        } else {
          onProgress?.call(done, total, null);
        }
      }
    }

    hits.sort((a, b) {
      final ba = a.brand == PosThermalPrinterBrand.generic ? 1 : 0;
      final bb = b.brand == PosThermalPrinterBrand.generic ? 1 : 0;
      if (ba != bb) return ba.compareTo(bb);
      return a.host.compareTo(b.host);
    });
    return hits;
  }

  @visibleForTesting
  static Future<PosLanPrinterHit?> probeHost(String host, int port) => _probeHost(host, port);

  static Future<PosLanPrinterHit?> _probeHost(String host, int port) async {
    Socket? socket;
    try {
      socket = await Socket.connect(host, port, timeout: _connectTimeout);
      socket.setOption(SocketOption.tcpNoDelay, true);
      final (model, escPos) = await _readId(socket);
      final brand = _guessBrand(model);
      return PosLanPrinterHit(
        host: host,
        port: port,
        brand: brand,
        model: model,
        escPos: escPos,
      );
    } catch (_) {
      return null;
    } finally {
      try {
        // close() có thể chờ máy in đóng chiều kia mãi — quét IP không được đứng.
        await socket?.close().timeout(const Duration(seconds: 1));
      } catch (_) {}
      socket?.destroy();
    }
  }

  /// (tên máy hoặc null, có trả lời kiểu ESC/POS không).
  static Future<(String?, bool)> _readId(Socket socket) async {
    try {
      socket.add(_idCmd);
      await socket.flush();
    } catch (_) {
      return (null, false);
    }
    final buf = BytesBuilder(copy: false);
    try {
      await for (final chunk in socket.timeout(
        _identifyTimeout,
        onTimeout: (sink) => sink.close(),
      )) {
        buf.add(chunk);
        if (buf.length >= 48) break;
      }
    } catch (_) {}
    final raw = buf.takeBytes();
    if (raw.isEmpty) return (null, false);
    final s = String.fromCharCodes(raw.where((b) => b >= 32 && b < 127))
        .trim();
    // Máy không hiểu GS I trả 1–2 byte rác (vd «c») — không phải tên model.
    return (s.length < 3 ? null : s, raw.any(isEscPosStatus) || s.length >= 3);
  }

  static PosThermalPrinterBrand _guessBrand(String? model) {
    final t = (model ?? '').toLowerCase();
    if (t.contains('xprinter') ||
        t.contains('xp-') ||
        t.contains('xp80') ||
        t.contains('xp58')) {
      return PosThermalPrinterBrand.xprinter;
    }
    if (t.contains('zywell') || t.contains('zp-') || t.contains('zw-')) {
      return PosThermalPrinterBrand.zywell;
    }
    if (t.contains('hprt') || t.contains('tp80') || t.contains('pos80')) {
      return PosThermalPrinterBrand.hprt;
    }
    if (t.contains('tm-u') || t.contains('tmu2') || t.contains('impact')) {
      return PosThermalPrinterBrand.impact;
    }
    if (t.contains('epson') || t.contains('tm-')) {
      return PosThermalPrinterBrand.epson;
    }
    if (t.contains('rongta') || t.contains('rp80')) {
      return PosThermalPrinterBrand.rp80;
    }
    return PosThermalPrinterBrand.generic;
  }
}
