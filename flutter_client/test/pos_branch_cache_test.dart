import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zkteco_flutter_client/models/pos_product.dart';
import 'package:zkteco_flutter_client/services/api_service.dart';
import 'package:zkteco_flutter_client/services/branch_session.dart';
import 'package:zkteco_flutter_client/services/pos_sell_catalog_cache.dart';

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

  test('Lưu danh mục trên máy giữ số thứ tự món: món vừa tải lại không bị xếp xuống cuối lưới', () {
    PosProduct p(int i) => PosProduct.fromJson({'id': 'p$i', 'productCode': 'M$i', 'name': 'Món $i', 'basePrice': 1000, 'sortOrder': i});
    final list = [p(3), for (var i = 0; i < 3; i++) PosProduct.fromJson(p(i).toSellCacheJson()), PosProduct.fromJson(p(4).toSellCacheJson())]
      ..sort((a, b) => a.sortOrder.compareTo(b.sortOrder));
    expect([for (final x in list) x.name], [for (var i = 0; i < 5; i++) 'Món $i']);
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
