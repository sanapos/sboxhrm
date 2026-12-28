import 'package:flutter_test/flutter_test.dart';
import 'package:zkteco_flutter_client/models/pos_sale_order.dart';
import 'package:zkteco_flutter_client/utils/pos_receipt_layout.dart';

/// Dòng dịch vụ tính giờ / đêm, giá rút gọn và gộp món trên hóa đơn in — các ngành karaoke, khách sạn, đồ uống.
void main() {
  String money(double v) => '${v.round()}';
  PosSaleOrderLine timed(String unit, DateTime from, DateTime? to, {double qty = 1, int billable = 60, double price = 100000}) => PosSaleOrderLine(
        productId: 'p', productName: 'Dịch vụ', unitName: unit, qty: qty, unitPrice: price, lineTotal: qty * price,
        serviceStartedAt: from, serviceEndedAt: to, durationMinutes: to?.difference(from).inMinutes, billableMinutes: billable);

  test('phòng nghỉ in cả ngày nhận và ngày trả', () {
    final l = timed('Đêm', DateTime(2026, 12, 24, 14), DateTime(2026, 12, 26, 11), qty: 2, billable: 2880);
    expect(l.timedNote(money), '24/12 14:00 – 26/12 11:00');
    expect(timed('Đêm', DateTime(2026, 12, 24, 14), DateTime(2026, 12, 25, 9), billable: 1440).timedNote(money), '24/12 14:00 – 25/12 09:00');
  });

  test('tính theo block ghi thêm thời lượng, theo giờ thì SL đã là thời lượng', () {
    expect(timed('Block', DateTime(2026, 12, 26, 16, 31), DateTime(2026, 12, 26, 18, 38), qty: 9, billable: 135).timedNote(money), '16:31–18:38 · 2h07');
    final hour = timed('Giờ', DateTime(2026, 12, 26, 22), DateTime(2026, 12, 27, 1, 30), qty: 3.5, billable: 210);
    expect(hour.timedQtyLabel, '3h30');
    expect(hour.timedNote(money), '22:00–01:30');
  });

  test('giá rút gọn khổ 58 dùng dấu phẩy thập phân', () {
    expect(PosReceiptLayout.compactPrintedMoney('1.800.000'), '1,8tr');
    expect(PosReceiptLayout.compactPrintedMoney('89.300'), '89,3k');
    expect(PosReceiptLayout.compactPrintedMoney('1.835.000'), '1.835k');
    expect(PosReceiptLayout.compactPrintedMoney('1.234.567'), '1.234.567');
  });

  test('gộp món không gộp ly khác topping và không gộp hai phiên tính giờ', () {
    PosSaleOrderLine tea(double qty, [List<PosSaleLineTopping> tops = const []]) =>
        PosSaleOrderLine(productId: 'tea', productName: 'Trà sữa', qty: qty, unitPrice: 30000, lineTotal: qty * 30000, lineNote: 'ít đá', toppings: tops);
    final pearl = PosSaleLineTopping.fromJson({'id': 't1', 'name': 'Trân châu', 'price': 5000, 'qty': 1});
    final merged = mergePosSaleLines([tea(1), tea(2), tea(1, [pearl]), timed('Giờ', DateTime(2026, 1, 1, 8), DateTime(2026, 1, 1, 9)), timed('Giờ', DateTime(2026, 1, 1, 9), DateTime(2026, 1, 1, 10))]);
    expect([for (final l in merged) l.qty], [3, 1, 1, 1]);
    expect(merged[0].lineNote, 'ít đá');
    expect(merged[1].toppings.single.name, 'Trân châu');
    expect(merged[3].serviceStartedAt, DateTime(2026, 1, 1, 9));
  });
}
