import 'package:flutter_test/flutter_test.dart';
import 'package:zkteco_flutter_client/models/pos_sale_order.dart';
import 'package:zkteco_flutter_client/utils/pos_offline_receipt.dart';
import 'package:zkteco_flutter_client/utils/pos_receipt_money.dart';

/// Hóa đơn in ngay lúc mất mạng: các dòng tiền phải cộng trừ ra đúng số khách trả, như hóa đơn máy chủ trả về.
void main() {
  PosSaleOrder receipt({
    double sub = 100000,
    double lineDiscount = 0,
    double orderDiscount = 0,
    double vat = 0,
    double surcharge = 0,
    double ship = 0,
    double? paid,
    String? note,
  }) {
    final goods = sub - lineDiscount - orderDiscount;
    return PosSaleOrder.fromJson(posOfflineReceiptJson(
      offlineNo: 'OFF-000007',
      soldAt: DateTime(2026, 12, 30, 10, 30),
      subTotal: sub,
      goodsTotal: goods,
      orderDiscount: orderDiscount,
      vat: vat,
      surcharge: surcharge,
      deliveryFee: ship,
      paid: paid ?? goods + vat + surcharge + ship,
      cashier: ' Lan ',
      orderNote: note,
      areaName: 'Tầng 1',
      tableName: 'Bàn 5',
      lines: [
        {
          'productName': 'Lẩu Thái',
          'qty': 1,
          'unitPrice': sub,
          'discountAmount': lineDiscount,
          'lineTotal': sub - lineDiscount,
        },
      ],
    ));
  }

  test('quán có VAT: tổng cộng không cộng thuế hai lần', () {
    final o = receipt(vat: 10000);
    expect(o.payableTotal, 110000);
    expect(o.vatAmount, 10000);
    expect(o.balanceDue, 0);
  });

  test('phụ thu có dòng riêng, tổng vẫn đúng số khách trả', () {
    final o = receipt(sub: 389000, surcharge: 19450);
    expect(o.surchargeAmount, 19450);
    expect(o.payableTotal, 408450);
    expect(o.discount, 0);
  });

  test('giảm giá món và giảm giá đơn không bị tính lẫn vào nhau', () {
    final o = receipt(lineDiscount: 10000, orderDiscount: 20000, vat: 7000, surcharge: 3500);
    final m = PosReceiptMoney.of(o);
    expect(m.goods, 100000);
    expect(m.lineDiscount, 10000);
    expect(m.orderDiscount, 20000);
    expect(m.net, o.total);
    expect(o.payableTotal, 80500);
  });

  test('khách đưa dư là tiền thối, không phải tiền thu; không in nợ', () {
    final o = receipt(sub: 89000, paid: 100000);
    expect(o.paidAmount, 89000);
    expect(o.hasRecordedDebt, isFalse);
  });

  test('có tên thu ngân, bàn, và giữ ghi chú đơn', () {
    final o = receipt(note: 'Xuất hóa đơn sau');
    expect(o.soldByName, 'Lan');
    expect(o.serviceResourceName, 'Bàn 5');
    expect(o.note, 'Xuất hóa đơn sau · HÓA ĐƠN OFFLINE (mất mạng) — chưa đồng bộ máy chủ');
    expect(receipt().note, 'HÓA ĐƠN OFFLINE (mất mạng) — chưa đồng bộ máy chủ');
  });
}
