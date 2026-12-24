import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:zkteco_flutter_client/models/pos_end_of_day_report.dart';
import 'package:zkteco_flutter_client/utils/pos_end_of_day_print.dart';
import 'package:zkteco_flutter_client/utils/pos_end_of_day_shifts.dart';
import 'package:zkteco_flutter_client/utils/pos_thermal_bitmap.dart';
import 'package:zkteco_flutter_client/utils/pos_thermal_printer_service.dart';
import 'package:zkteco_flutter_client/utils/pos_thermal_printer_settings.dart';

/// Khách báo 24/12: phiếu «Tổng kết cuối ngày» trên bản Android 6 in chữ thành «���» (máy Sunmi nhận UTF-8 thô),
/// mỗi món chiếm 2 dòng, tên có nhiều khoảng trắng bị xé làm hai cột.
PosEndOfDayReport _report({int products = 3}) => PosEndOfDayReport(
      from: DateTime(2026, 12, 24),
      to: DateTime(2026, 12, 24, 23, 59),
      filterBy: 'soldByEmployee',
      storeName: 'Trà sữa Hương Quê',
      generatedAt: DateTime(2026, 12, 24, 22, 5),
      orderCount: 42,
      orderDiscount: 0,
      totalSales: 1965000,
      vat: 0,
      netSales: 1965000,
      refundTotal: 0,
      totalAfterRefund: 1965000,
      canceledCount: 1,
      canceledTotal: 30000,
      cashTotal: 1200000,
      debtTotal: 0,
      actualReceived: 1965000,
      lineDiscountTotal: 0,
      drawerCash: 1200000,
      fundInToday: 1965000,
      products: [
        for (var i = 0; i < products; i++)
          PosEndOfDayProduct.fromJson({
            'productName': const [
              'Trà sữa full topping L',
              'Trà sữa sốt    socola kem cheese trân châu đường đen size L',
              'Cà phê muối',
            ][i % 3],
            'qty': i == 0 ? 6 : 12.5,
            'revenue': i == 0 ? 200000 : 1765000,
          }),
      ],
    );

/// Hai ca trong ngày: ca 1 đã đóng (thiếu 5.000), ca 2 đang mở.
Map<String, dynamic> _shift(int i) => {
      'id': 's$i',
      'openedByName': i == 1 ? 'lan@shop.vn' : 'minh@shop.vn',
      'openedAt': DateTime(2026, 12, 24, i == 1 ? 7 : 14).toUtc().toIso8601String(),
      'closedAt': i == 1 ? DateTime(2026, 12, 24, 14).toUtc().toIso8601String() : null,
      'openingCash': 500000,
      'expectedCash': i == 1 ? 1200000 : 1000000,
      'countedCash': i == 1 ? 1195000 : null,
      'difference': i == 1 ? -5000 : null,
      'status': i == 1 ? 'Closed' : 'Open',
    };

Map<String, dynamic> _summary(String id) => {
      'shiftId': id,
      'openedBy': id == 's1' ? 'lan@shop.vn' : 'minh@shop.vn',
      'orderCount': id == 's1' ? 25 : 15,
      'revenue': id == 's1' ? 1165000 : 750000,
      'payable': id == 's1' ? 1165000 : 750000,
      'openingCash': 500000,
      'refundCash': id == 's1' ? 100000 : 0,
      'expectedCash': id == 's1' ? 1200000 : 1000000,
      'countedCash': id == 's1' ? 1195000 : null,
      'difference': id == 's1' ? -5000 : null,
      'payments': [
        {'paymentMethod': 'Tiền mặt', 'total': id == 's1' ? 800000 : 500000, 'count': 10},
        {'paymentMethod': 'VietQR', 'total': id == 's1' ? 365000 : 250000, 'count': 5},
      ],
    };

