import 'package:flutter_test/flutter_test.dart';
import 'package:zkteco_flutter_client/models/pos_store_printer.dart';
import 'package:zkteco_flutter_client/utils/pos_local_printers_store.dart';
import 'package:zkteco_flutter_client/utils/pos_print_orchestrator.dart';
import 'package:zkteco_flutter_client/utils/pos_thermal_printer_settings.dart';
import 'package:zkteco_flutter_client/widgets/pos/pos_pending_warehouse_print_sheet.dart';

/// Phiếu bếp treo của máy LAN nội bộ trên chính thiết bị (I2 thử máy thật, lỗi 1 + 2).
void main() {
  const bar = PosStorePrinter(
    id: 'BAR-LOCAL',
    name: 'QA_Bar_gia',
    connectionType: 'Lan',
    lanHost: '192.168.1.50',
    lanPort: 9102,
    isDeviceLocal: true,
    ownerDeviceId: 'T2',
  );
  const barProfile = PosLocalPrinterProfile(
    id: 'loc-bar',
    name: 'Bar',
    connectionType: PosThermalConnectionType.lan,
    lanHost: '192.168.1.50',
    lanPort: 9102,
  );

  test('lý do: máy LAN trên thiết bị này không kết nối được → nói rõ IP:cổng, không «bật Chia sẻ»', () {
    final why = PosPrintOrchestrator.localPrinterUnreachableReason(
      printerName: 'QA_Bar_gia',
      connectionType: PosThermalConnectionType.lan,
      lanHost: '192.168.1.50',
      lanPort: 9102,
    );
    expect(why, contains('Không kết nối được máy in QA_Bar_gia (192.168.1.50:9102)'));
    expect(why, isNot(contains('Chia sẻ')));
    expect(PosPrintOrchestrator.isLocalUnreachableReason(why), isTrue);
    expect(
      PosPrintOrchestrator.isLocalUnreachableReason(
          'Không thiết bị nào nhận máy QA_Bar_gia — bật «Chia sẻ máy in»'),
      isFalse,
    );
    expect(PosPrintOrchestrator.isLocalUnreachableReason(null), isFalse);
  });

  test('phiếu treo mang lý do in thẳng lỗi thay cho «không thiết bị nào nhận»', () {
    final o = PosPrintOrchestrator.instance;
    expect(o.hangReason('job-x', 'QA_Bar_gia', printerId: bar.id), contains('Chưa in sau 60s'));
    o.debugNoteLocalFail(bar, barProfile);
    expect(o.localFailReason('bar-local'), contains('192.168.1.50:9102'));
    expect(o.hangReason('job-x', 'QA_Bar_gia', printerId: bar.id),
        startsWith('Không kết nối được máy in QA_Bar_gia'));
    // Máy khác không bị ảnh hưởng.
    expect(o.hangReason('job-x', 'Bếp', printerId: 'OTHER'), contains('Chưa in sau 60s'));
  });

  test('máy nội bộ không chia sẻ → không có đường cloud; đã chia sẻ (bản Agent) → có', () {
    final o = PosPrintOrchestrator.instance;
    o.debugPrinters = [bar];
    expect(o.hasNoCloudRoute(bar), isTrue);
    const twin = PosStorePrinter(
      id: 'BAR-CLOUD',
      name: 'QA_Bar_gia (in hộ)',
      connectionType: 'Lan',
      requiresAgent: true,
      sharedFromPrinterId: 'BAR-LOCAL',
    );
    o.debugPrinters = [bar, twin];
    expect(o.hasNoCloudRoute(bar), isFalse);
    // Máy cửa hàng (không phải máy nội bộ) luôn có thể có Agent.
    expect(o.hasNoCloudRoute(twin), isFalse);
    o.debugPrinters = [];
  });

  test('«In lại» chỉ xếp lại lệnh cloud → câu «đã gửi», không phải «thành công»', () {
    expect(PendingPrintRetryResult.values, hasLength(3));
    expect(kPendingRetrySentMessage, contains('Đã gửi lại lệnh in'));
    expect(kPendingRetrySentMessage, isNot(contains('thành công')));
  });
}
