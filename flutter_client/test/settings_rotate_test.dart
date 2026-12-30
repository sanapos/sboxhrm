import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zkteco_flutter_client/l10n/app_localizations.dart';
import 'package:zkteco_flutter_client/models/user.dart';
import 'package:zkteco_flutter_client/providers/auth_provider.dart';
import 'package:zkteco_flutter_client/providers/permission_provider.dart';
import 'package:zkteco_flutter_client/providers/theme_provider.dart';
import 'package:zkteco_flutter_client/screens/settings_hub_pages_hrm.dart';
import 'package:zkteco_flutter_client/screens/settings_hub_screen.dart';
import 'package:zkteco_flutter_client/utils/settings_hub_catalog.dart';
import 'package:zkteco_flutter_client/utils/settings_hub_hrm_hook.dart';
import 'package:zkteco_flutter_client/widgets/settings/settings_page.dart';

import 'guide_shots/guide_shot_kit.dart' show loadGuideFonts;

/// Xoay máy, kéo cửa sổ khi đang ở Thiết lập SBOX: menu trái hiện hay ẩn thì trang đang mở vẫn phải còn nguyên phần
/// chưa lưu. Trước đây qua mốc 1.100 điểm ảnh là trang dựng lại từ đầu, chữ đang gõ mất mà không hỏi.
/// Khung chính (điện thoại ↔ máy tính bảng) thử ở main_layout_rotate_test.dart.

const _ngang = Size(1280, 800), _doc = Size(800, 1280), _dienThoai = Size(390, 844);

http.Response _reply(http.BaseRequest r) {
  final p = r.url.path;
  Object? data = <String, dynamic>{};
  if (p.endsWith('/pos/sell-settings')) data = {'sellProfile': 'Restaurant', 'enableResources': true, 'showFloorPlan': true};
  if (['resource', 'sessions', 'products', 'my-modules'].any(p.contains)) data = const [];
  return http.Response(jsonEncode({'isSuccess': true, 'data': data}), 200, headers: {'content-type': 'application/json; charset=utf-8'});
}

Future<void> _wait(WidgetTester t, [int n = 6]) async {
  for (var i = 0; i < n; i++) {
    await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 5)));
    await t.pump(const Duration(milliseconds: 100));
  }
}

/// Gỡ màn, chờ mọi hẹn giờ còn lại chạy hết.
Future<void> _dong(WidgetTester t) async {
  await t.pumpWidget(const SizedBox());
  await t.pump(const Duration(seconds: 40));
}

Future<void> _xoay(WidgetTester t, Size size) async {
  t.view.physicalSize = size;
  await _wait(t, 3);
}

/// Mở thẳng trang [code] (null = trang tổng quan) ở màn ngang rồi chạy [body].
Future<void> _mo(WidgetTester t, String? code, Future<void> Function() body) async {
  t.view.physicalSize = _ngang;
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  // Dữ liệu giả rỗng, cửa sổ hẹp: vài trang tràn khung ở bài thử. Bài này chỉ xét trang có bị dựng lại không.
  final cu = FlutterError.onError;
  FlutterError.onError = (e) => '${e.exception}'.contains('overflowed by') ? null : cu?.call(e);
  final perm = PermissionProvider();
  try {
    await http.runWithClient(() async {
      await perm.loadPermissions(role: 'Admin', freshSession: true);
      await t.pumpWidget(MultiProvider(
        providers: [
          ChangeNotifierProvider(
              create: (_) =>
                  AuthProvider()..debugSetUser(User(id: 'u1', email: 'chu@shop.vn', fullName: 'Chủ', role: 'Admin', storeId: 's1'))),
          ChangeNotifierProvider.value(value: perm),
          ChangeNotifierProvider(create: (_) => ThemeProvider()),
        ],
        child: MaterialApp(
          theme: ThemeProvider().lightTheme,
          localizationsDelegates: const [AppLocalizations.delegate, DefaultMaterialLocalizations.delegate, DefaultWidgetsLocalizations.delegate],
          home: SettingsHubScreen(initialCode: code),
        ),
      ));
      await _wait(t);
      await body();
      await _dong(t);
    }, () => MockClient((r) async => _reply(r)));
  } finally {
    FlutterError.onError = cu;
    perm.dispose();
  }
}

