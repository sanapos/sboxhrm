import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zkteco_flutter_client/models/pos_sale_order.dart';
import 'package:zkteco_flutter_client/widgets/pos/pos_sale_order_receipt_view.dart';

PosSaleOrder _order(Map<String, dynamic> extra) => PosSaleOrder.fromJson({
      'id': 'o1',
      'orderNo': 'HD0001',
      'status': 'Completed',
      'subTotal': 80000,
      'discount': 0,
      'total': 80000,
      'paidAmount': 88000,
      'paymentMethod': 'Tiền mặt',
      'createdAt': '2026-12-14T08:00:00Z',
      'lines': [],
      ...extra,
    });

Future<void> _pump(WidgetTester tester, PosSaleOrder o) async {
  tester.view.physicalSize = const Size(900, 2400);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(MaterialApp(
    home: Scaffold(body: SingleChildScrollView(child: PosSaleOrderReceiptView(order: o, showMeta: false))),
  ));
  await tester.pump();
}

void main() {
  testWidgets('đơn có phụ thu: hiện dòng Phụ thu và Phải trả = tiền hàng + phụ thu', (tester) async {
    await _pump(tester, _order({'surchargeAmount': 8000}));
    expect(find.text('Phụ thu'), findsOneWidget);
    expect(find.text('Phải trả'), findsOneWidget);
    expect(find.textContaining('88.000'), findsWidgets);
  });

  testWidgets('đơn không VAT / phụ thu / phí giao: không thêm dòng Phải trả', (tester) async {
    await _pump(tester, _order({'paidAmount': 80000}));
    expect(find.text('Phụ thu'), findsNothing);
    expect(find.text('Phải trả'), findsNothing);
  });

  test('payableTotal = tiền hàng + VAT + phụ thu + phí giao (cột «Tổng» danh sách hóa đơn)', () {
    final o = _order({'vatAmount': 5000, 'surchargeAmount': 8000, 'deliveryFee': 2000});
    expect(o.payableTotal, 95000);
    expect(_order({}).payableTotal, 80000);
  });
}
