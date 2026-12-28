import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zkteco_flutter_client/widgets/notification_overlay.dart';

/// Popup thông báo thật và dòng báo kết quả thao tác («Đã lưu», «Đã duyệt») tới sát nhau.
void main() {
  final m = NotificationOverlayManager();
  var tapped = 0;

  Future<void> pump(WidgetTester t, Size size) async {
    t.view.physicalSize = size;
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    m.clear();
    tapped = 0;
    await t.pumpWidget(MaterialApp(
      builder: (_, child) => NotificationOverlay(child: child!),
      home: Scaffold(
        body: GestureDetector(
            behavior: HitTestBehavior.opaque, onTap: () => tapped++, child: const SizedBox.expand()),
      ),
    ));
  }

  void incoming(String title) => m.show(
      title: title,
      message: 'Nhân viên A xin tăng ca',
      duration: const Duration(seconds: 5),
      compact: false,
      incoming: true);

  Future<void> settle(WidgetTester t) async {
    await t.pump();
    await t.pump(const Duration(milliseconds: 400));
  }

  for (final (name, size) in [('điện thoại', const Size(360, 720)), ('màn rộng', const Size(1280, 800))]) {
    testWidgets('$name: «Đã duyệt» không xóa thông báo vừa tới', (t) async {
      await pump(t, size);
      incoming('Cần duyệt tăng ca');
      await t.pump();
      m.showSuccess(title: 'Đã duyệt', message: '');
      await settle(t);
      final card = t.getRect(find.text('Cần duyệt tăng ca'));
      final pill = t.getRect(find.textContaining('Đã duyệt', findRichText: true));
      expect(card.overlaps(pill), isFalse);
      expect(t.takeException(), isNull);

      // Dòng ngắn tắt trước, thông báo thật còn đủ 5 giây.
      await t.pump(const Duration(milliseconds: 2300));
      expect(find.textContaining('Đã duyệt', findRichText: true), findsNothing);
      expect(find.text('Cần duyệt tăng ca'), findsOneWidget);
      await t.pump(const Duration(seconds: 3));
      expect(find.text('Cần duyệt tăng ca'), findsNothing);
    });

    testWidgets('$name: thông báo mới tới không xóa lỗi đang đọc', (t) async {
      await pump(t, size);
      m.showError(title: 'Không lưu được', message: 'Kiểm tra kết nối rồi thử lại.');
      await t.pump();
      incoming('Đơn mới');
      await settle(t);
      final real = t.getRect(find.text('Đơn mới')), error = t.getRect(find.text('Không lưu được'));
      expect(real.bottom, lessThan(error.top), reason: 'thông báo thật nằm trên');
      expect(t.takeException(), isNull);
      await t.pump(const Duration(seconds: 6));
    });

    testWidgets('$name: báo thường vẫn chỉ hiện một (màn thu ngân)', (t) async {
      await pump(t, size);
      m.showSuccess(title: 'Đang gửi in', message: '', relatedEntityType: kPosPrintNotifyKind);
      m.showWarning(title: 'Máy in hết giấy', message: '');
      m.showSuccess(title: 'Đã in', message: '', relatedEntityType: kPosPrintNotifyKind);
      await settle(t);
      expect(m.notifications, hasLength(1));
      expect(find.textContaining('Đã in', findRichText: true), findsOneWidget);
      expect(find.text('Máy in hết giấy'), findsNothing);
      await t.pump(const Duration(seconds: 4));
    });

    testWidgets('$name: chạm cạnh và lên dòng ngắn vẫn tới màn bên dưới', (t) async {
      await pump(t, size);
      m.showSuccess(title: 'Đã lưu', message: '');
      await settle(t);
      final pill = t.getRect(find.textContaining('Đã lưu', findRichText: true));
      await t.tapAt(pill.center);
      await t.tapAt(Offset(12, pill.center.dy));
      await t.tapAt(Offset(size.width - 12, pill.center.dy));
      expect(tapped, 3);
      await t.pump(const Duration(seconds: 3));
    });
  }
}
