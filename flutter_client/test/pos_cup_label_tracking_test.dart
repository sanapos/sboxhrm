import 'package:flutter_test/flutter_test.dart';
import 'package:zkteco_flutter_client/utils/pos_cup_label_tracking.dart';

void main() {
  group('Hàng chờ tem ly (B8)', () {
    test('đơn mang đi khác (cùng nhãn «Bàn») in tem OK không xóa tem lỗi của đơn này', () {
      expect(cupPendingClearedByPrint(pendingOrderNo: 'HD001', printedOrderNo: 'HD002'), isFalse);
    });

    test('mã đơn rỗng không coi là trùng', () {
      expect(cupPendingClearedByPrint(pendingOrderNo: '', printedOrderNo: ''), isFalse);
      expect(cupPendingClearedByPrint(pendingOrderNo: null, printedOrderNo: ''), isFalse);
      expect(cupPendingClearedByPrint(pendingOrderNo: 'HD001', printedOrderNo: null), isFalse);
    });

    test('cùng mã đơn → coi là đã xử lý', () {
      expect(cupPendingClearedByPrint(pendingOrderNo: ' HD001', printedOrderNo: 'HD001 '), isTrue);
    });
  });
}
