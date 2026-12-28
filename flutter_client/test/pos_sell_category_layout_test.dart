import 'dart:ui' show PointerDeviceKind;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zkteco_flutter_client/services/api_service.dart';
import 'package:zkteco_flutter_client/utils/pos_sell_category_layout.dart';
import 'package:zkteco_flutter_client/widgets/pos/pos_h_scroll_chip_row.dart';
import 'package:zkteco_flutter_client/widgets/pos/pos_sell_category_layout_setting.dart';
import 'package:zkteco_flutter_client/widgets/pos/pos_sell_category_rail.dart';
import 'package:zkteco_flutter_client/widgets/pos/pos_sell_product_grid.dart';

const _longName = 'Combo tiệc sinh nhật trọn gói dành cho nhóm từ mười hai đến hai mươi người lớn';

/// Tùy chọn «Vị trí nhóm sản phẩm»: hàng ngang phía trên (mặc định) / cột dọc bên trái.
class _MenuApi implements ApiService {
  _MenuApi({this.groups = 3});

  /// Số nhóm gốc «Nhóm 1…n» ngoài hai nhóm có tên dài / có nhóm con.
  final int groups;

  @override
  Future<Map<String, dynamic>> getPosProductCategories() async => {
        'isSuccess': true,
        'data': [
          {'id': 'long', 'name': _longName, 'sortOrder': 0},
          {'id': 'drink', 'name': 'Đồ uống', 'sortOrder': 1},
          {'id': 'coffee', 'name': 'Cà phê', 'parentId': 'drink', 'sortOrder': 0},
          for (var i = 1; i <= groups; i++) {'id': 'g$i', 'name': 'Nhóm $i', 'sortOrder': i + 1},
        ],
      };

