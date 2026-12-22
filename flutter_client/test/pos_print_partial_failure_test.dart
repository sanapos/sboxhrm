import 'package:flutter_test/flutter_test.dart';
import 'package:zkteco_flutter_client/utils/pos_print_orchestrator.dart';

void main() {
  group('In nhiều máy, một máy lỗi (B14)', () {
    test('nêu tên máy lỗi và tỉ lệ', () {
      final msg = posPartialPrintFailureMessage(failedNames: ['Bếp LAN', ''], total: 3)!;
      expect(msg, contains('«Bếp LAN»'));
      expect(msg, contains('«Máy in»'));
      expect(msg, contains('2/3'));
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
      final msg = posPartialPrintFailureMessage(failedNames: ['A', 'B'], total: 3, reason: 'x')!;
      expect(msg, contains('«A», «B»'));
      expect(msg, contains('2/3'));
    });
  });
}
