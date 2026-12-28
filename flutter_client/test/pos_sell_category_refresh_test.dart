import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zkteco_flutter_client/models/pos_product.dart';
import 'package:zkteco_flutter_client/services/api_service.dart';
import 'package:zkteco_flutter_client/services/pos_sell_catalog_cache.dart';
import 'package:zkteco_flutter_client/utils/pos_sell_stock_patch.dart';
import 'package:zkteco_flutter_client/utils/screen_refresh_notifier.dart';
import 'package:zkteco_flutter_client/widgets/pos/pos_sell_product_grid.dart';

/// Nhập Excel / thêm nhóm ở nơi khác: thanh nhóm ở màn bán phải có nhóm mới mà không cần mở lại app.
class _Api implements ApiService {
  List<Map<String, dynamic>> cats = [];
  String? lastCategory;
  double onHand = 47.55, reserved = 0;
  List<Map<String, dynamic>>? items;
  Completer<void>? catGate;
  bool offline = false;

  @override
  Future<Map<String, dynamic>> getPosProductCategories() async {
    await catGate?.future;
    return offline ? {'isSuccess': false} : {'isSuccess': true, 'data': [...cats]};
  }

  @override
  Future<Map<String, dynamic>> getPosSellProducts({
    String? search,
    String? categoryId,
    bool categoryIncludeChildren = true,
    int page = 1,
    int pageSize = 48,
    DateTime? updatedSince,
  }) async {
    lastCategory = categoryId;
    if (offline) return {'isSuccess': false};
    return {
      'isSuccess': true,
      'data': {
        'total': items?.length ?? 1,
        'sellableTotal': items?.length ?? 1,
        'serverTime': DateTime.now().toUtc().toIso8601String(),
        'items': items ?? [
          {'id': 'p1', 'productCode': 'SP1', 'name': 'Bánh quy', 'basePrice': 10000, 'productType': 0, 'isActive': true, 'categoryId': 'c1',
            'onHandQty': onHand, 'reservedQty': reserved, 'allowDecimalQty': true},
        ],
      },
    };
  }

  @override
  Map<String, String>? get imageAuthHeaders => null;

  @override
  String getFileUrl(String path) => path;

  @override
  Map<String, String>? imageHeadersFor(String url) => null;

  @override
  dynamic noSuchMethod(Invocation invocation) => Future.value(<String, dynamic>{'isSuccess': false});
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  Future<void> settle(WidgetTester t) async {
    for (var i = 0; i < 15; i++) {
      await t.pump(const Duration(milliseconds: 200));
    }
  }

  testWidgets('nhóm hàng mới hiện ngay sau khi nhập, đổi tên / xóa ở nơi khác thì cập nhật', (t) async {
    t.view.physicalSize = const Size(1366, 768);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    final api = _Api();
    await t.pumpWidget(MaterialApp(home: Scaffold(body: PosSellProductGrid(api: api, onPick: (_) {}, storeId: 'st-1'))));
    await settle(t);
    expect(find.text('Bánh kẹo'), findsNothing);

    api.cats = [
      {'id': 'c1', 'name': 'Bánh kẹo'},
      {'id': 'c2', 'name': 'Trái cây'},
    ];
    ScreenRefreshNotifier.posSellProductGrid.value++;
    await settle(t);
    expect(find.text('Bánh kẹo'), findsOneWidget);
    expect(find.text('Trái cây'), findsOneWidget);

    await t.tap(find.text('Trái cây'));
    await settle(t);

    // App nằm nền, máy khác đổi tên nhóm 1 và xóa nhóm đang chọn → mở lại là thấy, lưới về «Tất cả».
    api.cats = [
      {'id': 'c1', 'name': 'Bánh ngọt'},
    ];
    for (final s in const [AppLifecycleState.inactive, AppLifecycleState.hidden, AppLifecycleState.paused, AppLifecycleState.hidden, AppLifecycleState.inactive, AppLifecycleState.resumed]) {
      t.binding.handleAppLifecycleStateChanged(s);
    }
    await settle(t);
    expect(find.text('Bánh ngọt'), findsOneWidget);
    expect(find.text('Trái cây'), findsNothing);
    expect(find.textContaining('Bánh quy'), findsWidgets);
    ScreenRefreshNotifier.posSellProductGrid.value = 0;
    await t.pumpWidget(const SizedBox());
    await t.pump(const Duration(seconds: 5));
  });

