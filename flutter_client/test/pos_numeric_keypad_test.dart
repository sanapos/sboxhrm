import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zkteco_flutter_client/widgets/pos/pos_numeric_keypad.dart';

void main() {
  Future<String?> enter(WidgetTester tester, String initial, List<String> keys,
      {bool allowDecimal = false, bool cashNotes = false, List<int>? percents}) async {
    tester.view.physicalSize = const Size(1200, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    String? result;
    await tester.pumpWidget(MaterialApp(
      home: Builder(
        builder: (ctx) => Scaffold(
          body: TextButton(
            onPressed: () async => result = await showPosNumericKeypad(
              context: ctx,
              title: 'Số tiền thanh toán',
              initial: initial,
              allowDecimal: allowDecimal,
              offerCashNotes: cashNotes,
              quickPercents: percents,
            ),
            child: const Text('open'),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    for (final k in keys) {
      await tester.tap(find.text(k).last);
      await tester.pump();
    }
    await tester.tap(find.text('Xong'));
    await tester.pumpAndSettle();
    return result;
  }

  testWidgets('phím đầu tiên thay số điền sẵn (khách đưa 100.000 khi cần trả 65.000)', (tester) async {
    expect(await enter(tester, '65000', ['1', '0', '0', '0', '0', '0']), '100000');
  });

  testWidgets('không gõ gì → giữ nguyên số điền sẵn', (tester) async {
    expect(await enter(tester, '65000', []), '65000');
  });

  testWidgets('xóa lùi đầu tiên xóa hết số điền sẵn, sau đó gõ bình thường', (tester) async {
    expect(await enter(tester, '65000', ['⌫', '5', '0']), '50');
  });

  testWidgets('ô trống / 0 gõ nối như cũ', (tester) async {
    expect(await enter(tester, '', ['1', '2']), '12');
  });

  testWidgets('mệnh giá tiền mặt: bấm đầu thay số điền sẵn, bấm tiếp cộng dồn', (tester) async {
    expect(await enter(tester, '65000', ['+200k', '+50k', '+10k'], cashNotes: true), '260000');
  });

  testWidgets('mệnh giá cộng vào số vừa gõ tay', (tester) async {
    expect(await enter(tester, '65000', ['5', '+1k'], cashNotes: true), '1005');
  });

  testWidgets('không bật mệnh giá → không có nút', (tester) async {
    tester.view.physicalSize = const Size(1200, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(
      home: Builder(
        builder: (ctx) => Scaffold(
          body: TextButton(
            onPressed: () => showPosNumericKeypad(context: ctx, title: 'Số lượng', allowDecimal: false),
            child: const Text('open'),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(find.text('+500k'), findsNothing);
  });

  testWidgets('nút % chọn nhanh thay giá trị, bấm lại % khác thì đổi', (tester) async {
    expect(await enter(tester, '0', ['10%', '25%'], percents: const [5, 10, 15, 20, 25]), '25');
  });

  testWidgets('số lẻ kiểu Việt: phím «,», mở lại «2,45» không thành 245, «1.234,5» là một nghìn mấy', (tester) async {
    expect(await enter(tester, '', ['2', ',', '4', '5'], allowDecimal: true), '2.45');
    expect(await enter(tester, '2,45', [], allowDecimal: true), '2.45');
    expect(await enter(tester, '2.45', [], allowDecimal: true), '2.45');
    expect(await enter(tester, '1.234,5', [], allowDecimal: true), '1234.5');
  });

  /// Bàn phím số mở ở màn thấp: mọi phím và nút «Xong» phải nằm trong màn, bấm được, không tràn.
  for (final (name, size) in [
    ('máy 1024×600 trừ thanh điều hướng', const Size(1024, 552)),
    ('laptop phóng 125%', const Size(1093, 505)),
    ('điện thoại dài xoay ngang', const Size(844, 390)),
    ('V2s xoay ngang', const Size(720, 336)),
    ('chia đôi màn điện thoại', const Size(360, 400)),
  ]) {
    testWidgets('$name ${size.width.round()}×${size.height.round()}: đủ phím, nhập được số', (tester) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      String? result;
      for (final (notes, percents, toggle) in [
        (true, null, false),
        (false, const [5, 10, 15, 20, 25, 30, 50, 75, 100], false),
        (false, null, true),
        (false, null, false),
      ]) {
        result = null;
        await tester.pumpWidget(MaterialApp(
          home: Builder(
            builder: (ctx) => Scaffold(
              body: TextButton(
                onPressed: () async => result = await showPosNumericKeypad(
                  context: ctx,
                  title: 'Số tiền thanh toán',
                  initial: '65000',
                  allowDecimal: false,
                  offerCashNotes: notes,
                  quickPercents: percents,
                  offerDecimalToggle: toggle,
                ),
                child: const Text('open'),
              ),
            ),
          ),
        ));
        await tester.tap(find.text('open'));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        final keys = ['7', '8', '9', '4', '5', '6', '1', '2', '3', '0', '⌫', 'Xóa', 'Xong', if (notes) '+500k', if (percents != null) '100%'];
        if (size.width > 400) {
          for (final k in keys) {
            expect(find.text(k).hitTestable(), findsOneWidget, reason: 'phím $k');
          }
        }
        for (final k in ['1', '0', '0', '⌫', '5', 'Xong']) {
          await tester.ensureVisible(find.text(k));
          await tester.pump();
          await tester.tap(find.text(k).hitTestable());
          await tester.pump();
        }
        await tester.pumpAndSettle();
        expect(result, '105');
      }
    });
  }
}
