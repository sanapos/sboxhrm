import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sbox_pos/models/pos_product.dart';
import 'package:sbox_pos/services/api_service.dart';
import 'package:sbox_pos/services/pos_network_monitor.dart';
import 'package:sbox_pos/services/pos_sell_catalog_cache.dart';
import 'package:sbox_pos/utils/pos_purchase_product_lookup.dart';
import 'package:sbox_pos/utils/pos_saved_catalog.dart';
import 'package:sbox_pos/widgets/pos/pos_purchase_product_search_bar.dart';

/// Bán lúc mất mạng: quét mã / gõ tìm phải ra hàng từ danh mục đã lưu trên máy.
class _Api implements ApiService {
  int calls = 0;

  @override
  Future<Map<String, dynamic>> lookupPosSellItem(String code) async {
    calls++;
    return {'isSuccess': false, 'errorKind': 'network'};
  }

  @override
  Map<String, String>? get imageAuthHeaders => null;

  @override
  String getFileUrl(String path) => path;

  @override
  Map<String, String>? imageHeadersFor(String url) => null;

  @override
  dynamic noSuchMethod(Invocation invocation) => Future.value(<String, dynamic>{'isSuccess': false, 'errorKind': 'network'});
}

void main() {
  PosProduct make(Map<String, dynamic> m) => PosProduct.fromJson({'basePrice': 10000, 'productType': 0, 'isActive': true, 'onHandQty': 9, 'reservedQty': 0, ...m});
  final items = [
    make({
      'id': 'p1', 'productCode': 'SP000123', 'name': 'Nước suối Lavie', 'barcode': '8934567890123',
      'units': [
        {'id': 'u1', 'unitName': 'Chai', 'isBaseUnit': true, 'conversionRate': 1},
        {'id': 'u2', 'unitName': 'Thùng', 'conversionRate': 24, 'basePrice': 220000, 'barcode': '18934567890120'},
      ],
    }),
    make({
      'id': 'p2', 'productCode': 'AO', 'name': 'Áo thun cổ tròn', 'variantCount': 2,
      'variants': [
        {'id': 'v1', 'skuCode': 'AO-M', 'name': 'M', 'basePrice': 99000, 'onHandQty': 3, 'isActive': true},
        {'id': 'v2', 'skuCode': 'AO-L', 'name': 'L', 'barcode': '036000291452', 'basePrice': 99000, 'onHandQty': 3, 'isActive': true},
      ],
    }),
    make({'id': 'p3', 'productCode': 'TC01', 'name': 'Cam sành', 'scalePlu': '25', 'allowDecimalQty': true, 'baseUnitName': 'Kg'}),
    make({'id': 'p4', 'productCode': 'TC02', 'name': 'Cam xoàn'}),
  ];

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await PosSellCatalogCache.instance.write('st-luu', items: items);
  });
  tearDown(() => PosNetworkMonitor.instance.reachable.value = true);

  test('tra đúng mã như máy chủ: biến thể, thùng, mã vạch lệch số 0 đầu, mã cân', () {
    expect(PosSavedCatalog.byCode(items, 'ao-m')?.variantId, 'v1');
    expect(PosSavedCatalog.byCode(items, '0036000291452')?.variantId, 'v2', reason: 'UPC-A 12 số quét ra EAN-13');
    final box = PosSavedCatalog.byCode(items, '18934567890120');
    expect((box?.product.id, box?.unitId, box?.unitLabel), ('p1', 'u2', 'Thùng'));
    expect(PosSavedCatalog.byCode(items, '8934567890123')?.product.id, 'p1');
    expect(PosSavedCatalog.byCode(items, '00025')?.product.id, 'p3');
    expect(PosSavedCatalog.byCode(items, '99999999'), isNull);
    expect(PosSavedCatalog.search(items, 'cam').map((p) => p.id), ['p3', 'p4']);
  });

  test('bản lưu trên máy giữ mã vạch thùng và mã cân', () {
    final back = [for (final p in items) PosProduct.fromJson(p.toSellCacheJson())];
    expect(PosSavedCatalog.byCode(back, '18934567890120')?.unitId, 'u2');
    expect(PosSavedCatalog.byCode(back, '25')?.product.id, 'p3');
  });

  Future<BuildContext> screen(WidgetTester t) async {
    late BuildContext ctx;
    await t.pumpWidget(MaterialApp(home: Scaffold(body: Builder(builder: (c) {
      ctx = c;
      return const SizedBox();
    }))));
    return ctx;
  }

  testWidgets('quét mã lúc mất mạng: ra đúng hàng, không mở hộp thêm hàng mới', (t) async {
    final ctx = await screen(t), api = _Api();
    PosNetworkMonitor.instance.reachable.value = false;
    var pick = await lookupOrPickPosProduct(ctx, api, '18934567890120', notifyNotFound: true);
    expect((pick?.product.id, pick?.unitId), ('p1', 'u2'));
    expect(api.calls, 0, reason: 'biết đang mất mạng thì khỏi đợi máy chủ hết giờ');

    // Mạng vừa đứt, máy chưa biết: gọi hỏng thì tra tại máy.
    PosNetworkMonitor.instance.reachable.value = true;
    pick = await lookupOrPickPosProduct(ctx, api, '8934567890123', notifyNotFound: true);
    expect((pick?.product.id, api.calls), ('p1', 1));

    PosNetworkMonitor.instance.reachable.value = false;
    pick = await lookupOrPickPosProduct(ctx, api, '4901234567894', notifyNotFound: true);
    await t.pump(const Duration(milliseconds: 300));
    expect(pick, isNull);
    expect(find.byType(BottomSheet), findsNothing);
    expect(find.byType(Dialog), findsNothing);
    await t.pump(const Duration(seconds: 10));
  });

  testWidgets('gõ tìm ở thanh trên lúc mất mạng: có gợi ý', (t) async {
    t.view.physicalSize = const Size(1366, 768);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    PosNetworkMonitor.instance.reachable.value = false;
    final got = <PosPurchaseLookupPick>[];
    await t.pumpWidget(MaterialApp(home: Scaffold(body: PosPurchaseProductSearchBar(api: _Api(), onPick: got.add, sellMode: true))));
    await t.enterText(find.byType(TextField).first, 'cam');
    await t.pump(const Duration(milliseconds: 400));
    await t.pump(const Duration(milliseconds: 100));
    expect(find.textContaining('Cam sành'), findsWidgets);
    expect(find.textContaining('Cam xoàn'), findsWidgets);
    expect(find.textContaining('Lavie'), findsNothing);
    await t.tap(find.textContaining('Cam sành').first);
    await t.pump(const Duration(milliseconds: 400));
    expect(got.single.product.id, 'p3');
    await t.pumpWidget(const SizedBox());
    await t.pump(const Duration(seconds: 1));
  });

  test('Mỗi lần nhận số mới là một dấu khác, kể cả khi nhiều lần rơi vào cùng một nhịp đồng hồ', () async {
    final cache = PosSellCatalogCache.instance, marks = <String>{};
    for (var i = 0; i < 300; i++) {
      await cache.write('st-luu', items: items);
      marks.add(cache.mark);
    }
    expect(marks.length, 300);
    final mark = cache.mark;
    cache.patchMemoryProducts('st-luu', {'p3'}, (p) => make({'id': 'p3', 'name': p.name, 'onHandQty': 8}));
    expect(cache.mark, mark, reason: 'máy này tự trừ thì dấu giữ nguyên');
  });
}
