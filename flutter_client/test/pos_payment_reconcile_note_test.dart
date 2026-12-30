import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zkteco_flutter_client/providers/theme_provider.dart';
import 'package:zkteco_flutter_client/screens/pos/pos_payment_reconcile_report_screen.dart';
import 'package:zkteco_flutter_client/utils/vietnamese_font.dart';
import 'package:zkteco_flutter_client/widgets/notification_overlay.dart';

/// Đối soát tiền về: ghi chú khoản lệch rồi lưu, hộp đóng lại êm; nút «Đánh dấu đã xử lý» giữ phông tiếng Việt của app.
void main() {
  final now = DateTime.now().toUtc();
  Map<String, Object?> row(String id, num amount, {String paid = 'Chuyển khoản'}) => {
        'id': id, 'status': 'Confirmed', 'provider': 'Tingee', 'amountExpected': amount, 'orderNo': 'HD-$id',
        'orderStatus': 'Completed', 'orderPaymentMethod': paid, 'transferContent': 'SBOX $id', 'standalone': false,
        'providerTransactionCode': 'GD-$id', 'tableName': '',
        'createdAt': now.subtract(const Duration(minutes: 40)).toIso8601String(),
        'confirmedAt': now.subtract(const Duration(minutes: 39)).toIso8601String(),
        'expiresAt': now.add(const Duration(minutes: 30)).toIso8601String(),
      };
  final cash = row('tienmat', 103000, paid: 'Tiền mặt');

  setUpAll(() async {
    final font = FontLoader(kVietnameseFontFamily);
    for (final f in ['Regular', 'Medium', 'SemiBold', 'Bold']) {
      font.addFont(Future.value(ByteData.view(File('assets/fonts/BeVietnamPro-$f.ttf').readAsBytesSync().buffer)));
    }
    await font.load();
  });

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    NotificationOverlayManager().clear();
  });

  testWidgets('đánh dấu «Đã xử lý» kèm ghi chú: hộp đóng không lỗi ô nhập, nút giữ phông của app', (t) async {
    final notes = <Object?>[];
    final client = MockClient((rq) async {
      final p = rq.url.path;
      final Object? data;
      if (p.endsWith('/tienmat/review')) {
        notes.add(jsonDecode(rq.body));
        data = {...cash, 'reviewedAt': now.toIso8601String(), 'reviewedBy': 'lan@caphemoc.vn', 'reviewNote': 'Đã sửa đơn sang chuyển khoản'};
      } else {
        data = p.endsWith('/transfer-intents') ? [row('khop', 100000), cash] : null;
      }
      return http.Response(jsonEncode({'isSuccess': true, 'data': data}), 200,
          headers: {'content-type': 'application/json; charset=utf-8'});
    });
    t.view.physicalSize = const Size(960, 900);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await http.runWithClient(() async {
      await t.pumpWidget(MaterialApp(theme: ThemeProvider().lightTheme, home: const PosPaymentReconcileReportScreen()));
      await t.pumpAndSettle();
      expect(find.text('Cần rà (1)'), findsOneWidget);

      final label = find.descendant(of: find.text('Đánh dấu đã xử lý'), matching: find.byType(RichText));
      final style = t.widget<RichText>(label).text.style!;
      expect(style.fontFamily, kVietnameseFontFamily, reason: 'kiểu chữ đặt ở nút làm mất phông của app');
      expect(style.fontSize, 12.5);

      await t.tap(find.text('Đánh dấu đã xử lý'));
      await t.pumpAndSettle();
      await t.enterText(find.byType(TextField), 'Đã sửa đơn sang chuyển khoản');
      await t.tap(find.text('Lưu'));
      // Từng nhịp một: hộp còn vẽ ô nhập trong lúc thu lại.
      for (var i = 0; i < 20; i++) {
        await t.pump(const Duration(milliseconds: 50));
        expect(t.takeException(), isNull, reason: 'nhịp $i');
      }
      expect(notes, [{'note': 'Đã sửa đơn sang chuyển khoản'}]);
      expect(find.text('Cần rà (0)'), findsOneWidget);
      expect(find.text('Đã sửa đơn sang chuyển khoản'), findsOneWidget);
      await t.pumpWidget(const SizedBox());
      await t.pump(const Duration(seconds: 12)); // thông báo tự tắt
    }, () => client);
  });
}
