import 'package:flutter_test/flutter_test.dart';
import 'package:zkteco_flutter_client/utils/number_formatter.dart';

// Form sửa hàng: tồn 1,5 kg / hoa hồng 2,5% / khối lượng 0,5 trước đây đọc bằng parseFormattedNumber (bỏ mọi dấu)
// → 15 / 25%; hiển thị toStringAsFixed(0) làm tròn mất phần lẻ mỗi lần lưu.
void main() {
  test('hiển thị số lẻ cho ô nhập', () {
    expect(formatViDecimalInput(1.5), '1,5');
    expect(formatViDecimalInput(2), '2');
    expect(formatViDecimalInput(0.25), '0,25');
    expect(formatViDecimalInput(1250.125), '1250,125');
    expect(formatViDecimalInput(null), '');
  });

  test('đọc lại đúng giá trị đã hiển thị', () {
    for (final v in [1.5, 2.0, 0.25, 1250.125, 12.0]) {
      expect(parseViDecimal(formatViDecimalInput(v)), v);
    }
    expect(parseViDecimal('2.5'), 2.5);
    expect(parseViDecimal('1.000.000'), 1000000);
    expect(parseViDecimal('25.000'), 25000);
  });
}
