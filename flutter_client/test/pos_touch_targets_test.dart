import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zkteco_flutter_client/models/user.dart';
import 'package:zkteco_flutter_client/providers/auth_provider.dart';
import 'package:zkteco_flutter_client/widgets/pos/pos_form_keyboard.dart';
import 'package:zkteco_flutter_client/widgets/pos/pos_mobile_widgets.dart';
import 'package:zkteco_flutter_client/widgets/pos/pos_touch_ui.dart';

/// Khách báo «bấm nút lúc được lúc không, chỉ ăn ở giữa, chạm mép không được» trên máy POS cảm ứng.
void main() {
  testWidgets('đang gõ: chạm giữ nút ngoài ô chữ — ô chưa mất focus tới khi nhấc tay, nút vẫn nhận chạm',
      (tester) async {
    final focus = FocusNode();
    var taps = 0;
    await tester.pumpWidget(MaterialApp(
      home: PosTouchImeHost(
        child: Scaffold(
          body: Column(children: [
            TextField(focusNode: focus),
            const SizedBox(height: 40),
            // Danh sách gợi ý đóng khi ô mất focus (như ô tìm hàng): trước đây đóng ngay lúc chạm xuống.
            ListenableBuilder(
              listenable: focus,
              builder: (_, __) => focus.hasFocus
                  ? ElevatedButton(onPressed: () => taps++, child: const Text('Gợi ý'))
                  : const SizedBox(height: 48),
            ),
          ]),
        ),
      ),
    ));
    focus.requestFocus();
    await tester.pump();
    expect(focus.hasFocus, isTrue);

    final g = await tester.startGesture(tester.getCenter(find.text('Gợi ý')));
    await tester.pump(const Duration(milliseconds: 400));
    expect(focus.hasFocus, isTrue, reason: 'chạm xuống không được làm đóng gợi ý');
    expect(find.text('Gợi ý'), findsOneWidget);
    await g.up();
    await tester.pump();
    expect(taps, 1);
    expect(focus.hasFocus, isFalse, reason: 'nhấc tay ngoài ô chữ thì vẫn bỏ focus như trước');
  });

  testWidgets('dòng hàng đang chọn: chạm viền / nút − mờ của bộ đếm không thêm nhầm món', (tester) async {
    var rowTaps = 0;
    var plus = 0;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: SizedBox(
          width: 420,
          child: PosMobileProductRow(
            name: 'Trà sữa',
            code: 'TS01',
            priceText: '25.000',
            stockText: '',
            isSelected: true,
            selectedQty: 1,
            onTap: () => rowTaps++,
            onIncrement: () => plus++,
          ),
        ),
      ),
    ));
    // Nút − không có onDecrement → mờ; trước đây chạm rơi xuống dòng = thêm 1 món.
    final minus = find.byIcon(Icons.remove);
    expect(minus, findsOneWidget);
    await tester.tap(minus);
    await tester.pump();
    expect(rowTaps, 0);
    // Chạm sát viền trái khung bộ đếm.
    final stepper = find.ancestor(of: minus, matching: find.byType(GestureDetector)).first;
    final r = tester.getRect(stepper);
    await tester.tapAt(Offset(r.left + 1, r.center.dy));
    await tester.pump();
    expect(rowTaps, 0);
    await tester.tap(find.byIcon(Icons.add));
    await tester.pump();
    expect(plus, 1);
    expect(rowTaps, 0);
    // Chạm phần tên hàng vẫn thêm món như cũ.
    await tester.tap(find.text('Trà sữa'));
    await tester.pump();
    expect(rowTaps, 1);
  });

  test('máy POS Android dùng cỡ chạm cho ngón tay', () {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    expect(posIsTouchUi(), isTrue);
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    expect(posIsTouchUi(), isFalse);
    debugDefaultTargetPlatformOverride = null;
  });

  test('cửa hàng gói bán hàng (không có chấm công mobile): không hỏi Bản đồ nhân sự', () {
    User u(List<String>? modules) =>
        User(id: 'u1', email: 'a@b.c', fullName: 'A', role: 'Manager', storeId: 's1', allowedModules: modules);
    final auth = AuthProvider();
    auth.debugSetUser(u(const ['PosSell', 'PosProduct']));
    expect(auth.packageAllowsLocationReport, isFalse);
    auth.debugSetUser(u(const ['PosSell', 'MobileAttendance']));
    expect(auth.packageAllowsLocationReport, isTrue);
    auth.debugSetUser(u(null));
    expect(auth.packageAllowsLocationReport, isTrue, reason: 'chưa tải danh sách chức năng thì vẫn thử');
    auth.debugSetUser(null);
    expect(auth.packageAllowsLocationReport, isFalse);
  });
}
