import 'package:flutter_test/flutter_test.dart';
import 'package:zkteco_flutter_client/models/pos_print_template.dart';
import 'package:zkteco_flutter_client/models/pos_print_template_v2.dart';
import 'package:zkteco_flutter_client/models/pos_store_printer.dart';
import 'package:zkteco_flutter_client/utils/pos_local_printers_store.dart';
import 'package:zkteco_flutter_client/utils/pos_print_orchestrator.dart';
import 'package:zkteco_flutter_client/utils/pos_print_template_compiler.dart';
import 'package:zkteco_flutter_client/utils/pos_print_template_runtime.dart';
import 'package:zkteco_flutter_client/utils/pos_print_template_v2_presets.dart';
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
    // Nút «In thử» trong Thiết lập dùng chung câu này — không nhắc «In lại» khi chưa có phiếu nào.
    expect(
        PosPrintOrchestrator.localPrinterUnreachableReason(
          printerName: 'QA_Tem',
          connectionType: PosThermalConnectionType.lan,
          lanHost: '192.168.1.55',
          retry: 'In thử',
        ),
        allOf(contains('192.168.1.55:9100'), endsWith('rồi bấm In thử')));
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
    expect(o.hangReason('job-x', 'QA_Bar_gia', printerId: bar.id), contains('chưa in phiếu này'));
    o.debugNoteLocalFail(bar, barProfile);
    expect(o.localFailReason('bar-local'), contains('192.168.1.50:9102'));
    expect(o.hangReason('job-x', 'QA_Bar_gia', printerId: bar.id),
        startsWith('Không kết nối được máy in QA_Bar_gia'));
    // Máy khác không bị ảnh hưởng.
    expect(o.hangReason('job-x', 'Bếp', printerId: 'OTHER'), contains('chưa in phiếu này'));
  });

  test('lệnh hỏng ở máy in hộ: phiếu treo ghi đúng lý do máy chủ trả, không ghi «chưa in sau 60 giây»', () {
    final o = PosPrintOrchestrator.instance;
    o.debugNoteJobFail('job-1', 'Không kết nối được máy in 192.168.1.50:9100');
    expect(o.hangReason('job-1', 'Bếp nóng', printerId: 'P1'), 'Không kết nối được máy in 192.168.1.50:9100 (Bếp nóng)');
    o.debugNoteJobFail('job-2', 'Máy in Bếp nóng hết giấy');
    expect(o.hangReason('job-2', 'Bếp nóng'), 'Máy in Bếp nóng hết giấy');
    // Chỉ có tên trạng thái thì dùng câu chung.
    o.debugNoteJobFail('job-3', 'Failed');
    expect(o.hangReason('job-3', 'Bếp nóng'), contains('chưa in phiếu này (Bếp nóng)'));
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

  group('I2 lỗi 9 — phiếu in lại / chuyển máy, bảng chọn máy', () {
    final tpl = PosPrintTemplateV2Presets.build(
      documentType: PosPrintDocumentTypes.kitchenSlip,
      paperSize: PosPrintPaperSizes.k80,
      printerProfile: PosPrintPrinterProfiles.genericK80,
    );
    PosPrintCompiledOutput compile({String? tag}) => PosPrintTemplateRuntime.compileKitchenSlip(
          template: tpl,
          tableName: 'Bàn 1',
          isCancel: false,
          lines: const [(name: 'Trà sữa', qty: '1', unit: null, note: null)],
          senderName: 'NV',
          orderNo: 'DH1',
          sentAt: DateTime(2026, 12, 15, 10),
          reprintTag: tag,
        );
    String text(PosPrintCompiledOutput o) => o.steps.whereType<PosPrintCompiledLine>().map((l) => l.text).join('\n');

    test('in lần đầu không có dấu; in lại / chuyển máy in dấu ở đầu phiếu (mẫu bếp mặc định)', () {
      expect(text(compile()), isNot(contains('IN LẠI')));
      expect((compile(tag: 'IN LẠI').steps.first as PosPrintCompiledLine).text, '*** IN LẠI ***');
      expect(text(compile(tag: 'CHUYỂN MÁY')), contains('*** CHUYỂN MÁY ***'));
    });

    test('dấu theo lần in đang chạy (in thẳng, Sunmi, Agent đều đọc được)', () async {
      expect(PosPrintTemplateRuntime.currentKitchenReprintTag, isNull);
      final inside = await PosPrintTemplateRuntime.withKitchenReprintTag('IN LẠI', () async {
        await Future<void>.delayed(Duration.zero);
        return text(compile());
      });
      expect(inside, contains('IN LẠI'));
      expect(PosPrintTemplateRuntime.currentKitchenReprintTag, isNull);
    });

    test('mẫu có ô tiêu đề → dấu nằm trên tiêu đề, không thêm dòng đầu', () {
      final titled = PosPrintTemplateV2(
        paperSize: tpl.paperSize,
        printerProfile: tpl.printerProfile,
        documentType: tpl.documentType,
        blocks: [
          const PosPrintBlock(type: PosPrintBlockType.field, field: 'Tieu_De_In'),
          ...tpl.blocks,
        ],
      );
      final out = PosPrintTemplateRuntime.compileKitchenSlip(
        template: titled,
        tableName: 'Bàn 1',
        isCancel: false,
        lines: const [(name: 'Trà sữa', qty: '1', unit: null, note: null)],
        senderName: 'NV',
        orderNo: 'DH1',
        sentAt: DateTime(2026, 12, 15, 10),
        reprintTag: 'CHUYỂN MÁY',
      );
      expect(text(out), contains('PHIẾU CHẾ BIẾN — CHUYỂN MÁY'));
      expect(text(out), isNot(contains('*** CHUYỂN MÁY ***')));
    });

    test('máy hóa đơn LAN nội bộ vẫn có trong bảng chọn khi cửa hàng có máy bếp LAN', () {
      const kitchen = PosStorePrinter(
        id: 'K', name: 'QA_Bep_gia', connectionType: 'Lan', lanHost: '192.168.1.5', lanPort: 9101);
      const invoice = PosStorePrinter(
        id: 'HD', name: 'Máy in nhiệt nội bộ', connectionType: 'Lan', lanHost: '127.0.0.1',
        isDeviceLocal: true, ownerDeviceId: 'dev-1');
      const clone = PosStorePrinter(
        id: 'K-LOCAL', name: '[Nội bộ] QA_Bep_gia', connectionType: 'Lan', lanHost: '10.0.0.9',
        lanPort: 9101, isDeviceLocal: true, ownerDeviceId: 'dev-1');
      final ids = PosPrintOrchestrator.uniquePrintersForPicker(
        [kitchen, invoice, clone],
        deviceId: 'dev-1',
      ).map((p) => p.id).toSet();
      expect(ids, {'K', 'HD'});
    });
  });
}
