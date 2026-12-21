import 'package:flutter_test/flutter_test.dart';
import 'package:zkteco_flutter_client/models/pos_store_printer.dart';
import 'package:zkteco_flutter_client/utils/pos_print_orchestrator.dart';
import 'package:zkteco_flutter_client/utils/pos_store_printer_mapper.dart';

/// Món gán máy «Bếp A» của chi nhánh khác: danh sách máy in khi bán chỉ có máy dùng chung + chi nhánh
/// đang thao tác → phải in ra máy cùng mã ở chi nhánh này (aliasPrinterIds), không rơi về bếp mặc định.
void main() {
  const kitchenB1 = PosStorePrinter(
    id: 'P-B1-KA',
    name: 'Bếp A (CN1)',
    connectionType: 'Lan',
    branchId: 'BR-1',
    slotCode: 'KitchenA',
    aliasPrinterIds: ['P-B2-KA', 'p-b3-ka'],
  );
  const sharedKa = PosStorePrinter(
    id: 'P-SHARED-KA',
    name: 'Bếp A (chung)',
    connectionType: 'Lan',
    slotCode: 'KitchenA',
    aliasPrinterIds: ['P-B2-KA'],
  );
  const bar = PosStorePrinter(id: 'P-BAR', name: 'Bar', connectionType: 'Lan');

  test('id có trong danh sách → đúng máy đó', () {
    expect(findPrinterByIdOrAlias([kitchenB1, bar], 'P-BAR')?.id, 'P-BAR');
    expect(findPrinterByIdOrAlias([kitchenB1, bar], ' p-b1-ka ')?.id, 'P-B1-KA');
  });

  test('id máy chi nhánh khác → máy cùng mã ở chi nhánh này (không phân biệt hoa thường)', () {
    expect(findPrinterByIdOrAlias([bar, kitchenB1], 'p-b2-ka')?.id, 'P-B1-KA');
    expect(findPrinterByIdOrAlias([bar, kitchenB1], 'P-B3-KA')?.id, 'P-B1-KA');
  });

  test('cùng mã ở máy dùng chung và máy riêng chi nhánh → ưu tiên máy riêng chi nhánh', () {
    expect(findPrinterByIdOrAlias([sharedKa, kitchenB1], 'P-B2-KA')?.id, 'P-B1-KA');
    expect(findPrinterByIdOrAlias([kitchenB1, sharedKa], 'P-B2-KA')?.id, 'P-B1-KA');
  });

  test('máy gốc có trong danh sách thắng alias', () {
    const b2 = PosStorePrinter(id: 'P-B2-KA', name: 'Bếp A (CN2)', connectionType: 'Lan');
    expect(findPrinterByIdOrAlias([kitchenB1, b2], 'P-B2-KA')?.id, 'P-B2-KA');
  });

  test('không thấy cả hai → null / giữ id cũ (rơi về máy bếp mặc định như trước)', () {
    expect(findPrinterByIdOrAlias([kitchenB1, bar], 'P-UNKNOWN'), isNull);
    expect(findPrinterByIdOrAlias([kitchenB1], ''), isNull);
    expect(findPrinterByIdOrAlias([kitchenB1], null), isNull);
    expect(resolvePrinterAliasId([kitchenB1, bar], 'P-UNKNOWN'), 'P-UNKNOWN');
    expect(resolvePrinterAliasId([kitchenB1, bar], 'P-B2-KA'), 'P-B1-KA');
    expect(resolvePrinterAliasId([kitchenB1], null), isNull);
  });

  test('orchestrator tra máy theo id gán món dùng alias', () {
    final o = PosPrintOrchestrator.instance;
    o.debugPrinters = [bar, kitchenB1];
    expect(o.printerByIdExact('P-B2-KA')?.id, 'P-B1-KA');
    expect(o.printerById('P-B2-KA')?.id, 'P-B1-KA');
    expect(o.resolveAliasPrinterId('P-B2-KA'), 'P-B1-KA');
    expect(o.printerByIdExact('P-NONE'), isNull);
    o.debugPrinters = const [];
  });

  test('đọc trường chi nhánh / mã máy in từ API', () {
    final p = PosStorePrinter.fromJson({
      'id': 'X',
      'name': 'Bếp',
      'connectionType': 'Lan',
      'branchId': 'BR-9',
      'branchName': 'Chi nhánh 9',
      'slotCode': 'BartenderB',
      'aliasPrinterIds': ['A1', null, '', 'A2'],
    });
    expect(p.branchId, 'BR-9');
    expect(p.branchName, 'Chi nhánh 9');
    expect(p.slotCode, 'BartenderB');
    expect(p.aliasPrinterIds, ['A1', 'A2']);
    final shared = PosStorePrinter.fromJson({'id': 'Y', 'name': 'Chung', 'branchId': null});
    expect(shared.branchId, isNull);
    expect(shared.aliasPrinterIds, isEmpty);
    // Bản lưu cũ không gửi phạm vi chi nhánh / mã — máy chủ giữ nguyên.
    expect(p.toSaveJson().containsKey('branchScope'), isFalse);
    expect(p.toSaveJson().containsKey('slotCode'), isFalse);
  });

  test('danh sách mã máy in dự phòng giống máy chủ (12 mã)', () {
    expect(PosPrinterSlotCode.fallback.map((c) => c.code), [
      'KitchenA', 'KitchenB', 'KitchenC', 'KitchenD',
      'BartenderA', 'BartenderB', 'BartenderC', 'BartenderD',
      'StampA', 'StampB', 'StampC', 'StampD',
    ]);
    expect(PosPrinterSlotCode.labelOf('kitchena'), 'Bếp A');
    expect(PosPrinterSlotCode.labelOf('BartenderD'), 'Pha chế D');
    expect(PosPrinterSlotCode.byCode('StampC')?.isLabelLane, isTrue);
    expect(PosPrinterSlotCode.fromJson({'code': 'KitchenB'}).label, 'Bếp B');
    expect(PosPrinterSlotCode.fromJson({'code': 'KitchenB', 'label': 'Bếp 2', 'lane': 'Kitchen'}).lane, 'kitchen');
  });
}
