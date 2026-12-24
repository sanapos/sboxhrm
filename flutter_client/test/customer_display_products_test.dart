import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zkteco_flutter_client/models/customer_display_models.dart';
import 'package:zkteco_flutter_client/models/pos_product.dart';
import 'package:zkteco_flutter_client/services/api_service.dart';
import 'package:zkteco_flutter_client/services/customer_display_sync.dart';
import 'package:zkteco_flutter_client/utils/customer_display_promos.dart';
import 'package:zkteco_flutter_client/widgets/pos/pos_display_products_field.dart';
import 'package:shared_preferences/shared_preferences.dart';

String _id(int i) => '0f8fad5b-d9cb-469f-a165-${i.toRadixString(16).padLeft(12, '0')}';

Map<String, dynamic> _json(int i, {bool image = true, bool active = true}) => {
      'id': _id(i),
      'productCode': 'HH$i',
      'name': 'Món $i',
      'basePrice': 1000 * i,
      'isActive': active,
      'imageUrl': image ? 'stores/a/uploads/pos-products/$i.jpg' : null,
    };

PosProduct _p(int i, {bool image = true, bool active = true}) =>
    PosProduct.fromJson(_json(i, image: image, active: active));

class _FakeApi implements ApiService {
  final requests = <String?>[];

  @override
  String getPublicFileUrl(String? path) => '';

  @override
  Future<Map<String, dynamic>> getPosProductCategories() async => {'isSuccess': true, 'data': []};

  @override
  dynamic noSuchMethod(Invocation i) {
    if (i.memberName == #getPosProducts) {
      final q = i.namedArguments[#search] as String?;
      requests.add(q);
      final page = i.namedArguments[#page] as int;
      final all = [for (var n = 1; n <= 30; n++) _json(n, image: n != 2)];
      return Future<Map<String, dynamic>>.value({
        'isSuccess': true,
        'data': {'items': page > 1 ? [] : [for (final e in all) if (q == null || e['name'] == q) e]},
      });
    }
    return super.noSuchMethod(i);
  }
}

void main() {
  test('lưu danh sách sản phẩm: giữ thứ tự, gọn, bỏ trùng và mã hỏng', () {
    final ids = [for (var i = 24; i > 0; i--) _id(i)];
    final cfg = const CustomerDisplayConfig(viewerCode: 'ABCD1234').copyWith(productIds: [...ids, ids.first, 'hỏng']);
    final json = cfg.mergeIntoExtraJson('{"sellTax":{"vatRate":8},"customerDisplay":{"mucMoi":1}}');
    expect(CustomerDisplayConfig.fromExtraJson(json).productIds, ids);
    expect(json, contains('"vatRate":8'));
    expect(json, contains('"mucMoi":1'));
    expect(CustomerDisplayConfig.packProductIds(ids).length, lessThan(600));
  });

  test('thiết lập cũ chưa có danh sách → chiếu chung', () {
    final cfg = CustomerDisplayConfig.fromExtraJson('{"customerDisplay":{"enabled":true}}');
    expect(cfg.productIds, isEmpty);
    expect(cfg.useProductImages, isTrue);
  });

  test('lấy đúng món đã chọn theo thứ tự, bỏ món ngừng bán / không ảnh / đã xóa', () async {
    final asked = <String>[];
    final got = await resolveCustomerDisplayProducts(
      [_id(5), _id(1), _id(2), _id(3), _id(9), _id(8)],
      cached: [_p(1), _p(2, image: false), _p(3, active: false), _p(4)],
      fetch: (id) async {
        asked.add(id);
        if (id == _id(8)) throw Exception('mất mạng');
        return id == _id(5) ? _p(5) : null;
      },
    );
    expect(got.map((e) => e.name), ['Món 5', 'Món 1']);
    expect(asked, [_id(5), _id(9), _id(8)]);
  });

  test('đổi danh sách → màn khách chiếu ngay danh sách mới', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    final sync = CustomerDisplaySync.instance;
    sync.applyConfig(const CustomerDisplayConfig(enabled: true, target: CustomerDisplayTarget.window));
    await sync.publish(const CustomerDisplayState(
        promoItems: [CustomerDisplayPromoItem(title: 'Cũ', imageUrl: 'cu.jpg')]));
    await sync.refreshMedia((u) => u,
        productItems: const [CustomerDisplayPromoItem(title: 'Mới', imageUrl: 'moi.jpg')]);
    expect(sync.state.promoItems.map((e) => e.title), ['Mới']);
  });

  testWidgets('hộp chọn: chạm để chọn / bỏ, món chưa có ảnh không chọn được, tìm vẫn giữ món đã chọn', (tester) async {
    tester.view.physicalSize = const Size(1280, 720);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    PosDisplayProductPick? result;
    final api = _FakeApi();
    await tester.pumpWidget(MaterialApp(
      home: Builder(
        builder: (context) => TextButton(
          onPressed: () async =>
              result = await showPosDisplayProductPicker(context, api: api, selectedIds: [_id(3)]),
          child: const Text('mở'),
        ),
      ),
    ));
    await tester.tap(find.text('mở'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.text('Đã chọn 1/24'), findsOneWidget);
    await tester.tap(find.text('Món 1'));
    await tester.tap(find.text('Món 2'));
    await tester.pump();
    expect(find.text('Đã chọn 2/24'), findsOneWidget);
    await tester.enterText(find.byType(TextField), 'Món 7');
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pumpAndSettle();
    expect(api.requests.last, 'Món 7');
    await tester.tap(find.descendant(of: find.byType(GridView), matching: find.text('Món 7')));
    await tester.pump();
    await tester.tap(find.text('Xong'));
    await tester.pumpAndSettle();
    expect(result!.ids, [_id(3), _id(1), _id(7)]);
  });

  testWidgets('điện thoại: hộp chọn chiếm cả màn, không tràn', (tester) async {
    tester.view.physicalSize = const Size(360, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(
      home: Builder(
        builder: (context) => TextButton(
          onPressed: () => showPosDisplayProductPicker(context,
              api: _FakeApi(), selectedIds: [for (var i = 1; i <= 24; i++) _id(i)]),
          child: const Text('mở'),
        ),
      ),
    ));
    await tester.tap(find.text('mở'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.text('Đã chọn đủ 24 sản phẩm'), findsOneWidget);
  });
}
