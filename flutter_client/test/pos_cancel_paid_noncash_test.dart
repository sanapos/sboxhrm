import 'package:flutter_test/flutter_test.dart';
import 'package:zkteco_flutter_client/utils/pos_payment_label.dart';

void main() {
  test('Tiền mặt / công nợ: không nhắc hoàn ngoài app', () {
    expect(posNonCashPaidOf('Tiền mặt', paid: 100000), isNull);
    expect(posNonCashPaidOf('Cash', paid: 100000), isNull);
    expect(posNonCashPaidOf('Debt', paid: 0), isNull);
    expect(posNonCashPaidOf('Chuyển khoản', paid: 0), isNull);
  });

  test('Chỉ chuyển khoản / VietQR: số chính xác', () {
    final r = posNonCashPaidOf('BankTransfer', paid: 250000)!;
    expect(r.methods, 'Chuyển khoản');
    expect(r.amount, 250000);
    expect(r.exact, isTrue);
    final q = posNonCashPaidOf('VietQR - Vietcombank', paid: 90000)!;
    expect(q.methods, 'VietQR - Vietcombank');
    expect(q.exact, isTrue);
  });

  test('Tiền mặt + CK: chỉ biết mức tối đa', () {
    final r = posNonCashPaidOf('Cash + Card', paid: 300000)!;
    expect(r.methods, 'Thẻ');
    expect(r.exact, isFalse);
    final m = posNonCashPaidOf('Mixed', paid: 300000)!;
    expect(m.methods, 'CK');
    expect(m.exact, isFalse);
  });
}
