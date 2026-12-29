import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:zkteco_flutter_client/models/pos_sale_order.dart';
import 'package:zkteco_flutter_client/models/pos_sell_industry.dart';
import 'package:zkteco_flutter_client/utils/pos_resource_words.dart';
import 'package:zkteco_flutter_client/utils/pos_sell_settings_helper.dart';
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

Future<void> _pump(WidgetTester tester, PosSaleOrder o, {bool meta = false}) async {
  tester.view.physicalSize = const Size(900, 2400);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(MaterialApp(
    home: Scaffold(body: SingleChildScrollView(child: PosSaleOrderReceiptView(order: o, showMeta: meta))),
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
  testWidgets('trả hàng một phần: đầu khung + «Còn lại sau trả hàng» gồm phụ thu, khớp cột Tổng danh sách', (tester) async {
    // 60.000 + phụ thu 10.000, trả 30.000 tiền hàng → còn 30.000 hàng + 10.000 phụ thu = 40.000 (= đã thanh toán).
    await _pump(tester, _order({'subTotal': 60000, 'total': 30000, 'returnedAmount': 30000, 'surchargeAmount': 10000, 'paidAmount': 40000}));
    final row = find.ancestor(of: find.text('Còn lại sau trả hàng'), matching: find.byType(Row)).first;
    expect(find.descendant(of: row, matching: find.textContaining('40.000')), findsOneWidget);
    expect(find.text('40.000 đ'), findsWidgets); // đầu khung (+ dòng đã thanh toán)
    expect(find.text('30.000 đ'), findsNothing);
  });

  testWidgets('hóa đơn xem lại gọi ô theo loại: quán bi-a có bàn «05», karaoke có phòng «VIP 1»', (tester) async {
    await initializeDateFormatting('vi_VN');
    addTearDown(() {
      PosSellSettingsHelper.lastProfile = null;
      posKnownResources = const [];
    });
    PosSellSettingsHelper.lastProfile = PosSellProfile.roomHourly;
    posKnownResources = [
      for (final (name, kind) in const [('05', 'Table'), ('VIP 1', 'Room')])
        PosServiceResourceDto.fromJson({'id': name, 'name': name, 'areaName': 'Tầng 1', 'resourceKind': kind}),
    ];
    for (final (name, label) in const [('05', 'Bàn'), ('VIP 1', 'Phòng'), ('07', 'Phòng / bàn')]) {
      await _pump(tester, _order({'serviceResourceName': name, 'serviceAreaName': 'Tầng 1'}), meta: true);
      expect(find.textContaining('$label: Tầng 1 · $name', findRichText: true), findsOneWidget);
    }
  });
}
