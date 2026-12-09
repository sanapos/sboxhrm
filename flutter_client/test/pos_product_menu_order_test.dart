import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zkteco_flutter_client/models/pos_product.dart';
import 'package:zkteco_flutter_client/widgets/pos/pos_category_chip_bar.dart';

/// Hàng hóa «Theo thực đơn» khi lọc trên máy + thanh chọn nhóm hàng.
/// Cùng quy tắc với API (PosMenuOrder.OrderByMenu): nhóm (SortOrder → tên) trước,
/// hàng chưa có nhóm xuống cuối, trong nhóm theo SortOrder món.
void main() {
  final cats = [
    PosCatalogItem(id: 'drink', name: 'Đồ uống', sortOrder: 1),
    PosCatalogItem(id: 'main', name: 'Món chính', sortOrder: 0),
    PosCatalogItem(id: 'tea', name: 'Trà', parentId: 'drink', sortOrder: 0),
    PosCatalogItem(id: 'coffee', name: 'Cà phê', parentId: 'drink', sortOrder: 1),
  ];

  PosProduct p(String name, String? cat, int sort, {bool fav = false}) => PosProduct(
        id: 'id-$name',
        productCode: name,
        name: name,
        categoryId: cat,
        sortOrder: sort,
        isFavorite: fav,
      );

  test('xếp nhóm trước, món trong nhóm sau, chưa có nhóm xuống cuối', () {
    final list = [
      p('Trà đá', 'drink', 1),
      p('Khăn lạnh', null, 0),
      p('Phở bò', 'main', 1),
      p('Nước suối', 'drink', 0),
      p('Cơm gà', 'main', 0),
    ];
    final sorted = posSortProductsByMenu(list, {for (final c in cats) c.id: c});
    expect(sorted.map((e) => e.name),
        ['Cơm gà', 'Phở bò', 'Nước suối', 'Trà đá', 'Khăn lạnh']);
  });

  test('nhóm cùng thứ tự thì theo tên nhóm, không xen món', () {
    final same = {
      'bia': PosCatalogItem(id: 'bia', name: 'Bia', sortOrder: 0),
      'an': PosCatalogItem(id: 'an', name: 'Ăn sáng', sortOrder: 0),
    };
    final sorted = posSortProductsByMenu([
      p('Tiger', 'bia', 0),
      p('Xôi gà', 'an', 1),
      p('Heineken', 'bia', 1),
      p('Bánh mì', 'an', 0),
    ], same);
    // «Ăn sáng» trước «Bia»: so tên bỏ dấu như PostgreSQL, không theo mã ký tự.
    expect(sorted.map((e) => e.name), ['Bánh mì', 'Xôi gà', 'Tiger', 'Heineken']);
  });

  test('cây nhóm: nhóm con đứng ngay sau nhóm cha, theo thứ tự', () {
    final ordered = posCategoriesInMenuOrder(cats);
    expect(ordered.map((e) => '${e.$1.name}/${e.$2}'),
        ['Món chính/0', 'Đồ uống/0', 'Trà/1', 'Cà phê/1']);
  });

  test('cha trỏ vòng hoặc mất cha không làm mất nhóm', () {
    final broken = [
      PosCatalogItem(id: 'a', name: 'A', parentId: 'missing'),
      PosCatalogItem(id: 'b', name: 'B', parentId: 'b'),
    ];
    expect(posCategoriesInMenuOrder(broken).map((e) => e.$1.id).toSet(), {'a', 'b'});
  });

  test('chọn nhóm cha gồm cả nhóm con (khớp categoryIncludeChildren của API)', () {
    expect(posCategoryWithDescendants(cats, 'drink'), {'drink', 'tea', 'coffee'});
    expect(posCategoryWithDescendants(cats, 'main'), {'main'});
  });

  testWidgets('thanh nhóm hàng: chạm chọn, chạm lại bỏ chọn', (tester) async {
    String? value;
    late StateSetter setOuter;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: StatefulBuilder(builder: (context, setState) {
          setOuter = setState;
          return PosCategoryChipBar(
            categories: cats,
            value: value,
            onChanged: (v) => setOuter(() => value = v),
          );
        }),
      ),
    ));

    expect(find.text('Tất cả nhóm'), findsOneWidget);
    expect(find.text('Món chính'), findsOneWidget);
    expect(find.text('› Trà'), findsOneWidget);

    await tester.tap(find.text('Món chính'));
    await tester.pumpAndSettle();
    expect(value, 'main');

    await tester.tap(find.text('Món chính'));
    await tester.pumpAndSettle();
    expect(value, isNull);
  });
}
