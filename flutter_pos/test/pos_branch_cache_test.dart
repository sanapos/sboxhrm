import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sbox_pos/models/pos_product.dart';
import 'package:sbox_pos/services/api_service.dart';
import 'package:sbox_pos/services/branch_session.dart';
import 'package:sbox_pos/services/pos_sell_catalog_cache.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));
  tearDown(() => ApiService.currentBranchId = null);

  PosProduct product(num qty) =>
      PosProduct.fromJson({'id': 'p1', 'productCode': 'CF', 'name': 'Cà phê', 'basePrice': 1000, 'onHandQty': qty});

  test('Danh mục đệm riêng từng chi nhánh: đổi chi nhánh không hiện tồn của chi nhánh cũ', () async {
    final cache = PosSellCatalogCache.instance;
    ApiService.currentBranchId = 'a';
    await cache.write('s1', items: [product(9)]);
    ApiService.currentBranchId = 'b';
    expect(await cache.read('s1'), isNull);
    // Đọc bằng mã đã gắn chi nhánh (vá tồn dùng lastStoreId) không gắn thêm lần nữa.
    await cache.write('s1', items: [product(3)]);
    expect((await cache.read(cache.lastStoreId!))!.items.single.onHandQty, 3);
    cache.patchMemoryProducts('s1', {'p1'}, (_) => product(2));
    expect((await cache.read('s1'))!.items.single.onHandQty, 2);
  });

  test('Danh mục lưu trên máy giữ cờ tồn kho của thành phần combo; bản lưu của app cũ thiếu cờ thì vẫn hiện nhưng phải tải lại',
      () async {
    final dir = Directory.systemTemp.createTempSync('sbox_cache');
    addTearDown(() {
      try {
        dir.deleteSync(recursive: true);
      } on FileSystemException catch (_) {
        // Windows chưa nhả tệp vừa đọc: để đó, máy tự dọn thư mục tạm.
      }
    });
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel('plugins.flutter.io/path_provider'), (_) async => dir.path);
    final combo = PosProduct.fromJson({
      'id': 'k1', 'productCode': 'KM', 'name': 'Combo', 'productType': 'Combo', 'basePrice': 1000, 'onHandQty': 0,
      'comboLines': [
        {'componentProductId': 'm1', 'qty': 1, 'componentOnHandQty': 0, 'componentProductType': 'Goods', 'trackStock': false},
        {'componentProductId': 'd1', 'qty': 1, 'componentOnHandQty': 0, 'componentProductType': 'Service', 'trackStock': false},
        {'componentProductId': 'h1', 'qty': 1, 'componentOnHandQty': 5, 'componentProductType': 'Goods', 'trackStock': true},
      ],
    });
    final now = DateTime.now().millisecondsSinceEpoch;
    SharedPreferences.setMockInitialValues({'pos_sell_catalog_v5_moi_at': now, 'pos_sell_catalog_v5_cu_at': now});
    Map<String, dynamic> saved() => jsonDecode(jsonEncode(combo.toSellCacheJson())) as Map<String, dynamic>;
    File('${dir.path}/pos_sell_catalog_moi.json').writeAsStringSync(jsonEncode({'format': 2, 'items': [saved()]}));
    final old = saved();
    for (final c in old['comboLines'] as List) {
      (c as Map)..remove('trackStock')..remove('componentProductType');
    }
    File('${dir.path}/pos_sell_catalog_cu.json').writeAsStringSync(jsonEncode({'items': [old]}));

    final cache = PosSellCatalogCache.instance;
    final lines = (await cache.read('moi'))!.items.single.comboLines!;
    expect(lines.map((l) => l.trackStock), [false, false, true]);
    expect(lines[1].componentProductType, 'Service');
    expect(await cache.shouldSync('moi'), isFalse);
    expect((await cache.read('cu'))!.items.single.name, 'Combo');
    expect(await cache.shouldSync('cu'), isTrue);
  });

  test('Chưa cho đổi thì giữ nguyên chi nhánh; gỡ chặn thì đổi được', () async {
    final s = BranchSession.instance..usesBranches = true..currentId = 'a';
    ApiService.currentBranchId = 'a';
    Future<String?> busy() async => 'Đang thanh toán';
    s.addBeforeSwitch(busy);
    expect(await s.select('b'), 'Đang thanh toán');
    expect(ApiService.currentBranchId, 'a');
    s.removeBeforeSwitch(busy);
    expect(await s.select('b'), isNull);
    expect(ApiService.currentBranchId, 'b');
    s.clear();
  });
}
