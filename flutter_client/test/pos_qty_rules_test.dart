import 'package:flutter_test/flutter_test.dart';
import 'package:zkteco_flutter_client/models/pos_product.dart';
import 'package:zkteco_flutter_client/utils/pos_qty_rules.dart';
import 'package:zkteco_flutter_client/utils/pos_combo_stock.dart';

PosProduct _p(Map<String, dynamic> extra) => PosProduct.fromJson({
      'id': 'p1',
      'productCode': 'SP1',
      'name': 'Hàng',
      'productType': 'Goods',
      ...extra,
    });

void main() {
  group('PosQtyRules — bán số lẻ theo loại hàng', () {
    test('dịch vụ / combo / NVL bật được «Bán số lẻ»', () {
      for (final type in ['Goods', 'Service', 'Combo', 'Material', 'Topping']) {
        expect(PosQtyRules.canUseDecimal(_p({'productType': type})), isTrue, reason: type);
      }
      final massage = _p({'productType': 'Service', 'allowDecimalQty': true});
      expect(PosQtyRules.allowsDecimal(massage), isTrue);
      expect(PosQtyRules.validate(massage, 1.5), isNull);
    });

    test('seri, gói buổi, dịch vụ tính giờ không bật được', () {
      expect(PosQtyRules.canUseDecimal(_p({'requiresSerial': true})), isFalse);
      final pack = _p({'productType': 'Service', 'sessionPackCount': 10, 'allowDecimalQty': true});
      expect(PosQtyRules.canUseDecimal(pack), isFalse);
      expect(PosQtyRules.validate(pack, 0.5), isNotNull);
      final bida = _p({'productType': 'Service', 'serviceBillingMode': 'PerHour'});
      expect(PosQtyRules.canUseDecimal(bida), isFalse);
      expect(PosQtyRules.decimalBlockedReason(bida), isNotNull);
    });

    test('chưa bật cờ thì chặn số lẻ, số nguyên vẫn được', () {
      final cat = _p({'productType': 'Service'});
      expect(PosQtyRules.validate(cat, 2), isNull);
      expect(PosQtyRules.validate(cat, 0.5), isNotNull);
    });

    test('hiện đúng phần lẻ kể cả hàng chưa bật cờ (không làm tròn 1,5 thành 2)', () {
      final cat = _p({'productType': 'Service'});
      expect(PosQtyRules.format(1.5, product: cat), '1,5');
      expect(PosQtyRules.format(2, product: cat), '2');
      expect(PosQtyRules.format(999.975), '999,975');
      // Cố ý làm tròn khi người gọi yêu cầu.
      expect(PosQtyRules.format(2.6, allowDecimal: false), '3');
    });
  });

  test('parse: phẩy thập phân, chấm nhóm nghìn, chấm đơn là thập phân', () {
    expect(PosQtyRules.parse('1,5'), 1.5);
    expect(PosQtyRules.parse('1.000'), 1.0); // không phẩy → chấm là thập phân (bàn phím số)
    expect(PosQtyRules.parse('1.000,5'), 1000.5);
    expect(PosQtyRules.parse('0,125'), 0.125);
    expect(PosQtyRules.parse(' 12 '), 12);
    expect(PosQtyRules.parse(''), isNull);
  });

  test('formatInput: không nhóm nghìn, đủ 4 số lẻ, đọc lại đúng', () {
    expect(PosQtyRules.formatInput(1000), '1000');
    expect(PosQtyRules.formatInput(1.5), '1,5');
    expect(PosQtyRules.formatInput(0.0625), '0,0625');
    for (final v in [1000.0, 1.5, 0.0625, 12.375, 2.0]) {
      expect(PosQtyRules.parse(PosQtyRules.formatInput(v)), v);
    }
  });

  test('combo bán số lẻ giữ phần lẻ của tồn', () {
    final lines = [
      PosComboLine.fromJson({
        'componentProductId': 'a',
        'qty': 10,
        'componentOnHandQty': 7,
        'componentProductType': 'Goods',
      }),
    ];
    expect(computeComboSellableQty(lines), 0);
    expect(computeComboSellableQty(lines, allowFraction: true), 0.7);
  });
}
