import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:zkteco_flutter_client/utils/pos_local_printers_store.dart';
import 'package:zkteco_flutter_client/utils/pos_printer_auto_detect.dart';
import 'package:zkteco_flutter_client/utils/pos_thermal_printer_settings.dart';
import 'package:zkteco_flutter_client/utils/pos_usb_printer.dart';
import 'package:zkteco_flutter_client/utils/pos_windows_spooler.dart';

const _offline = PosWinSpool.attrWorkOffline;

List<PosUsbDevice> _devs(List<PosWinPrinter> p) => PosUsbPrinter.windowsDevices(p);

List<PosLocalPrinterProfile> _plan(
  List<PosWinPrinter> printers, {
  List<PosLocalPrinterProfile> existing = const [],
  Set<String> ignored = const {},
}) {
  var n = 0;
  return PosPrinterAutoDetect.planNewProfiles(
    existing: existing,
    devices: _devs(printers),
    isSunmiDevice: false,
    sunmiHasCutter: false,
    storeHasKitchenPrinter: false,
    ignored: ignored,
    newId: () => 'auto_${n++}',
  );
}

PosLocalPrinterProfile _saved(String id, String name) => PosLocalPrinterProfile(
      id: id,
      name: name,
      connectionType: PosThermalConnectionType.usb,
      usbDeviceName: 'win:$name|$name',
      roles: const {PosLocalPrinterRoles.saleInvoice},
    );

