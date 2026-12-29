import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zkteco_flutter_client/models/pos_sale_order.dart';
import 'package:zkteco_flutter_client/utils/pos_order_discount.dart';

import 'fixtures/pos_discount_shop.dart';

/// Giảm giá của từng món. Giảm 10% một món rồi rời bàn, vào lại thành 20.000 đ cứng: tăng lên 2 phần vẫn chỉ giảm 20.000 đ.

void main() {
  useShop();

  /// Nút «+» của món thứ [i] trong giỏ.
  Future<void> plus(WidgetTester t, [int i = 0]) async {
    await t.tap(find.byIcon(wide(t) ? Icons.add_rounded : Icons.add).hitTestable().at(i));
    await settle(t);
  }

  /// Mở hộp «Giá & chiết khấu» của món thứ [i] rồi đọc ô chiết khấu: «10 %», «15.000 đ».
  Future<String> discountOf(WidgetTester t, [int i = 0]) async {
    await t.tap(find.byTooltip('Thêm chức năng').hitTestable().at(i));
    await settle(t);
    await tap(t, find.text('Giá & chiết khấu'));
    return shownIn(t, 'Chiết khấu dòng');
  }

  Future<void> apply(WidgetTester t) => tap(t, find.text('Áp dụng'));

  /// Bàn 1 có một món 200.000 đ.
  ShopServer shop({double discount = 0, double? percent, bool knowsPercent = true}) => ShopServer(
      knowsPercent: knowsPercent, orders: [ShopOrder('o1', 't1', [ShopLine('p1', discount: discount, percent: percent)])]);
  Future<void> saved(WidgetTester t, ShopServer srv, String dishes) =>
      until(t, () => srv.at('t1')!.dishes == dishes, () => 'máy chủ phải có «$dishes», đang là «${srv.at('t1')!.dishes}»');

  /// Máy khác lưu [line] cho bàn đang mở ở máy này; chờ tới khi máy này tải lại đơn.
  Future<void> editedElsewhere(WidgetTester t, ShopServer srv, ShopLine line) async {
    final before = srv.reads;
    srv.at('t1')!
      ..lines = [line]
      ..version += 1;
    await until(t, () => srv.reads > before, () => 'máy bán phải tải lại đơn');
    await settle(t);
  }

  group('đọc giảm giá của các món trên một đơn', () {
    /// Các dòng cùng một món; [promo] là khuyến mãi của món đó, đơn ghi chung một số.
    List<String> read(List<(double gross, double amount, double percent)> lines, [double promo = 0]) => [
          for (final d in PosOrderDiscount.readLines(
              [for (final (gross, amount, percent) in lines) (key: 'p1||', gross: gross, amount: amount, percent: percent)],
              {'p1||': promo}))
            '${d.input.round()} ${d.isPercent ? '%' : 'đ'}',
        ];

    test('phân biệt giảm theo % với số tiền cố định, khuyến mãi không lọt vào ô nhập', () {
      expect(read([(200000, 20000, 10), (200000, 20000, 0), (200000, 0, 0)]), ['10 %', '20000 đ', '0 đ']);
      expect(read([(200000, 60000, 10)], 40000), ['10 %']);
      expect(read([(200000, 55000, 0)], 40000), ['15000 đ']);
      expect(PosOrderDiscount.readLines([(key: 'p1||', gross: 200000, amount: 20000, percent: 0)], null).single.input, 20000);
    });

    test('hai dòng cùng món, một dòng giảm 10%: khuyến mãi được chia đúng dòng, dòng kia không hiện thành giảm tay', () {
      expect(read([(200000, 60000, 10), (200000, 40000, 0)], 80000), ['10 %', '0 đ']);
      expect(read([(200000, 40000, 0), (200000, 60000, 10)], 80000), ['0 đ', '10 %']);
      expect(read([(400000, 120000, 10), (200000, 55000, 0)], 120000), ['10 %', '15000 đ']);
    });

    test('dòng món đọc từ máy chủ có mức %', () {
      double? of(Map<String, dynamic> j) => PosSaleOrderLine.fromJson({'productId': 'p1', 'qty': 1, 'discountAmount': 20000, ...j}).discountPercent;
      expect((of({'discountPercent': 7.5}), of({'discountPercent': null}), of({})), (7.5, null, null));
    });
  });

  for (final (why, size, pic) in [('điện thoại', phone, 'dt'), ('máy ngang', landscape, 'ngang')]) {
    testWidgets('$why: giảm 10% một món rồi rời bàn, vào lại vẫn là 10% và tăng số lượng thì giảm thêm', (t) async {
      final srv = shop();
      await sell(t, srv, size: size, () async {
        await open(t, 'Bàn 1');
        await discountOf(t);
        await tap(t, find.text('%'));
        await tap(t, find.text('10%'));
        await shot(t, 'mon-$pic-1-dat');
        await apply(t);
        await saved(t, srv, 'p1 ×1 giảm 20000 · 10%');
        await leave(t);

        await open(t, 'Bàn 1');
        expect(await discountOf(t), '10 %', reason: 'trước đây vào lại thành «20.000 đ»');
        await shot(t, 'mon-$pic-2-vao-lai');
        await apply(t);
        await plus(t);
        await saved(t, srv, 'p1 ×2 giảm 40000 · 10%');
        expect(srv.saves.last['baseLines'][0]['discountPercent'], 10, reason: 'máy chủ cần mức lúc đồng bộ để gộp với máy khác');
        expect(see('360.000'), findsWidgets);
        await shot(t, 'mon-$pic-3-hai-phan');
      });
    });
  }

  testWidgets('giảm số tiền cố định: vào lại, tăng số lượng vẫn đúng số tiền đó; đổi qua lại giữa % và tiền đều lưu', (t) async {
    final srv = shop(discount: 20000, percent: 10);
    await sell(t, srv, () async {
      await open(t, 'Bàn 1');
      expect(await discountOf(t), '10 %');
      await tap(t, find.text('đ').last);
      await typeIn(t, 'Chiết khấu dòng', '15000');
      await apply(t);
      await saved(t, srv, 'p1 ×1 giảm 15000 · tiền');
      await leave(t);

      await open(t, 'Bàn 1');
      await plus(t);
      await saved(t, srv, 'p1 ×2 giảm 15000 · tiền');
      expect(await discountOf(t), '15.000 đ');
      await tap(t, find.text('%'));
      await typeIn(t, 'Chiết khấu dòng', '7,5');
      await apply(t);
      await saved(t, srv, 'p1 ×2 giảm 30000 · 7.5%');
      await leave(t);
      await open(t, 'Bàn 1');
      expect(await discountOf(t), '7.5 %');
    });
  });

  testWidgets('vào lại rồi bấm món đó trên thực đơn: phần mới nằm dòng riêng, không ăn theo mức giảm', (t) async {
    final srv = shop(discount: 20000, percent: 10);
    await sell(t, srv, () async {
      await open(t, 'Bàn 1');
      await add(t, 'Lẩu thái');
      await saved(t, srv, 'p1 ×1 giảm 20000 · 10%, p1 ×1');
      await leave(t);
      await open(t, 'Bàn 1');
      expect(await discountOf(t), '0 đ', reason: 'món mới gọi nằm trên cùng');
      await apply(t);
      expect(await discountOf(t, 1), '10 %');
    });
  });

  testWidgets('bàn đang mở, máy khác đổi 20.000 đ thành 10%: máy này thấy 10% và không lưu đè về số tiền cứng', (t) async {
    final srv = shop(discount: 20000);
    await sell(t, srv, () async {
      await open(t, 'Bàn 1');
      expect(await discountOf(t), '20.000 đ');
      await apply(t);
      await editedElsewhere(t, srv, ShopLine('p1', discount: 20000, percent: 10));
      expect(await discountOf(t), '10 %');
      await apply(t);
      await editedElsewhere(t, srv, ShopLine('p1', discount: 20000, percent: 10)); // lưu lại, không đổi gì
      await plus(t);
      await saved(t, srv, 'p1 ×2 giảm 40000 · 10%');
      expect(srv.saves.last['baseLines'][0]['discountPercent'], 10);
    });
  });

  testWidgets('máy chủ chưa có mức %: giữ đúng số tiền như trước, không báo lỗi', (t) async {
    final srv = shop(discount: 20000, knowsPercent: false);
    await sell(t, srv, () async {
      await open(t, 'Bàn 1');
      await plus(t);
      await saved(t, srv, 'p1 ×2 giảm 20000 · tiền');
      expect(await discountOf(t), '20.000 đ');
    });
  });

  testWidgets('mất mạng: tăng số lượng, rời bàn rồi vào lại vẫn 10%, có mạng thì máy chủ nhận đủ mức và tiền', (t) async {
    final srv = shop(discount: 20000, percent: 10);
    await sell(t, srv, () async {
      await open(t, 'Bàn 1');
      network(srv, false);
      await plus(t);
      await leave(t);
      await open(t, 'Bàn 1');
      expect(see('360.000'), findsWidgets);
      expect(await discountOf(t), '10 %');
      await apply(t);
      await leave(t);
      expect(srv.at('t1')!.dishes, 'p1 ×1 giảm 20000 · 10%', reason: 'chưa có mạng thì chưa gửi');
      network(srv, true);
      await saved(t, srv, 'p1 ×2 giảm 40000 · 10%');
    });
  });

  testWidgets('bàn mở lúc mất mạng, tắt app rồi mở lại: món giảm 10%, đơn giảm 5% đều còn mức', (t) async {
    final srv = ShopServer();
    await sell(t, srv, () async {
      network(srv, false);
      await open(t, 'Bàn 2');
      await add(t, 'Lẩu thái');
      await discountOf(t);
      await tap(t, find.text('%'));
      await tap(t, find.text('10%'));
      await apply(t);
      await pay(t);
      await tap(t, find.text('%'));
      await typeIn(t, 'Giảm giá đơn', '5');
      await closePay(t);
      await leave(t);
      await restart(t);

      await open(t, 'Bàn 2');
      expect(see('171.000'), findsWidgets);
      expect(await discountOf(t), '10 %');
      await apply(t);
      await plus(t);
      expect(see('342.000'), findsWidgets, reason: '400.000 giảm 10% rồi cả đơn giảm 5%');
      await pay(t);
      expect(shownIn(t, 'Giảm giá đơn'), '5 %');
    });
  });

  testWidgets('món đang có khuyến mãi 20%: ô chiết khấu chỉ hiện phần giảm tay (10%, 5.000 đ), tăng số lượng thì khuyến mãi cũng tăng',
      (t) async {
    final srv = ShopServer(promotions: [
      {'id': 'k1', 'name': 'Giờ vàng', 'type': 'time_discount', 'configJson': jsonEncode({'percent': 20})},
    ], orders: [
      ShopOrder('o1', 't1', [ShopLine('p1', discount: 60000, percent: 10), ShopLine('p2', discount: 25000)],
          promotions: jsonEncode({'applied': <Object>[], 'lines': {'p1||': 40000, 'p2||': 20000}, 'bill': 0})),
    ]);
    await sell(t, srv, () async {
      await open(t, 'Bàn 1');
      expect(see('215.000'), findsWidgets);
      expect(await discountOf(t), '5.000 đ');
      await apply(t);
      expect(await discountOf(t, 1), '10 %');
      await apply(t);
      await plus(t, 1);
      await saved(t, srv, 'p1 ×2 giảm 120000 · 10%, p2 ×1 giảm 25000 · tiền');
      expect(jsonDecode(srv.at('t1')!.promotions!)['lines'], {'p1||': 80000, 'p2||': 20000});
      await shot(t, 'mon-khuyen-mai');
    });
  });

  testWidgets('thu tiền: gửi đúng số tiền giảm khách thấy, kèm mức % của món', (t) async {
    final srv = ShopServer(orders: [
      ShopOrder('o1', 't1', [ShopLine('p1', qty: 2, discount: 40000, percent: 10), ShopLine('p2')]),
    ]);
    await sell(t, srv, () async {
      await open(t, 'Bàn 1');
      await pay(t);
      await complete(t, srv);
      expect([for (final l in srv.paid!['lines'] as List) (l['discountAmount'], l['discountPercent'])], [(40000, 10), (0, 0)]);
      expect(srv.paid!['paidAmount'], 460000);
    });
  });
}
