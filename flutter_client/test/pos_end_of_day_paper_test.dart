import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zkteco_flutter_client/models/pos_store_printer.dart';
import 'package:zkteco_flutter_client/utils/pos_end_of_day_print.dart';
import 'package:zkteco_flutter_client/utils/pos_print_device_scope.dart';
import 'package:zkteco_flutter_client/utils/pos_print_orchestrator.dart';
import 'package:zkteco_flutter_client/utils/pos_thermal_printer_settings.dart';

/// Khách báo 24/12: phiếu tổng kết phải theo khổ giấy của máy in đã cài, không theo «Bill K58» đặt sẵn trên màn.
PosStorePrinter _printer(String id, String paper, List<String> docs, {String? owner}) => PosStorePrinter.fromJson({
      if (owner != null) 'isDeviceLocal': true,
      if (owner != null) 'ownerDeviceId': owner,
      'id': id,
      'name': id,
      'connectionType': 'Lan',
      'lanHost': '$id.local', // khác địa chỉ, trùng là bị gộp thành một máy
      'paperSize': paper,
      'isActive': true,
      'documentTypes': docs,
    });

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    PosPrintOrchestrator.instance.debugPrinters = [];
  });

  Future<void> local(String paper) async {
    await PosThermalPrinterSettings(
      enabled: true,
      connectionType: PosThermalConnectionType.lan,
      lanHost: '192.168.1.60',
      paperSize: paper,
    ).save();
  }

  test('chỉ in máy cài ở đây; máy của máy khác chỉ khi ở đây không có máy in', () async {
    final o = PosPrintOrchestrator.instance;
    final me = await PosPrintDeviceScope.myDeviceId();
    const eod = PosCloudDocumentTypes.endOfDayReport;
    Future<List<String>> ids() async =>
        [for (final p in await o.resolvePrintersForThisDevice(eod)) p.id]..sort();
    o.debugPrinters = [
      _printer('t1', 'K58', [eod], owner: 'may-khac'),
      _printer('chung', 'K80', [eod]),
      _printer('t2', 'K80', [eod], owner: me),
    ];
    expect(await ids(), ['chung', 't2']);
    o.debugPrinters = [_printer('t1', 'K58', [eod], owner: 'may-khac')];
    expect(await ids(), ['t1']);
    await local('K80');
    expect(await ids(), isEmpty);
    expect(await resolvePosEndOfDayBillFormat(), PosEndOfDayPrintFormat.bill80);
  });

  test('chưa cài máy in thì để người dùng tự chọn khổ', () async {
    expect(await resolvePosEndOfDayBillFormat(), isNull);
  });

  test('theo khổ máy in cục bộ', () async {
    await local('K80');
    expect(await resolvePosEndOfDayBillFormat(), PosEndOfDayPrintFormat.bill80);
    await local('K58');
    expect(await resolvePosEndOfDayBillFormat(), PosEndOfDayPrintFormat.bill58);
  });

  test('máy gán vai trò tổng kết thắng máy cục bộ; máy hóa đơn là sau cùng', () async {
    await local('K58');
    PosPrintOrchestrator.instance.debugPrinters = [
      _printer('hoa-don', 'K58', [PosCloudDocumentTypes.saleInvoice]),
      _printer('tong-ket', 'K80', [PosCloudDocumentTypes.endOfDayReport]),
    ];
    expect(await resolvePosEndOfDayBillFormat(), PosEndOfDayPrintFormat.bill80);
    SharedPreferences.setMockInitialValues({});
    PosPrintOrchestrator.instance.debugPrinters = [
      _printer('hoa-don', 'K80', [PosCloudDocumentTypes.saleInvoice]),
    ];
    expect(await resolvePosEndOfDayBillFormat(), PosEndOfDayPrintFormat.bill80);
  });
}
