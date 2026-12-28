import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zkteco_flutter_client/providers/theme_provider.dart';
import 'package:zkteco_flutter_client/services/api_service.dart';
import 'package:zkteco_flutter_client/widgets/pos/pos_quick_sell_notes_sheet.dart';

import 'guide_shots/guide_shot_kit.dart' show loadGuideFonts;

/// Soạn sổ tay bán nhanh: lọc theo nhóm, chọn nhiều món một lượt, vuốt không trôi, lưu lỗi không mất món.
/// Đặt NOTE_SHOT_DIR để lưu ảnh.

final _products = [
  for (var i = 0; i < 230; i++)
    {
      'id': 'p$i', 'productCode': 'SP$i', 'name': i.isEven ? 'Cà phê sữa đá $i' : 'Bánh mì thịt nướng đặc biệt $i',
      'categoryId': i.isEven ? 'c0' : 'c1', 'basePrice': 25000 + i * 1000, 'onHandQty': 9, 'productType': '0',
      'isActive': true, 'isDirectSale': true,
    },
];

/// Lần gọi món (query) và nội dung lưu sổ.
final _reads = <Map<String, String>>[];
final _saved = <Map<String, dynamic>>[];
var _failSave = false;
var _notes = <Map<String, dynamic>>[];

final _client = MockClient((req) async {
  Object? data = const [];
  var ok = true;
  final p = req.url.path;
  final q = req.url.queryParameters;
  if (p.endsWith('/api/pos/catalog/categories')) {
    data = [
      {'id': 'c0', 'name': 'Cà phê', 'productCount': 115, 'sortOrder': 0},
      {'id': 'c1', 'name': 'Bánh mì', 'productCount': 115, 'sortOrder': 1},
      for (var i = 2; i < 12; i++) {'id': 'c$i', 'name': 'Nhóm hàng $i', 'productCount': 0, 'sortOrder': i},
    ];
  } else if (p.endsWith('/api/pos/sales/products')) {
    _reads.add(q);
    final all = _products
        .where((x) => (q['categoryId'] ?? x['categoryId']) == x['categoryId'] && '${x['name']}'.contains(q['search'] ?? ''))
        .toList();
    final size = int.parse(q['pageSize']!);
    data = {'items': all.skip((int.parse(q['page']!) - 1) * size).take(size).toList(), 'totalCount': all.length};
  } else if (req.method != 'GET') {
    ok = !_failSave;
    if (ok) _saved.add(jsonDecode(req.body) as Map<String, dynamic>);
  }
  return http.Response(jsonEncode({'isSuccess': ok, 'data': data, 'message': ok ? null : 'Máy chủ bận'}), ok ? 200 : 400,
      headers: {'content-type': 'application/json; charset=utf-8'});
});

Future<void> _settle(WidgetTester t, [int frames = 12]) async {
  for (var i = 0; i < frames; i++) {
    await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
    await t.pump(const Duration(milliseconds: 60));
  }
}

final _root = GlobalKey();

Future<void> _shot(WidgetTester t, String name) async {
  final dir = Platform.environment['NOTE_SHOT_DIR'];
  if (dir == null) return;
  await t.runAsync(() async {
    final img = await (_root.currentContext!.findRenderObject()! as RenderRepaintBoundary).toImage();
    final png = await img.toByteData(format: ui.ImageByteFormat.png);
    File('$dir/$name.png').writeAsBytesSync(png!.buffer.asUint8List());
  });
}

Future<void> _run(WidgetTester t, Size size, Future<void> Function() body,
    {List<PosQuickSellCartItem> cart = const []}) async {
  t.view.physicalSize = size;
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  late BuildContext ctx;
  await http.runWithClient(() async {
    await t.pumpWidget(RepaintBoundary(
      key: _root,
      child: MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: ThemeProvider().lightTheme,
        home: Builder(builder: (c) {
          ctx = c;
          return const Scaffold(backgroundColor: Colors.grey);
        }),
      ),
    ));
    PosQuickSellNotesSheet.show(ctx,
        api: ApiService(), cartItems: cart, loadNotes: () async => {'isSuccess': true, 'data': _notes});
    await _settle(t);
    await body();
    await t.pumpWidget(const SizedBox());
    await t.pump(const Duration(seconds: 10));
  }, () => _client);
}

Finder _tile(String name) => find.ancestor(of: find.text(name), matching: find.byType(InkWell)).first;

