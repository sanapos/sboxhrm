import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:zkteco_flutter_client/models/pos_sale_order.dart';
import 'package:zkteco_flutter_client/screens/pos_sale_order_editor_screen.dart';
import 'package:zkteco_flutter_client/utils/pos_order_discount.dart';

import 'fixtures/pos_discount_shop.dart';

/// Giảm giá đặt cho cả đơn. Đặt 10% rồi rời bàn, vào lại thành 20.000 đ cứng: khách gọi thêm món không được giảm thêm.

void main() {
  useShop();

  /// Ô giảm giá đơn đang hiện gì: «10 %», «20000 đ».
  String shown(WidgetTester t) => shownIn(t, 'Giảm giá đơn');
  Future<void> type(WidgetTester t, String keys) => typeIn(t, 'Giảm giá đơn', keys);

  /// Bàn 1 có một món 200.000 đ, đơn đã giảm 20.000 đ.
  ShopServer discounted({double? percent, bool knowsPercent = true}) => ShopServer(
      knowsPercent: knowsPercent, orders: [ShopOrder('o1', 't1', [ShopLine('p1')], discount: 20000, percent: percent)]);

  group('đọc giảm giá của một đơn', () {
    String read(double amount, double? percent, [double promo = 0]) {
      final d = PosOrderDiscount.read(amount: amount, percent: percent, promotion: promo);
      return '${d.input} ${d.isPercent ? '%' : 'đ'}';
    }

    test('phân biệt giảm theo % với số tiền cố định, khuyến mãi không lọt vào ô nhập', () {
      expect(read(20000, 10), '10.0 %');
      expect(read(35000, 10, 15000), '10.0 %');
      expect(read(0, 10), '10.0 %', reason: 'mức vẫn còn dù lúc này chưa giảm được đồng nào');
      expect(read(20000, 0), '20000.0 đ');
      expect(read(20000, null), '20000.0 đ', reason: 'đơn cũ hoặc máy chủ cũ');
      expect(read(35000, null, 15000), '20000.0 đ');
      expect(read(10000, null, 15000), '0.0 đ');
    });

    test('tiền giảm làm tròn như máy chủ', () {
      double of(double input, double goods, {bool isPercent = true}) =>
          PosOrderDiscount.amountOf(isPercent: isPercent, input: input, goods: goods);
      expect([of(10, 300000), of(7.5, 33333), of(5, 50), of(0.35, 43000), of(0.58, 1667500)], [30000, 2500, 3, 151, 9672]);
      expect([of(20000, 300000, isPercent: false), of(-1, 300000)], [20000, 0]);
    });

    test('so giỏ với máy chủ: máy khác gọi thêm món làm tiền giảm đổi thì không phải vừa sửa giảm giá', () {
      String mark(double percent, double amount) => PosOrderDiscount.mark(percent: percent, amount: amount);
      expect(mark(10, 20000), mark(10, 30000));
      expect(mark(10, 20000), isNot(mark(0, 20000)));
      expect(mark(10, 20000), isNot(mark(15, 20000)));
      expect(mark(0, 20000), isNot(mark(0, 30000)));
    });

    test('đơn đọc từ máy chủ và bản dùng để in đều còn mức %', () {
      final o = PosSaleOrder.fromJson(const {'id': 'o', 'orderNo': 'HD1', 'discount': 20000, 'discountPercent': 10, 'lines': <Object>[]});
      expect((o.discountPercent, o.copyWithPrintContext().discountPercent), (10, 10));
      expect(PosSaleOrder.fromJson(const {'id': 'o', 'orderNo': 'HD1', 'discount': 20000, 'lines': <Object>[]}).discountPercent, isNull);
    });
  });

  for (final (why, size, pic) in [('điện thoại', phone, 'dt'), ('máy ngang', landscape, 'ngang')]) {
    testWidgets('$why: đặt 10% rồi rời bàn, vào lại vẫn là 10% và món gọi thêm cũng được giảm', (t) async {
      final srv = ShopServer(orders: [ShopOrder('o1', 't1', [ShopLine('p1')])]);
      await sell(t, srv, size: size, () async {
        await open(t, 'Bàn 1');
        await pay(t);
        await tap(t, find.text('%'));
        await type(t, '10');
        expect(see('Chiết khấu đơn: -20.000'), findsOneWidget);
        await shot(t, 'giam-$pic-1-dat');
        await until(t, () => srv.at('t1')!.cut == '20000 · 10%', () => 'máy chủ phải nhận mức %: ${srv.at('t1')!.cut}');
        await closePay(t);
        await leave(t);

        await open(t, 'Bàn 1');
        await pay(t);
        await shot(t, 'giam-$pic-2-vao-lai');
        expect(shown(t), '10 %', reason: 'trước đây vào lại thành «20000 đ»');
        await closePay(t);
        await add(t, 'Nước ép');
        await until(t, () => srv.at('t1')!.cut == '30000 · 10%', () => 'món gọi thêm phải được giảm: ${srv.at('t1')!.cut}');
        expect(see('270.000'), findsWidgets);
        await shot(t, 'giam-$pic-3-goi-them');
        await pay(t);
        expect(shown(t), '10 %');
        expect(see('Chiết khấu đơn: -30.000'), findsOneWidget);
      });
    });
  }

  testWidgets('giảm số tiền cố định: vào lại, gọi thêm vẫn đúng số tiền đó; đổi qua lại giữa % và tiền đều lưu', (t) async {
    final srv = discounted(percent: 10);
    await sell(t, srv, () async {
      await open(t, 'Bàn 1');
      await pay(t);
      expect(shown(t), '10 %');
      await tap(t, find.text('đ'));
      await type(t, '15000');
      await until(t, () => srv.at('t1')!.cut == '15000 · tiền', () => srv.at('t1')!.cut);
      await closePay(t);
      await leave(t);

      await open(t, 'Bàn 1');
      await add(t, 'Nước ép');
      await until(t, () => srv.at('t1')!.lines.length == 2, () => 'món phải lưu');
      expect(srv.at('t1')!.cut, '15000 · tiền');
      await pay(t);
      expect(shown(t), '15000 đ');
      await tap(t, find.text('%'));
      await type(t, '7,5');
      await until(t, () => srv.at('t1')!.cut == '22500 · 7.5%', () => srv.at('t1')!.cut);
      await closePay(t);
      await leave(t);
      await open(t, 'Bàn 1');
      await pay(t);
      expect(shown(t), '7.5 %');
    });
  });

  testWidgets('máy chủ chưa có mức %: giữ đúng số tiền như trước, không báo lỗi', (t) async {
    final srv = discounted(knowsPercent: false);
    await sell(t, srv, () async {
      await open(t, 'Bàn 1');
      await add(t, 'Nước ép');
      await until(t, () => srv.at('t1')!.lines.length == 2, () => 'món phải lưu');
      expect(srv.at('t1')!.cut, '20000 · tiền');
      await pay(t);
      expect(shown(t), '20000 đ');
    });
  });

  testWidgets('mất mạng: gọi thêm món, rời bàn rồi vào lại vẫn 10%, có mạng thì máy chủ nhận đủ mức và tiền', (t) async {
    final srv = discounted(percent: 10);
    await sell(t, srv, () async {
      await open(t, 'Bàn 1');
      network(srv, false);
      await add(t, 'Nước ép');
      await leave(t);
      await open(t, 'Bàn 1');
      expect([see('Nước ép'), see('270.000')], everyElement(findsWidgets));
      await pay(t);
      expect(shown(t), '10 %');
      await shot(t, 'giam-mat-mang');
      await closePay(t);
      await leave(t);
      expect(srv.at('t1')!.cut, '20000 · 10%', reason: 'chưa có mạng thì chưa gửi');
      network(srv, true);
      await until(t, () => srv.at('t1')!.cut == '30000 · 10%', () => srv.at('t1')!.cut);
      expect(srv.at('t1')!.dishes, 'p1 ×1, p2 ×1');
    });
  });

  testWidgets('thu tiền: gửi đúng số tiền giảm khách thấy, kèm mức %', (t) async {
    final srv = ShopServer(orders: [ShopOrder('o1', 't1', [ShopLine('p1'), ShopLine('p2')], discount: 20000, percent: 10)]);
    await sell(t, srv, () async {
      await open(t, 'Bàn 1');
      expect(see('270.000'), findsWidgets, reason: 'app cũ vừa gọi thêm món mà chưa tính lại tiền giảm');
      await pay(t);
      await complete(t, srv);
      expect((srv.paid!['discount'], srv.paid!['discountPercent'], srv.paid!['paidAmount']), (30000, 10, 270000));
    });
  });

  testWidgets('màn sửa đơn: đơn giảm 10% vẫn là 10% khi đổi số lượng, gõ số vào ô thì giảm đúng số tiền đó', (t) async {
    final srv = discounted(percent: 10);
    final nav = GlobalKey<NavigatorState>();
    t.view.physicalSize = landscape;
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await http.runWithClient(() async {
      Future<void> edit() async {
        unawaited(nav.currentState!.push(MaterialPageRoute<void>(builder: (_) => const PosSaleOrderEditorScreen(orderId: 'o1'))));
        await settle(t);
      }

      Future<void> save() async {
        await t.ensureVisible(find.text('Lưu tạm'));
        await tap(t, find.text('Lưu tạm'));
      }

      await t.pumpWidget(shopApp(const Scaffold(), nav: nav));
      await settle(t, 4);
      await edit();
      expect(find.text('10% = 20.000'), findsOneWidget);
      await t.enterText(find.widgetWithText(TextField, '1').hitTestable().first, '2');
      await settle(t, 2);
      expect(find.text('10% = 40.000'), findsOneWidget);
      expect(see('360.000'), findsWidgets);
      await shot(t, 'giam-sua-don');
      await save();
      await until(t, () => srv.at('t1')!.cut == '40000 · 10%', () => srv.at('t1')!.cut);

      nav.currentState!.popUntil((r) => r.isFirst);
      await edit();
      await t.enterText(find.widgetWithText(TextField, '10% = 40.000').hitTestable(), '15000');
      await settle(t, 2);
      expect(see('385.000'), findsWidgets);
      await save();
      await until(t, () => srv.at('t1')!.cut == '15000 · tiền', () => srv.at('t1')!.cut);
      await t.pumpWidget(const SizedBox());
      await t.pump(const Duration(seconds: 12));
    }, () => srv.client);
  });
}
