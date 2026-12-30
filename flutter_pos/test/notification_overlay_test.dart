import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sbox_pos/theme/sbox_theme.dart';
import 'package:sbox_pos/widgets/notification_overlay.dart';

Future<void> _loadFonts() async {
  Future<void> load(String family, List<File> files) async {
    final l = FontLoader(family);
    for (final f in files.where((f) => f.existsSync())) {
      l.addFont(Future.value(ByteData.view(f.readAsBytesSync().buffer)));
    }
    await l.load();
  }

  await load('BeVietnamPro', [
    for (final w in ['Regular', 'Medium', 'SemiBold', 'Bold', 'ExtraBold']) File('assets/fonts/BeVietnamPro-$w.ttf'),
  ]);
  await load('MaterialIcons', [
    File('${Platform.environment['FLUTTER_ROOT']}/bin/cache/artifacts/material_fonts/MaterialIcons-Regular.otf'),
  ]);
}

/// Popup thông báo thật và dòng báo kết quả thao tác («Đã lưu», «Đã duyệt») tới sát nhau.
void main() {
  setUpAll(_loadFonts);
  final m = NotificationOverlayManager();
  var tapped = 0;

  Future<void> pump(WidgetTester t, Size size) async {
    t.view.physicalSize = size;
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    m.clear();
    tapped = 0;
    await t.pumpWidget(MaterialApp(
      theme: SboxTheme.light(),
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

    testWidgets('$name: màn thu ngân chỉ có một cảnh báo và một dòng ngắn, «Đã in» không xóa cảnh báo', (t) async {
      await pump(t, size);
      m.showSuccess(title: 'Đang gửi in', message: '', relatedEntityType: kPosPrintNotifyKind);
      m.showWarning(title: 'Máy in hết giấy', message: '');
      m.showSuccess(title: 'Đã in', message: '', relatedEntityType: kPosPrintNotifyKind);
      await settle(t);
      expect(find.textContaining('Đang gửi in', findRichText: true), findsNothing);
      final card = t.getRect(find.text('Máy in hết giấy'));
      final pill = t.getRect(find.textContaining('Đã in', findRichText: true));
      expect(card.overlaps(pill), isFalse);

      m.showError(title: 'Không lưu được', message: '');
      await settle(t);
      expect(m.notifications.single.title, 'Không lưu được', reason: 'cảnh báo mới thay cảnh báo cũ, không chồng thẻ');
      expect(t.takeException(), isNull);
      await t.pump(const Duration(seconds: 6));
    });

    testWidgets('$name: cảnh báo dài hiện đủ chữ, ở lại đủ lâu để đọc', (t) async {
      await pump(t, size);
      const title = 'Đã báo bếp 3 món, chưa in phiếu giấy';
      const message = 'Máy in XP-80C cắm ở thiết bị khác của quán đang tắt hoặc mất mạng. Mở lại trong 5 phút thì phiếu tự in.';
      m.showWarning(title: title, message: message, duration: const Duration(seconds: 1), onTap: () => tapped++, actionLabel: 'Xem phiếu');
      await settle(t);
      for (final text in [title, message]) {
        final box = t.renderObject<RenderParagraph>(find.descendant(of: find.text(text), matching: find.byType(RichText)));
        expect(box.didExceedMaxLines, isFalse, reason: 'bị cắt: $text');
      }
      await t.pump(const Duration(seconds: 7));
      expect(find.text(message), findsOneWidget, reason: '${title.length + message.length} chữ, đọc gần 10 giây');
      await t.tap(find.text('Xem phiếu'));
      await settle(t);
      expect(tapped, 1);
      expect(find.text(message), findsNothing);
      await t.pump(const Duration(seconds: 12));
    });

    testWidgets('$name: dòng ngắn quá một hàng thì xuống dòng, không cắt', (t) async {
      await pump(t, size);
      const message = 'Trà sữa trân châu đường đen, Cà phê muối, Bánh mì chảo hai trứng, Nước ép dưa hấu';
      m.showSuccess(title: 'Đã chuyển 4 món sang Bàn 12', message: message);
      await settle(t);
      final box = t.renderObject<RenderParagraph>(find.textContaining('Đã chuyển 4 món', findRichText: true));
      expect(box.didExceedMaxLines, isFalse);
      expect(box.text.toPlainText(), contains(message));
      expect(t.takeException(), isNull);
      await t.pump(const Duration(seconds: 12));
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
