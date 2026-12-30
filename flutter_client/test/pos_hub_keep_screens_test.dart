import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zkteco_flutter_client/screens/pos/pos_mobile_hub_screen.dart';
import 'package:zkteco_flutter_client/utils/navigation_notifier.dart';

import 'fixtures/pos_discount_shop.dart';

/// App SBOX POS: máy ngang (T1, D2, C20) có thanh bên ở mọi ô trừ Bán hàng. Trước đây thanh bên hiện ra là cả khung dựng lại:
/// xem Tổng quan một lát rồi quay lại thì bàn đang mở đã đóng, màn bán tải lại từ đầu hai lần.
void main() {
  useShop();

  State man(WidgetTester t, String lop) =>
      t.state(find.byWidgetPredicate((w) => '${w.runtimeType}' == lop, skipOffstage: false));

  Future<void> sangO(WidgetTester t, int o) async {
    NavigationNotifier.posHubTab.value = o;
    await settle(t, 6);
  }

  for (final (ten, size) in const [
    ('T1, D2', Size(960, 540)),
    ('D1', Size(1366, 768)),
    ('điện thoại', phone),
  ]) {
    testWidgets('$ten: đang mở bàn, xem Tổng quan / Hàng hóa rồi quay lại vẫn đúng bàn đó', (t) async {
      final srv = ShopServer(orders: [ShopOrder('o1', 't1', [ShopLine('p1')])]);
      await sell(t, srv, size: size, home: const PosMobileHubScreen(restoreLastTab: false), () async {
        await open(t, 'Bàn 1');
        expect(see('Lẩu thái'), findsWidgets);
        final truoc = man(t, '_PosSellBody');
        for (final o in [0, 2, 1, 2]) {
          await sangO(t, o);
          expect(identical(man(t, '_PosSellBody'), truoc), isTrue, reason: 'sang ô $o thì màn bán dựng lại');
        }
        expect(see('Lẩu thái'), findsWidgets);
        expect(see('Thanh toán'), findsWidgets);
      });
    });
  }

  testWidgets('Xoay điện thoại khi đang ở Hàng hóa: vẫn là màn đó', (t) async {
    await sell(t, ShopServer(), home: const PosMobileHubScreen(restoreLastTab: false), () async {
      await sangO(t, 1);
      final truoc = man(t, 'PosProductsScreen');
      for (final size in const [Size(760, 360), phone, Size(760, 360)]) {
        t.view.physicalSize = size;
        await settle(t, 6);
        expect(identical(man(t, 'PosProductsScreen'), truoc), isTrue, reason: 'sang $size thì dựng lại');
      }
    });
  });
}
