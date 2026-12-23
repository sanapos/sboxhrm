import 'package:flutter_test/flutter_test.dart';
import 'package:zkteco_flutter_client/models/pos_store_printer.dart';
import 'package:zkteco_flutter_client/utils/pos_local_printers_store.dart';
import 'package:zkteco_flutter_client/utils/pos_printer_auto_detect.dart';
import 'package:zkteco_flutter_client/utils/pos_printer_transport.dart';
import 'package:zkteco_flutter_client/utils/pos_thermal_printer_settings.dart';
import 'package:zkteco_flutter_client/utils/pos_usb_printer.dart';

const full = {
  PosLocalPrinterRoles.saleInvoice,
  PosLocalPrinterRoles.endOfDay,
  PosLocalPrinterRoles.stockIssue,
  PosLocalPrinterRoles.kitchenSlip,
  PosLocalPrinterRoles.kitchenVoid,
};
const noKitchen = {
  PosLocalPrinterRoles.saleInvoice,
  PosLocalPrinterRoles.endOfDay,
  PosLocalPrinterRoles.stockIssue,
};
const kitchenOnly = {PosLocalPrinterRoles.kitchenSlip, PosLocalPrinterRoles.kitchenVoid};

PosUsbDevice usb({
  required String path,
  int vid = 0x0416,
  int pid = 0x5011,
  String? product,
  String? serial,
  bool printerClass = true,
}) =>
    PosUsbDevice(
      deviceName: path,
      vendorId: vid,
      productId: pid,
      deviceId: 1,
      stableId: '$vid:$pid:${serial ?? ''}',
      displayName: product ?? 'USB',
      productName: product,
      serialNumber: serial,
      isPrinterClass: printerClass,
    );

List<PosLocalPrinterProfile> plan({
  List<PosLocalPrinterProfile> existing = const [],
  List<PosUsbDevice> devices = const [],
  bool sunmi = false,
  /// null = có máy in trong đúng khi là máy Sunmi.
  bool? sunmiReady,
  bool cutter = false,
  bool storeHasKitchen = false,
  Set<String> ignored = const {},
  List<PosUsbDevice>? skipped,
}) {
  var n = 0;
  return PosPrinterAutoDetect.planNewProfiles(
    existing: existing,
    devices: devices,
    isSunmiDevice: sunmi,
    sunmiPrinterReady: sunmiReady ?? sunmi,
    sunmiHasCutter: cutter,
    storeHasKitchenPrinter: storeHasKitchen,
    ignored: ignored,
    newId: () => 'id${n++}',
    onSkipped: skipped?.add,
  );
}

