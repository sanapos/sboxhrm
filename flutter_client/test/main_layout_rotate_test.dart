import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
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
import 'package:zkteco_flutter_client/screens/main_layout.dart';
import 'package:zkteco_flutter_client/screens/main_layout_hrm_nav.dart';
import 'package:zkteco_flutter_client/screens/main_layout_nav_hook.dart';
import 'package:zkteco_flutter_client/screens/settings_hub_screen.dart';
import 'package:zkteco_flutter_client/services/pos_offline_service.dart';
import 'package:zkteco_flutter_client/services/signalr_service.dart';
import 'package:zkteco_flutter_client/utils/pos_usb_printer.dart';
import 'package:zkteco_flutter_client/utils/settings_hub_catalog.dart';
import 'package:zkteco_flutter_client/widgets/settings/settings_page.dart';

import 'guide_shots/guide_shot_kit.dart' show loadGuideFonts;

/// Xoay máy khi Thiết lập SBOX đang mở trong khung chính. Qua mốc 768 (điện thoại, iPad mini) khung điện thoại và khung
/// máy tính bảng là hai cây khác nhau: trước đây trang đang sửa bị đóng, về trang tổng quan, mất phần chưa lưu.
const _modules = ['SettingsHub', 'PosSell', 'PosProducts', 'PosSaleOrders', 'Employee', 'WorkSchedule'];

http.Response _json(Object? data) => http.Response(jsonEncode({'isSuccess': true, 'data': data}), 200,
    headers: {'content-type': 'application/json; charset=utf-8'});

final _api = MockClient((r) async {
  final p = r.url.path;
  if (p.endsWith('/my-permissions')) {
    return _json([
      for (final m in _modules)
        {'module': m, 'canView': true, 'canCreate': true, 'canEdit': true, 'canDelete': true, 'canExport': true, 'canApprove': true},
    ]);
  }
  if (p.contains('my-modules')) return _json(_modules);
  return _json(['resource', 'sessions', 'products', 'notif'].any(p.contains) ? const [] : const <String, dynamic>{});
});

/// Có sẵn từ trước ở môi trường thử: khung chính báo quyền của chủ ngay lúc dựng, dữ liệu giả rỗng nên vài chỗ tràn khung.
final _boQua = RegExp('overflowed by|called during build|MissingPluginException');

void main() {
  setUpAll(() async {
    await loadGuideFonts();
    hrmNavItemsHook = hrmNavItems;
    // Dịch vụ sống suốt app: tạo trước, ngoài đồng hồ giả của từng bài.
    SharedPreferences.setMockInitialValues({});
    await PosOfflineService.instance.init('s1');
    PosUsbPrinter.deviceEvents.listen((_) {});
    await hrmScreensLib.ensure();
    AndroidFlutterLocalNotificationsPlugin.registerWith();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel('dexterous.com/flutter/local_notifications'), (c) async => c.method == 'initialize' ? true : null);
  });

  Future<void> cho(WidgetTester t, [int n = 6]) => http.runWithClient(() async {
        for (var i = 0; i < n; i++) {
          await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
          await t.pump(const Duration(milliseconds: 100));
        }
      }, () => _api);

  for (final (ten, ngang, doc) in [
    ('điện thoại', const Size(844, 390), const Size(390, 844)),
    ('iPad mini', const Size(1133, 744), const Size(744, 1133)),
    ('iPad', const Size(1180, 820), const Size(820, 1180)),
    ('máy tính bảng 10 inch', const Size(1280, 800), const Size(800, 1280)),
  ]) {
    testWidgets('Xoay $ten khi đang sửa Thông tin cửa hàng: trang còn mở, chữ còn đó', (t) async {
      SharedPreferences.setMockInitialValues({});
      SettingsHubScreen.debugPermittedItems = SettingsHubCatalog.allItems;
      t.view.physicalSize = ngang;
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      final cu = FlutterError.onError;
      FlutterError.onError = (e) => _boQua.hasMatch('${e.exception}') ? null : cu?.call(e);
      try {
        await http.runWithClient(
            () => t.pumpWidget(MultiProvider(
                  providers: [
                    ChangeNotifierProvider(
                        create: (_) => AuthProvider()
                          ..debugSetUser(User(
                              id: 'u1', email: 'chu@quan.vn', fullName: 'Chủ', role: 'Admin', storeId: 's1', allowedModules: _modules))),
                    ChangeNotifierProvider(create: (_) => PermissionProvider()),
                  ],
                  child: MaterialApp(
                    theme: ThemeProvider().lightTheme,
                    localizationsDelegates: const [
                      AppLocalizations.delegate,
                      GlobalMaterialLocalizations.delegate,
                      GlobalWidgetsLocalizations.delegate,
                      GlobalCupertinoLocalizations.delegate,
                    ],
                    supportedLocales: const [Locale('vi')],
                    locale: const Locale('vi'),
                    home: const MainLayout(),
                  ),
                )),
            () => _api);
        await cho(t);
        final trang = SettingsHubCatalog.byCode('store')!;
        SettingsHubScreen.pendingSubIndex.value = trang.index;
        NavigationNotifier.goToModule('SettingsHub');
        await cho(t, 8);
        final o = find.descendant(of: find.byKey(ValueKey('settings-${trang.index}')), matching: find.byType(EditableText)).first;
        await t.enterText(o, 'Quán đang sửa tên');
        await cho(t, 2);
        for (final size in [doc, ngang, doc]) {
          t.view.physicalSize = size;
          await cho(t, 4);
          expect(SettingsHubScreen.activeSubPageTitle, trang.label, reason: 'sang $size thì về trang tổng quan');
          expect(find.text('Quán đang sửa tên'), findsWidgets, reason: 'sang $size thì mất chữ');
          expect(SettingsLeaveGuard.active, isTrue, reason: 'sang $size thì quên là chưa lưu');
          expect(SettingsHubScreen.internalBackCallback, isNotNull, reason: 'sang $size thì nút quay lại không về danh sách');
        }
      } finally {
        await t.pumpWidget(const SizedBox.shrink());
        await http.runWithClient(SignalRService().disconnect, () => _api); // dùng chung: dừng vòng nối lại
        await t.pump(const Duration(minutes: 1));
        FlutterError.onError = cu;
        SettingsHubScreen.debugPermittedItems = null;
        SettingsLeaveGuard.set(null);
        NavigationNotifier.resetForNewSession();
      }
    });
  }
}