  @override
  Future<Map<String, dynamic>> getPosSellProducts({
    String? search,
    String? categoryId,
    bool categoryIncludeChildren = true,
    int page = 1,
    int pageSize = 48,
    DateTime? updatedSince,
  }) async {
    // Như máy chủ: hỏi «món đổi sau lúc …» mà không món nào đổi thì trả rỗng.
    final items = page > 1 || updatedSince != null
        ? <Map<String, dynamic>>[]
        : [
            for (final (i, cat) in ['long', 'drink', 'coffee', 'g1', 'g2', 'g3'].indexed)
              // Như máy chủ: lọc nhóm cha gồm cả nhóm con.
              if (categoryId == null || cat == categoryId || (categoryId == 'drink' && cat == 'coffee'))
              {
                'id': 'p$i',
                'productCode': 'SP$i',
                'name': 'Món $cat',
                'categoryId': cat,
                'basePrice': 10000,
                'productType': 0,
                'isActive': true,
              },
          ];
    return {
      'isSuccess': true,
      'data': {
        'total': 6,
        'sellableTotal': 6,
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

final _rail = find.byType(PosSellCategoryRail);
final _strip = find.byType(PosHScrollChipRow);

Finder _inRail(String text) => find.descendant(of: _rail, matching: find.text(text));

Future<void> _settle(WidgetTester t, [int frames = 12]) async {
  for (var i = 0; i < frames; i++) {
    await t.pump(const Duration(milliseconds: 200));
  }
}

var _storeSeq = 0;

Future<void> _pumpGrid(
  WidgetTester t, {
  required Size pane,
  int groups = 3,
  bool listLayout = false,
  double textScale = 1,
}) async {
  await t.binding.setSurfaceSize(pane);
  addTearDown(() => t.binding.setSurfaceSize(null));
  await t.pumpWidget(MaterialApp(
    builder: (c, child) => MediaQuery(
      data: MediaQuery.of(c).copyWith(textScaler: TextScaler.linear(textScale)),
      child: child!,
    ),
    home: Scaffold(
      body: PosSellProductGrid(
        api: _MenuApi(groups: groups),
        onPick: (_) {},
        // Mỗi lần dựng một cửa hàng riêng để không dùng lại danh mục đệm của test trước.
        storeId: 'store-cat-${_storeSeq++}',
        sellListLayout: listLayout,
      ),
    ),
  ));
  await _settle(t);
}

Future<void> _close(WidgetTester t) async {
  await t.pumpWidget(const SizedBox());
  await t.pump(const Duration(seconds: 5));
}

int _columns(WidgetTester t) =>
    (t.widget<GridView>(find.byType(GridView)).gridDelegate
            as SliverGridDelegateWithFixedCrossAxisCount)
        .crossAxisCount;

ScrollPosition _railPosition(WidgetTester t) => t
    .state<ScrollableState>(find.descendant(of: _rail, matching: find.byType(Scrollable)))
    .position;

void _useLeft() =>
    SharedPreferences.setMockInitialValues({PosSellCategoryLayoutPrefs.prefKey: 'left'});

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    PosSellCategoryLayoutPrefs.current.value = PosSellCategoryLayout.top;
  });

  testWidgets('Mặc định: nhóm nằm hàng ngang phía trên, không có cột dọc', (t) async {
    await _pumpGrid(t, pane: const Size(768, 640));
    expect(_strip, findsOneWidget);
    expect(_rail, findsNothing);
    expect(_columns(t), 5);
    await _close(t);
  });

  testWidgets('Cột dọc: sát mép trái, đủ «Tất cả» + nhóm + nhóm con đúng thứ tự', (t) async {
    _useLeft();
    await _pumpGrid(t, pane: const Size(768, 640));
    expect(_strip, findsNothing);
    expect(t.getTopLeft(_rail).dx, 0);
    expect(t.getTopLeft(find.byType(GridView)).dx, PosSellCategoryRail.width);

    final labels = ['Tất cả', _longName, 'Đồ uống', 'Cà phê', 'Nhóm 1', 'Nhóm 2', 'Nhóm 3'];
    final tops = [for (final l in labels) t.getTopLeft(_inRail(l)).dy];
    expect(tops, [...tops]..sort());
    await _close(t);
  });

  testWidgets('Cột dọc: bấm nhóm thì lọc món, nhóm cha gồm cả nhóm con, bấm «Tất cả» bỏ lọc', (t) async {
    _useLeft();
    await _pumpGrid(t, pane: const Size(768, 640));

    await t.tap(_inRail('Đồ uống'));
    await _settle(t);
    expect(find.text('Món drink'), findsOneWidget);
    expect(find.text('Món coffee'), findsOneWidget);
    expect(find.text('Món g1'), findsNothing);
    expect(t.widget<Text>(_inRail('Đồ uống')).style!.color, Colors.white);
    expect(t.widget<Text>(_inRail('Tất cả')).style!.color, isNot(Colors.white));

    await t.tap(_inRail('Tất cả'));
    await _settle(t);
    expect(find.text('Món g1'), findsOneWidget);
    await _close(t);
  });

  // 60% bề ngang màn chính của máy POS: 800×480, 1024×600, 1280×720, 1366×768, 1920×1080.
  for (final (pane, cols) in [
    (const Size(480, 400), 3),
    (const Size(614, 520), 4),
    (const Size(768, 640), 5),
    (const Size(820, 690), 5),
    (const Size(1152, 1000), 5),
  ]) {
    testWidgets('Cột dọc trên khung ${pane.width.toInt()}×${pane.height.toInt()}: $cols cột món, không tràn', (t) async {
      _useLeft();
      await _pumpGrid(t, pane: pane, groups: 40);
      expect(_rail, findsOneWidget);
      expect(_columns(t), cols);
      expect(t.getRect(find.byType(GridView)).right, pane.width);
      expect(t.takeException(), isNull);
      await _close(t);
    });
  }

  testWidgets('Tên nhóm dài: rút gọn 2 dòng trong ô, chữ phóng to không tràn, ô đủ lớn để chạm', (t) async {
    _useLeft();
    await _pumpGrid(t, pane: const Size(614, 520), textScale: 1.6);
    final name = _inRail(_longName);
    expect(t.widget<Text>(name).maxLines, 2);
    final tile = t.getRect(find.ancestor(of: name, matching: find.byType(InkWell)).first);
    final text = t.getRect(name);
    expect(tile.contains(text.topLeft) && tile.contains(text.bottomRight), isTrue);
    expect(tile.height, greaterThanOrEqualTo(64));
    expect(tile.width, greaterThanOrEqualTo(90));
    expect(t.takeException(), isNull);
    await _close(t);
  });

  testWidgets('Nhiều nhóm: cuộn được; nhóm đang chọn nằm ngoài khung thì tự cuộn tới', (t) async {
    _useLeft();
    await _pumpGrid(t, pane: const Size(614, 520), groups: 40);
    expect(_inRail('Nhóm 40'), findsNothing);
    // Màn cảm ứng không khai loại (một số máy POS, adb) gửi «unknown»: vẫn phải kéo được.
    await t.drag(_rail, const Offset(0, -200), kind: PointerDeviceKind.unknown);
    await _settle(t);
    expect(_railPosition(t).pixels, greaterThan(100));
    // Ô cuộn khuất không vẽ nền ra ngoài cột (Ink vẽ trên Material gần nhất → phải cắt mép).
    final ink = Material.of(t.element(find.descendant(of: _rail, matching: find.byType(InkWell)).first));
    final clip = find.ancestor(
        of: find.descendant(of: _rail, matching: find.byType(ListView)), matching: find.byType(Material));
    expect(t.widget<Material>(clip.first).clipBehavior, Clip.hardEdge);
    expect((ink as RenderBox).size, t.getSize(clip.first));
    await t.drag(_rail, const Offset(0, -6000));
    await _settle(t);
    await t.tap(_inRail('Nhóm 40'));
    await _settle(t);
    final end = _railPosition(t).pixels;
    expect(end, greaterThan(0));

    // Chuyển sang hàng ngang rồi quay lại: cột dựng mới, vẫn thấy ngay «Nhóm 40» đang chọn.
    await PosSellCategoryLayoutPrefs.save(PosSellCategoryLayout.top);
    await _settle(t);
    expect(_strip, findsOneWidget);
    await PosSellCategoryLayoutPrefs.save(PosSellCategoryLayout.left);
    await _settle(t);
    expect(_inRail('Nhóm 40'), findsOneWidget);
    expect(t.getRect(_rail).contains(t.getCenter(_inRail('Nhóm 40'))), isTrue);
    expect(t.takeException(), isNull);
    await _close(t);
  });

  testWidgets('Khung hẹp / điện thoại cầm dọc: chọn cột dọc vẫn xếp hàng ngang', (t) async {
    _useLeft();
    await _pumpGrid(t, pane: const Size(390, 800), listLayout: true);
    expect(_strip, findsOneWidget);
    expect(_rail, findsNothing);
    await _close(t);

    await _pumpGrid(t, pane: const Size(380, 600));
    expect(_strip, findsOneWidget);
    expect(_rail, findsNothing);
    await _close(t);

    // Danh sách món trên máy tính bảng: đủ rộng → có cột dọc, ô tìm vẫn ở trên cùng.
    await _pumpGrid(t, pane: const Size(700, 900), listLayout: true);
    expect(_rail, findsOneWidget);
    expect(find.byType(TextField), findsOneWidget);
    expect(t.takeException(), isNull);
    await _close(t);
  });

  testWidgets('Thiết lập: đổi có tác dụng ngay ở màn bán đang mở, ghi vào máy, mở lại vẫn giữ', (t) async {
    await t.binding.setSurfaceSize(const Size(1200, 700));
    addTearDown(() => t.binding.setSurfaceSize(null));
    await t.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Row(children: [
          Expanded(child: PosSellProductGrid(api: _MenuApi(), onPick: (_) {}, storeId: 'store-cat-set')),
          const SizedBox(width: 420, child: PosSellCategoryLayoutSetting()),
        ]),
      ),
    ));
    await _settle(t);
    expect(_strip, findsOneWidget);

    await t.tap(find.text('Cột dọc bên trái'));
    await _settle(t);
    expect(_rail, findsOneWidget);
    expect(_strip, findsNothing);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString(PosSellCategoryLayoutPrefs.prefKey), 'left');
    await _close(t);

    // Mở lại app: bộ nhớ RAM về mặc định, chỉ còn bản ghi trên máy.
    PosSellCategoryLayoutPrefs.current.value = PosSellCategoryLayout.top;
    await _pumpGrid(t, pane: const Size(768, 640));
    expect(_rail, findsOneWidget);

    await PosSellCategoryLayoutPrefs.save(PosSellCategoryLayout.top);
    await _settle(t);
    expect(_strip, findsOneWidget);
    expect(_rail, findsNothing);
    await _close(t);
  });
}