  testWidgets('máy ngang: màn thanh toán che lưới, thu tiền xong mở lại thì tồn đúng số máy chủ', (t) async {
    t.view.physicalSize = const Size(1366, 768);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    // Lưới nạp lúc đơn tạm đang giữ 2,45 kg.
    final api = _Api()..reserved = 2.45;
    Widget grid() => MaterialApp(home: Scaffold(body: PosSellProductGrid(api: api, onPick: (_) {}, storeId: 'st-2')));
    await t.pumpWidget(grid());
    await settle(t);
    expect(find.textContaining('45,1'), findsWidgets);

    // Sang màn thanh toán: lưới bị đóng. Máy chủ trừ kho và nhả phần giữ; app tự trừ tồn vào bản lưu.
    await t.pumpWidget(const MaterialApp(home: SizedBox()));
    api
      ..onHand = 45.1
      ..reserved = 0;
    ScreenRefreshNotifier.refreshPosAfterStockChange(
      sellStockLines: const [PosSellStockLineDelta(productId: 'p1', qty: 2.45)],
      reloadSellCatalog: false,
      storeId: 'st-2',
    );
    await t.pump(const Duration(milliseconds: 500));

    await t.pumpWidget(grid());
    await settle(t);
    expect(find.textContaining('42,65'), findsNothing, reason: 'trừ hai lần phần của chính đơn vừa thu');
    expect(find.textContaining('45,1'), findsWidgets);
    ScreenRefreshNotifier.posSellProductGrid.value = 0;
    await t.pumpWidget(const SizedBox());
    await t.pump(const Duration(seconds: 5));
  });

  // Theo tên: Kem, Lẩu. Theo thực đơn: nhóm «Món chính» đứng trước nên Lẩu, Kem.
  final menuCats = [
    {'id': 'g1', 'name': 'Tráng miệng', 'sortOrder': 2},
    {'id': 'g2', 'name': 'Món chính', 'sortOrder': 1},
  ];
  final menuItems = [
    {'id': 'm1', 'productCode': 'K', 'name': 'Kem dừa', 'basePrice': 39000, 'productType': 0, 'isActive': true, 'categoryId': 'g1', 'onHandQty': 9, 'reservedQty': 0, 'sortOrder': 0},
    {'id': 'm2', 'productCode': 'L', 'name': 'Lẩu Thái', 'basePrice': 350000, 'productType': 0, 'isActive': true, 'categoryId': 'g2', 'onHandQty': 9, 'reservedQty': 0, 'sortOrder': 0},
  ];
  bool lauTruoc(WidgetTester t) {
    final kem = t.getTopLeft(find.textContaining('Kem dừa').first), lau = t.getTopLeft(find.textContaining('Lẩu Thái').first);
    return lau.dy < kem.dy || (lau.dy == kem.dy && lau.dx < kem.dx);
  }

  testWidgets('mở lại lưới lúc nhóm hàng tải về chậm: món đúng chỗ ngay, không nhảy sang chỗ khác', (t) async {
    t.view.physicalSize = const Size(1366, 768);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    final api = _Api()
      ..cats = menuCats
      ..items = menuItems;
    Widget grid() => MaterialApp(home: Scaffold(body: PosSellProductGrid(api: api, onPick: (_) {}, storeId: 'st-3')));
    await t.pumpWidget(grid());
    await settle(t);
    expect(lauTruoc(t), isTrue);

    await t.pumpWidget(const MaterialApp(home: SizedBox()));
    api.catGate = Completer<void>();
    await t.pumpWidget(grid());
    for (var i = 0; i < 4; i++) {
      await t.pump(const Duration(milliseconds: 50));
    }
    expect(lauTruoc(t), isTrue, reason: 'xếp theo tên trong lúc chờ nhóm: bấm Kem lại trúng Lẩu');
    api.catGate!.complete();
    await settle(t);
    expect(lauTruoc(t), isTrue);
    await t.pumpWidget(const SizedBox());
    await t.pump(const Duration(seconds: 5));
  });

  testWidgets('mở app lúc mất mạng: vẫn có thanh nhóm và lọc được theo nhóm', (t) async {
    t.view.physicalSize = const Size(1366, 768);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    SharedPreferences.setMockInitialValues({'pos_sell_groups_v1_st-4': jsonEncode(menuCats)});
    await PosSellCatalogCache.instance.write('st-4', items: [for (final e in menuItems) PosProduct.fromJson(e)], complete: true);
    final api = _Api()..offline = true;
    await t.pumpWidget(MaterialApp(home: Scaffold(body: PosSellProductGrid(api: api, onPick: (_) {}, storeId: 'st-4'))));
    await settle(t);
    expect(find.text('Món chính'), findsOneWidget);
    expect(lauTruoc(t), isTrue);
    await t.tap(find.text('Món chính'));
    await settle(t);
    expect(find.textContaining('Lẩu Thái'), findsWidgets);
    expect(find.textContaining('Kem dừa'), findsNothing);
    await t.pumpWidget(const SizedBox());
    await t.pump(const Duration(seconds: 5));
  });
}
