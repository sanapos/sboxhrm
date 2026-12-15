import 'package:flutter_test/flutter_test.dart';
import 'package:zkteco_flutter_client/models/pos_store_printer.dart';
import 'package:zkteco_flutter_client/utils/pos_print_orchestrator.dart';

void main() {
  group('Số liên hóa đơn một nguồn (B13)', () {
    const routes = [
      PosPrinterRoute(documentType: 'SaleInvoice', printerId: 'A', defaultCopies: 2),
      PosPrinterRoute(documentType: 'KitchenSlip', printerId: 'B', defaultCopies: 3),
    ];

    test('vai trò máy đặt 2 liên, thiết lập 1 → 2 (trước lấy min = 1)', () {
      expect(
        posCopiesForPrinter(
            routes: routes, documentType: 'SaleInvoice', printerIdsLower: {'a'}, settingsCopies: 1),
        2,
      );
    });

    test('vai trò không đặt cho máy này → theo thiết lập (không mượn số liên của máy khác)', () {
      expect(
        posCopiesForPrinter(
            routes: routes, documentType: 'SaleInvoice', printerIdsLower: {'c'}, settingsCopies: 3),
        3,
      );
      expect(
        posCopiesForPrinter(
            routes: routes, documentType: 'SaleInvoice', printerIdsLower: {'b'}, settingsCopies: 1),
        1,
      );
    });

    test('giới hạn 1–10', () {
      expect(
        posCopiesForPrinter(
            routes: const [], documentType: 'SaleInvoice', printerIdsLower: const {}, settingsCopies: 0),
        1,
      );
      expect(
        posCopiesForPrinter(
            routes: const [], documentType: 'SaleInvoice', printerIdsLower: const {}, settingsCopies: 25),
        10,
      );
    });
  });
}
