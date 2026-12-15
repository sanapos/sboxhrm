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
  });
}