/// Các ô nhập được trong trang (không tính ô tìm ở menu trái).
List<EditableText> _oNhap(Finder page) => [
      for (final e in find.descendant(of: page, matching: find.byType(EditableText)).evaluate())
        if (e.widget case final EditableText w when !w.readOnly) w,
    ];

/// Tìm lại ô theo bộ giữ chữ: trang vẽ lại thì widget đã là cái khác.
Finder _cuaO(EditableText o) => find.byWidgetPredicate((w) => w is EditableText && w.controller == o.controller);

void main() {
  setUpAll(loadGuideFonts);
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    SettingsHubScreen.debugPermittedItems = SettingsHubCatalog.allItems;
    settingsHubHrmPage = hrmSettingsHubPage;
  });
  tearDown(() {
    SettingsHubScreen.debugPermittedItems = null;
    SettingsLeaveGuard.set(null);
  });

  group('Xoay máy, trang đang mở còn nguyên:', () {
    for (final item in SettingsHubCatalog.allItems) {
      if (item.code == 'gateway') continue; // mở là dò mạng LAN thật; trang không có gì để nhập
      testWidgets(item.label, (t) async {
        await _mo(t, item.code, () async {
          final page = find.byKey(ValueKey('settings-${item.index}'));
          final luc = t.element(page);
          // Gõ vào từng ô như người dùng (ô tiền tự thêm dấu chấm nên lấy chữ sau khi gõ).
          final da = <String>[];
          for (final (i, o) in _oNhap(page).indexed) {
            await t.showKeyboard(_cuaO(o));
            t.testTextInput.enterText('${71 + i}');
            await t.pump();
            da.add(o.controller.text);
          }
          await _wait(t, 2);
          for (final size in [_doc, _ngang, _dienThoai, _ngang]) {
            await _xoay(t, size);
            expect(page, findsOneWidget, reason: 'sang $size thì trang bị đóng');
            expect(identical(t.element(page), luc), isTrue, reason: 'sang $size thì trang bị dựng lại');
          }
          final con = [for (final o in _oNhap(page)) o.controller.text];
          expect([for (final chu in da) if (!con.contains(chu)) chu], isEmpty, reason: 'chữ đã gõ $da, còn $con');
        });
      });
    }
  });

  testWidgets('Đang sửa dở, xoay máy rồi bấm quay lại: chữ còn đó và vẫn hỏi trước khi bỏ', (t) async {
    await _mo(t, 'store', () async {
      final page = find.byKey(ValueKey('settings-${SettingsHubCatalog.byCode('store')!.index}'));
      await t.enterText(_cuaO(_oNhap(page).first), 'Quán đang sửa tên');
      await _wait(t, 2);
      expect(SettingsLeaveGuard.active, isTrue);
      for (final size in [_doc, _dienThoai, _ngang, _doc]) {
        await _xoay(t, size);
        expect(find.text('Quán đang sửa tên'), findsWidgets, reason: 'sang $size thì mất chữ');
        expect(SettingsLeaveGuard.active, isTrue, reason: 'sang $size thì quên là chưa lưu');
      }
      SettingsHubScreen.internalBackCallback!();
      await _wait(t, 3);
      expect(find.text('Bỏ thay đổi chưa lưu?'), findsOneWidget);
      await t.tap(find.text('Ở lại'));
      await _wait(t, 3);
      expect(find.text('Quán đang sửa tên'), findsWidgets);
    });
  });

  testWidgets('Trang tổng quan: xoay máy còn chữ đang tìm và kết quả', (t) async {
    await _mo(t, null, () async {
      await t.enterText(find.byType(TextField).first, 'phụ thu');
      await _wait(t, 3);
      expect(find.text('Phụ thu & phí giao hàng'), findsWidgets);
      for (final size in [_doc, _dienThoai, _ngang]) {
        await _xoay(t, size);
        expect(find.widgetWithText(TextField, 'phụ thu'), findsWidgets, reason: 'sang $size thì ô tìm trống');
        expect(find.text('Phụ thu & phí giao hàng'), findsWidgets, reason: 'sang $size thì mất kết quả');
      }
    });
  });
}
