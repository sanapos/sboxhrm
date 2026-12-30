import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zkteco_flutter_client/l10n/app_tr.dart';
import 'package:zkteco_flutter_client/models/user.dart';
import 'package:zkteco_flutter_client/providers/auth_provider.dart';
import 'package:zkteco_flutter_client/providers/permission_provider.dart';
import 'package:zkteco_flutter_client/providers/theme_provider.dart';
import 'package:zkteco_flutter_client/screens/role_permissions_screen.dart';

import 'guide_shots/guide_shot_kit.dart' show loadGuideFonts;

/// Trang Phân quyền: chủ quán tìm chỗ cho / không cho nhân viên in tạm tính. Dòng «↳ In tạm tính» phải hiện khi máy chủ
/// gửi về, bảng phải thấy đủ cột ở mọi bề rộng cửa sổ, và lưu không được đụng tới quyền mà trang này không hiện.
const _package = ['PosSell', 'PosProducts', 'PosSellDiscount', 'PosSellPrintBill', 'PosSellVoidSent'];

class _Auth extends AuthProvider {
  @override
  User? get user => User(id: 'u1', email: 'chu@quan.vn', fullName: 'Chủ', role: 'Admin', storeId: 's1', allowedModules: _package);
  @override
  User? get currentUser => user;
}

class _Perm extends PermissionProvider {
  _Perm({this.editable = true});
  final bool editable;
  @override
  bool canEdit(String? moduleCode) => editable;
}

Map<String, dynamic> _row(String module, {bool view = true, bool edit = false, bool approve = false}) => {
      'permissionId': 'id-$module', 'module': module, 'moduleDisplayName': module, 'displayOrder': 1, 'canView': view,
      'canCreate': false, 'canEdit': edit, 'canDelete': false, 'canExport': false, 'canApprove': approve,
    };

Future<void> _settle(WidgetTester t) async {
  for (var i = 0; i < 8; i++) {
    await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
    await t.pump(const Duration(milliseconds: 100));
  }
}

/// Mở vai trò [role] trên trang, làm [act] rồi bấm lưu; trả các dòng đã gửi lên theo mã chức năng.
/// [menus] = bề rộng menu và danh sách thiết lập nằm bên trái trang.
Future<Map<String, Map>> _saveCashier(WidgetTester t, Size size, List<Map<String, dynamic>> rows,
    [Future<void> Function()? act, double menus = 0, Map<String, String> role = _cashier]) async {
  List<dynamic>? sent;
  await _openCashier(t, size, rows, () async {
    await act?.call();
    await t.pump();
    final save = find.text('Lưu thay đổi').evaluate().isEmpty ? find.byIcon(Icons.save) : find.text('Lưu thay đổi');
    await t.tap(save.first);
    await _settle(t);
    await t.pump(const Duration(seconds: 6)); // thông báo tự ẩn
  }, menus: menus, role: role, onSave: (body) => sent = body);
  return {for (final p in sent!.cast<Map>()) '${p['module']}': p};
}

const _cashier = {'roleName': 'Cashier', 'roleDisplayName': 'Thu ngân'};

/// Mở vai trò [role] trên trang rồi làm [act]; [onSave] nhận bảng quyền gửi lên.
Future<void> _openCashier(WidgetTester t, Size size, List<Map<String, dynamic>> rows, Future<void> Function() act,
    {double menus = 0, bool editable = true, Map<String, String> role = _cashier, void Function(List<dynamic>)? onSave}) async {
  t.view.physicalSize = size;
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  await http.runWithClient(() async {
    await t.pumpWidget(MultiProvider(
      providers: [
        ChangeNotifierProvider<AuthProvider>(create: (_) => _Auth()),
        ChangeNotifierProvider<PermissionProvider>(create: (_) => _Perm(editable: editable)),
      ],
      child: MaterialApp(theme: ThemeProvider().lightTheme, home: Scaffold(body: Row(children: [SizedBox(width: menus), const Expanded(child: RolePermissionsScreen())]))),
    ));
    await _settle(t);
    await t.tap(find.text(trRole(role['roleDisplayName']!)));
    await _settle(t);
    await act();
  }, () => MockClient((r) async {
        final path = r.url.path;
        Object? data = const [];
        if (path.endsWith('/all')) data = [{...role, 'permissions': rows}];
        if (path.endsWith('/modules')) data = [for (final m in rows) {'id': m['permissionId'], 'module': m['module'], 'moduleDisplayName': m['module'], 'displayOrder': 1}];
        if (path.endsWith('/by-role')) data = {...role, 'permissions': rows};
        if (r.method == 'PUT') {
          onSave?.call(jsonDecode(r.body) as List);
          data = true;
        }
        return http.Response(jsonEncode({'isSuccess': true, 'data': data}), 200, headers: {'content-type': 'application/json; charset=utf-8'});
      }));
  expect(t.takeException(), isNull);
}

