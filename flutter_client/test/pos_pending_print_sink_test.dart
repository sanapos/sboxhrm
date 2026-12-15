import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zkteco_flutter_client/utils/pos_cup_label_print.dart';
import 'package:zkteco_flutter_client/utils/pos_kitchen_print.dart';
import 'package:zkteco_flutter_client/utils/pos_pending_print_sink.dart';
import 'package:zkteco_flutter_client/utils/pos_pending_print_store.dart';

PendingKitchenPrintJob _kitchen(String id) => PendingKitchenPrintJob(
      id: id,
      isCancel: false,
      tableName: 'Bàn 1',
      senderName: 'Thu ngân',
      lines: const [KitchenTicketLine(productName: 'Phở', qty: 1)],
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    PosPendingPrintSink.instance.resetForTest();
  });

  test('không có màn bán đang mở → phiếu treo ghi thẳng xuống kho (B4)', () async {
    final sink = PosPendingPrintSink.instance;
    await sink.addKitchen(_kitchen('kitchen_hang_1'), storeId: 'S1');
    await sink.addKitchen(_kitchen('kitchen_hang_2'), storeId: 'S1');
    await sink.addCup(
      PendingCupLabelPrintJob(id: 'cup_hang_1', tickets: [const CupLabelTicket(productName: 'Trà')]),
      storeId: 'S1',
    );
    final snap = await PosPendingPrintStore.load(storeId: 'S1');
    expect(snap.kitchen.map((j) => j.id), ['kitchen_hang_2', 'kitchen_hang_1']);
    expect(snap.cups.single.id, 'cup_hang_1');
    // Cửa hàng khác không thấy.
    expect((await PosPendingPrintStore.load(storeId: 'S2')).isEmpty, isTrue);
  });

  test('gỡ bản ghi tạm (WAL) khi màn đã đóng', () async {
    final sink = PosPendingPrintSink.instance;
    await sink.addKitchen(_kitchen('kitchen_wal_1'), storeId: 'S1');
    await sink.addKitchen(_kitchen('kitchen_hang_9'), storeId: 'S1');
    await sink.removeKitchen('kitchen_wal_1', storeId: 'S1');
    final snap = await PosPendingPrintStore.load(storeId: 'S1');
    expect(snap.kitchen.map((j) => j.id), ['kitchen_hang_9']);
  });

  test('có màn bán đang mở cùng cửa hàng → giao cho màn đó, không ghi đĩa', () async {
    final got = <String>[];
    final removed = <String>[];
    final l = PosPendingPrintListener(
      storeId: () => 's1',
      onKitchen: (j) => got.add(j.id),
      onCup: (j) => got.add(j.id),
      onSale: (j) => got.add(j.id),
      onRemoveKitchen: removed.add,
    );
    final sink = PosPendingPrintSink.instance..attach(l);
    await sink.addKitchen(_kitchen('k1'), storeId: 'S1');
    await sink.removeKitchen('w1', storeId: 'S1');
    // Khác cửa hàng → đĩa.
    await sink.addKitchen(_kitchen('k2'), storeId: 'S2');
    expect(got, ['k1']);
    expect(removed, ['w1']);
    expect((await PosPendingPrintStore.load(storeId: 'S1')).isEmpty, isTrue);
    expect((await PosPendingPrintStore.load(storeId: 'S2')).kitchen.single.id, 'k2');

    // Màn đóng (detach) → quay về ghi đĩa.
    sink.detach(l);
    await sink.addKitchen(_kitchen('k3'), storeId: 'S1');
    expect((await PosPendingPrintStore.load(storeId: 'S1')).kitchen.single.id, 'k3');
  });
}