ScrollPosition _grid(WidgetTester t) => t
    .state<ScrollableState>(find
        .ancestor(of: find.byType(SliverGrid), matching: find.byType(Scrollable))
        .first)
    .position;

void main() {
  setUpAll(loadGuideFonts);
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    _reads.clear();
    _saved.clear();
    _failSave = false;
    _notes = [];
  });

  for (final (name, size) in [('pos', const Size(1280, 800)), ('c20', const Size(960, 540))]) {
    testWidgets('màn rộng $name: chọn nhiều món ở nhiều nhóm rồi lưu một lần', (t) async {
      await _run(t, size, () async {
        await t.tap(find.text('Mục mới'));
        await _settle(t);
        await t.enterText(find.widgetWithText(TextField, 'Tên mục'), 'Mâm 4 người');

        await t.tap(_tile('Cà phê sữa đá 0'));
        await t.pump();
        await t.tap(_tile('Cà phê sữa đá 0'));
        await t.pump();
        await t.tap(_tile('Cà phê sữa đá 2'));
        await t.pump();

        await t.tap(find.text('Bánh mì'));
        await _settle(t);
        expect(_reads.last['categoryId'], 'c1');
        expect(find.textContaining('Bánh mì thịt nướng đặc biệt 1'), findsWidgets);
        await t.tap(_tile('Bánh mì thịt nướng đặc biệt 1'));
        await _settle(t, 3);
        await _shot(t, '$name-soan');
        expect(find.text('Món trong mục (3)'), findsOneWidget);

        await t.tap(find.text('Lưu'));
        await _settle(t);
        expect(_saved.single['name'], 'Mâm 4 người');
        expect([for (final i in _saved.single['items'] as List) (i['productId'], i['qty'])],
            [('p0', 2.0), ('p2', 1.0), ('p1', 1.0)]);
      });
    });
  }

  testWidgets('điện thoại: trang chọn món riêng, chọn nhiều rồi bấm Xong', (t) async {
    await _run(t, const Size(390, 844), () async {
      await t.tap(find.text('Mục mới'));
      await _settle(t);
      await t.enterText(find.widgetWithText(TextField, 'Tên mục'), 'Combo sáng');
      await _shot(t, 'dt-1-soan');
      await t.tap(find.text('Thêm món'));
      await _settle(t);
      await t.tap(_tile('Cà phê sữa đá 0'));
      await t.pump();
      await t.tap(_tile('Cà phê sữa đá 2'));
      await t.pump();
      await t.tap(_tile('Cà phê sữa đá 2'));
      await _settle(t, 3);
      await _shot(t, 'dt-2-chon');

      // Bớt về 0 là bỏ món.
      await t.tap(find.descendant(of: _tile('Cà phê sữa đá 0'), matching: find.byTooltip('Bớt')));
      await t.pump();
      expect(find.text('Xong (1)'), findsOneWidget);
      // Back ở trang chọn món: về trang soạn, không đóng cả bảng.
      await t.binding.handlePopRoute();
      await _settle(t);
      expect(find.text('Món trong mục (1)').hitTestable(), findsOneWidget);
      await _shot(t, 'dt-3-xong');
      await t.tap(find.text('Lưu'));
      await _settle(t);
      expect(_saved.single['items'], [{'productId': 'p2', 'qty': 2.0, 'sortOrder': 0}]);
    });
  });

  testWidgets('vẩy mạnh: danh sách dừng trong khoảng một màn, không thêm nhầm món', (t) async {
    await _run(t, const Size(1280, 800), () async {
      await t.tap(find.text('Mục mới'));
      await _settle(t);
      final pos = _grid(t);
      await t.fling(find.text('Cà phê sữa đá 8'), const Offset(0, -100), 6000);
      for (var i = 0; i < 200; i++) {
        await t.pump(const Duration(milliseconds: 16));
      }
      debugPrint('vẩy 100px: đi ${pos.pixels.round()}px, khung ${pos.viewportDimension.round()}px');
      expect(pos.pixels, greaterThan(150));
      expect(pos.pixels, lessThan(pos.viewportDimension * 1.1));
      expect(find.text('Món trong mục (0)'), findsOneWidget);
    });
  });

  testWidgets('cuộn tới cuối: tải trang sau, đủ 230 món, không trùng', (t) async {
    await _run(t, const Size(1280, 800), () async {
      await t.tap(find.text('Mục mới'));
      await _settle(t);
      for (var i = 0; i < 4; i++) {
        _grid(t).jumpTo(_grid(t).maxScrollExtent);
        await _settle(t, 4);
      }
      expect(_reads.map((r) => r['page']), ['1', '2', '3']);
      expect(find.text('Bánh mì thịt nướng đặc biệt 229'), findsOneWidget);
    });
  });

  testWidgets('tìm món: hỏi máy chủ theo từ khóa', (t) async {
    await _run(t, const Size(1280, 800), () async {
      await t.tap(find.text('Mục mới'));
      await _settle(t);
      await t.enterText(find.widgetWithText(TextField, 'Tìm tên, mã hàng, mã vạch…'), 'sữa đá 10');
      await _settle(t);
      expect(_reads.last['search'], 'sữa đá 10');
      expect(find.text('Cà phê sữa đá 100'), findsOneWidget);
      expect(find.text('Cà phê sữa đá 0'), findsNothing);
    });
  });

  testWidgets('lưu lỗi: mở lại đúng bản đang soạn', (t) async {
    await _run(t, const Size(1280, 800), () async {
      _failSave = true;
      await t.tap(find.text('Mục mới'));
      await _settle(t);
      await t.enterText(find.widgetWithText(TextField, 'Tên mục'), 'Mâm lỗi');
      await t.tap(_tile('Cà phê sữa đá 0'));
      await t.pump();
      await t.tap(find.text('Lưu'));
      await _settle(t);
      expect(find.text('Món trong mục (1)'), findsOneWidget);
      expect(find.text('Mâm lỗi'), findsOneWidget);
      _failSave = false;
      await t.tap(find.text('Lưu'));
      await _settle(t);
      expect(_saved.single['name'], 'Mâm lỗi');
    });
  });

  testWidgets('đóng khi đã chọn món thì hỏi; chưa đổi gì thì đóng luôn', (t) async {
    await _run(t, const Size(1280, 800), () async {
      await t.tap(find.text('Mục mới'));
      await _settle(t);
      await t.tap(find.byTooltip('Đóng').last);
      await _settle(t);
      expect(find.text('Tên mục'), findsNothing);

      await t.tap(find.text('Mục mới'));
      await _settle(t);
      await t.tap(_tile('Cà phê sữa đá 0'));
      await t.pump();
      await t.binding.handlePopRoute();
      await _settle(t);
      expect(find.text('Bỏ thay đổi?'), findsOneWidget);
      await t.tap(find.text('Ở lại'));
      await _settle(t);
      expect(find.text('Món trong mục (1)'), findsOneWidget);
    });
  });

  testWidgets('lưu giỏ thành sổ: đóng phải hỏi vì chưa lưu', (t) async {
    await _run(t, const Size(1280, 800), cart: const [
      PosQuickSellCartItem(productId: 'p0', productName: 'Cà phê sữa đá 0', qty: 2),
    ], () async {
      await t.tap(find.text('Lưu giỏ này'));
      await _settle(t);
      expect(find.text('Món trong mục (1)'), findsOneWidget);
      await t.tap(find.byTooltip('Đóng').last);
      await _settle(t);
      expect(find.text('Bỏ thay đổi?'), findsOneWidget);
    });
  });

  testWidgets('bàn phím ảo trên máy thấp (C20): không tràn, nút Lưu còn thấy', (t) async {
    await _run(t, const Size(960, 540), () async {
      await t.tap(find.text('Mục mới'));
      await _settle(t);
      for (final inset in [280.0, 340.0]) {
        t.view.viewInsets = FakeViewPadding(bottom: inset);
        await _settle(t);
        expect(t.takeException(), isNull);
        expect(find.text('Lưu').hitTestable(), findsOneWidget);
      }
    });
  });

  testWidgets('bảng sổ: vuốt xuống ở tiêu đề hay trên thẻ đều không trôi, không đóng', (t) async {
    _notes = [
      for (var i = 0; i < 5; i++)
        {'id': 'n$i', 'name': 'Mâm $i', 'items': [{'productId': 'p1', 'productName': 'Bún chả', 'qty': 2, 'price': 40000}]},
    ];
    await _run(t, const Size(1280, 800), () async {
      await _shot(t, 'pos-so');
      final title = find.text('Sổ tay bán nhanh');
      final y = t.getTopLeft(title).dy;
      for (final f in [title, find.text('Mâm 0')]) {
        await t.fling(f, const Offset(0, 90), 2000);
        await _settle(t);
        expect(t.getTopLeft(title).dy, y);
      }
    });
  });
}
