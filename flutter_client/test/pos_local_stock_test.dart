import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:zkteco_flutter_client/models/pos_product.dart';
import 'package:zkteco_flutter_client/utils/pos_combo_stock.dart';
import 'package:zkteco_flutter_client/utils/pos_local_stock.dart';
import 'package:zkteco_flutter_client/utils/pos_sell_stock_patch.dart';
import 'package:zkteco_flutter_client/utils/pos_sell_unit_views.dart';
import 'package:zkteco_flutter_client/widgets/pos/pos_product_unit_view.dart';

/// Hàng máy này đã lấy mà máy chủ chưa biết (đơn thu lúc mất mạng, món gọi thêm ở bàn đã rời) trừ khỏi số còn bán.
void main() {
  PosProduct product(Map<String, Object?> json) => applyComboSellableToProduct(PosProduct.fromJson({
        'productCode': 'X', 'name': 'X', 'basePrice': 1000, 'onHandQty': 0, 'isActive': true, ...json,
      }));
  PosSellStockLineDelta line(String id, double qty, [String? variant]) =>
      PosSellStockLineDelta(productId: id, variantId: variant, qty: qty);

  /// Số còn bán của từng ĐVT / biến thể.
  List<double> left(PosProduct p, PosLocalStock stock) {
    final s = stock.sellable(p, buildPosSellUnitViewsFromProduct(p));
    return [for (final v in s.views) resolvePosSellAvailableQty(s.product, v)];
  }

  final tea = product({'id': 'tra', 'productType': 'Goods', 'onHandQty': 5});

  test('Bán 4 trong 5 thì còn 1; bán quá thì về 0; món không dính thì trả chính nó', () {
    expect(left(tea, PosLocalStock(taken: [line('tra', 3), line('tra', 1)])), [1]);
    expect(left(tea, PosLocalStock(taken: [line('tra', 9)])), [0]);
    final other = PosLocalStock(taken: [line('nuoc', 4)]), views = buildPosSellUnitViewsFromProduct(tea);
    expect(identical(other.of(tea), tea), isTrue);
    expect(identical(other.sellable(tea, views).views, views), isTrue);
    expect(identical(PosLocalStock.none.of(tea), tea), isTrue);
  });

  test('Hóa đơn máy chủ đã giữ chỗ: chỉ trừ phần gọi thêm; thu xong thì nhả đúng phần đã giữ, không đụng phần của bàn khác', () {
    // Tồn 10, đang giữ 3: bàn này 2, bàn khác 1.
    final held = product({'id': 'tra', 'productType': 'Goods', 'onHandQty': 10, 'reservedQty': 3});
    final cart = [line('tra', 5)], reserved = [line('tra', 2)];
    expect(left(held, PosLocalStock.none), [7]);
    expect(left(held, PosLocalStock.beyond(cart, reserved)), [4]);
    expect(left(held, PosLocalStock(taken: cart, freed: reserved)), [4]);
    expect(PosLocalStock.beyond([line('tra', 1)], reserved).isEmpty, isTrue, reason: 'bớt món thì chờ máy chủ nhả, không cộng khống');
  });

  test('Nhiều đơn cộng dồn; cất xuống máy đọc lại y nguyên', () {
    final sum = PosLocalStock.sum([
      PosLocalStock(taken: [line('tra', 1), line('ao', 2, 'L')], freed: [line('tra', 1)]),
      PosLocalStock(taken: [line('tra', 2), line('ao', 1, 'M')]),
    ]);
    expect([for (final l in sum.taken) (l.productId, l.variantId, l.qty)], [('tra', null, 3), ('ao', 'L', 2), ('ao', 'M', 1)]);
    final back = PosLocalStock.fromJson(jsonDecode(jsonEncode(sum.toJson())));
    expect((back.signature, back.isEmpty), (sum.signature, false));
    for (final old in [null, const {}, 'hỏng']) {
      expect(PosLocalStock.fromJson(old).isEmpty, isTrue, reason: 'đơn lưu từ bản cũ không có phần này');
    }
    expect(PosLocalStock(taken: [line('tra', 1)]).signature, isNot(PosLocalStock(taken: [line('tra', 2)]).signature));
  });

  test('Lon và thùng cùng một kho; áo size L bán không trừ size M', () {
    final beer = product({
      'id': 'bia', 'productType': 'Goods', 'onHandQty': 60, 'baseUnitName': 'Lon',
      'units': [
        {'id': 'lon', 'unitName': 'Lon', 'conversionRate': 1, 'basePrice': 15000, 'isDirectSale': true, 'isBaseUnit': true},
        {'id': 'thung', 'unitName': 'Thùng', 'conversionRate': 24, 'basePrice': 330000, 'isDirectSale': true},
      ],
    });
    expect(left(beer, PosLocalStock(taken: [line('bia', 24)])).map((q) => q.floor()), [36, 1]);

    final shirt = product({
      'id': 'ao', 'productType': 'Goods', 'onHandQty': 9,
      'variants': [
        for (final (id, q) in [('L', 4), ('M', 5)])
          {'id': id, 'name': id, 'basePrice': 90000, 'onHandQty': q, 'attributeJson': '{"Size":"$id"}'},
      ],
    });
    final stock = PosLocalStock(taken: [line('ao', 3, 'L')]);
    expect([for (final v in stock.of(shirt).variants!) v.onHandQty], [1, 5]);
    expect(left(shirt, stock), [1, 5]);
  });

  test('Món định lượng và combo hết theo nguyên liệu đã lấy ở đơn khác', () {
    Map<String, Object?> flour(num qty) =>
        {'componentProductId': 'bot', 'componentProductName': 'Bột', 'qty': qty, 'componentOnHandQty': 700, 'componentProductType': 'Material'};
    final cake = product({'id': 'banh', 'productType': 'Goods', 'recipeLines': [flour(100)]});
    final combo = product({
      'id': 'combo', 'productType': 'Combo', 'comboTrackStock': false,
      'comboLines': [{'componentProductId': 'banh', 'qty': 2, 'componentProductType': 'Goods', 'trackStock': false}],
      'stockNeeds': [flour(200)],
    });
    final stock = PosLocalStock(taken: [line('bot', 400)]);
    expect((resolveProductSellableQty(cake), resolveProductSellableQty(combo)), (7, 3));
    expect((resolveProductSellableQty(stock.of(cake)), resolveProductSellableQty(stock.of(combo))), (3, 1));
    expect(resolveProductSellableQty(PosLocalStock(taken: [line('bot', 700)]).of(combo)), 0);
  });
}
