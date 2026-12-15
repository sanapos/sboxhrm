import 'package:flutter_test/flutter_test.dart';
import 'package:zkteco_flutter_client/services/pos_network_monitor.dart';

/// Rà 2 máy T2 + V2s: giỏ sửa lúc mất mạng gặp bàn đang mở trên máy khác (phần chưa lưu), mốc «mất kết nối từ».
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('PosNetworkMonitor.offlineSince', () {
    final mon = PosNetworkMonitor.instance;
    late DateTime now;

    setUp(() {
      now = DateTime(2026, 12, 15, 9, 0);
      PosNetworkMonitor.clock = () => now;
      mon.debugMarkOk();
      // Thoát hẳn cửa sổ «chập chờn» của lần test trước.
      now = now.add(const Duration(minutes: 10));
      mon.debugMarkOk();
    });

    tearDown(() {
      mon.debugMarkOk();
      PosNetworkMonitor.clock = DateTime.now;
    });

    test('mạng chập chờn (có lại vài giây rồi mất) giữ mốc mất đầu tiên', () {
      final lostAt = now;
      mon.debugMarkFail(force: true);
      expect(mon.reachable.value, isFalse);
      expect(mon.offlineSince, lostAt);

      now = now.add(const Duration(minutes: 3));
      mon.debugMarkOk();
      expect(mon.reachable.value, isTrue);
      now = now.add(const Duration(seconds: 20));
      mon.debugMarkFail(force: true);
      expect(mon.offlineSince, lostAt, reason: 'băng đỏ không được trôi theo giờ hiện tại');
    });

    test('có mạng ổn định lâu rồi mới mất lại thì tính lần mất mới', () {
      mon.debugMarkFail(force: true);
      now = now.add(const Duration(minutes: 1));
      mon.debugMarkOk();
      now = now.add(const Duration(minutes: 5));
      final second = now;
      mon.debugMarkFail(force: true);
      expect(mon.offlineSince, second);
    });
  });
}
