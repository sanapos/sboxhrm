// Mở đơn cũ dùng ĐVT / biến thể kèm sẵn trong danh mục bán — chỉ khi chắc chắn khớp dòng đơn.
import 'package:flutter_test/flutter_test.dart';
import 'package:zkteco_flutter_client/models/pos_product.dart';
import 'package:zkteco_flutter_client/utils/pos_sell_unit_views.dart';

PosProduct _p({Object? units = const [], Object? variants = const []}) => PosProduct.fromJson({
      'id': 'p', 'productCode': 'P', 'name': 'Trà', 'basePrice': 20000, 'baseUnitName': 'Ly', 'isActive': true,
      if (units != null) 'units': units,
      if (variants != null) 'variants': variants,
    });
Map<String, Object?> _u(String name, num rate, num price, {bool base = false, bool sell = true}) =>
    {'id': 'u$name', 'unitName': name, 'conversionRate': rate, 'basePrice': price, 'isBaseUnit': base, 'isDirectSale': sell};
List<dynamic>? _views(PosProduct p, List<(String?, String?)> lines) =>
    embeddedSellViewsForLines(p, [for (final (v, u) in lines) (variantId: v, unitLabel: u)]);

void main() {
  test('mon mot DVT kem san: dung ngay, giu ma DVT', () {
    final v = embeddedSellViewsForLines(_p(units: [_u('Ly', 1, 20000, base: true)]), [(variantId: null, unitLabel: 'Ly')]);
    expect(v!.single.unitId, 'uLy');
    expect(v.single.basePrice, 20000);
  });
  test('danh muc bao khong co DVT / bien the rieng (danh sach rong): van dung ngay', () {
    expect(_views(_p(), [(null, 'Ly'), (null, null), ('', '')]), hasLength(1));
  });
  test('mon lay le theo id thieu bien the hoac DVT: phai hoi may chu', () {
    expect(_views(_p(variants: null), [(null, 'Ly')]), isNull);
    expect(_views(_p(units: null), [(null, 'Ly')]), isNull);
  });
  test('DVT tren don khong con trong danh muc: phai hoi may chu', () {
    expect(_views(_p(units: [_u('Ly', 1, 20000, base: true)]), [(null, 'Ly'), (null, 'Thùng')]), isNull);
    expect(_views(_p(units: [_u('Ly', 1, 20000, base: true), _u('Thùng', 24, 400000, sell: false)]), [(null, 'Thùng')]), isNull);
  });
  test('bien the tren don khong con trong danh muc: phai hoi may chu', () {
    final p = _p(variants: [
      {'id': 'v1', 'skuCode': 'P-M', 'attributeJson': '{"Size":"M"}', 'basePrice': 25000, 'isActive': true},
    ]);
    expect(_views(p, [('v9', null)]), isNull);
    expect(_views(p, [('v1', null)]), isNotNull);
  });
}
