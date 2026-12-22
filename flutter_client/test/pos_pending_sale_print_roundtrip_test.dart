import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zkteco_flutter_client/models/pos_sale_order.dart';
import 'package:zkteco_flutter_client/utils/pos_pending_print_store.dart';
import 'package:zkteco_flutter_client/utils/pos_sale_order_print.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('hóa đơn trong hàng chờ in giữ đủ thuế / phụ thu / giao hàng / HĐĐT sau khởi động lại', () async {
    final saleDate = DateTime(2026, 12, 20, 14, 30);
    final order = PosSaleOrder(
      id: 'o1',
      orderNo: 'HD001',
      status: 'Completed',
      subTotal: 200000,
      discount: 10000,
      total: 190000,
      vatAmount: 15200,
      surchargeAmount: 5000,
      deliveryFee: 20000,
      paidAmount: 230200,
      balanceDue: 0,
      customerName: 'Anh A',
      customerPhone: '0900000000',
      isDelivery: true,
      deliveryAddress: '1 Lê Lợi',
      deliveryPhone: '0911111111',
      deliveryWard: 'Bến Nghé',
      voucherCode: 'GIAM10',
      voucherDiscount: 10000,
      pointsRedeemed: 50,
      pointsDiscount: 5000,
      printTemplateId: 'tpl-1',
      printNote: 'Giao trước 5h',
      eInvoiceNo: '00000123',
      eInvoiceLookupUrl: 'https://tra.cuu/abc',
      eInvoicePrintOnReceipt: true,
      transferQrUrl: 'https://img.vietqr.io/qa.png',
      transferQrAmount: 230200,
      saleDate: saleDate,
      lines: [
        PosSaleOrderLine(
          productId: 'p1',
          productName: 'Điện thoại',
          productCode: 'DT01',
          qty: 2,
          unitPrice: 100000,
          lineTotal: 200000,
          returnedQty: 1,
          serialNumbers: const ['SN1', 'SN2'],
          warrantyMonths: 12,
          warrantyExpiry: DateTime(2027, 12, 20),
        ),
      ],
    );
    await PosPendingPrintStore.save(
      PosPendingPrintSnapshot(sales: [PendingSalePrintJob(order: order, sourceJobId: 'j1')]),
      storeId: 'S1',
    );
    final back = (await PosPendingPrintStore.load(storeId: 'S1')).sales.single;
    final o = back.order;
    expect(back.sourceJobId, 'j1');
    expect(o.vatAmount, 15200);
    expect(o.surchargeAmount, 5000);
    expect(o.deliveryFee, 20000);
    expect(o.payableTotal, order.payableTotal);
    expect(o.voucherDiscount, 10000);
    expect(o.pointsRedeemed, 50);
    expect(o.pointsDiscount, 5000);
    expect(o.customerPhone, '0900000000');
    expect(o.isDelivery, isTrue);
    expect(o.deliveryAddress, '1 Lê Lợi');
    expect(o.deliveryWard, 'Bến Nghé');
    expect(o.printTemplateId, 'tpl-1');
    expect(o.printNote, 'Giao trước 5h');
    expect(o.eInvoiceNo, '00000123');
    expect(o.eInvoiceLookupUrl, 'https://tra.cuu/abc');
    expect(o.transferQrUrl, order.transferQrUrl);
    expect(o.transferQrAmount, 230200);
    expect(o.eInvoicePrintOnReceipt, isTrue);
    // Giờ bán không lệch múi giờ khi đọc lại.
    expect(o.saleDate, saleDate);
    final l = o.lines.single;
    expect(l.productCode, 'DT01');
    expect(l.returnedQty, 1);
    expect(l.serialNumbers, ['SN1', 'SN2']);
    expect(l.warrantyMonths, 12);
    expect(l.warrantyExpiry, DateTime(2027, 12, 20));
  });
}