Future<List<Map<String, dynamic>>> _shifts({String? failId}) => loadPosEodShiftDetails(
      [_shift(1), _shift(2)],
      (id) async => id == failId
          ? {'isSuccess': false}
          : {'isSuccess': true, 'data': _summary(id)},
      displayName: (e) => e == 'lan@shop.vn' ? 'Nguyễn Thị Lan' : e,
    );

const _utf8Sunmi = PosThermalPrinterSettings(
  enabled: true,
  connectionType: PosThermalConnectionType.sunmi,
  printerBrand: PosThermalPrinterBrand.sunmi,
  textMode: PosThermalTextMode.utf8,
  paperSize: 'K58',
);

Future<List<int>> _bytes(PosThermalPrinterSettings s, {int products = 3}) =>
    PosThermalPrinterService.buildTextEscPosBytes(
      settings: s,
      header: 'Trà sữa Hương Quê',
      title: 'TỔNG KẾT CUỐI NGÀY',
      lines: buildPosEndOfDayThermalLines(_report(products: products),
          chars: s.paperWidthMm <= 58 ? 32 : 48),
      footer: 'In lúc 24/12/2026 22:05 · SBOX POS',
      tabular: true,
    );

/// (số ảnh GS v 0, tổng chiều cao, phần byte nằm ngoài ảnh)
(int, int, List<int>) _rasters(List<int> b) {
  var n = 0, h = 0, i = 0;
  final rest = <int>[];
  while (i < b.length) {
    if (i + 7 < b.length && b[i] == 0x1D && b[i + 1] == 0x76 && b[i + 2] == 0x30) {
      final bpr = b[i + 4] + (b[i + 5] << 8), rows = b[i + 6] + (b[i + 7] << 8);
      n++;
      h += rows;
      i += 8 + bpr * rows;
    } else {
      rest.add(b[i++]);
    }
  }
  return (n, h, rest);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    await initializeDateFormatting('vi_VN');
    final font = FontLoader('BeVietnamPro');
    for (final w in ['Regular', 'Bold']) {
      font.addFont(rootBundle.load('assets/fonts/BeVietnamPro-$w.ttf'));
    }
    await font.load();
  });

  test('Mỗi món một dòng, khoảng trắng thừa trong tên được gộp', () {
    final lines = buildPosEndOfDayThermalLines(_report());
    final rows = lines.where((l) => l.contains('\t')).toList();
    expect(rows, [
      'HÀNG BÁN\tSL\tTiền',
      'Trà sữa full topping L\t6\t200.000',
      'Trà sữa sốt socola kem cheese trân châu đường đen size L\t12,5\t1.765.000',
      'Cà phê muối\t12,5\t1.765.000',
    ]);
    expect(lines.any((l) => l.contains('  SL ')), isFalse);
  });

  test('Không in các dòng 0 của VAT, chiết khấu, ghi nợ, cọc', () {
    final text = buildPosEndOfDayThermalLines(_report()).join('\n');
    for (final s in ['VAT', 'Chiết khấu đơn', 'Ghi nợ', 'CỌC', 'Mất cọc', 'Đang giữ']) {
      expect(text.contains(s), isFalse, reason: s);
    }
    for (final s in ['Số đơn', 'Doanh thu', 'DT ròng', 'Hủy đơn', 'Tiền mặt HĐ', 'QUỸ VÀO HÔM NAY']) {
      expect(text.contains(s), isTrue, reason: s);
    }
  });

  test('Quản lý: sau phần tổng có khối tổng các ca và chi tiết từng ca', () async {
    final lines = buildPosEndOfDayThermalLines(_report(), shifts: await _shifts())
        .map((l) => l.replaceAll(RegExp(r' +'), ' ').trim())
        .toList();
    final i = lines.indexOf('>> TỔNG 2 CA');
    expect(i, greaterThan(lines.indexWhere((l) => l.startsWith('QUỸ VÀO HÔM NAY'))));
    expect(lines.sublist(i, lines.indexWhere((l) => l.startsWith('HÀNG BÁN'))), [
      '>> TỔNG 2 CA',
      'Số đơn 40',
      'DT ròng 1.915.000',
      'Đơn bán ngoài ca 2',
      'THIẾU 5.000',
      startsWith('---'),
      '>> CA 1 · Nguyễn Thị Lan',
      '24/12 07:00 – 14:00',
      'Số đơn 25',
      'DT ròng 1.165.000',
      'Tiền mặt 800.000',
      'VietQR 365.000',
      'Tiền đầu ca 500.000',
      'Hoàn tiền trả hàng -100.000',
      'Két phải có 1.200.000',
      'Két đếm được 1.195.000',
      'THIẾU 5.000',
      startsWith('---'),
      '>> CA 2 · minh',
      '24/12 14:00 – đang mở',
      'Số đơn 15',
      'DT ròng 750.000',
      'Tiền mặt 500.000',
      'VietQR 250.000',
      'Tiền đầu ca 500.000',
      'Két phải có 1.000.000',
      startsWith('---'),
    ]);
  });

  test('Phần tổng tách riêng thừa / thiếu; chi nhánh chỉ ghi khi các ca khác chi nhánh', () async {
    final d = await _shifts();
    d[1] = {...d[1], 'difference': 80000, 'countedCash': 1080000, 'branchName': 'CN 2'};
    List<String> rows() => buildPosEodShiftRows(_report(), d).map((e) => '${e.left} ${e.right}'.trim()).toList();
    expect(rows().sublist(0, 6), [
      '>> TỔNG 2 CA', 'Số đơn 40', 'DT ròng 1.915.000', 'Đơn bán ngoài ca 2', 'THIẾU 5.000', 'THỪA 80.000',
    ]);
    d[0] = {...d[0], 'branchName': 'CN 1'};
    expect(rows(), containsAll(['Chi nhánh: CN 1', 'Chi nhánh: CN 2']));
    d[1] = {...d[1], 'branchName': 'CN 1'};
    expect(rows().any((l) => l.startsWith('Chi nhánh')), isFalse);
  });

  test('Một ca tải lỗi: vẫn in số đếm két, ghi rõ và không cộng tổng thiếu', () async {
    final text = buildPosEndOfDayThermalLines(_report(), shifts: await _shifts(failId: 's1')).join('\n');
    expect(text, contains('(chưa tải được đơn hàng của ca)'));
    expect(text, contains('Két đếm được'));
    expect(text, isNot(contains('Đơn bán ngoài ca')));
    expect(RegExp('DT ròng').allMatches(text).length, 2); // phần tổng + ca 2
  });

  test('Không có ca (thu ngân / tắt chi tiết ca): phiếu như cũ', () {
    expect(buildPosEndOfDayThermalLines(_report()).any((l) => l.contains(' CA')), isFalse);
  });

  test('PDF A4 nhiều món + ca không bị cắt và có phông tiếng Việt', () async {
    final b = await buildPosEndOfDayPdfBytes(_report(products: 200),
        format: PosEndOfDayPrintFormat.a4, shifts: await _shifts());
    final s = latin1.decode(b);
    expect(RegExp(r'/Type\s*/Page\b').allMatches(s).length, greaterThan(2));
    expect(s, contains('BeVietnamPro'));
    final dir = Platform.environment['EOD_PNG_DIR'];
    if (dir != null) File('$dir/a4.pdf').writeAsBytesSync(b);
  });

  for (final (name, s) in [
    ('Sunmi', _utf8Sunmi),
    ('Xprinter chọn utf8', _utf8Sunmi.copyWith(
        connectionType: PosThermalConnectionType.lan,
        printerBrand: PosThermalPrinterBrand.xprinter,
        paperSize: 'K80')),
  ]) {
    testWidgets('$name: phiếu ra ảnh, không gửi chữ UTF-8 thô', (tester) async {
      final (n, h, rest) = (await tester.runAsync(() async => _rasters(await _bytes(s))))!;
      expect(n, 1);
      expect(h, greaterThan(200));
      expect(rest.where((b) => b >= 0x80), isEmpty);
      expect(rest.length, lessThan(40), reason: '$rest');
    });
  }

  testWidgets('Chế độ chữ không dấu người dùng tự chọn vẫn in chữ, mỗi món vừa khổ', (tester) async {
    final b = (await tester.runAsync(() => _bytes(_utf8Sunmi.copyWith(
          printerBrand: PosThermalPrinterBrand.xprinter,
          textMode: PosThermalTextMode.ascii,
        ))))!;
    final out = latin1.decode(_rasters(b).$3).split('\n');
    final row = out.firstWhere((l) => l.startsWith('Tra sua full'));
    expect(row.length, 32, reason: row);
    expect(row, endsWith('200.000'));
    final i = out.indexOf(row);
    // Tên dài: số ở dòng đầu, phần tên còn lại xuống dòng dưới, không dòng nào tràn khổ.
    expect(out[i + 1], ' topping L');
    expect(out[i + 2], endsWith('1.765.000'));
    expect(out.sublist(i, i + 6).where((l) => l.length > 32), isEmpty, reason: out.join('\n'));
  });

  testWidgets('Phiếu 400 món cắt nhiều ảnh, không mất đuôi', (tester) async {
    final (n, h, _) = (await tester.runAsync(
        () async => _rasters(await _bytes(_utf8Sunmi, products: 400))))!;
    expect(n, greaterThan(6));
    // 400 món, trong đó 1/3 tên dài xuống 2–3 dòng: một ảnh cũ bị chặn ở 8000 điểm.
    expect(h, greaterThan(400 * 26));
  });

  testWidgets('Chỉ đậm dòng tổng IN HOA, không đậm mã hóa đơn; ảnh nối giữ khoảng cách dòng', (tester) async {
    await tester.runAsync(() async {
      final lines = await PosThermalPrinterService.buildTextImageLines(
        settings: _utf8Sunmi,
        lines: const ['TIỀN MẶT KÉT    1.200.000', 'HD181220260007    nháp 18/12'],
        tabular: true,
      );
      expect(lines.map((l) => l.bold), [true, false]);
      // 60 món (1 ảnh) và 120 món (2 ảnh): mỗi món cao như nhau, không mất khoảng cách ở chỗ nối.
      Future<int> h(int n) async => _rasters(await PosThermalPrinterService.buildTextEscPosBytes(
            settings: _utf8Sunmi,
            lines: [for (var i = 0; i < n; i++) PosThermalPrinterService.productRow('Cà phê', '1', '10.000')],
            tabular: true,
          )).$2;
      final one = await h(60), two = await h(120);
      expect((two - 2 * one).abs(), lessThan(14), reason: '$one $two');
      expect(two, greaterThanOrEqualTo(2 * one));
    });
  });

  testWidgets('Ảnh phiếu để xem mắt (EOD_PNG_DIR)', (tester) async {
    final dir = Platform.environment['EOD_PNG_DIR'];
    if (dir == null) return;
    await tester.runAsync(() async {
      final shifts = await _shifts();
      for (final paper in ['K58', 'K80']) {
        final s = _utf8Sunmi.copyWith(paperSize: paper);
        final lines = await PosThermalPrinterService.buildTextImageLines(
          settings: s,
          header: 'Trà sữa Hương Quê',
          title: 'TỔNG KẾT CUỐI NGÀY',
          lines: buildPosEndOfDayThermalLines(_report(products: 9),
              chars: s.paperWidthMm <= 58 ? 32 : 48, shifts: shifts),
          footer: 'In lúc 24/12/2026 22:05 · SBOX POS',
          tabular: true,
        );
        final png = await PosThermalBitmapEncoder.receiptToPng(lines,
            paperDots: PosThermalBitmapEncoder.paperDots(s.paperWidthMm));
        File('$dir/zkteco_flutter_client_$paper.png').writeAsBytesSync(png!);
      }
    });
  });
}
