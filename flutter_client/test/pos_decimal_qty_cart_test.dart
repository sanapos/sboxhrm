import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zkteco_flutter_client/utils/pos_qty_rules.dart';

import 'fixtures/pos_discount_shop.dart';

/// Món bán theo cân: bớt, gộp, tách, trả trên giỏ phải ra đúng con số. Trước đây app cộng trừ số thực không làm tròn:
/// 1,2 bớt 1 còn 0,19999999999999996 (trả 0,2 không cho), 0,1 gộp 0,2 rồi trả 0,3 thì món vẫn nằm lại với số lượng 0.
void main() {
  useShop();
  setUpAll(() => addDishByWeight('p3', 'Bề bề', 650000));

  ShopServer shop(List<ShopLine> crab) => ShopServer(orders: [ShopOrder('o1', 't1', [ShopLine('p1'), ...crab])]);
  Future<void> saved(WidgetTester t, ShopServer srv, String dishes) =>
      until(t, () => srv.at('t1')!.dishes == dishes, () => 'máy chủ phải có «$dishes», đang là «${srv.at('t1')!.dishes}»');

  /// Chọn [what] trong nút ⋯ của món bán theo cân (gọi sau nên nằm trên cùng giỏ).
  Future<void> menu(WidgetTester t, String what) async {
    await t.tap(find.byTooltip('Thêm chức năng').hitTestable().first);
    await settle(t);
    await t.ensureVisible(find.text(what).last);
    await settle(t, 2);
    await tap(t, find.text(what));
  }

  /// Trả hết phần đang có: hộp tự điền sẵn số lượng.
  Future<void> giveBack(WidgetTester t) async {
    await menu(t, 'Trả hàng');
    await tap(t, find.widgetWithText(FilledButton, 'Trả hàng'), 14);
  }

  test('Phần dư của phép cộng trừ thì bỏ, số lẻ thật thì giữ', () {
    for (final (raw, want) in [
      (1.2 - 1, 0.2), (0.1 + 0.2, 0.3), (0.1 + 0.2 - 0.3, 0.0), (0.3 - (0.1 + 0.2), 0.0), (2.3 - 1.1, 1.2),
      (-0.00001, 0.0), (3.0, 3.0), (0.0001, 0.0001), (-0.8, -0.8), (1000000.1 + 0.2, 1000000.3),
      // Bán theo diện tích, tiền giờ: nhiều hơn 4 số lẻ là số thật.
      (1.23456, 1.23456), (115 / 60, 115 / 60),
    ]) {
      expect(PosQtyRules.settle(raw), want, reason: '$raw');
    }
    expect(PosQtyRules.settle(double.infinity), double.infinity);
  });

  for (final (name, size) in [('điện thoại', phone), ('máy ngang', landscape)]) {
    testWidgets('Bớt 1 từ 1,2 còn đúng 0,2 rồi trả nốt 0,2: $name', (t) async {
      final srv = shop([ShopLine('p3', qty: 1.2)]);
      await sell(t, srv, () async {
        await open(t, 'Bàn 1');
        await t.tap(find.byIcon(wide(t) ? Icons.remove_rounded : Icons.remove).hitTestable().first);
        await saved(t, srv, 'p1 ×1, p3 ×0.2');
        await giveBack(t);
        await saved(t, srv, 'p1 ×1');
        expect(find.byTooltip('Thêm chức năng').hitTestable(), findsOneWidget, reason: 'giỏ chỉ còn một món');
      }, size: size);
    }, timeout: const Timeout(Duration(seconds: 90)));
  }

  testWidgets('Gộp dòng 0,1 với dòng 0,2 rồi trả 0,3: món rời giỏ, không nằm lại với số lượng 0', (t) async {
    final srv = shop([ShopLine('p3', qty: 0.1), ShopLine('p3', qty: 0.2)]);
    await sell(t, srv, () async {
      await open(t, 'Bàn 1');
      await menu(t, 'Gộp dòng');
      await saved(t, srv, 'p1 ×1, p3 ×0.3');
      await giveBack(t);
      await saved(t, srv, 'p1 ×1');
      expect(find.byTooltip('Thêm chức năng').hitTestable(), findsOneWidget, reason: 'giỏ chỉ còn một món');
    });
  }, timeout: const Timeout(Duration(seconds: 90)));

  testWidgets('Tách dòng 1,2 đã báo bếp: ra 0,2 và 1, dòng nào cũng báo đủ', (t) async {
    final srv = shop([ShopLine('p3', qty: 1.2, sent: 1.2)]);
    await sell(t, srv, () async {
      await open(t, 'Bàn 1');
      await menu(t, 'Tách dòng');
      await saved(t, srv, 'p1 ×1, p3 ×0.2, p3 ×1');
      expect([for (final l in srv.at('t1')!.lines.skip(1)) l.sent], [0.2, 1.0]);
    });
  }, timeout: const Timeout(Duration(seconds: 90)));
}
