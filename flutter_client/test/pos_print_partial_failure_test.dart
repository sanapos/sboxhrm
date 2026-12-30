import 'package:flutter_test/flutter_test.dart';
import 'package:zkteco_flutter_client/utils/pos_print_orchestrator.dart';

void main() {
  group('In nhiều máy, một máy lỗi (B14)', () {
    test('nêu tên máy lỗi, còn mấy máy đã in', () {
      expect(posPartialPrintFailureMessage(failedNames: ['Máy in Bếp LAN', ''], total: 3),
          'Máy in Bếp LAN chưa in được, 1 máy in khác đã in. Kiểm tra máy in rồi in lại ở máy in đó.');
      expect(posPartialPrintFailureMessage(failedNames: ['Bếp LAN', 'Quầy bar'], total: 2),
          'Máy in Bếp LAN, Quầy bar chưa in được. Kiểm tra máy in đã bật, còn giấy rồi in lại.');
    });

    test('không máy lỗi → không báo', () {
      expect(posPartialPrintFailureMessage(failedNames: const [], total: 2), isNull);
    });

    // T1 22/12/2026: Sunmi in xong, máy Xprinter không có Agent → nêu đúng lý do máy chủ, không câu chung.
    test('một máy lỗi có lý do máy chủ → dùng câu đó', () {
      const why = 'Máy in «Xprinter 80» không có máy bán hàng nào nhận lệnh in (Print Agent)';
      expect(posPartialPrintFailureMessage(failedNames: ['Xprinter 80'], total: 2, reason: why), why);
    });

    test('nhiều máy lỗi → vẫn liệt kê tên, bỏ lý do riêng', () {
      expect(posPartialPrintFailureMessage(failedNames: ['A', 'B'], total: 3, reason: 'x'), startsWith('Máy in A, B chưa in được, 1 '));
    });
  });
}
