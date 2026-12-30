import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zkteco_flutter_client/models/pos_sale_order.dart';
import 'package:zkteco_flutter_client/models/pos_store_printer.dart';
import 'package:zkteco_flutter_client/screens/pos/setup_wizard/pos_setup_printers.dart';
import 'package:zkteco_flutter_client/utils/pos_kitchen_fanout.dart';
import 'package:zkteco_flutter_client/utils/pos_kitchen_print.dart';
import 'package:zkteco_flutter_client/utils/pos_local_printers_store.dart';
import 'package:zkteco_flutter_client/utils/pos_print_orchestrator.dart';
import 'package:zkteco_flutter_client/utils/pos_print_problem.dart';
import 'package:zkteco_flutter_client/utils/pos_printer_auto_detect.dart';

/// Cửa hàng chỉ có máy in bếp gắn riêng ở thiết bị khác (chưa chia sẻ): trước đây phiếu bếp vẫn được gửi lên máy chủ
/// cho máy đó — không ai nhận, nằm «Hàng đợi in» mãi, «In lại» lại gửi vào đúng chỗ cũ.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(const MethodChannel('plugins.it_nomads.com/flutter_secure_storage'), (_) async => null);
  });

  PosStorePrinter foreign(String id, String name) => PosStorePrinter(
        id: id,
        name: name,
        connectionType: 'Usb',
        isDeviceLocal: true,
        ownerDeviceId: 'MAY-KHAC',
        documentTypes: const ['KitchenSlip', 'KitchenVoid'],
      );

  test('chỉ có máy in riêng của thiết bị khác → phiếu treo ngay kèm việc cần làm, không ghim vào máy kia', () async {
    PosPrintOrchestrator.instance.debugPrinters = [foreign('L1', 'Máy in XP-80C'), foreign('L2', 'Máy in Sunmi (T2)')];
    final failed = <({String id, String? error, int lines})>[];
    final sw = Stopwatch()..start();
    final ok = await printKitchenCompactSlip(
      tableName: 'Bàn 2',
      isCancel: false,
      lines: [KitchenTicketLine(productName: 'Cuộn bụng cá hồi bơ', qty: 1)],
      senderName: 'demo',
      orderNo: 'HD001',
      showFeedback: false,
      onPrinterFailed: ({required printerId, required printerName, required lines, String? errorMessage}) =>
          failed.add((id: printerId, error: errorMessage, lines: lines.length)),
    );
    expect(ok, isFalse);
    expect(failed, hasLength(1));
    expect(failed.single.id, isEmpty, reason: 'không ghim máy của thiết bị khác — «In lại» phải tự chọn lại máy');
    expect(failed.single.error, kitchenNoSharedPrinterMessage);
    expect(failed.single.lines, 1);
    expect(sw.elapsed, lessThan(const Duration(seconds: 20)), reason: 'không chờ Agent 120 giây');
  });

  test('quán chưa có máy in phiếu kho: một lần «Báo kho» chỉ giữ một phiếu, mỗi mặt hàng một lần', () async {
    PosPrintOrchestrator.instance.debugPrinters = [];
    final order = PosSaleOrder(id: 'o1', orderNo: 'HD1', status: 'Completed', lines: [
      PosSaleOrderLine(productId: 'a', productName: 'Bia Sapporo', qty: 2, unitPrice: 30000),
      PosSaleOrderLine(productId: 'b', productName: 'Trà đào', qty: 1, unitPrice: 25000),
    ]);
    final result = await printWarehouseSlipForOrder(order: order);
    expect(result.anySuccess, isFalse);
    final slip = result.toPendingJobs(order: order).single;
    expect(slip.errorMessage, warehouseNoPrinterMessage);
    expect([for (final l in slip.lines) l.productName], ['Bia Sapporo', 'Trà đào']);
  });

  test('màn «Bắt đầu bán hàng»: máy in riêng của thiết bị khác không tính là đã có máy nhận Báo bếp', () async {
    PosPrintOrchestrator.instance.debugPrinters = [foreign('L1', 'Máy in XP-80C')];
    expect((await loadPosSetupPrinterSummary(forceRefresh: false)).hasKitchen, isFalse);
    PosPrintOrchestrator.instance.debugPrinters = [
      const PosStorePrinter(id: 'S1', name: 'Máy bếp', connectionType: 'Lan', lanHost: '192.168.1.89', documentTypes: ['KitchenSlip']),
    ];
    expect((await loadPosSetupPrinterSummary(forceRefresh: false)).hasKitchen, isTrue);
  });

  test('máy in nhiệt đầu tiên thêm tay nhận đủ việc; bếp đã có máy dùng chung thì không giành', () {
    expect(
      PosPrinterAutoDetect.receiptRolesFor(others: const [], storeHasKitchenPrinter: false),
      containsAll([PosLocalPrinterRoles.saleInvoice, PosLocalPrinterRoles.kitchenSlip, PosLocalPrinterRoles.kitchenVoid]),
    );
    expect(
      PosPrinterAutoDetect.receiptRolesFor(others: const [], storeHasKitchenPrinter: true),
      isNot(contains(PosLocalPrinterRoles.kitchenSlip)),
    );
  });
}
