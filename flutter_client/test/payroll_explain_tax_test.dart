import 'package:flutter_test/flutter_test.dart';
import 'package:payroll_engine/payroll/payroll_explain.dart';

/// Diễn giải thuế TNCN phải đúng cách bảng lương đã tính (lũy tiến / 10% / 20%, tăng ca miễn thuế, đoàn phí không trừ).
Map<String, dynamic> _explain({String method = '', required double pit, required double taxable, double exempt = 0}) =>
    explainPayrollRow({
      'name': 'An', 'totalSalary': 30000000, 'netSalary': 30000000 - 3300000 - pit, 'totalDeduction': 3300000 + pit,
      'totalInsurance': 3300000, 'unionFeePart': 300000, 'insuranceSalary': 30000000, 'pit': pit, 'taxableIncome': taxable,
      'calc': {
        'grossIncome': 30000000, 'taxMethod': method, 'pitExemptOvertime': exempt, 'socialInsType': '1',
        'personalDeduction': 15500000, 'dependentDeduction': 6200000, 'dependents': 0, 'bhxhRate': 8, 'unionFeeRate': 1,
      },
    }, from: DateTime(2026, 12, 1), to: DateTime(2026, 12, 31));

String _tax(Map<String, dynamic> r) =>
    (r['steps'] as List).cast<Map>().firstWhere((s) => s['label'] == 'Thuế thu nhập cá nhân')['formula'] as String;

void main() {
  test('Lũy tiến: trừ bảo hiểm bắt buộc (không tính đoàn phí) và phần tăng ca miễn thuế', () {
    // 30.000.000 − 3.000.000 − 1.000.000 − 15.500.000 = 10.500.000
    final f = _tax(_explain(pit: 550000, taxable: 10500000, exempt: 1000000));
    expect(f, contains('bảo hiểm 3.000.000 đ'));
    expect(f, contains('1.000.000 đ tăng ca, làm đêm được miễn thuế'));
    expect(f, contains('10.500.000 đ chịu thuế, tính theo biểu thuế lũy tiến'));
  });

  test('Khấu trừ 10% / 20%: không nhắc giảm trừ gia cảnh hay biểu lũy tiến', () {
    for (final (method, rate, pit) in [('flat10', 10, 3000000.0), ('nonresident20', 20, 6000000.0)]) {
      final f = _tax(_explain(method: method, pit: pit, taxable: 30000000));
      expect(f, contains('30.000.000 đ × $rate%'));
      expect(f, isNot(contains('lũy tiến')));
    }
  });

  test('10% nhưng dưới mức khấu trừ: ghi đúng lý do', () {
    final notes = (_explain(method: 'flat10', pit: 0, taxable: 0)['notes'] as List).join('\n');
    expect(notes, contains('chưa tới mức phải khấu trừ 10%'));
  });
}
