import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zkteco_flutter_client/widgets/sbox/sbox_ui.dart';

void main() {
  Widget chip(String label, String value) => SboxFilterChip<int>(
        key: ValueKey(label),
        label: label,
        value: 0,
        options: {0: value},
        onChanged: (_) {},
      );

  final many = [
    chip('Nhóm hàng', 'Tất cả'),
    chip('Sắp xếp', 'Theo thực đơn'),
    chip('Tồn kho', 'Tất cả'),
    chip('Trạng thái', 'Hoàn thành'),
  ];

  Future<void> pump(WidgetTester tester, double width, List<Widget> filters, List<Widget> actions) async {
    tester.view.physicalSize = const Size(2400, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Align(
          alignment: Alignment.topLeft,
          child: SizedBox(width: width, child: SboxFilterBar(filters: filters, actions: actions)),
        ),
      ),
    ));
    expect(tester.takeException(), isNull);
  }

  List<double> tops(WidgetTester tester) =>
      [for (final w in many) tester.getCenter(find.byKey(w.key!)).dy];

  final buttons = [
    SboxButton(label: 'Tạo mới', icon: Icons.add, onPressed: () {}),
    SboxButton.secondary(label: 'Xuất file', icon: Icons.download_outlined, onPressed: () {}),
  ];

  testWidgets('Màn rộng: tìm, lọc, nút trên một hàng', (tester) async {
    await pump(tester, 2200, many, buttons);
    final y = tester.getCenter(find.byType(TextField)).dy;
    for (final t in tops(tester)) {
      expect(t, closeTo(y, 0.6));
    }
    expect(tester.getCenter(find.text('Tạo mới')).dy, closeTo(y, 1));
    expect(tester.getTopRight(find.byType(SboxFilterBar)).dx, 2200);
  });

  testWidgets('Không đủ chỗ: bộ lọc xuống đúng một hàng riêng, sát trái', (tester) async {
    await pump(tester, 1300, many, buttons);
    final ys = tops(tester);
    final search = tester.getRect(find.byType(TextField));
    expect(ys.toSet().length, 1, reason: 'bộ lọc không được rớt nhiều hàng');
    expect(ys.first, greaterThan(search.bottom));
    expect(tester.getTopLeft(find.byKey(many.first.key!)).dx, 0);
    expect(tester.getCenter(find.text('Tạo mới')).dy, closeTo(search.center.dy, 1));
    expect(tester.getSize(find.byType(SboxFilterBar)).height, lessThan(110));
  });

  testWidgets('Hàng dưới vẫn bấm được', (tester) async {
    await pump(tester, 1300, many, buttons);
    await tester.tap(find.byKey(many.last.key!));
    await tester.pumpAndSettle();
    expect(find.byType(PopupMenuItem<int>), findsOneWidget);
  });

  testWidgets('Không có bộ lọc hoặc không có nút vẫn không lỗi', (tester) async {
    await pump(tester, 900, const [], buttons);
    expect(tester.getSize(find.byType(SboxFilterBar)).height, lessThan(60));
    await pump(tester, 900, many.take(1).toList(), const []);
    expect(tester.getSize(find.byType(SboxFilterBar)).height, lessThan(60));
    await pump(tester, 900, const [], const []);
  });

  testWidgets('Điện thoại: bộ lọc một hàng cuộn ngang', (tester) async {
    await pump(tester, 390, many, buttons.take(1).toList());
    expect(tops(tester).toSet().length, 1);
  });
}
