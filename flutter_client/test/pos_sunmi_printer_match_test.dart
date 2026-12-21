import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zkteco_flutter_client/models/pos_store_printer.dart';
import 'package:zkteco_flutter_client/utils/pos_device_identity.dart';
import 'package:zkteco_flutter_client/utils/pos_local_printers_store.dart';
import 'package:zkteco_flutter_client/utils/pos_thermal_printer_settings.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    SharedPreferences.setMockInitialValues({
      'pos_cashier_device_id': 'dev-1',
      'pos_cashier_device_id_source': 'uuid_v2',
      'pos_cashier_device_name': 'SUNMI T2',
    });
    await PosDeviceIdentity.get();
  });

  final local = PosLocalPrinterProfile(
    id: 'loc-sunmi',
    name: 'Máy in Sunmi (máy này)',
    connectionType: PosThermalConnectionType.sunmi,
  );
  PosStorePrinter store({String? owner, String name = 'Máy in Sunmi (SUNMI T2)'}) =>
      PosStorePrinter(
        id: 'store-sunmi',
        name: name,
        connectionType: 'Sunmi',
        isDeviceLocal: true,
        ownerDeviceId: owner,
      );

  test('máy Sunmi của chính máy này khớp dù máy chủ lưu tên đã đổi «(máy này)»', () {
    expect(PosLocalPrintersStore.matchesStorePrinter(local, store(owner: 'dev-1')), isTrue);
  });

  test('máy Sunmi của thiết bị khác không khớp dù cùng tên', () {
    expect(
      PosLocalPrintersStore.matchesStorePrinter(
          local, store(owner: 'dev-2', name: 'Máy in Sunmi (máy này)')),
      isFalse,
    );
  });

  test('bản ghi chưa có chủ: so tên sau khi đổi «(máy này)» thành tên thiết bị', () {
    expect(PosLocalPrintersStore.matchesStorePrinter(local, store()), isTrue);
    expect(
      PosLocalPrintersStore.matchesStorePrinter(local, store(name: 'Máy in Sunmi (Quầy 2)')),
      isFalse,
    );
  });
}