/// Chỗ bấm của quyền có chữ [caption]: dạng bảng là ô tích ngay trên chữ, dạng thẻ thì bấm thẳng vào chữ.
Finder _box(WidgetTester t, String caption) {
  final text = find.text(caption);
  expect(text, findsOneWidget);
  if (find.text('Phê duyệt').evaluate().isEmpty) return text;
  return find
      .descendant(of: find.ancestor(of: text, matching: find.byType(Column)).first, matching: find.byType(Checkbox))
      .first;
}

void main() {
  setUpAll(loadGuideFonts); // phông thật, không thì chữ rộng gấp đôi và báo tràn oan
  setUp(() => SharedPreferences.setMockInitialValues({}));

  final full = [
    _row('PosSell', edit: true, approve: true), _row('PosProducts'), _row('PosSellDiscount', edit: true),
    _row('PosSellPrintBill', approve: true), _row('PosSellVoidSent', view: false),
  ];

  for (final (name, size) in [('may tinh', const Size(1500, 2600)), ('dien thoai', const Size(420, 4200))]) {
    testWidgets('Bo tick In tam tinh roi luu - $name', (t) async {
      final sent = await _saveCashier(t, size, full, () async {
        expect(find.text('↳ In tạm tính'), findsOneWidget);
        expect(find.text('↳ Giảm giá / chiết khấu khi bán'), findsOneWidget);
        expect(find.text('Phê duyệt'), name == 'dien thoai' ? findsNothing : findsOneWidget);
        await t.tap(_box(t, 'Được in'));
      });
      expect(sent['PosSellPrintBill']!['canApprove'], isFalse);
      expect(sent['PosSellPrintBill']!['canView'], isTrue);
      expect(sent['PosSellDiscount']!['canEdit'], isTrue);
      expect(sent['PosSell']!['canApprove'], isTrue);
    });
  }

  // Màn KPI bảo quản lý «nhờ chủ cửa hàng đánh dấu Gửi thông báo»: trước đây ô này bị ẩn nên không ai cấp được quyền.
  for (final (name, size) in [('may tinh', const Size(1500, 2600)), ('dien thoai', const Size(420, 4200))]) {
    testWidgets('Cho gui thong bao roi luu - $name', (t) async {
      final sent = await _saveCashier(t, size, [...full, _row('Notification')], () => t.tap(_box(t, 'Gửi thông báo')), 0,
          const {'roleName': 'Manager', 'roleDisplayName': 'Quản lý'});
      expect(sent['Notification']!['canCreate'], isTrue);
      expect(sent['Notification']!['canView'], isTrue);
    });

    testWidgets('Thu ngan khong co o Gui thong bao, may chu cung khong cho gui - $name', (t) async {
      await _openCashier(t, size, [...full, _row('Notification')], () async {
        expect(find.text('Thông báo'), findsWidgets);
        expect(find.text('Gửi thông báo'), findsNothing);
      });
    });
  }

  for (final width in const [360.0, 390.0]) {
    testWidgets('Điện thoại ${width.round()}: các nút trên đầu trang không che tên trang, không tràn', (t) async {
      final sent = await _saveCashier(t, Size(width, 4200), full, () async {
        final title = find.descendant(of: find.byType(AppBar), matching: find.text('Phân quyền'));
        expect(t.getSize(title).width, greaterThan(60));
        expect(find.byTooltip('Mẫu phân quyền'), findsOneWidget);
      });
      expect(sent.keys, contains('PosSell'));
    });
  }

  testWidgets('Dong may chu khong gui ve thi khong ghi de', (t) async {
    // Máy chủ bản cũ lọc mất quyền con: trước đây app tự thêm dòng trống rồi lưu cả nó, thu ngân mất quyền in tạm tính.
    final sent = await _saveCashier(t, const Size(1500, 2600), full.take(2).toList());
    expect(sent.keys, unorderedEquals(['PosSell', 'PosProducts']));
  });

  testWidgets('Dong may chu khong gui ma chu quan tick thi van gui', (t) async {
    final sent = await _saveCashier(t, const Size(1500, 2600), full.take(3).toList(), () async {
      await t.tap(_box(t, 'Được in'));
    });
    expect(sent['PosSellPrintBill']!['canApprove'], isTrue);
    expect(sent.keys, isNot(contains('PosSellVoidSent')));
  });

  // Trong Thiết lập, trang nằm sau menu trái (60 thu gọn, 250 mở rộng) và danh sách thiết lập (291, cửa sổ từ 1.100).
  // Trước đây bảng rộng cứng: cửa sổ 1.366 mất cột «Phê duyệt», máy bán hàng 1.280 mở menu chỉ còn cột «Xem danh sách».
  for (final (window, menu) in [
    (800, 60), (1024, 60), (1024, 250), (1100, 250), (1280, 60), (1280, 250), (1366, 60), (1366, 250),
    (1440, 60), (1440, 250), (1536, 60), (1600, 250), (1920, 60), (1920, 250),
  ]) {
    testWidgets('Thay va tick duoc moi o quyen - cua so $window, menu $menu', (t) async {
      final menus = menu + (window >= 1100 ? 291 : 0);
      final sent = await _saveCashier(t, Size(window.toDouble(), 6000), full, () async {
        for (final f in [find.byType(Checkbox), find.byIcon(Icons.check_circle), find.byIcon(Icons.circle_outlined)]) {
          for (var i = 0; i < f.evaluate().length; i++) {
            expect(t.getRect(f.at(i)).right, lessThanOrEqualTo(window), reason: 'ô tích nằm ngoài cửa sổ');
          }
        }
        for (final label in ['Vào bán', 'Order', 'Thanh toán', 'Được in', 'Được hủy']) {
          expect(find.text(label).hitTestable(), findsOneWidget, reason: label);
        }
        await t.tap(_box(t, 'Được in'));
      }, menus.toDouble());
      expect(sent['PosSellPrintBill']!['canApprove'], isFalse);
      expect(sent['PosSell']!['canApprove'], isTrue);
    });
  }

  // Dạng thẻ hiện cả trên máy tính: người chỉ được xem bấm vào thì quyền không được đổi, như ô tích trong bảng.
  for (final (name, size, menus) in [('bang', const Size(1500, 2600), 0.0), ('the', const Size(1366, 2600), 541.0)]) {
    testWidgets('Nguoi chi duoc xem bam vao quyen thi khong doi - dang $name', (t) async {
      await _openCashier(t, size, full, () async {
        final on = find.byWidgetPredicate((w) => w is Checkbox ? w.value == true : w is Icon && w.icon == Icons.check_circle);
        final before = on.evaluate().length;
        await t.tap(_box(t, 'Được in'), warnIfMissed: false);
        await t.pump();
        expect(on.evaluate().length, before);
        expect(find.text('Lưu thay đổi'), findsNothing);
      }, menus: menus, editable: false);
    });
  }

  // «Quản lý» ở đây là người: trước đây trang hiện như nút «Quản lý» (Manage), còn mức «Toàn quyền» thành Governor.
  for (final (lang, person, button) in const [
    ('en', 'Manager', 'Manage'), ('ko', '매니저', '관리'), ('ja', 'マネージャー', '管理'), ('zh', '经理', '管理'), //
  ]) {
    testWidgets('Tieng nuoc ngoai ($lang): ten chuc danh dung nghia, bang khong tran', (t) async {
      SharedPreferences.setMockInitialValues({'languageCode': lang}); // lúc mở, app đọc lại ngôn ngữ đã lưu
      await t.runAsync(() => trUseLanguage(lang));
      addTearDown(() => trUseLanguage('vi'));
      for (final (size, menus) in const [(Size(1500, 2600), 0.0), (Size(1366, 6000), 541.0), (Size(390, 4200), 0.0)]) {
        await _openCashier(t, size, full, () async {
          expect(find.textContaining(person), findsWidgets, reason: '$size');
          expect(find.text(button), findsNothing, reason: '$size');
          if (menus == 0 && size.width > 1000) {
            final all = t.renderObject<RenderParagraph>(find.text(tr('Toàn quyền')).first);
            expect(all.didExceedMaxLines, isFalse, reason: 'tên cột bị cắt');
          }
        }, menus: menus, role: const {'roleName': 'Manager', 'roleDisplayName': 'Quản lý'});
      }
    });
  }
}