void main() {
  final onWindows = Platform.isWindows;

  group('Quy tắc hàng đợi', () {
    PosWinJobStep step(int? job, {int blocked = 0, int waited = 0}) => PosWinSpoolRules.nextStep(
          jobStatus: job,
          blockedFor: Duration(seconds: blocked),
          waited: Duration(seconds: waited),
          blockedLimit: const Duration(seconds: 5),
          totalLimit: const Duration(seconds: 25),
        );

    test('Lệnh rời hàng đợi / Printed = xong; kẹt quá hạn = hủy', () {
      expect(step(null), PosWinJobStep.done);
      expect(step(PosWinSpool.jobPrinted), PosWinJobStep.done);
      expect(step(PosWinSpool.jobPrinting), PosWinJobStep.wait);
      expect(step(PosWinSpool.jobOffline, blocked: 2), PosWinJobStep.wait);
      expect(step(PosWinSpool.jobOffline, blocked: 5), PosWinJobStep.cancel);
      expect(step(0, waited: 25), PosWinJobStep.cancel);
      expect(step(PosWinSpool.jobDeleting), PosWinJobStep.deleted);
    });

    test('Chỉ coi là «chưa in» khi gỡ được lệnh và máy in chưa nhận', () {
      expect(PosWinSpoolRules.afterCancel(removed: true, startedPrinting: false), PosWinPrintOutcome.notSent);
      expect(PosWinSpoolRules.afterCancel(removed: true, startedPrinting: true), PosWinPrintOutcome.maybePrinted);
      expect(PosWinSpoolRules.afterCancel(removed: false, startedPrinting: false), PosWinPrintOutcome.maybePrinted);
    });

    test('Lý do rõ: hết giấy, ngoại tuyến, tạm dừng', () {
      String? r({int job = 0, int st = 0, int at = 0}) =>
          PosWinSpoolRules.jobReason(jobStatus: job, printerStatus: st, attributes: at);
      expect(r(job: PosWinSpool.jobPaperOut), contains('hết giấy'));
      expect(r(st: PosWinSpool.printerDoorOpen), contains('Nắp'));
      expect(r(at: _offline), contains('ngoại tuyến'));
      expect(r(st: PosWinSpool.printerPaused), contains('tạm dừng'));
      expect(r(job: PosWinSpool.jobPrinting), isNull);
      // «Hết giấy» còn sót từ lần in trước không được chặn trước khi gửi.
      expect(PosWinSpoolRules.precheckReason(status: PosWinSpool.printerPaperOut, attributes: 0), isNull);
    });
  });

  group('Danh sách máy in', () {
    test('Bỏ máy in ảo, giữ máy nhiệt và máy văn phòng', () {
      final d = _devs(const [
        PosWinPrinter(name: 'Microsoft Print to PDF', driver: 'Microsoft Print To PDF', port: 'PORTPROMPT:'),
        PosWinPrinter(name: 'Microsoft XPS Document Writer', port: 'PORTPROMPT:'),
        PosWinPrinter(name: 'Fax', port: 'SHRFAX:'),
        PosWinPrinter(name: 'OneNote (Desktop)', port: 'nul:'),
        PosWinPrinter(name: 'AnyDesk Printer', port: 'AD_Port'),
        PosWinPrinter(name: 'XP-80C', driver: 'XP-80C', port: 'USB001'),
        PosWinPrinter(name: 'Quầy', driver: 'Generic / Text Only', port: 'USB002'),
        PosWinPrinter(name: 'HP LaserJet M12', driver: 'HP LaserJet M12', port: 'USB003'),
      ]);
      expect(d.map((e) => e.deviceName), ['XP-80C', 'Quầy', 'HP LaserJet M12']);
    });
  });

  group('Tự nhận máy in', () {
    test('Máy nhiệt đầu tiên nhận hóa đơn, máy văn phòng không tự cài', () {
      final r = _plan(const [
        PosWinPrinter(name: 'HP LaserJet Printer', driver: 'HP Universal Printing', port: 'USB003'),
        PosWinPrinter(name: 'Quầy', driver: 'XP-80C', port: 'USB001'),
      ]);
      expect(r, hasLength(1));
      expect(r.first.usbDeviceName, 'win:Quầy|Quầy');
      expect(r.first.name, 'Máy in Quầy');
      expect(r.first.paperSize, 'K80');
      expect(r.first.hasRole(PosLocalPrinterRoles.saleInvoice), isTrue);
    });

    test('Máy 58 mm lấy khổ K58; máy tem nhận vai tem', () {
      expect(_plan(const [PosWinPrinter(name: 'XP-58', driver: 'XP-58', port: 'USB001')]).first.paperSize, 'K58');
      final t = _plan(const [PosWinPrinter(name: 'Xprinter XP-365B', driver: 'Xprinter XP-365B', port: 'USB001')]);
      expect(t.first.kind, PosLocalPrinterKind.label);
    });

    test('Máy đang rút cáp, máy đã xóa trong app, máy trùng IP LAN: không cài', () {
      expect(_plan(const [PosWinPrinter(name: 'XP-80C', port: 'USB001', attributes: _offline)]), isEmpty);
      expect(_plan(const [PosWinPrinter(name: 'XP-80C', port: 'USB001')], ignored: {'win:XP-80C'}), isEmpty);
      const lan = PosLocalPrinterProfile(
        id: 'lan',
        name: 'Quầy',
        connectionType: PosThermalConnectionType.lan,
        lanHost: '192.168.1.8',
        roles: {PosLocalPrinterRoles.saleInvoice},
      );
      expect(_plan(const [PosWinPrinter(name: 'XP-80C', port: 'IP_192.168.1.8')], existing: [lan]), isEmpty);
      // .89 không phải .8
      expect(_plan(const [PosWinPrinter(name: 'XP-80C', port: '192.168.1.89')], existing: [lan]), hasLength(1));
    });

    test('Đã cài rồi thì lượt quét sau không thêm trùng; khóa xóa đọc được tên có dấu hai chấm', () {
      final p = const [PosWinPrinter(name: 'XP-80C', port: 'USB001')];
      expect(_plan(p, existing: _plan(p)), isEmpty);
      expect(PosPrinterAutoDetect.savedKey('win:XP-80C|XP-80C'), 'win:XP-80C');
      expect(PosPrinterAutoDetect.savedKey('1046:20497:SN1|/dev/x'), '1046:20497');
    });
  });

  group('Cắm sang cổng USB khác', () {
    List<({String id, String? savedRaw})> prof(List<PosLocalPrinterProfile> l) =>
        [for (final p in l) (id: p.id, savedRaw: p.usbDeviceName)];

    test('Windows tạo «XP-80C (Copy 1)», máy cũ ngoại tuyến → dùng máy mới', () {
      final m = PosUsbPrinter.matchProfilesExclusive(prof([_saved('a', 'XP-80C')]), _devs(const [
        PosWinPrinter(name: 'XP-80C', port: 'USB001', attributes: _offline),
        PosWinPrinter(name: 'XP-80C (Copy 1)', port: 'USB002'),
      ]));
      expect(m['a']?.deviceName, 'XP-80C (Copy 1)');
    });

    test('Bản sao đang thuộc máy khác trong app → không lấy, giữ máy cũ', () {
      final m = PosUsbPrinter.matchProfilesExclusive(prof([_saved('a', 'XP-80C'), _saved('b', 'XP-80C (Copy 1)')]),
          _devs(const [
        PosWinPrinter(name: 'XP-80C', port: 'USB001', attributes: _offline),
        PosWinPrinter(name: 'XP-80C (Copy 1)', port: 'USB002'),
      ]));
      expect(m['a']?.deviceName, 'XP-80C');
      expect(m['b']?.deviceName, 'XP-80C (Copy 1)');
    });

    test('Máy đang bật thì giữ nguyên dù có bản sao', () {
      final m = PosUsbPrinter.matchProfilesExclusive(prof([_saved('a', 'XP-80C')]), _devs(const [
        PosWinPrinter(name: 'XP-80C', port: 'USB001'),
        PosWinPrinter(name: 'XP-80C (Copy 1)', port: 'USB002'),
      ]));
      expect(m['a']?.deviceName, 'XP-80C');
    });
  });

  group('Gọi Windows thật', () {
    // flutter_test_config.dart để danh sách máy in trống cho mọi bài thử; nhóm này cần máy in thật.
    setUp(() => PosWindowsSpooler.debugPrinterInfos = null);
    tearDown(() => PosWindowsSpooler.debugPrinterInfos = const []);

    test('Liệt kê máy in + mở được máy in', () async {
      final printers = await PosWindowsSpooler.listPrinters();
      expect(printers, isNotEmpty);
      expect(await PosWindowsSpooler.canOpen('Không có máy in này 123'), isFalse);
      final def = await PosWindowsSpooler.defaultPrinter();
      if (def != null) expect(printers, contains(def));
      for (final d in await PosUsbPrinter.listDevices()) {
        expect(PosUsbPrinter.matchInList([d], d.savedRef)?.deviceName, d.deviceName);
        expect(PosUsbPrinter.matchInList([d], d.stableId)?.deviceName, d.deviceName);
      }
    });

    test('Không gửi byte rỗng / máy in không tồn tại', () async {
      final r = await PosWindowsSpooler.printRaw('Không có máy in này 123', [0x1B, 0x40]);
      expect(r.outcome, PosWinPrintOutcome.notSent);
      expect((await PosWindowsSpooler.printRaw('x', const [])).outcome, PosWinPrintOutcome.notSent);
    });

    test('In qua hàng đợi thật ra tệp: chờ xong mới báo đã in, byte giữ nguyên', () async {
      const xps = 'Microsoft XPS Document Writer';
      if (!(await PosWindowsSpooler.listPrinters()).contains(xps)) return markTestSkipped('Không có $xps');
      final dir = await Directory.systemTemp.createTemp('sbox_spool');
      final out = File('${dir.path}\\phieu.bin');
      final bytes = [for (var i = 0; i < 20000; i++) i & 0xFF];
      final r = await PosWindowsSpooler.printRaw(xps, bytes, docName: 'SBOX test «phiếu»', outputFile: out.path);
      expect(r.outcome, PosWinPrintOutcome.printed, reason: r.reason);
      expect(await out.readAsBytes(), bytes);
      await dir.delete(recursive: true);
    });
  }, skip: onWindows ? false : 'Chỉ chạy trên Windows');
}
