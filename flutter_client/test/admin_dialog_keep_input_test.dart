import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zkteco_flutter_client/providers/auth_provider.dart';
import 'package:zkteco_flutter_client/providers/permission_provider.dart';
import 'package:zkteco_flutter_client/screens/hr_documents_screen.dart';
import 'package:zkteco_flutter_client/screens/system_admin/admin_dialog_submit.dart';
import 'package:zkteco_flutter_client/screens/system_admin/users_tab.dart';
import 'package:zkteco_flutter_client/widgets/notification_overlay.dart';

/// 25/12/2026: tạo Super Admin bị máy chủ từ chối thì bảng nhập phải còn nguyên dữ liệu và hiện lỗi ngay trong bảng.
class _FullAccess extends PermissionProvider {
  @override
  bool canCreate(String? moduleCode) => true;
  @override
  bool canEdit(String? moduleCode) => true;
}

const _dup = 'Email chu@x.test đã được dùng cho một tài khoản quản trị (Super Admin / đại lý) khác.';

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  Future<void> settle(WidgetTester t) async {
    for (var i = 0; i < 8; i++) {
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await t.pump(const Duration(milliseconds: 100));
    }
  }

  for (final size in const [Size(1400, 900), Size(390, 780)]) {
    testWidgets('Tạo SuperAdmin lỗi: giữ dữ liệu, sửa rồi tạo lại được (${size.width.toInt()})', (t) async {
      t.view.physicalSize = size;
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      final sent = <Map<String, dynamic>>[];
      final client = MockClient((req) async {
        Map<String, dynamic> body = {'isSuccess': true, 'data': []};
        var code = 200;
        if (req.url.path.endsWith('/create-superadmin')) {
          sent.add(jsonDecode(req.body) as Map<String, dynamic>);
          if (sent.length == 1) {
            code = 400;
            body = {'isSuccess': false, 'message': _dup};
          } else {
            body = {'isSuccess': true, 'data': {}};
          }
        }
        return http.Response.bytes(utf8.encode(jsonEncode(body)), code,
            headers: {'content-type': 'application/json; charset=utf-8'});
      });
      await http.runWithClient(() async {
        await t.pumpWidget(MultiProvider(
          providers: [
            ChangeNotifierProvider(create: (_) => AuthProvider()),
            ChangeNotifierProvider<PermissionProvider>(create: (_) => _FullAccess()),
          ],
          child: const MaterialApp(home: Scaffold(body: UsersTab())),
        ));
        await settle(t);
        final create = find.ancestor(of: find.byIcon(Icons.person_add), matching: find.bySubtype<ButtonStyleButton>());
        await t.tap(create.evaluate().isNotEmpty ? create.first : find.byIcon(Icons.add).first);
        await settle(t);
        final dialog = find.byType(AlertDialog);
        expect(dialog, findsOneWidget);
        Finder field(int i) => find.descendant(of: dialog, matching: find.byType(TextField)).at(i);
        final submit = find.descendant(of: dialog, matching: find.widgetWithText(FilledButton, 'Tạo'));

        // Thiếu thông tin: lỗi trong bảng, không gọi máy chủ.
        await t.tap(submit);
        await settle(t);
        expect(find.descendant(of: dialog, matching: find.text('Vui lòng điền đầy đủ thông tin')), findsOneWidget);
        expect(sent, isEmpty);

        await t.enterText(field(0), 'Nguyễn Văn An');
        await t.enterText(field(1), 'chu@x.test');
        await t.enterText(field(2), 'matkhau123');
        await t.tap(submit);
        await settle(t);

        expect(dialog, findsOneWidget, reason: 'máy chủ từ chối thì bảng không được đóng');
        expect(find.descendant(of: dialog, matching: find.text(_dup)), findsOneWidget);
        expect([for (var i = 0; i < 3; i++) t.widget<TextField>(field(i)).controller!.text],
            ['Nguyễn Văn An', 'chu@x.test', 'matkhau123']);

        // Chạm nhầm ra ngoài không mất dữ liệu.
        await t.tapAt(const Offset(4, 4));
        await settle(t);
        expect(dialog, findsOneWidget);

        await t.enterText(field(1), 'khac@x.test');
        await t.tap(submit);
        await settle(t);
        expect(dialog, findsNothing);
        expect(sent.last, {'email': 'khac@x.test', 'password': 'matkhau123', 'fullName': 'Nguyễn Văn An'});
        await t.pump(const Duration(seconds: 6)); // thông báo nổi + hủy ô nhập
        expect(t.takeException(), isNull);
      }, () => client);
    });
  }

  testWidgets('Tài liệu nhân sự: máy chủ từ chối thì báo và giữ bảng, trước đây đóng bảng im lặng', (t) async {
    t.view.physicalSize = const Size(1400, 900);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    final sent = <String>[];
    final client = MockClient((req) async {
      final post = req.method == 'POST' && req.url.path.endsWith('/api/hr-documents');
      if (post) sent.add((jsonDecode(req.body) as Map)['title'] as String);
      final refused = post && sent.length == 1;
      return http.Response.bytes(
          utf8.encode(jsonEncode(refused
              ? {'isSuccess': false, 'message': 'Nhân viên này nằm ngoài phạm vi của bạn.'}
              : {'isSuccess': true, 'data': []})),
          refused ? 403 : 200,
          headers: {'content-type': 'application/json; charset=utf-8'});
    });
    NotificationOverlayManager().clear();
    await http.runWithClient(() async {
      await t.pumpWidget(ChangeNotifierProvider<PermissionProvider>(
        create: (_) => _FullAccess(),
        child: const MaterialApp(home: HrDocumentsScreen()),
      ));
      await settle(t);
      await t.tap(find.text('Thêm tài liệu'));
      await settle(t);
      final name = find.widgetWithText(TextField, 'Tên tài liệu *');
      await t.enterText(name, 'Hợp đồng An');
      final submit = find.text('Tạo');
      await t.tap(submit);
      await settle(t);
      expect(t.widget<TextField>(name).controller!.text, 'Hợp đồng An', reason: 'bảng còn mở, chữ còn nguyên');
      final shown = NotificationOverlayManager().notifications.single;
      expect((shown.title, shown.message), ('Không lưu được tài liệu', 'Nhân viên này nằm ngoài phạm vi của bạn.'));

      await t.tap(submit);
      await settle(t);
      expect(name, findsNothing);
      expect(sent, ['Hợp đồng An', 'Hợp đồng An']);
      NotificationOverlayManager().clear();
      await t.pump(const Duration(seconds: 12)); // hẹn giờ của thông báo nổi
      expect(t.takeException(), isNull);
    }, () => client);
  });

  testWidgets('Mất mạng (lời gọi ném lỗi): bảng còn mở và bấm lại được', (t) async {
    var calls = 0, saved = 0;
    final submit = AdminDialogSubmit();
    await t.pumpWidget(MaterialApp(
      home: Builder(
        builder: (context) => TextButton(
          onPressed: () => showDialog(
            context: context,
            builder: (ctx) => AlertDialog(
              content: submit.content(const TextField()),
              actions: [
                submit.saveButton(ctx, label: 'Lưu', call: () async {
                  if (++calls == 1) throw Exception('mất mạng');
                  return {'isSuccess': true};
                }, onSaved: (_) => saved++),
              ],
            ),
          ),
          child: const Text('mở'),
        ),
      ),
    ));
    await t.tap(find.text('mở'));
    await t.pumpAndSettle();
    await t.tap(find.text('Lưu'));
    await t.pumpAndSettle();
    expect(find.text('Không lưu được, thử lại sau.'), findsOneWidget);
    await t.tap(find.text('Lưu'));
    await t.pumpAndSettle();
    expect((calls, saved), (2, 1));
    expect(find.byType(AlertDialog), findsNothing);
  });
}
