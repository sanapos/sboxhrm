import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zkteco_flutter_client/services/api_service.dart';
import 'package:zkteco_flutter_client/widgets/pos/pos_sell_product_grid.dart';

/// Thứ tự thực đơn trên lưới bán hàng: NHÓM trước, món trong nhóm sau.
/// Số thứ tự món đánh lại từ 0 ở TỪNG nhóm, nên xếp theo `sortOrder` suông thì
/// xem «Tất cả» sẽ xen món của các nhóm vào nhau.
class _MenuApi implements ApiService {
  /// Nhóm trả về ĐẢO thứ tự (sortOrder 1 trước 0) để chắc là máy tự xếp lại.
  @override
  Future<Map<String, dynamic>> getPosProductCategories() async => {
        'isSuccess': true,
        'data': [
          {'id': 'cat-drink', 'name': 'Đồ uống', 'sortOrder': 1},
          {'id': 'cat-main', 'name': 'Món chính', 'sortOrder': 0},
        ],
      };

  /// Món trả về xen kẽ giữa 2 nhóm (đúng kiểu lỗi cũ) — lưới phải gom lại theo nhóm.
  @override
  Future<Map<String, dynamic>> getPosSellProducts({
    String? search,
    String? categoryId,
    bool categoryIncludeChildren = true,
    int page = 1,
    int pageSize = 48,
    DateTime? updatedSince,
  }) async {
    Map<String, dynamic> item(String id, String name, String? cat, int sort) => {
          'id': id,
          'productCode': id.toUpperCase(),
          'name': name,
          'categoryId': cat,
          'sortOrder': sort,
          'basePrice': 10000,
          'productType': 0,
          'isActive': true,
        };
    final items = page > 1
        ? <Map<String, dynamic>>[]
        : [
            item('p1', 'Cà phê', 'cat-drink', 0),
            item('p2', 'Cơm gà', 'cat-main', 0),
            item('p3', 'Trà đá', 'cat-drink', 1),
            item('p4', 'Phở bò', 'cat-main', 1),
            item('p5', 'Khăn lạnh', null, 0),
          ];
    return {
      'isSuccess': true,
      'data': {
        'total': 5,
        'sellableTotal': 5,
        'serverTime': DateTime.now().toUtc().toIso8601String(),
        'items': items,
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
  dynamic noSuchMethod(Invocation invocation) =>
      Future.value(<String, dynamic>{'isSuccess': false});
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  testWidgets('Lưới bán hàng gom món theo nhóm rồi mới theo số thứ tự trong nhóm',
      (tester) async {
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: PosSellProductGrid(
          api: _MenuApi(),
          onPick: (_) {},
          storeId: 'store-menu',
        ),
      ),
    ));
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 200));
    }

    const menu = ['Cà phê', 'Cơm gà', 'Trà đá', 'Phở bò', 'Khăn lạnh'];
    final shown = tester
        .widgetList<Text>(find.byType(Text))
        .map((t) => t.data)
        .where((s) => s != null && menu.contains(s))
        .toList();

    // «Món chính» (sortOrder 0) trước «Đồ uống» (1); món chưa gán nhóm xuống cuối.
    expect(shown, ['Cơm gà', 'Phở bò', 'Cà phê', 'Trà đá', 'Khăn lạnh']);

    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 5));
  });
}
