import 'package:flutter_test/flutter_test.dart';
import 'package:sbox_pos/utils/pos_cup_label_tracking.dart';

void main() {
  group('I2 lỗi 7 — giỏ dựng lại trong lúc in tem', () {
    final sig = cupLineSignature(productId: 'TS', unitLabel: 'Ly');

    test('dòng mới cùng khóa nhận số tem đã in của dòng cũ → báo thêm 1 ly chỉ in 1 tem', () {
      // Giỏ dựng lại từ máy chủ (dòng mới, chưa biết tem đã in) trong lúc in tem ly thứ nhất.
      final next = carryCupPrinted(
        current: [(sig: sig, qty: 1, printed: 0)],
        printedTotals: {sig: 1},
      );
      expect(next, [1]);
      // Sau đó thêm 1 ly: SL 2, đã in 1 → chỉ 1 tem mới (không «1/2, 2/2»).
      expect(2 - next.first, 1);
    });

    test('không hạ số đã có, không vượt SL dòng, khóa khác không bị ảnh hưởng', () {
      final other = cupLineSignature(productId: 'CF');
      final next = carryCupPrinted(
        current: [
          (sig: sig, qty: 2, printed: 2),
          (sig: other, qty: 1, printed: 0),
          (sig: sig, qty: 1, printed: 0),
        ],
        printedTotals: {sig: 2},
      );
      expect(next, [2, 0, 0]);
      expect(carryCupPrinted(current: [(sig: sig, qty: 1, printed: 0)], printedTotals: {sig: 5}), [1]);
    });
  });
}
