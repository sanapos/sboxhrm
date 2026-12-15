import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:zkteco_flutter_client/widgets/pos/pos_shift_summary_sheet.dart';

/// Ca in thử QA 15/12 (005102_010.png): 2 đơn, doanh thu 80.000 = tiền mặt 50.000 + ghi nợ 30.000.
Map<String, dynamic> _shift({double debt = 30000, double deposit = 0}) => {
      'shiftId': 's1',
      'storeName': 'QA Retail',
      'openedBy': 'qa@sbox-qa.test',
      'openedAt': '2026-12-14T17:43:00Z',
      'closedAt': '2026-12-14T17:50:00Z',
      'orderCount': 2,
      'revenue': 80000,
      'payable': 80000,
      'payments': [
        {'paymentMethod': 'Tiền mặt', 'total': 50000, 'count': 2},
      ],
      'debtTotal': debt,
      'depositApplied': deposit,
      'openingCash': 100000,
      'saleCash': 50000,
      'debtCash': 30000,
      'expectedCash': 180000,
      'countedCash': 180000,
      'difference': 0,
      'products': const [],
    };

double _amt(String line) => double.parse(line.trim().split(RegExp(r'\s{2,}')).last.replaceAll('.', ''));

void main() {
  setUpAll(() => initializeDateFormatting('vi_VN'));

  for (final chars in [32, 48]) {
    test('Phiếu ca ($chars) — THANH TOÁN có ghi nợ, cộng ra phải thu', () {
      final lines = buildPosShiftSummaryLines(_shift(), chars: chars);
      final start = lines.indexOf('THANH TOÁN');
      final end = lines.indexOf('TIỀN KÉT');
      final pay = lines.sublist(start + 1, end).where((l) => !l.startsWith('-')).toList();
      expect(pay.any((l) => l.startsWith('Ghi nợ')), isTrue, reason: lines.join('\n'));
      final sum = pay.fold<double>(0, (s, l) => s + _amt(l));
      final payable = _amt(lines.firstWhere((l) => l.startsWith('Phải thu')));
      expect(sum, payable);
      for (final l in pay) {
        expect(l.length, chars);
      }
    });
  }

  test('Không ghi nợ / không trừ cọc thì không in dòng 0', () {
    final lines = buildPosShiftSummaryLines(_shift(debt: 0), chars: 32);
    expect(lines.where((l) => l.startsWith('Ghi nợ') || l.startsWith('Trừ cọc')), isEmpty);
  });

  test('Đơn trả bằng cọc in «Trừ cọc đặt bàn»', () {
    final lines = buildPosShiftSummaryLines(_shift(debt: 0, deposit: 30000), chars: 32);
    expect(lines.any((l) => l.startsWith('Trừ cọc đặt bàn') && l.endsWith('30.000')), isTrue);
  });
}
