import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zkteco_flutter_client/utils/pos_cup_label_print.dart';
import 'package:zkteco_flutter_client/utils/pos_local_printers_store.dart';
import 'package:zkteco_flutter_client/utils/pos_thermal_printer_settings.dart';

/// Máy tem LAN tắt: phiếu tem treo phải nói rõ máy nào mất kết nối, địa chỉ nào (trước chỉ «In tem ly thất bại»).
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('máy tem LAN không kết nối được → còn nguyên tem và có lý do kèm địa chỉ máy', () async {
    SharedPreferences.setMockInitialValues({});
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(const MethodChannel('plugins.it_nomads.com/flutter_secure_storage'), (_) async => null);
    await PosLocalPrintersStore.instance.saveAll([
      const PosLocalPrinterProfile(
        id: 'tem1',
        name: 'Máy tem quầy',
        kind: PosLocalPrinterKind.label,
        roles: {PosLocalPrinterRoles.kitchenLabel},
        connectionType: PosThermalConnectionType.lan,
        lanHost: '127.0.0.1',
        lanPort: 9,
      ),
    ]);
    final left = await printCupLabelsRemaining(tickets: const [
      CupLabelTicket(productName: 'Trà đào', qtyLabel: '1/2'),
      CupLabelTicket(productName: 'Trà đào', qtyLabel: '2/2'),
    ]);
    expect(left, hasLength(2));
    expect(lastCupLabelFailure, contains('Máy tem quầy'));
    expect(lastCupLabelFailure, contains('127.0.0.1:9'));
    expect(lastCupLabelFailure, contains('kiểm tra máy in đã bật'));
  });
}