void main() {
  group('Sunmi', () {
    test('máy cầm tay (không dao cắt) → máy hóa đơn K58, nhận luôn báo bếp', () {
      final r = plan(sunmi: true);
      expect(r, hasLength(1));
      expect(r.first.connectionType, PosThermalConnectionType.sunmi);
      expect(r.first.paperSize, 'K58');
      // Máy in trong là máy duy nhất: nhận đủ Hóa đơn, Tổng kết, Báo kho, Báo bếp, Hủy bếp.
      expect(r.first.roles, full);
    });

    test('máy hãng Sunmi nhưng không thấy máy in trong → KHÔNG cài mò', () {
      expect(plan(sunmi: true, sunmiReady: false), isEmpty);
    });

    test('Sunmi không có máy in trong, cắm một máy USB → máy USB nhận đủ', () {
      final r = plan(sunmi: true, sunmiReady: false, devices: [
        usb(path: '/dev/bus/usb/001/005', product: 'XP-80C'),
      ]);
      expect(r.single.connectionType, PosThermalConnectionType.usb);
      expect(r.single.roles, full);
    });

    test('Sunmi + máy nhiệt USB → chỉ một máy hóa đơn, máy USB làm bếp', () {
      final r = plan(sunmi: true, devices: [usb(path: '/dev/bus/usb/001/005', product: 'XP-80C')]);
      expect(r, hasLength(2));
      expect(r[0].connectionType, PosThermalConnectionType.sunmi);
      expect(r[0].roles, noKitchen);
      expect(r[1].roles, kitchenOnly);
    });

    test('Sunmi đã cài đủ vai, cắm thêm máy USB → máy USB làm bếp, không thêm hóa đơn thứ hai', () {
      const s = PosLocalPrinterProfile(
          id: 'a', name: 'S', connectionType: PosThermalConnectionType.sunmi, roles: full);
      final r = plan(sunmi: true, existing: [s], devices: [usb(path: '/dev/bus/usb/001/005')]);
      expect(r.single.roles, kitchenOnly);
    });

    test('Sunmi + máy tem USB → Sunmi vẫn đủ vai, máy tem chỉ in tem', () {
      final r = plan(sunmi: true, devices: [usb(path: '/dev/bus/usb/001/006', product: 'XP-365B')]);
      expect(r[0].roles, full);
      expect(r[1].isLabel, isTrue);
      expect(r[1].roles.every(PosLocalPrinterRoles.labelRoles.contains), isTrue);
    });

    test('máy in trong hiện cả trên USB → không thêm trùng', () {
      final r = plan(sunmi: true, devices: [
        usb(path: '/dev/bus/usb/001/002', vid: 0x0525, pid: 0xA4A8, product: 'Gadget Printer'),
      ]);
      expect(r.single.connectionType, PosThermalConnectionType.sunmi);
      expect(r.single.roles, full);
    });

    test('trạng thái máy in trong: hết giấy vẫn là có máy in, NO_PRINTER thì không', () {
      expect(PosPrinterTransport.sunmiStatusMeansPrinter('READY'), isTrue);
      expect(PosPrinterTransport.sunmiStatusMeansPrinter('OUT_OF_PAPER'), isTrue);
      expect(PosPrinterTransport.sunmiStatusMeansPrinter('NO_PRINTER_DETECTED'), isFalse);
      for (final s in [null, '', 'ERROR', 'OFFLINE', 'UNKNOWN', 'ABNORMAL_COMMUNICATION']) {
        expect(PosPrinterTransport.sunmiStatusMeansPrinter(s), isNull, reason: '$s');
      }
      expect(PosPrinterTransport.sunmiPrinterIdLooksReal('N302D1234567'), isTrue);
      for (final s in [null, '', 'NOT FOUND', 'null', '0000']) {
        expect(PosPrinterTransport.sunmiPrinterIdLooksReal(s), isFalse, reason: '$s');
      }
    });

    test('đã có máy nhiệt nội bộ nhận báo bếp → máy Sunmi không giành báo bếp', () {
      const kitchenLan = PosLocalPrinterProfile(
        id: 'k',
        name: 'Bếp LAN',
        connectionType: PosThermalConnectionType.lan,
        lanHost: '192.168.1.230',
        roles: {PosLocalPrinterRoles.kitchenSlip},
      );
      final r = plan(sunmi: true, existing: [kitchenLan]);
      expect(r, hasLength(1));
      expect(r.first.roles, noKitchen);
    });

    test('cửa hàng đã có máy in bếp (cloud/Agent) → máy Sunmi không giành báo bếp', () {
      // Báo bếp ưu tiên máy nội bộ: giành vai là phiếu về máy cầm tay, bếp không nhận nữa.
      final r = plan(sunmi: true, storeHasKitchen: true);
      expect(r, hasLength(1));
      expect(r.first.roles, noKitchen);
    });

    test('Sunmi T2 có dao cắt → K80', () {
      expect(plan(sunmi: true, cutter: true).first.paperSize, 'K80');
    });

    test('đã có máy Sunmi / đã xóa / đã có máy hóa đơn khác → không thêm', () {
      const sunmiProfile = PosLocalPrinterProfile(
          id: 'a', name: 'S', connectionType: PosThermalConnectionType.sunmi);
      const lanInvoice = PosLocalPrinterProfile(
          id: 'b', name: 'LAN', connectionType: PosThermalConnectionType.lan, lanHost: '1.2.3.4');
      expect(plan(sunmi: true, existing: [sunmiProfile]), isEmpty);
      expect(plan(sunmi: true, ignored: {PosPrinterAutoDetect.sunmiIgnoreKey}), isEmpty);
      expect(plan(sunmi: true, existing: [lanInvoice]), isEmpty);
    });
  });

  group('USB', () {
    test('không cắm gì vào USB → không cài máy nào', () {
      expect(plan(), isEmpty);
    });

    test('thiết bị USB ghi được nhưng không phải máy in → không cài', () {
      // Có bulk OUT như máy in; trước đây bị cài thành «Máy in … (USB)» nhận hóa đơn.
      for (final d in [
        // Máy Android cắm vào POS (đúng thiết bị thấy trên Sunmi T2 ngày 23/12/2026).
        usb(path: '/dev/bus/usb/001/002', vid: 0x05C6, pid: 0x904E, product: 'Android', printerClass: false),
        usb(path: '/dev/bus/usb/001/003', vid: 0x12D1, pid: 0x1506, product: 'HUAWEI Mobile', printerClass: false),
        usb(path: '/dev/bus/usb/001/004', vid: 0x0483, pid: 0x5740, product: 'STM32 Virtual ComPort', printerClass: false),
        usb(path: '/dev/bus/usb/001/005', vid: 0x1A86, pid: 0x7523, product: 'USB Serial', printerClass: false),
        usb(path: '/dev/bus/usb/001/006', vid: 0x0781, pid: 0x5567, product: 'Cruzer Blade', printerClass: false),
        usb(path: '/dev/bus/usb/001/007', vid: 0x0FE6, pid: 0x9700, product: 'USB 2.0 10/100M Ethernet Adaptor', printerClass: false),
        usb(path: '/dev/bus/usb/001/008', vid: 0x28E9, pid: 0x0289, printerClass: false),
      ]) {
        expect(plan(devices: [d]), isEmpty, reason: d.productName ?? 'không tên');
      }
    });

    test('máy in dùng lớp USB riêng của hãng nhưng tên ghi rõ → vẫn cài', () {
      for (final name in ['USB Printer', 'XP-80C', 'POS80', 'Rongta RP80', 'TM-T82', 'GP-L80160']) {
        final r = plan(devices: [usb(path: '/dev/bus/usb/001/005', product: name, printerClass: false)]);
        expect(r.single.roles, full, reason: name);
      }
    });

    test('đã có máy hóa đơn + máy bếp → máy nhiệt nữa không tự cài, có báo', () {
      const cur = PosLocalPrinterProfile(
        id: 'cur',
        name: 'Quầy',
        connectionType: PosThermalConnectionType.usb,
        usbDeviceName: '1046:20497:SN1|/dev/bus/usb/001/005',
        roles: full,
      );
      final skipped = <PosUsbDevice>[];
      final d = usb(path: '/dev/bus/usb/001/007', vid: 0x28E9, pid: 0x0289, product: 'ZY-80');
      expect(
        plan(existing: [cur], devices: [usb(path: '/dev/bus/usb/001/005', serial: 'SN1'), d], skipped: skipped),
        isEmpty,
      );
      expect(skipped, [d]);
    });

    test('máy người dùng tự thêm (không mang lớp máy in) đang cắm vẫn giữ vai hóa đơn', () {
      const cur = PosLocalPrinterProfile(
        id: 'tay',
        name: 'Máy tự thêm',
        connectionType: PosThermalConnectionType.usb,
        usbDeviceName: '6790:29987:|/dev/bus/usb/001/005',
      );
      final r = plan(existing: [cur], devices: [
        usb(path: '/dev/bus/usb/001/005', vid: 0x1A86, pid: 0x7523, product: 'USB Serial', printerClass: false),
        usb(path: '/dev/bus/usb/001/007', product: 'XP-80C'),
      ]);
      expect(r.single.roles, kitchenOnly);
    });

    test('máy nhiệt cắm vào → máy hóa đơn K80, nhận hãng Xprinter', () {
      final r = plan(devices: [usb(path: '/dev/bus/usb/001/005', product: 'XP-80C')]);
      expect(r, hasLength(1));
      expect(r.first.kind, PosLocalPrinterKind.receipt);
      expect(r.first.paperSize, 'K80');
      // Máy duy nhất → đủ chức năng, không chỉ Hóa đơn.
      expect(r.first.roles, full);
      expect(r.first.printerBrand, PosThermalPrinterBrand.xprinter);
      expect(r.first.usbDeviceName, '1046:20497:|/dev/bus/usb/001/005');
    });

    test('máy tem (XP-365B) → máy in tem 50×30', () {
      final r = plan(devices: [usb(path: '/dev/bus/usb/001/006', product: 'XP-365B')]);
      expect(r.first.kind, PosLocalPrinterKind.label);
      expect(r.first.labelTemplateId, 'roll_1_50x30');
      expect(r.first.roles.contains(PosLocalPrinterRoles.barcodeLabel), isTrue);
      expect(r.first.roles.contains(PosLocalPrinterRoles.saleInvoice), isFalse);
    });

    test('đã có máy hóa đơn → máy nhiệt thứ hai làm máy bếp', () {
      final r = plan(devices: [
        usb(path: '/dev/bus/usb/001/005', product: 'XP-80C'),
        usb(path: '/dev/bus/usb/001/007', vid: 0x28E9, pid: 0x0289, product: 'ZY-80'),
      ]);
      expect(r, hasLength(2));
      expect(r[0].roles, noKitchen);
      expect(r[1].roles, kitchenOnly);
    });

    test('máy LAN / máy USB cũ đã rút có vai trò hóa đơn → máy cắm USB vẫn là máy hóa đơn', () {
      // Giống C20: «Bếp LAN» có Hóa đơn + «xprinter usb» cũ (khác model, đang rút).
      const lan = PosLocalPrinterProfile(
        id: 'lan',
        name: 'Bếp LAN',
        connectionType: PosThermalConnectionType.lan,
        lanHost: '192.168.1.230',
      );
      const oldUsb = PosLocalPrinterProfile(
        id: 'old',
        name: 'xprinter usb',
        connectionType: PosThermalConnectionType.usb,
        usbDeviceName: '1626:1:|/dev/bus/usb/003/003',
      );
      final r = plan(
        existing: [lan, oldUsb],
        devices: [usb(path: '/dev/bus/usb/004/002', vid: 1155, pid: 22339, serial: '012345678AB')],
      );
      expect(r, hasLength(1));
      expect(r.first.roles, contains(PosLocalPrinterRoles.saleInvoice));
      expect(r.first.paperSize, 'K80');
    });

    test('đã có máy hóa đơn USB đang cắm → máy USB mới làm máy bếp', () {
      const cur = PosLocalPrinterProfile(
        id: 'cur',
        name: 'Quầy',
        connectionType: PosThermalConnectionType.usb,
        usbDeviceName: '1046:20497:SN1|/dev/bus/usb/001/005',
      );
      final r = plan(existing: [cur], devices: [
        usb(path: '/dev/bus/usb/001/005', serial: 'SN1'),
        usb(path: '/dev/bus/usb/001/007', vid: 0x28E9, pid: 0x0289, product: 'ZY-80'),
      ]);
      expect(r, hasLength(1));
      expect(r.first.roles.contains(PosLocalPrinterRoles.kitchenSlip), isTrue);
    });

    test('rút ra cắm cổng khác (không serial) → không tạo máy trùng', () {
      const existing = PosLocalPrinterProfile(
        id: 'x',
        name: 'Máy in Xprinter (USB)',
        connectionType: PosThermalConnectionType.usb,
        usbDeviceName: '1046:20497:|/dev/bus/usb/001/005',
      );
      final r = plan(existing: [existing], devices: [usb(path: '/dev/bus/usb/002/009')]);
      expect(r, isEmpty);
      final m = PosUsbPrinter.matchProfilesExclusive(
        [(id: 'x', savedRaw: existing.usbDeviceName)],
        [usb(path: '/dev/bus/usb/002/009')],
      );
      expect(m['x']?.deviceName, '/dev/bus/usb/002/009');
    });

    test('máy đã xóa tay (cùng VID/PID) → không tự thêm lại', () {
      expect(
        plan(devices: [usb(path: '/dev/bus/usb/001/005')], ignored: {'1046:20497'}),
        isEmpty,
      );
    });

    test('bỏ máy quét mã (HID) / không có cổng in', () {
      const hid = PosUsbDevice(
        deviceName: '/dev/bus/usb/001/003',
        vendorId: 0x05E0,
        productId: 0x1200,
        deviceId: 3,
        stableId: '1504:4608:',
        displayName: 'Scanner',
        isHid: true,
        canPrint: false,
      );
      expect(plan(devices: [hid]), isEmpty);
    });
  });

  test('định danh USB bỏ đường dẫn cổng', () {
    expect(
      PosLocalPrintersStore.usbIdentity('1046:20497:|/dev/bus/usb/001/005'),
      PosLocalPrintersStore.usbIdentity('1046:20497:|/dev/bus/usb/002/009'),
    );
  });

  group('Cài lại app: lấy lại máy đã lưu trên máy chủ', () {
    PosStorePrinter srv(String id, String conn, {String? usbName}) => PosStorePrinter.fromJson({
          'id': id,
          'name': id,
          'connectionType': conn,
          'usbDeviceName': usbName,
          'isActive': true,
          'isDeviceLocal': true,
        });

    test('máy in trong Sunmi → đúng bản Sunmi', () {
      final p = plan(sunmi: true).single;
      expect(
        PosPrinterAutoDetect.serverMatchFor(p, [srv('lan', 'Lan'), srv('s', 'Sunmi')])?.id,
        's',
      );
      expect(PosPrinterAutoDetect.serverMatchFor(p, [srv('lan', 'Lan')]), isNull);
    });

    test('USB: đổi cổng / chưa đọc được serial vẫn nhận ra; hai máy cùng model thì không đoán', () {
      final p = plan(devices: [usb(path: '/dev/bus/usb/002/009')]).single;
      expect(
        PosPrinterAutoDetect.serverMatchFor(
            p, [srv('a', 'Usb', usbName: '1046:20497:SN1|/dev/bus/usb/001/005')])?.id,
        'a',
      );
      expect(
        PosPrinterAutoDetect.serverMatchFor(p, [
          srv('a', 'Usb', usbName: '1046:20497:SN1|/dev/bus/usb/001/005'),
          srv('b', 'Usb', usbName: '1046:20497:SN2|/dev/bus/usb/001/006'),
        ]),
        isNull,
      );
      expect(
        PosPrinterAutoDetect.serverMatchFor(
            p, [srv('c', 'Usb', usbName: '1155:22339:|/dev/bus/usb/001/005')]),
        isNull,
      );
    });

    test('khác serial là máy khác', () {
      final p = plan(devices: [usb(path: '/dev/bus/usb/002/009', serial: 'SN9')]).single;
      expect(
        PosPrinterAutoDetect.serverMatchFor(
            p, [srv('a', 'Usb', usbName: '1046:20497:SN1|/dev/bus/usb/001/005')]),
        isNull,
      );
    });
  });

  group('Máy đã tự cài từ bản cũ nhận thêm chức năng', () {
    const sunmi = PosLocalPrinterProfile(
      id: 'auto_sunmi_builtin',
      name: 'Máy in Sunmi (máy này)',
      connectionType: PosThermalConnectionType.sunmi,
      roles: {PosLocalPrinterRoles.saleInvoice},
    );
    const usbAuto = PosLocalPrinterProfile(
      id: 'auto_1_0',
      name: 'Máy in Xprinter (USB)',
      connectionType: PosThermalConnectionType.usb,
      usbDeviceName: '1046:20497:|/dev/bus/usb/001/005',
      roles: {PosLocalPrinterRoles.saleInvoice},
    );

    PosLocalPrinterProfile? up(
      List<PosLocalPrinterProfile> existing, {
      bool storeHasKitchen = false,
      Set<String> kitchenDone = const {},
      Set<String> reportDone = const {},
      Set<String> restored = const {},
    }) =>
        PosPrinterAutoDetect.planRoleUpgrade(
          existing: existing,
          storeHasKitchenPrinter: storeHasKitchen,
          kitchenDone: kitchenDone,
          reportDone: reportDone,
          restored: restored,
        );

    test('máy duy nhất (Sunmi / iMin / USB tự cài) chỉ có Hóa đơn → đủ chức năng', () {
      expect(up([sunmi])?.roles, full);
      expect(up([sunmi.copyWith(connectionType: PosThermalConnectionType.imin)])?.roles, full);
      expect(up([usbAuto])?.roles, full);
    });

    test('cửa hàng đã có máy in bếp → thêm Tổng kết, Báo kho, không giành bếp', () {
      expect(up([sunmi], storeHasKitchen: true)?.roles, noKitchen);
    });

    test('máy khác trên thiết bị đã nhận bếp → không giành bếp', () {
      const kitchenUsb = PosLocalPrinterProfile(
        id: 'k',
        name: 'Bếp USB',
        connectionType: PosThermalConnectionType.usb,
        usbDeviceName: '/dev/bus/usb/001/002',
        roles: {PosLocalPrinterRoles.kitchenSlip},
      );
      expect(up([sunmi, kitchenUsb])?.roles, noKitchen);
    });

    test('đã thêm một lần rồi người dùng bỏ → không thêm lại', () {
      expect(up([sunmi], kitchenDone: {sunmi.id}, reportDone: {sunmi.id}), isNull);
      expect(up([sunmi], kitchenDone: {sunmi.id})?.roles, noKitchen);
    });

    test('người dùng đã tự chọn Tổng kết mà bỏ Báo kho → giữ ý người dùng', () {
      final p = sunmi.copyWith(roles: {
        PosLocalPrinterRoles.saleInvoice,
        PosLocalPrinterRoles.endOfDay,
        ...kitchenOnly,
      });
      expect(up([p]), isNull);
    });

    test('vừa khôi phục, đã có Tổng kết nhưng không có bếp → giữ nguyên', () {
      final p = sunmi.copyWith(roles: noKitchen);
      expect(up([p], restored: {p.id}), isNull);
    });

    test('máy tắt / máy tem / máy USB, LAN người dùng tự thêm / không nhận Hóa đơn → không đụng', () {
      expect(up([sunmi.copyWith(enabled: false)]), isNull);
      expect(up([sunmi.copyWith(roles: const {})]), isNull);
      const manual = PosLocalPrinterProfile(
        id: 'u',
        name: 'Máy in Xprinter (USB)',
        connectionType: PosThermalConnectionType.usb,
        usbDeviceName: '/dev/bus/usb/001/003',
        roles: {PosLocalPrinterRoles.saleInvoice},
      );
      expect(up([manual]), isNull);
      expect(up([manual.copyWith(connectionType: PosThermalConnectionType.lan)]), isNull);
    });
  });
}
