import 'package:flutter_test/flutter_test.dart';
import 'package:zkteco_flutter_client/services/pos_network_monitor.dart';
import 'package:zkteco_flutter_client/utils/pos_offline_cart_lock.dart';

/// Rà 2 máy T2 + V2s: giỏ sửa lúc mất mạng gặp bàn đang mở trên máy khác (phần chưa lưu), mốc «mất kết nối từ».
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('PosOfflineCartLock.unsavedExtras', () {
    ({String productId, String? variantId, String? note, String name, double qty}) l(
            String id, double q, {String? note, String? name}) =>
        (productId: id, variantId: null, note: note, name: name ?? id, qty: q);

    test('chỉ phần nhiều hơn bản đồng bộ lần cuối là chưa lưu', () {
      final extras = PosOfflineCartLock.unsavedExtras(
        [l('A', 3, name: 'Phở'), l('B', 1, name: 'Trà đá'), l('C', 2, name: 'Nem')],
        [
          {'productId': 'a', 'qty': 1},
          {'productId': 'B', 'qty': 1},
        ],
      );
      expect(extras.map((e) => '${e.name}:${e.qty}'), ['Phở:2.0', 'Nem:2.0']);
      expect(PosOfflineCartLock.describe(extras), 'Phở ×2, Nem ×2');
    });

    test('ghi chú khác là dòng khác; không có bản nền thì cả giỏ chưa lưu', () {
      final extras = PosOfflineCartLock.unsavedExtras(
        [l('A', 1, note: 'ít cay'), l('A', 1)],
        [
          {'productId': 'A', 'qty': 1},
        ],
      );
      expect(extras.single.qty, 1);
      expect(PosOfflineCartLock.unsavedExtras([l('A', 2)], null).single.qty, 2);
    });

    test('bớt món so với nền không tính là chưa lưu', () {
      expect(
        PosOfflineCartLock.unsavedExtras([l('A', 1)], [
          {'productId': 'A', 'qty': 3},
        ]),
        isEmpty,
      );
    });
  });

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
