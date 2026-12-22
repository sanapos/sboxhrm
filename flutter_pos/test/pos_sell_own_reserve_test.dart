import 'package:flutter_test/flutter_test.dart';
import 'package:sbox_pos/models/pos_product.dart';
import 'package:sbox_pos/models/pos_sale_order.dart';
import 'package:sbox_pos/widgets/pos/pos_product_unit_view.dart';

void main() {
  group('Tồn khả dụng khi thanh toán đơn đã tự lưu', () {
    PosProduct p(double onHand, double reserved) => PosProduct(
          id: 'k',
          productCode: 'HH12',
          name: 'Bánh',
          basePrice: 10000,
          onHandQty: onHand,
          reservedQty: reserved,
        );
    PosProductUnitView v(double onHand) => PosProductUnitView(
          viewKey: 'k',
          label: 'Cái',
          displayCode: 'HH12',
          basePrice: 10000,
          costPrice: 0,
          onHandQty: onHand,
        );

    test('tồn 2, đơn này giữ 1 + đơn khác giữ 1 → vẫn bán được 1 (T1: «còn 0, cần 1»)', () {
      expect(resolvePosSellAvailableQty(p(2, 2), v(2)), 0);
      expect(resolvePosSellAvailableQty(p(2, 2), v(2), ownReservedBase: 1), 1);
    });

    test('máy khác giữ thêm → chỉ trừ phần của máy khác', () {
      expect(resolvePosSellAvailableQty(p(5, 3), v(5), ownReservedBase: 1), 3);
    });

    test('phần của đơn lớn hơn số giữ chỗ (dữ liệu cũ) → không vượt tồn thực', () {
      expect(resolvePosSellAvailableQty(p(2, 1), v(2), ownReservedBase: 4), 2);
    });

    test('ĐVT lớn: giữ chỗ quy theo ĐVT gốc rồi đổi lại', () {
      expect(resolvePosSellAvailableQty(p(48, 24), v(2), ownReservedBase: 24), 2);
      expect(resolvePosSellAvailableQty(p(48, 24), v(2)), 1);
    });
  });

  group('Nhãn thanh toán chi tiết hóa đơn', () {
    PosSaleOrder o(String status, {double paid = 0, double total = 20000}) => PosSaleOrder.fromJson({
          'id': 'o1',
          'orderNo': 'HD1',
          'status': status,
          'paymentMethod': 'Cash',
          'subTotal': total,
          'total': total,
          'paidAmount': paid,
          'balanceDue': total - paid,
          'lines': const [],
        });

    test('đơn thu một phần → «Tiền mặt + Công nợ», không phải «Cash»', () {
      expect(o('Completed', paid: 10000).paymentLabel, 'Tiền mặt + Công nợ');
    });

    test('đơn đã hủy vẫn đổi mã sang tiếng Việt', () {
      expect(o('Cancelled', paid: 20000).paymentLabel, 'Tiền mặt');
    });
  });
}
