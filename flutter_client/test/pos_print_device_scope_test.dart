import 'package:flutter_test/flutter_test.dart';
import 'package:zkteco_flutter_client/models/pos_store_printer.dart';
import 'package:zkteco_flutter_client/utils/pos_kitchen_fanout.dart';
import 'package:zkteco_flutter_client/utils/pos_print_device_scope.dart';

void main() {
  group('Món gán máy nội bộ thiết bị khác (B12)', () {
    const foreignLocal = PosStorePrinter(
      id: 'L1',
      name: 'Bếp USB quầy 2',
      connectionType: 'Usb',
      isDeviceLocal: true,
      ownerDeviceId: 'DEV-B',
    );
    const cloudTwin = PosStorePrinter(id: 'C1', name: 'Bếp USB quầy 2 (Agent)', connectionType: 'Usb');

    test('máy nội bộ thiết bị khác, không có bản cloud → không tới được (không coi là chưa gán)', () {
      expect(
        PosPrintDeviceScope.isUnsharedForeignLocal(
          printer: foreignLocal,
          ownedHere: false,
          cloudTwin: foreignLocal,
        ),
        isTrue,
      );
      expect(const KitchenPrintRoute.unreachable('L1').lane, KitchenPrintLane.unreachable);
    });

    test('đã chia sẻ (có bản Agent) / máy của chính thiết bị này / máy cloud → không thuộc trường hợp này', () {
      expect(
        PosPrintDeviceScope.isUnsharedForeignLocal(
            printer: foreignLocal, ownedHere: false, cloudTwin: cloudTwin),
        isFalse,
      );
      expect(
        PosPrintDeviceScope.isUnsharedForeignLocal(
            printer: foreignLocal, ownedHere: true, cloudTwin: foreignLocal),
        isFalse,
      );
      expect(
        PosPrintDeviceScope.isUnsharedForeignLocal(
            printer: cloudTwin, ownedHere: false, cloudTwin: cloudTwin),
        isFalse,
      );
    });

    test('câu báo nêu tên máy và việc cần làm', () {
      final msg = kitchenUnreachablePrinterMessage('Bếp USB quầy 2');
      expect(msg, contains('Bếp USB quầy 2'));
      expect(msg, contains('chưa chia sẻ'));
    });
  });
}
