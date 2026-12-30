import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sbox_pos/widgets/pos/pos_mobile_widgets.dart';
import 'package:sbox_pos/widgets/sbox/sbox_ui.dart';

Widget _app(Widget child) => MaterialApp(
      debugShowCheckedModeBanner: false,
      home: MediaQuery(
        data: MediaQueryData(size: const Size(360, 780), textScaler: TextScaler.noScaling),
        child: Scaffold(body: SingleChildScrollView(child: child)),
      ),
    );

void _dienThoai(WidgetTester t) {
  t.view.physicalSize = const Size(360, 780);
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
}

void main() {
  testWidgets('Màn bán: chọn món có tên hai dòng không làm hàng cao thêm', (t) async {
    _dienThoai(t);
    Widget dong(bool chon) => _app(PosMobileProductRow(
          name: 'Trà sữa trân châu',
          code: 'SP01',
          priceText: '35.000',
          stockText: 'Tồn 9',
          kiotSellStyle: true,
          isSelected: chon,
          selectedQty: chon ? 1 : 0,
          onIncrement: () {},
          onDecrement: () {},
          onTap: () {},
        ));
    await t.pumpWidget(dong(false));
    final h0 = t.getSize(find.byType(PosMobileProductRow)).height;
    await t.pumpWidget(dong(true));
    expect(t.takeException(), isNull);
    expect(t.getSize(find.byType(PosMobileProductRow)).height, h0);
    expect(find.text('Tồn 9'), findsOneWidget);
  });

  testWidgets('Nút nổi có chữ thu nhỏ khi cuộn xuống, hiện đủ lại khi cuộn lên, lúc nào cũng bấm được', (t) async {
    _dienThoai(t);
    var bam = 0;
    await t.pumpWidget(MaterialApp(
      home: Scaffold(
        floatingActionButton: SboxFabExtended(onPressed: () => bam++, icon: const Icon(Icons.add), label: const Text('Thêm nhân viên')),
        body: ListView.builder(itemCount: 60, itemBuilder: (_, i) => SizedBox(height: 56, child: Text('Dòng $i'))),
      ),
    ));
    expect(find.text('Thêm nhân viên'), findsOneWidget);
    final rong = t.getSize(find.byType(FloatingActionButton)).width;

    await t.drag(find.byType(ListView), const Offset(0, -400));
    await t.pumpAndSettle();
    expect(find.text('Thêm nhân viên'), findsNothing);
    expect(t.getSize(find.byType(FloatingActionButton)).width, lessThan(rong / 2));
    await t.tap(find.byType(FloatingActionButton));
    expect(bam, 1);

    await t.drag(find.byType(ListView), const Offset(0, 120));
    await t.pumpAndSettle();
    expect(find.text('Thêm nhân viên'), findsOneWidget);
    await t.tap(find.byType(FloatingActionButton));
    expect(bam, 2);
  });
}
