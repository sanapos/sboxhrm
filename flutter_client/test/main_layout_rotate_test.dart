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
import 'package:zkteco_flutter_client/services/branch_session.dart';
import 'package:zkteco_flutter_client/services/mobile_bottom_nav_prefs.dart';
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

  /// Dựng khung chính ở cỡ [size], chạy [than] rồi gỡ sạch. [tran] nhận các lỗi tràn khung.
  Future<void> khung(WidgetTester t, Size size, Future<void> Function() than,
      {List<String> modules = _modules, List<String>? tran}) async {
    SharedPreferences.setMockInitialValues({});
    SettingsHubScreen.debugPermittedItems = SettingsHubCatalog.allItems;
    t.view.physicalSize = size;
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    final cu = FlutterError.onError;
    FlutterError.onError = (e) {
      final chu = '${e.exception}';
      if (chu.contains('overflowed by')) tran?.add(chu.split('\n').first);
      if (!_boQua.hasMatch(chu)) cu?.call(e);
    };
    try {
      await http.runWithClient(
          () => t.pumpWidget(MultiProvider(
                providers: [
                  ChangeNotifierProvider(
                      create: (_) => AuthProvider()
                        ..debugSetUser(User(
                            id: 'u1', email: 'chu@quan.vn', fullName: 'Chủ', role: 'Admin', storeId: 's1', allowedModules: modules))),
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
      await than();
    } finally {
      await t.pumpWidget(const SizedBox.shrink());
      await http.runWithClient(SignalRService().disconnect, () => _api); // dùng chung: dừng vòng nối lại
      await t.pump(const Duration(minutes: 1));
      FlutterError.onError = cu;
      SettingsHubScreen.debugPermittedItems = null;
      SettingsLeaveGuard.set(null);
      NavigationNotifier.resetForNewSession();
    }
  }

  for (final (ten, ngang, doc) in [
    ('điện thoại', const Size(844, 390), const Size(390, 844)),
    ('iPad mini', const Size(1133, 744), const Size(744, 1133)),
    ('iPad', const Size(1180, 820), const Size(820, 1180)),
    ('máy tính bảng 10 inch', const Size(1280, 800), const Size(800, 1280)),
  ]) {
    testWidgets('Xoay $ten khi đang sửa Thông tin cửa hàng: trang còn mở, chữ còn đó', (t) async {
      await khung(t, ngang, () async {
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
      });
    });
  }

  // Màn nào cũng phải giữ: màn bán đang có giỏ, màn nhân viên đang gõ tìm. Trước đây chỉ Thiết lập SBOX đi theo khi đổi khung.
  // «Hàng hóa», «Hóa đơn» trên điện thoại nằm trong khung POS riêng.
  for (final (ma, lop) in [
    ('PosSell', '_PosSellBody'),
    ('Employee', 'EmployeesScreen'),
    ('PosProducts', 'PosProductsScreen'),
    ('PosSaleOrders', 'PosSaleOrderListScreen'),
  ]) {
    for (final (ten, doc, ngang) in [
      ('điện thoại', const Size(390, 844), const Size(844, 390)),
      ('iPad mini', const Size(744, 1133), const Size(1133, 744)),
    ]) {
      testWidgets('Xoay $ten khi đang mở $ma: vẫn là màn đó, không dựng lại', (t) async {
        await khung(t, doc, () async {
          NavigationNotifier.goToModule(ma);
          await cho(t, 8);
          State dangMo() => t.state(find.byWidgetPredicate((w) => '${w.runtimeType}' == lop));
          final truoc = dangMo();
          for (final size in [ngang, doc, ngang]) {
            t.view.physicalSize = size;
            await cho(t, 4);
            expect(identical(dangMo(), truoc), isTrue, reason: 'sang $size thì $ma dựng lại từ đầu');
          }
        });
      });
    }
  }

  testWidgets('Điện thoại: đổi ô Hàng hóa ↔ Hóa đơn thì màn cũ còn nguyên, về Trang chủ rồi mở lại mới tải mới', (t) async {
    await khung(t, const Size(390, 844), () async {
      State man(String lop) => t.state(find.byWidgetPredicate((w) => '${w.runtimeType}' == lop, skipOffstage: false));
      Future<void> mo(String ma) async {
        NavigationNotifier.goToModule(ma);
        await cho(t, 6);
      }

      await mo('PosProducts');
      final hang = man('PosProductsScreen');
      await mo('PosSaleOrders');
      expect(identical(man('PosProductsScreen'), hang), isTrue);
      await mo('PosProducts');
      expect(identical(man('PosProductsScreen'), hang), isTrue);
      NavigationNotifier.leavePosHubToAppHome();
      await cho(t, 6);
      expect(hang.mounted, isFalse);
      await mo('PosProducts');
      expect(man('PosProductsScreen').mounted, isTrue);
    });
  });

  // Mặt trái của việc giữ màn: đổi chi nhánh thì phải là màn mới. «Thiết lập SBOX» nằm ở thanh dưới, «Nhân viên» mở từ menu.
  for (final (ten, size) in [('điện thoại', const Size(390, 844)), ('máy tính', const Size(1280, 800))]) {
    for (final (ma, lop) in [
      ('SettingsHub', 'SettingsHubScreen'),
      ('Employee', 'EmployeesScreen'),
      ('PosSaleOrders', 'PosSaleOrderListScreen'),
    ]) {
      testWidgets('Đổi chi nhánh trên $ten khi đang mở $ma: dựng màn mới, không giữ dữ liệu chi nhánh cũ', (t) async {
        await khung(t, size, () async {
          MobileBottomNavPrefs.mainCustomized = true; // bộ ô mặc định: Trang chủ · Bán hàng · Chấm công · Thiết lập SBOX · Thêm
          MobileBottomNavPrefs.revision.value++;
          NavigationNotifier.goToModule(ma);
          await cho(t, 8);
          State dangMo() => t.state(find.byWidgetPredicate((w) => '${w.runtimeType}' == lop));
          final truoc = dangMo();
          final oDuoi = find.byWidgetPredicate((w) => '${w.key}'.contains('mobile_bottom_'));
          expect(oDuoi, size.width < 768 && ma == 'SettingsHub' ? findsOneWidget : findsNothing);
          final cn = BranchSession.instance..usesBranches = true;
          expect(await cn.select('cn2'), isNull);
          await cho(t, 4);
          expect(identical(dangMo(), truoc), isFalse);
          cn.clear();
          MobileBottomNavPrefs.clearCache();
          await cho(t, 2);
        });
      });
    }
  }

  testWidgets('Máy tính bảng dựng dọc: menu trái cuộn được tới mục cuối, tiêu đề dài không đẩy nút tài khoản ra ngoài', (t) async {
    final tran = <String>[];
    await khung(t, const Size(800, 700), tran: tran, () async {
      NavigationNotifier.goToModule('SettingsHub');
      SettingsHubScreen.pendingSubIndex.value = SettingsHubCatalog.byCode('store')!.index;
      await cho(t, 8);
      final menu = find.byType(NavigationRail);
      final muc = t.widget<NavigationRail>(menu).destinations;
      final cuoi = find.descendant(of: menu, matching: find.text((muc.last.label as Text).data!));
      expect(t.getRect(cuoi).bottom, greaterThan(700), reason: 'bài này cần menu dài hơn màn');
      await t.drag(menu, const Offset(0, -4000));
      await cho(t, 4);
      expect(t.getRect(cuoi).bottom, lessThanOrEqualTo(700));
      expect(t.getRect(find.byIcon(Icons.keyboard_arrow_down).first).right, lessThanOrEqualTo(800));
    }, modules: const [
      ..._modules, 'Dashboard', 'Attendance', 'Leave', 'Payroll', 'Task', 'KPI', 'Communication', 'PosSalesReport', 'Asset', 'CashTransaction',
      'MobileAttendance', 'AdvanceRequests', 'BonusPenalty', 'Meal', 'Feedback', 'Production', 'Department',
    ]);
    expect(tran.where((x) => x.contains('right')), isEmpty);
  });
}
