import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zkteco_flutter_client/providers/auth_provider.dart';
import 'package:zkteco_flutter_client/providers/permission_provider.dart';
import 'package:zkteco_flutter_client/providers/theme_provider.dart';
import 'package:zkteco_flutter_client/screens/accounts_v2/ac_common.dart';
import 'package:zkteco_flutter_client/screens/accounts_v2/ac_editor.dart';
import 'package:zkteco_flutter_client/screens/role_permissions_screen.dart';
import 'package:zkteco_flutter_client/widgets/sbox/sbox_basics.dart';

const _json = {'content-type': 'application/json; charset=utf-8'};
http.Response _ok(Object? data) => http.Response(jsonEncode({'isSuccess': true, 'data': data}), 200, headers: _json);

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 10; i++) {
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
    await tester.pump(const Duration(milliseconds: 100));
  }
}

Widget _app(Widget home) => MaterialApp(theme: ThemeProvider().lightTheme, home: home);

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  // Tên bài không dấu để chạy lọc bằng --name trên Windows.
  test('Thu kho: xem duoc man ban, khong tao / sua don ban', () async {
    final p = PermissionProvider();
    await http.runWithClient(
        () => p.loadPermissions(role: 'ThuKho', freshSession: true, cacheKey: 'k:1'),
        () => MockClient((_) async => _ok([
              {'module': 'PosProducts', 'canView': true, 'canCreate': true, 'canEdit': true, 'canDelete': true, 'canExport': true},
            ])));
    expect(p.canView('PosSell'), isTrue);
    expect(p.canCreate('PosSell'), isFalse);
    expect(p.canEdit('PosSell'), isFalse);
    expect(p.canDelete('PosSell'), isFalse);
    expect(p.canCreate('PosPurchaseReceipts'), isTrue);
  });

  test('Chuc danh rieng doc tu tai khoan va chinh sach', () {
    final p = RolePolicy.fromJson({
      'isOwner': true,
      'myRole': 'Admin',
      'assignableRoles': ['Employee'],
      'titles': [
        {'code': 'ThuQuy', 'name': 'Thủ quỹ'},
      ],
    }, myUserId: 'me');
    expect([for (final t in p.titles) t.code], ['ThuQuy']);
    expect(p.titleName('ThuQuy'), 'Thủ quỹ');
  });

  testWidgets('Loi tai bang quyen: hien Thu lai, khong hien bang de luu', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1280, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final sent = <String>[];
    await http.runWithClient(() async {
      await tester.pumpWidget(MultiProvider(providers: [ChangeNotifierProvider(create: (_) => PermissionProvider()), ChangeNotifierProvider(create: (_) => AuthProvider())], child: _app(const Scaffold(body: RolePermissionsScreen()))));
      await _settle(tester);
    }, () => MockClient((r) async {
          sent.add('${r.method} ${r.url.path}');
          return http.Response(jsonEncode({'isSuccess': false, 'message': 'x'}), 500, headers: _json);
        }));
    expect(tester.takeException(), isNull);
    expect(find.byType(SboxEmptyState), findsWidgets);
    expect(find.byType(Checkbox), findsNothing);
    expect(sent.where((s) => !s.startsWith('GET')), isEmpty);
  });

  testWidgets('Tai khoan: chon chuc danh thi gan sau khi luu', (tester) async {
    await tester.binding.setSurfaceSize(const Size(900, 1400));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final sent = <String>[];
    final policy = RolePolicy.fromJson({
      'isOwner': true,
      'myRole': 'Admin',
      'assignableRoles': ['Employee', 'Cashier'],
      'titles': [
        {'code': 'ThuQuy', 'name': 'Thủ quỹ'},
      ],
    }, myUserId: 'me');
    final raw = {
      'id': 'u9', 'userName': 'an', 'email': 'an@t.vn', 'firstName': 'An', 'lastName': 'Lê', 'roles': ['Employee'],
      'isActive': true, 'permissionRole': null,
    };
    await http.runWithClient(() async {
      await tester.pumpWidget(_app(Scaffold(body: AcEditor(account: Account(raw), policy: policy, roleOptions: const []))));
      await _settle(tester);
      expect(tester.takeException(), isNull);
      await tester.ensureVisible(find.text('Thủ quỹ'));
      await tester.tap(find.text('Thủ quỹ'));
      await tester.pump();
      await tester.tap(find.text('Lưu'));
      await _settle(tester);
    }, () => MockClient((r) async {
          sent.add('${r.method} ${r.url.path} ${r.body}');
          return _ok(r.url.path.endsWith('service-areas') ? [] : raw);
        }));
    expect(sent.any((s) => s.startsWith('PUT') && s.contains('/api/accounts/u9/title') && s.contains('ThuQuy')), isTrue, reason: sent.join('\n'));
  });
}
