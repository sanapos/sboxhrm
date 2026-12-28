import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zkteco_flutter_client/widgets/pos/pos_qty_area_dialog.dart';

/// Ô «Số lượng»: giỏ hàng ghi «2,45» thì ô này cũng phải ghi «2,45», kể cả sau khi bấm bàn phím số.
void main() {
  testWidgets('Số lẻ hiện dấu phẩy trước và sau khi bấm bàn phím số, trả về đúng số', (t) async {
    t.view.physicalSize = const Size(1366, 900);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    PosLineQtyResult? result;
    await t.pumpWidget(MaterialApp(
      home: Builder(
        builder: (ctx) => Scaffold(
          body: TextButton(
            onPressed: () async => result = await showPosLineQtyDialog(
              context: ctx, productName: 'Xoài cát', unitName: 'Kg', initialQty: 2.45, allowDecimal: true, enterByArea: false,
            ),
            child: const Text('open'),
          ),
        ),
      ),
    ));
    await t.tap(find.text('open'));
    await t.pumpAndSettle();
    String shown() => t.widget<EditableText>(find.byType(EditableText)).controller.text;
    expect(shown(), '2,45');
    await t.tap(find.byType(EditableText));
    await t.pumpAndSettle();
    for (final k in ['1', ',', '7', '5']) {
      await t.tap(find.text(k).last);
      await t.pump();
    }
    await t.tap(find.text('Xong'));
    await t.pumpAndSettle();
    expect(shown(), '1,75');
    await t.tap(find.text('Áp dụng'));
    await t.pumpAndSettle();
    expect(result?.qty, 1.75);
  });
}
