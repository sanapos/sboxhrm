import 'package:flutter_test/flutter_test.dart';
import 'package:zkteco_flutter_client/models/pos_sale_order.dart';
import 'package:zkteco_flutter_client/screens/pos_sale_return_screen.dart';

void main() {
  final a = PosSaleOrderLine(id: 'a', productId: 'A', productName: 'Hàng QA A', qty: 2, unitPrice: 50000, lineTotal: 100000);
  final b = PosSaleOrderLine(id: 'b', productId: 'B', productName: 'Hàng QA B', qty: 1, unitPrice: 30000, lineTotal: 30000);

  // HD15122026-0001: 130.000, chiết khấu đơn 5.000 → trả 1 «Hàng QA A»: dòng hiện 50.000, cần trả 48.077.
  test('Trả hàng đơn có chiết khấu: hiện phần chiết khấu đơn phân bổ', () {
    final o = PosSaleOrder(id: 'o', orderNo: 'HD0001', status: 'Completed', subTotal: 130000, discount: 5000,
        total: 125000, lines: [b, a]);
    final r = posReturnRefundBreakdown(o, [(a, 1), (b, 0)]);
    expect(r.gross, 50000);
    expect(r.refund, 48077);
    expect(r.allocated, 1923);
    expect(r.gross - r.allocated, r.refund);
  });

  test('Đơn không giảm giá: không có phần phân bổ', () {
    final o = PosSaleOrder(id: 'o', orderNo: 'HD2', status: 'Completed', subTotal: 130000, total: 130000, lines: [b, a]);
    final r = posReturnRefundBreakdown(o, [(a, 2), (b, 1)]);
    expect(r.allocated, 0);
    expect(r.refund, 130000);
  });

  test('Voucher + đổi điểm cũng chia theo tỷ lệ', () {
    final o = PosSaleOrder(id: 'o', orderNo: 'HD3', status: 'Completed', subTotal: 130000, voucherDiscount: 10000,
        pointsDiscount: 3000, total: 117000, lines: [b, a]);
    final r = posReturnRefundBreakdown(o, [(b, 1)]);
    expect(r.gross, 30000);
    expect(r.refund, 27000);
    expect(r.allocated, 3000);
  });
}
