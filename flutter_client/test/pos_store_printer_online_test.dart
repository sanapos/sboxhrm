import 'package:flutter_test/flutter_test.dart';
import 'package:zkteco_flutter_client/models/pos_store_printer.dart';

PosStorePrinter _p(String health, Duration ago) => PosStorePrinter.fromJson({
      'id': 'p1', 'name': 'Máy bếp', 'connectionType': 'Lan', 'healthStatus': health,
      // Máy chủ trả giờ quốc tế không kèm «Z».
      'lastSeenAt': DateTime.now().toUtc().subtract(ago).toIso8601String().replaceAll('Z', ''),
    });

void main() {
  test('Máy in dùng chung: trạm in ghi «thấy máy» 2 phút một lần vẫn là đang bật', () {
    expect(_p('Online', const Duration(seconds: 5)).isOnline, isTrue);
    expect(_p('Busy', const Duration(seconds: 125)).isOnline, isTrue);
  });

  test('Máy in dùng chung: mất tăm quá lâu hoặc trạm in báo mất kết nối thì là tắt', () {
    expect(_p('Online', const Duration(minutes: 5)).isOnline, isFalse);
    expect(_p('Offline', const Duration(seconds: 5)).isOnline, isFalse);
  });
}
