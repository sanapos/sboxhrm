import 'package:flutter_test/flutter_test.dart';
import 'package:zkteco_flutter_client/models/pos_store_printer.dart';
import 'package:zkteco_flutter_client/utils/pos_print_orchestrator.dart';

PosStorePrinter _p(Map<String, dynamic> j) => PosStorePrinter.fromJson(j);

void main() {
  // Tạm tính ở T1 ra cả máy USB của D2: vai trò Hóa đơn của máy nội bộ D2 chỉ dành cho D2.
  final sunmiT1 = _p({
    'id': 'sunmi-t1', 'name': 'Máy in Sunmi', 'connectionType': 'Sunmi',
    'ownerDeviceId': 't1', 'documentTypes': ['SaleInvoice'],
  });
  final d2Local = _p({
    'id': 'd2-local', 'name': '[Nội bộ] Xprinter', 'connectionType': 'Usb',
    'usbDeviceName': '/dev/bus/usb/001/002', 'isDeviceLocal': true,
    'ownerDeviceId': 'd2', 'documentTypes': ['SaleInvoice', 'KitchenSlip'],
  });
  final d2Cloud = _p({
    'id': 'd2-cloud', 'name': 'Xprinter USB', 'connectionType': 'Usb',
    'usbDeviceName': '/dev/bus/usb/001/002', 'documentTypes': ['KitchenSlip'],
  });
  final orch = PosPrintOrchestrator.instance;

  setUp(() => orch.debugPrinters = [sunmiT1, d2Local, d2Cloud]);

  List<String> ids(List<PosStorePrinter> l) => [for (final p in l) p.id];

  test('máy có máy hóa đơn riêng: bỏ máy nội bộ của máy khác', () {
    expect(ids(orch.resolveCloudPrinters('SaleInvoice', ownDeviceOnly: 't1')), ['sunmi-t1']);
  });

  test('máy không có máy hóa đơn (web/A7): vẫn gửi sang máy của máy khác như cũ', () {
    expect(ids(orch.resolveCloudPrinters('SaleInvoice')), containsAll(['sunmi-t1', 'd2-cloud']));
  });

  test('máy cloud tự có vai trò Hóa đơn vẫn giữ', () {
    orch.debugPrinters = [
      sunmiT1,
      d2Local,
      _p({
        'id': 'd2-cloud', 'name': 'Xprinter USB', 'connectionType': 'Usb',
        'usbDeviceName': '/dev/bus/usb/001/002', 'documentTypes': ['SaleInvoice'],
      }),
    ];
    expect(ids(orch.resolveCloudPrinters('SaleInvoice', ownDeviceOnly: 't1')),
        containsAll(['sunmi-t1', 'd2-cloud']));
  });

  test('máy nội bộ của chính máy này vẫn tính', () {
    expect(ids(orch.resolveCloudPrinters('SaleInvoice', ownDeviceOnly: 'd2')),
        containsAll(['sunmi-t1', 'd2-cloud']));
  });
}
