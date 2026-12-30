import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zkteco_flutter_client/widgets/pos/pos_phone_totals.dart';
import 'package:zkteco_flutter_client/widgets/sbox/sbox_report.dart';

/// Khung điện thoại 360dp: font thử của Flutter rộng hơn font thật nên đây là trường hợp khắt khe.
Future<void> _pump(WidgetTester tester, Widget child, {double width = 360}) async {
  await tester.binding.setSurfaceSize(Size(width, 740));
  addTearDown(() => tester.binding.setSurfaceSize(null));
  await tester.pumpWidget(MaterialApp(home: Scaffold(body: child)));
}

bool _cut(WidgetTester tester, String text) {
  final para = tester.renderObject<RenderParagraph>(find.descendant(of: find.text(text), matching: find.byType(RichText)));
  return para.didExceedMaxLines;
}

void main() {
  testWidgets('tổng tiền sơ đồ bàn: hàng tỷ vẫn đủ chữ số trong ô hẹp', (tester) async {
    await _pump(
      tester,
      const Align(
        alignment: Alignment.topLeft,
        child: SizedBox(
          width: 130,
          height: 52,
          child: PosFloorTotalsText(
              amount: '1.079.465.000', openLabel: '18 bàn', color: Colors.black, compact: true),
        ),
      ),
    );
    expect(tester.takeException(), isNull);
    expect(find.text('1.079.465.000 đ'), findsOneWidget);
    expect(_cut(tester, '1.079.465.000 đ'), isFalse);
    expect(tester.getRect(find.byType(FittedBox).first).width, lessThanOrEqualTo(130));
    expect(find.text('Tổng · 18 bàn'), findsOneWidget);
  });

  testWidgets('màn rộng giữ «Tổng … đ» một dòng', (tester) async {
    await _pump(
      tester,
      const SizedBox(
        width: 300,
        height: 52,
        child: PosFloorTotalsText(amount: '79.465.000', openLabel: '8 bàn', color: Colors.black, compact: false),
      ),
      width: 1280,
    );
    expect(find.text('Tổng 79.465.000 đ'), findsOneWidget);
    expect(find.text('8 bàn'), findsOneWidget);
  });

  testWidgets('thanh «Khách cần trả»: số lớn + tiền thối không tràn ở 320dp', (tester) async {
    await _pump(
      tester,
      const Align(
        alignment: Alignment.bottomCenter,
        child: PosPhoneDueBar(
          label: 'Tổng cần thu (đơn + nợ cũ)',
          amount: '1.028.484.000',
          extras: [
            PosPhoneDueExtra(label: 'Tiền trả khách', amount: '15.000', color: Colors.green),
          ],
        ),
      ),
      width: 320,
    );
    expect(tester.takeException(), isNull);
    expect(_cut(tester, '1.028.484.000 đ'), isFalse);
    expect(tester.getRect(find.text('1.028.484.000 đ')).right, lessThanOrEqualTo(320));
    expect(find.text('15.000 đ'), findsOneWidget);
    // Hai số cùng sát lề phải (đệm 14).
    expect(tester.getRect(find.text('15.000 đ')).right, closeTo(306, 0.5));
    expect(tester.getRect(find.text('1.028.484.000 đ')).right, closeTo(306, 0.5));
  });

  testWidgets('thống kê khách trên điện thoại: một hàng vuốt ngang, không chiếm nửa màn', (tester) async {
    final items = [
      for (var i = 0; i < 5; i++) SboxKpi(label: 'Chỉ số $i', value: '1.234.567 đ', icon: Icons.star),
    ];
    await _pump(tester, Column(children: [SboxKpiStrip(items: items, scrollOnPhone: true)]));
    expect(tester.takeException(), isNull);
    final tops = {for (var i = 0; i < 5; i++) tester.getTopLeft(find.text('Chỉ số $i')).dy};
    expect(tops.length, 1);
    expect(tester.getSize(find.byType(SboxKpiStrip)).height, lessThan(90));

    // Không bật cờ thì vẫn là lưới như cũ.
    await _pump(tester, Column(children: [SboxKpiStrip(items: items)]));
    final grid = {for (var i = 0; i < 5; i++) tester.getTopLeft(find.text('Chỉ số $i')).dy};
    expect(grid.length, greaterThan(1));
  });
}
