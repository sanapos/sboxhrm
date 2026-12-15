import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:zkteco_flutter_client/models/pos_end_of_day_report.dart';
import 'package:zkteco_flutter_client/utils/pos_end_of_day_print.dart';

/// Số liệu phiếu in thử QA 15/12 (005252_012.png): tiền mặt HĐ 195.000 + khách trả nợ 70.000 − hoàn 48.077
/// = tiền mặt thu trong kỳ 216.923. Trước đây phiếu thiếu 2 dòng thu nợ / hoàn trả.
PosEndOfDayReport _report({double debt = 70000, double refund = 48077}) => PosEndOfDayReport(
      from: DateTime(2026, 12, 15),
      to: DateTime(2026, 12, 15, 23, 59),
      filterBy: 'soldByEmployee',
      storeName: 'QA Retail',
      generatedAt: DateTime(2026, 12, 15, 0, 51),
      orderCount: 4,
      orderDiscount: 5000,
      totalSales: 211923,
      vat: 0,
      netSales: 206923,
      refundTotal: 48077,
      totalAfterRefund: 206923,
      canceledCount: 1,
      canceledTotal: 30000,
      cashTotal: 195000,
      debtTotal: 60000,
      actualReceived: 195000,
      lineDiscountTotal: 0,
      debtCollected: debt,
      debtCollectedCash: debt,
      refundPaid: refund,
      refundPaidCash: refund,
      drawerCash: 195000 + debt - refund,
      fundInToday: 195000 + debt - refund,
    );

double _amount(String s) {
  final neg = s.trim().startsWith('-');
  final v = double.parse(s.replaceAll(RegExp(r'[^0-9]'), ''));
  return neg ? -v : v;
}

void main() {
  setUpAll(() => initializeDateFormatting('vi_VN'));

  for (final chars in [32, 48]) {
    test('Phiếu nhiệt cuối ngày ($chars ký tự) có thu nợ / hoàn trả, cộng ra tiền mặt thu trong kỳ', () {
      final lines = buildPosEndOfDayThermalLines(_report(), chars: chars);
      String valueOf(String label) {
        final l = lines.firstWhere((x) => x.trimLeft().startsWith(label), orElse: () => '');
        expect(l, isNotEmpty, reason: 'thiếu dòng «$label»\n${lines.join('\n')}');
        expect(l.length, lessThanOrEqualTo(chars));
        // Cặp trái / phải phải cách ≥ 2 dấu cách để chế độ tabular in thẳng cột.
        expect(RegExp(r'\S\s{2,}\S').hasMatch(l), isTrue, reason: l);
        return l.trim().split(RegExp(r'\s{2,}')).last;
      }

      expect(lines, contains('>> THU NỢ / HOÀN TRẢ'));
      final cash = _amount(valueOf('Tiền mặt HĐ'));
      final debt = _amount(valueOf('Khách trả nợ'));
      final refund = _amount(valueOf('Hoàn tiền trả hàng'));
      final drawer = _amount(valueOf('TIỀN MẶT THU TRONG KỲ'));
      expect(refund, -48077);
      expect(cash + debt + refund, drawer);
    });
  }

  test('Không có thu nợ / hoàn trả thì không in mục rỗng', () {
    final lines = buildPosEndOfDayThermalLines(_report(debt: 0, refund: 0));
    expect(lines.where((l) => l.contains('THU NỢ')), isEmpty);
  });

  test('Bản Sunmi / PDF cũng có thu nợ / hoàn trả trước tiền mặt thu trong kỳ', () {
    final rows = buildPosEndOfDayPaymentRows(_report());
    final labels = rows.map((e) => e.left).toList();
    final iDebt = labels.indexOf('Khách trả nợ');
    final iRefund = labels.indexOf('Hoàn tiền trả hàng');
    final iDrawer = labels.indexOf('TIỀN MẶT THU TRONG KỲ');
    expect(iDebt, greaterThan(0));
    expect(iRefund, greaterThan(iDebt));
    expect(iDrawer, greaterThan(iRefund));
    expect(rows[iRefund].right, '-48.077');
  });

  test('Thu nợ chuyển khoản: in thêm phần tiền mặt để đối chiếu két', () {
    final r = _report();
    final transfer = PosEndOfDayReport(
      from: r.from, to: r.to, filterBy: r.filterBy, generatedAt: r.generatedAt, orderCount: 1,
      orderDiscount: 0, totalSales: 0, vat: 0, netSales: 0, refundTotal: 0, totalAfterRefund: 0,
      canceledCount: 0, canceledTotal: 0, cashTotal: 0, debtTotal: 0, actualReceived: 0, lineDiscountTotal: 0,
      debtCollected: 70000, debtCollectedCash: 0, drawerCash: 0, fundInToday: 70000,
    );
    final lines = buildPosEndOfDayThermalLines(transfer);
    expect(lines.any((l) => l.contains('· tiền mặt') && l.trim().endsWith('0')), isTrue, reason: lines.join('\n'));
  });
}
