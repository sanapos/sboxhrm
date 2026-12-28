import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:zkteco_flutter_client/models/pos_product.dart';
import 'package:zkteco_flutter_client/utils/pos_combo_stock.dart';
import 'package:zkteco_flutter_client/utils/pos_sell_stock_patch.dart';
import 'package:zkteco_flutter_client/utils/pos_sell_unit_views.dart';

/// Tồn của combo / món định lượng đổi theo thành phần (máy chủ báo tồn mới, hoặc chính máy này vừa bán).
void main() {
  PosProduct product(Map<String, Object?> json) => applyComboSellableToProduct(PosProduct.fromJson({
        'productCode': 'X', 'name': 'X', 'basePrice': 1000, 'onHandQty': 0, 'isActive': true, ...json,
      }));

  /// Bánh = 100 bột (size L khai riêng 150).
  final cake = product({
    'id': 'banh', 'productType': 'Goods', 'sellableQty': 7,
    'recipeLines': [
      {'componentProductId': 'BOT', 'qty': 100, 'componentOnHandQty': 700},
      {'componentProductId': 'BOT', 'qty': 150, 'componentOnHandQty': 700, 'variantId': 'L'},
    ],
  });

  /// Combo = 2 bánh + 1 nước; bán 1 combo trừ 200 bột + 1 nước.
  PosProduct cakeCombo({bool track = false, double own = 0}) => product({
        'id': 'combo', 'productType': 'Combo', 'sellableQty': 3, 'comboTrackStock': track, 'onHandQty': own,
        'comboLines': [
          {'componentProductId': 'banh', 'qty': 2, 'componentOnHandQty': 0, 'componentProductType': 'Goods', 'trackStock': false},
          {'componentProductId': 'nuoc', 'qty': 1, 'componentOnHandQty': 9, 'componentProductType': 'Goods', 'trackStock': true},
        ],
        'stockNeeds': [
          {'componentProductId': 'bot', 'componentProductName': 'Bột', 'qty': 200, 'componentOnHandQty': 700, 'componentProductType': 'Material'},
          {'componentProductId': 'nuoc', 'componentProductName': 'Nước', 'qty': 1, 'componentOnHandQty': 9, 'componentProductType': 'Goods'},
        ],
      });

  test('Máy chủ báo tồn thành phần mới: tính lại đúng món dùng nó, món khác giữ nguyên', () {
    final stocks = parsePosComponentStocks([{'id': 'Bot', 'qty': 450}, {'id': 'hu', 'qty': null}]);
    expect(stocks, {'bot': 450.0});
    expect(resolveProductSellableQty(applyPosComponentStocks(cake, stocks)), 4);
    expect(applyPosComponentStocks(cake, stocks).onHandQty, 4); // thẻ món đọc tồn này
    expect(applyPosComponentStocks(cake, stocks).recipeLinesFor('L').single.componentOnHandQty, 450);
    expect(resolveProductSellableQty(applyPosComponentStocks(cakeCombo(), stocks)), 2);
    final tea = product({'id': 'tra', 'productType': 'Service'});
    expect(identical(applyPosComponentStocks(tea, stocks), tea), isTrue);
    expect(identical(applyPosComponentStocks(cake, const {}), cake), isTrue);
    expect(parsePosComponentStocks(null), isEmpty); // máy chủ bản cũ
  });

  test('Hết rồi có lại; combo giữ tồn riêng thì không vượt tồn đó', () {
    final empty = applyPosComponentStocks(cakeCombo(), {'bot': 0});
    expect(resolveProductSellableQty(empty), 0);
    expect(resolveProductSellableQty(applyPosComponentStocks(empty, {'bot': 1000})), 5);
    expect(resolveProductSellableQty(applyPosComponentStocks(cakeCombo(track: true, own: 2), {'bot': 1000})), 2);
  });

  test('Máy này vừa bán bánh: combo dùng chung bột giảm theo ngay, hủy thì cộng lại', () {
    PosSellStockLineDelta bot(bool back) => PosSellStockLineDelta(productId: 'bot', qty: 400, addBack: back);
    final sold = applyPosSellStockLines(cakeCombo(), [bot(false)]);
    expect(resolveProductSellableQty(sold), 1);
    expect(resolveProductSellableQty(applyPosSellStockLines(sold, [bot(true)])), 3);
  });

  test('Kiểm tồn combo trong giỏ theo nguyên liệu của món chế biến', () {
    String? check(double qty, [Map<String, double> held = const {}]) =>
        comboStockErrorMessage(combo: cakeCombo(), requiredComboQty: qty, componentReserved: held);
    expect(check(3), isNull);
    expect(check(4), contains('Bột'));
    expect(check(3, {'bot': 200}), contains('Bột'));
  });

  test('Lưu xuống máy rồi đọc lại vẫn đủ nguyên liệu của combo; combo không giới hạn vẫn lưu được', () {
    PosProduct saved(PosProduct p) =>
        PosProduct.fromJson(jsonDecode(jsonEncode(p.toSellCacheJson())) as Map<String, dynamic>);
    expect(resolveProductSellableQty(applyPosComponentStocks(saved(cakeCombo()), {'bot': 450})), 2);
    final free = product({
      'id': 'spa', 'productType': 'Combo', 'sellableQty': 999999999, 'comboTrackStock': false,
      'comboLines': [
        {'componentProductId': 'goi', 'qty': 1, 'componentProductType': 'Service', 'trackStock': false},
      ],
    });
    expect(resolveProductSellableQty(free), double.infinity);
    expect(resolveProductSellableQty(saved(free)), double.infinity);
  });

  test('Món đang nằm trong giỏ: chỉ chép tồn mới, giá đang bán và combo giữ nguyên', () {
    PosProduct shoe(num s, num m, num price) => product({
          'id': 'g', 'onHandQty': s + m, 'reservedQty': s, 'basePrice': price,
          'variants': [
            for (final (id, q) in [('s', s), ('m', m)])
              {'id': id, 'name': id, 'basePrice': price, 'onHandQty': q, 'attributeJson': '{"Size":"$id"}'},
          ],
        });
    final inCart = shoe(1, 0, 90000), out = copyPosSellStock(inCart, shoe(4, 7, 120000));
    expect((out.onHandQty, out.reservedQty, out.basePrice), (11, 4, 90000));
    expect([for (final v in out.variants!) (v.onHandQty, v.basePrice)], [(4, 90000), (7, 90000)]);
    expect(identical(copyPosSellStock(inCart, inCart), inCart), isTrue);

    PosProduct beer(num lon) => product({
          'id': 'b', 'onHandQty': lon, 'basePrice': 15000, 'baseUnitName': 'Lon',
          'units': [
            {'id': 'lon', 'unitName': 'Lon', 'conversionRate': 1, 'basePrice': 15000, 'isDirectSale': true, 'isBaseUnit': true},
            {'id': 'thung', 'unitName': 'Thùng', 'conversionRate': 24, 'basePrice': 330000, 'isDirectSale': true},
          ],
        });
    final old = buildPosSellUnitViewsFromProduct(beer(0));
    final now = copyPosSellViewStock(old, buildPosSellUnitViewsFromProduct(beer(48)));
    expect([for (final v in now) v.onHandQty], [48, 2]);
    expect([for (final v in now) (v.viewKey, v.basePrice)], [for (final v in old) (v.viewKey, v.basePrice)]);

    final combo = copyPosSellStock(cakeCombo(), applyPosComponentStocks(cakeCombo(), {'bot': 1000}));
    expect(resolveProductSellableQty(combo), 5);
    expect(copyPosSellStock(cakeCombo(), product({'id': 'x', 'productType': 'Combo'})).stockNeeds, isNotEmpty);
  });
}
