import 'package:flutter_test/flutter_test.dart';
import 'package:zkteco_flutter_client/models/pos_sale_order.dart';

void main() {
  // Đơn 130.000 giảm 5.000 (125.000) trả hết: máy chủ lưu subTotal = 130.000 − hoàn 125.000 = 5.000.
  test('Đơn trả hết: tạm tính hiển thị là tiền hàng gốc, không phải 5.000 lẻ', () {
    final o = PosSaleOrder.fromJson({
      'id': 'o1',
      'orderNo': 'HD0001',
      'status': 'Completed',
      'returnStatus': 'Full',
      'subTotal': 5000,
      'discount': 5000,
      'total': 0,
      'paidAmount': 0,
      'returnedAmount': 125000,
    });
    expect(o.subTotal, 5000);
    expect(o.grossSubTotal, 130000);
    // Tạm tính − giảm giá − đã trả = tổng còn lại (cột «Tổng» + chip «Đã trả»).
    expect(o.grossSubTotal - o.discount - o.returnedAmount, o.total);
  });

  test('Trả một phần đơn có chiết khấu', () {
    final o = PosSaleOrder.fromJson({
      'id': 'o2',
      'orderNo': 'HD0002',
      'status': 'Completed',
      'subTotal': 81923,
      'discount': 5000,
      'total': 76923,
      'returnedAmount': 48077,
    });
    expect(o.grossSubTotal, 130000);
    expect(o.grossSubTotal - o.discount - o.returnedAmount, o.total);
  });

  test('Đơn chưa trả hàng: giữ nguyên tạm tính', () {
    final o = PosSaleOrder.fromJson({'id': 'o3', 'orderNo': 'HD3', 'subTotal': 130000, 'discount': 5000, 'total': 125000});
    expect(o.grossSubTotal, 130000);
  });
}
