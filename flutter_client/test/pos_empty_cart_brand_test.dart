import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zkteco_flutter_client/widgets/pos/pos_empty_cart_brand.dart';

/// Ô giỏ trống: chiều cao còn lại từ vài chục dp (điện thoại xoay ngang) tới cả màn, có nút hoặc không.
void main() {
  Future<void> pump(WidgetTester t, double height, {bool button = true}) => t.pumpWidget(MaterialApp(
        home: Scaffold(
          body: Align(
            alignment: Alignment.topCenter,
            child: SizedBox(
              width: 337,
              height: height,
              child: PosEmptyCartBrand(
                hint: 'Hóa đơn tách chưa có món — thêm từ thực đơn hoặc xóa hóa đơn',
                below: button ? OutlinedButton(onPressed: () {}, child: const Text('Xóa hóa đơn tách')) : null,
              ),
            ),
          ),
        ),
      ));

  testWidgets('Ô giỏ trống không tràn ở mọi chiều cao, nút luôn bấm được', (t) async {
    for (final h in const [72.0, 104.0, 160.0, 218.0, 260.0, 330.0, 600.0]) {
      await pump(t, h);
      expect(t.takeException(), isNull, reason: 'cao $h');
      await t.ensureVisible(find.text('Xóa hóa đơn tách'));
      await t.pump();
      expect(find.text('Xóa hóa đơn tách').hitTestable(), findsOneWidget, reason: 'cao $h');
      await pump(t, h, button: false);
      expect(t.takeException(), isNull, reason: 'cao $h, không nút');
    }
  });

  testWidgets('Đủ chỗ mới hiện logo', (t) async {
    await pump(t, 104);
    expect(find.byType(Image), findsNothing);
    await pump(t, 400);
    expect(find.byType(Image), findsOneWidget);
  });
}
