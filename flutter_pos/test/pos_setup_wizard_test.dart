import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:intl/date_symbol_data_local.dart';
import 'package:provider/provider.dart';
import 'package:sbox_pos/l10n/app_locale.dart';
import 'package:sbox_pos/main.dart';
import 'package:sbox_pos/models/pos_sell_industry.dart';
import 'package:sbox_pos/providers/permission_provider.dart';
import 'package:sbox_pos/screens/hrm_module_unavailable_screen.dart';
import 'package:sbox_pos/screens/main_layout.dart' show ScreenRefreshNotifier;
import 'package:sbox_pos/screens/pos/pos_accounts_screen.dart';
import 'package:sbox_pos/screens/pos/pos_mobile_hub_screen.dart';
import 'package:sbox_pos/screens/pos/setup_wizard/pos_setup_printers.dart';
import 'package:sbox_pos/screens/pos/setup_wizard/pos_setup_quick_tables.dart';
import 'package:sbox_pos/screens/pos/setup_wizard/pos_setup_wizard_screen.dart';
import 'package:sbox_pos/screens/pos/setup_wizard/pos_setup_wizard_state.dart';
import 'package:sbox_pos/screens/settings_hub_screen.dart';
import 'package:sbox_pos/services/pos_network_monitor.dart';
import 'package:sbox_pos/utils/navigation_notifier.dart';
import 'package:sbox_pos/utils/pos_lite_mode.dart';
import 'package:sbox_pos/utils/pos_print_orchestrator.dart';
import 'package:sbox_pos/utils/pos_sell_settings_helper.dart';
import 'package:sbox_pos/utils/settings_hub_catalog.dart';
import 'package:sbox_pos/widgets/notification_overlay.dart';
import 'package:sbox_pos/widgets/sbox/sbox_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/pos_screen_harness.dart';

/// Trình «Bắt đầu bán hàng»: cửa hàng mới được dẫn qua đủ các bước, mở lại được từ Thiết lập SBOX, cửa hàng đã xong
/// thì không bị làm phiền.

const _t1 = Size(960, 540); // T1 / T2 / D2: 1920×1080, độ phóng 2
const _d1 = Size(1366, 768);
const _v2s = Size(360, 720);
const _v1s = Size(360, 640);

/// Gói bán hàng thường gặp + các mục thiết lập trình này mở sang.
const _modules = [
  'PosSell', 'PosProducts', 'PosCustomers', 'PosSaleOrders', 'SettingsHub', 'PosPrinters', 'UserManagement', 'CashTransaction', //
];

/// Cửa hàng giả: số liệu đổi theo những gì trình này tạo.
class _Shop {
  _Shop({this.profile = 'Restaurant', this.products = 0, this.resources = 0, this.staff = 0, this.banks = 0, this.age = 1});

  String profile;
  int products, resources, staff, banks, age;

  /// Máy chủ không trả lời được tình trạng cửa hàng.
  bool down = false;

  /// Cho bán khi hết hàng; cửa hàng mới mặc định tắt.
  bool sellWhenOut = false;
  List<Map<String, Object?>> impact = const [];
  final areas = <Map<String, Object?>>[];
  final health = <Map<String, Object?>>[];

  /// Máy in đã khai trên máy chủ.
  final printers = <Map<String, Object?>>[];

  /// Món và bàn tạo từ trình này, trả lại cho lưới bán và sơ đồ.
  final menu = <Map<String, Object?>>[], tables = <Map<String, Object?>>[];

  Object _menu(http.Request rq) {
    final items = rq.url.queryParameters.containsKey('updatedSince') ? const <Object?>[] : menu;
    return {
      'items': items, 'total': menu.length, 'totalCount': menu.length, 'sellableTotal': menu.length, 'page': 1, 'totalPages': 1, //
      'serverTime': DateTime.now().toUtc().toIso8601String(),
    };
  }

  /// Quyền của vai tự tạo (chủ cửa hàng thì không hỏi).
  List<Map<String, Object?>> permissions = const [];

  bool get _floor => const {'Restaurant', 'Salon', 'RoomHourly', 'Hotel'}.contains(profile);

  int get asked => server.calls.where((c) => c.endsWith('/api/settings-health/setup')).length;

  late final server = FakePosServer({
    '/api/settings-health/setup': (_) => down
        ? const FakeError('Máy chủ đang bận', 503)
        : {
            'sellProfile': profile,
            'usesFloor': _floor,
            'products': products,
            'resources': resources,
            'staffAccounts': staff,
            'bankAccounts': banks,
            'cashierShift': false,
            'storeAgeDays': age,
            'needsSetup': products == 0 || (_floor && resources == 0 && age <= 30),
          },
    '/api/settings-health': (_) => health,
    '/api/pos/sell-settings/profile-change-impact': (_) => impact,
    '/api/pos/sell-settings': (rq) {
      if (rq.method == 'PUT') {
        final b = jsonDecode(rq.body) as Map;
        profile = '${b['sellProfile']}';
        sellWhenOut = b['allowNegativeStock'] == true;
      }
      return {'id': 'ss1', 'sellProfile': profile, 'enableResources': _floor, 'showFloorPlan': _floor, 'allowNegativeStock': sellWhenOut};
    },
    '/api/pos/products/quick': (rq) {
      products++;
      final b = jsonDecode(rq.body) as Map;
      menu.add({
        'id': 'p$products', 'productCode': 'P$products', 'name': b['name'], 'basePrice': b['basePrice'], 'productType': '0', //
        'isActive': true, 'isDirectSale': true, 'baseUnitName': 'Ly', 'units': const <Object?>[], 'variants': const <Object?>[],
      });
      return menu.last;
    },
    '/api/pos/products': _menu,
    '/api/pos/sales/products': _menu,
    '/api/pos/service-areas': (rq) {
      if (rq.method == 'GET') return areas;
      final a = {'id': 'k${areas.length + 1}', 'name': (jsonDecode(rq.body) as Map)['name']};
      areas.add(a);
      return a;
    },
    '/api/pos/service-resources': (rq) {
      if (rq.method == 'GET') return tables;
      resources++;
      tables.add({'id': 'b$resources', 'occupancyStatus': 'Free', 'lineCount': 0, 'subtotal': 0, ...jsonDecode(rq.body) as Map<String, dynamic>});
      return tables.last;
    },
    '/api/pos/printers': (rq) => rq.method == 'GET' ? printers : {'id': 'may-moi', ...jsonDecode(rq.body) as Map<String, dynamic>},
    '/my-permissions': (_) => permissions,
    for (final p in ['/hub-health', '/commercial-profile', '/customer-display', '/einvoice/settings', '/loyalty-settings'])
      p: (_) => <String, Object?>{},
  });
}

/// Đứng thay màn chính của app.
class _Home extends StatelessWidget {
  const _Home();
  @override
  Widget build(BuildContext context) {
    context.watch<PermissionProvider>(); // khung chính tải quyền trước rồi mới mời
    return const Scaffold(body: Center(child: Text('MÀN CHÍNH')));
  }
}

BuildContext _home(WidgetTester t) => t.element(find.text('MÀN CHÍNH', skipOffstage: false));

/// Việc khung chính làm sau khi tải quyền.
Future<void> _autoOpen(WidgetTester t) async {
  unawaited(PosSetupWizardScreen.maybeAutoOpen(_home(t)));
  await settle(t, 16);
}

Finder _btn(String label) => find.widgetWithText(SboxButton, label);

Future<void> _tap(WidgetTester t, Finder f) async {
  await settle(t, 3); // ô vừa gõ còn đang tự cuộn
  await t.ensureVisible(f);
  await t.pump();
  await t.tap(f);
  await settle(t);
}

bool _on(WidgetTester t, String label) => t.widget<SboxButton>(_btn(label)).onPressed != null;

final _wizard = find.byType(PosSetupWizardScreen);

/// Nút «Để sau» trên thanh tiêu đề (đóng cả trình), khác «Để sau» của từng bước.
final _later = find.descendant(of: find.byType(AppBar), matching: find.text('Để sau'));

/// Máy in USB đang cắm vào máy giả.
var _usb = <Map<String, Object?>>[];

/// Nhãn các bước đang hiện, theo thứ tự.
List<String> _steps(WidgetTester t) => [
      for (final w in t.widgetList<Text>(find.byType(Text)))
        if (w.style?.fontSize == 15 && w.style?.fontWeight == FontWeight.w800) w.data!,
    ];

final _dau = RegExp('[ăâđêôơưáàảãạắằẳẵặấầẩẫậéèẻẽẹếềểễệíìỉĩịóòỏõọốồổỗộớờởỡợúùủũụứừửữựýỳỷỹỵ]', caseSensitive: false);

PosSetupStatus _st({
  PosSellProfile profile = PosSellProfile.restaurant,
  bool usesFloor = true,
  int products = 0,
  int resources = 0,
  int banks = 0,
  int age = 1,
  bool needs = true,
}) =>
    PosSetupStatus(
      profile: profile,
      usesFloor: usesFloor,
      products: products,
      resources: resources,
      staffAccounts: 0,
      bankAccounts: banks,
      cashierShift: false,
      storeAgeDays: age,
      needsSetup: needs,
    );

void main() {
  setUpAll(() async {
    await initializeDateFormatting('vi_VN');
    await loadPosFonts();
  });
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    NotificationOverlayManager().clear();
    PosSellSettingsHelper.lastProfile = null;
    PosSellSettingsHelper.lastUsage = null;
    PosPrintOrchestrator.instance.debugPrinters = const [];
    NavigationNotifier.posHubTab.value = null;
    PosSetupWizardScreen.debugForget();
    PosLiteMode.enabled = false;
    _usb = [];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(const MethodChannel('com.sboxhrm/usb_printer'), (c) async => c.method == 'listDevices' ? _usb : null);
  });
  tearDown(() {
    PosLiteMode.enabled = false;
    AppLocale.setLanguageCode('vi');
    PosPrintOrchestrator.instance.debugPrinters = const [];
    PosSellSettingsHelper.lastProfile = null;
    PosSellSettingsHelper.lastUsage = null;
  });

  group('Quy tắc', () {
    test('bước «Bàn» chỉ hiện với ngành có sơ đồ', () {
      expect(PosSetupRules.visibleSteps(_st()), contains(PosSetupStep.tables));
      expect(PosSetupRules.visibleSteps(_st(profile: PosSellProfile.retail, usesFloor: false)),
          isNot(contains(PosSetupStep.tables)));
    });

    test('tự đánh dấu xong khi đã có dữ liệu; bước đầu chưa xong / chưa để sau', () {
      final prefs = PosSetupWizardPrefs();
      const none = PosSetupPrinterSummary();
      final s = _st(products: 3, banks: 1);
      bool done(PosSetupStep x, [PosSetupPrinterSummary p = none]) => PosSetupRules.isDone(x, s, p, prefs);
      expect(done(PosSetupStep.industry), isTrue, reason: 'cửa hàng đã có hàng');
      expect(done(PosSetupStep.products), isTrue);
      expect(done(PosSetupStep.tables), isFalse);
      expect(done(PosSetupStep.payment), isTrue);
      expect(done(PosSetupStep.printers), isFalse);
      expect(done(PosSetupStep.printers, const PosSetupPrinterSummary(hasInvoice: true)), isTrue);
      final steps = PosSetupRules.visibleSteps(s);
      expect(PosSetupRules.firstOpen(steps, done, prefs), PosSetupStep.tables);
      prefs.skipped.add('tables');
      expect(PosSetupRules.firstOpen(steps, done, prefs), PosSetupStep.printers);
      prefs.done.add('printers');
      expect(PosSetupRules.firstOpen(steps, done, prefs), PosSetupStep.staff);
    });

    test('tự mở: chỉ khi thiếu dữ liệu bán và chưa đóng', () {
      final prefs = PosSetupWizardPrefs();
      expect(PosSetupRules.shouldAutoOpen(status: _st(), prefs: prefs), isTrue);
      expect(PosSetupRules.shouldAutoOpen(status: _st(needs: false), prefs: prefs), isFalse);
      prefs.dismissed = true;
      expect(PosSetupRules.shouldAutoOpen(status: _st(), prefs: prefs), isFalse);
    });

    test('mã bàn tạo nhanh không trùng', () {
      expect(PosSetupQuickTables.codePrefix('Tầng 1'), 'T1');
      final plan = PosSetupQuickTables.plan(
          areaName: 'Tầng 1', count: 3, kind: PosResourceKind.table, usedCodes: {'t101', 'T103'});
      expect(plan.map((e) => e.code), ['T102', 'T104', 'T105']);
      expect(plan.first.name, 'Bàn 2');
    });

    test('mục máy in trong «Việc cần làm»', () {
      String status(PosSetupPrinterSummary s, {bool pos = true, bool kitchen = true}) =>
          '${posPrinterHealthItem(s, posChecks: pos, kitchenNeeded: kitchen)['status']}';
      const none = PosSetupPrinterSummary();
      expect(status(none, pos: false), 'info');
      expect(status(none, kitchen: false), 'todo');
      expect(status(const PosSetupPrinterSummary(local: 1, hasInvoice: true)), 'tip');
      expect(status(const PosSetupPrinterSummary(local: 1, hasInvoice: true), kitchen: false), 'ok');
      expect(status(const PosSetupPrinterSummary(local: 1, hasInvoice: true, hasKitchen: true)), 'ok');
    });
  });

  group('Cửa hàng mới đi hết các bước', () {
    for (final size in const [_t1, _d1, _v2s, _v1s]) {
      final name = '${size.width.toInt()}×${size.height.toInt()}';
      testWidgets('quán cafe, màn $name', (t) async {
        final shop = _Shop();
        final grid = <int>[];
        void onGrid() => grid.add(shop.products);
        ScreenRefreshNotifier.posSellProductGrid.addListener(onGrid);
        addTearDown(() => ScreenRefreshNotifier.posSellProductGrid.removeListener(onGrid));
        Future<void> pic(String s) => shot(t, 'trinh_${size.width.toInt()}x${size.height.toInt()}_$s');

        await withPosScreen(t, shop.server, const _Home(), () async {
          await _autoOpen(t);
          expect(_wizard, findsOneWidget);
          expect(_steps(t), ['Ngành hàng', 'Thực đơn', 'Bàn', 'Máy in', 'Nhận tiền', 'Nhân viên', 'Bán thử một đơn']);
          expect(find.text('0/7'), findsOneWidget);
          expect(find.text('Nhà hàng / Cafe'), findsWidgets);
          await pic('1_nganh');

          await _tap(t, _btn('Dùng ngành này'));
          expect(find.text('1/7'), findsOneWidget);
          expect(find.textContaining('Chưa có món nào để bán'), findsOneWidget);
          expect(_on(t, 'Tiếp tục'), isFalse, reason: 'chưa có món thì chưa đi tiếp, chỉ «Để sau»');
          await pic('2_mon');

          await t.enterText(find.widgetWithText(TextField, 'Tên món'), 'Cà phê sữa');
          await t.enterText(find.widgetWithText(TextField, 'Giá bán (đ)'), '25.000');
          await _tap(t, _btn('Thêm'));
          expect(shop.server.bodies('/products/quick').single, {'name': 'Cà phê sữa', 'basePrice': 25000.0});
          expect(grid, [1], reason: 'lưới bán nằm dưới phải tải lại, không thì vào bán vẫn thấy trống');
          expect(find.text('2/7'), findsOneWidget);
          expect(find.text('1 món / hàng đang bán'), findsOneWidget);
          await pic('2_mon_da_them');
          // Món vừa thêm có tồn kho 0, cửa hàng mới đang chặn bán khi hết hàng: bật được ngay ở đây.
          expect(find.textContaining('sẽ báo «Hết hàng», không bán được'), findsOneWidget);
          await _tap(t, find.byType(Switch));
          expect(shop.sellWhenOut, isTrue);
          expect(find.text('Đang bật: món chưa nhập tồn kho vẫn bán được.'), findsOneWidget);
          await _tap(t, _btn('Tiếp tục'));

          expect(t.widget<TextField>(find.widgetWithText(TextField, 'Tên khu')).controller!.text, 'Tầng 1');
          await _tap(t, find.widgetWithText(ChoiceChip, '4'));
          await pic('3_ban');
          await _tap(t, _btn('Tạo 4 bàn'));
          expect(shop.areas.single['name'], 'Tầng 1');
          expect([for (final b in shop.server.bodies('/service-resources')) b['code']], ['T101', 'T102', 'T103', 'T104']);
          expect(find.text('4 bàn'), findsOneWidget);
          await _tap(t, _btn('Tiếp tục'));

          expect(find.text('Chưa có máy in Hóa đơn'), findsOneWidget);
          await _tap(t, _btn('Tự dò máy in'));
          expect(find.textContaining('Không thấy máy in gắn sẵn hay cắm USB'), findsOneWidget);
          await pic('4_may_in');
          await _tap(t, _btn('Không dùng máy in'));
          // Bước vừa mở nằm trong tầm nhìn dù bước trên vừa gập lại.
          final top = t.getTopLeft(find.text('Nhận tiền')).dy;
          expect(top, inInclusiveRange(40, size.height * .6), reason: 'đầu bước vừa mở');

          expect(_btn('Thêm tài khoản nhận tiền'), findsOneWidget);
          await pic('5_nhan_tien');
          await _tap(t, _btn('Để sau'));

          expect(_btn('Thêm tài khoản nhân viên'), findsOneWidget);
          await pic('6_nhan_vien');
          await _tap(t, _btn('Tôi bán một mình'));

          expect(_btn('Mở màn bán hàng'), findsOneWidget);
          expect(find.textContaining('đang chặn bán khi hết hàng'), findsNothing);
          await pic('7_ban_thu');
          await _tap(t, _btn('Mở màn bán hàng'));
          expect(_wizard, findsNothing);
          expect(find.text('MÀN CHÍNH'), findsOneWidget);
          expect(NavigationNotifier.posHubTab.value, 2, reason: 'về tab Bán hàng');

          final prefs = await PosSetupWizardPrefs.load('s1');
          expect(prefs.done, {'industry', 'printers', 'staff', 'trySale'});
          expect(prefs.skipped, {'payment'});
          expect(prefs.dismissed, isTrue);
        }, size: size, auth: FakeAuth(modules: _modules));
      });
    }

    testWidgets('chưa cho bán khi hết hàng: bước bán thử nhắc trước; máy chủ không cho đổi thì công tắc về chỗ cũ', (t) async {
      final shop = _Shop(products: 1, resources: 1);
      shop.server.answers['/api/pos/sell-settings'] = (rq) => rq.method == 'PUT'
          ? const FakeError('Chỉ chủ cửa hàng được đổi mục này', 403)
          : {'id': 'ss1', 'sellProfile': 'Restaurant', 'enableResources': true, 'showFloorPlan': true};
      await withPosScreen(t, shop.server, const PosSetupWizardScreen(), () async {
        await _tap(t, find.text('Thực đơn'));
        await _tap(t, find.byType(Switch));
        expect(NotificationOverlayManager().notifications.single.message, 'Chỉ chủ cửa hàng được đổi mục này');
        expect(t.widget<Switch>(find.byType(Switch)).value, isFalse);
        await _tap(t, find.text('Bán thử một đơn'));
        expect(find.textContaining('Cửa hàng đang chặn bán khi hết hàng'), findsOneWidget);
        await shot(t, 'trinh_nhac_het_hang');
      }, size: _v2s, auth: FakeAuth(modules: _modules));
    });

    testWidgets('tài khoản không được thêm hàng vẫn thấy công tắc mà bước bán thử chỉ tới', (t) async {
      final shop = _Shop(products: 1, resources: 1)
        ..permissions = [
          {'module': 'PosSell', 'canView': true, 'canCreate': true},
          {'module': 'SettingsHub', 'canView': true, 'canEdit': true},
        ];
      await withPosScreen(t, shop.server, const PosSetupWizardScreen(), () async {
        await _tap(t, find.text('Thực đơn'));
        expect(find.textContaining('Tài khoản chưa có quyền thêm hàng hóa'), findsOneWidget);
        expect(_btn('Thêm'), findsNothing);
        await _tap(t, find.byType(Switch));
        expect(shop.sellWhenOut, isTrue);
        await _tap(t, find.text('Bán thử một đơn'));
        expect(find.textContaining('Cửa hàng đang chặn bán khi hết hàng'), findsNothing);
      }, size: _v2s, auth: FakeAuth(role: 'Manager', modules: _modules));
    });

    testWidgets('mở lại: nhớ bước đã làm, còn đúng việc để sau; làm nốt thì báo sẵn sàng', (t) async {
      final shop = _Shop(products: 5, resources: 4);
      final done = PosSetupWizardPrefs(done: {'industry', 'printers', 'staff', 'trySale'}, skipped: {'payment'}, dismissed: true);
      SharedPreferences.setMockInitialValues({
        PosSetupWizardPrefs.keyFor('s1'):
            jsonEncode({'done': done.done.toList(), 'skipped': done.skipped.toList(), 'dismissed': true}),
      });
      for (final size in const [_t1, _v1s]) {
        shop.banks = 0;
        await withPosScreen(t, shop.server, const PosSetupWizardScreen(), () async {
          expect(find.text('6/7'), findsOneWidget);
          expect(find.text('Đã đi hết các bước. Bước để sau vẫn xem lại được bên dưới.'), findsOneWidget);
          await shot(t, 'trinh_${size.width.toInt()}_het_buoc');
        }, size: size, auth: FakeAuth(modules: _modules));
        shop.banks = 1;
        await withPosScreen(t, shop.server, const PosSetupWizardScreen(), () async {
          expect(find.text('7/7'), findsOneWidget);
          expect(find.text('Cửa hàng đã sẵn sàng bán hàng.'), findsOneWidget);
          expect(find.text('1 tài khoản nhận tiền'), findsOneWidget);
          await shot(t, 'trinh_${size.width.toInt()}_san_sang');
        }, size: size, auth: FakeAuth(modules: _modules));
      }
    });

    testWidgets('đổi sang bán lẻ: báo trước phần giữ / phần tắt, bỏ bước bàn, chữ theo ngành', (t) async {
      final shop = _Shop()
        ..impact = [
          {'label': 'Sơ đồ bàn', 'detail': '3 bàn', 'kept': false},
          {'label': 'Topping', 'detail': '2 nhóm', 'kept': true},
        ];
      await withPosScreen(t, shop.server, const PosSetupWizardScreen(), () async {
        await _tap(t, find.widgetWithText(ChoiceChip, 'Bán lẻ / Siêu thị'));
        expect(find.byType(AlertDialog), findsOneWidget);
        expect(find.textContaining('Vẫn giữ vì đang có dữ liệu:\n• Topping: 2 nhóm'), findsOneWidget);
        expect(find.textContaining('Sẽ tắt:\n• Sơ đồ bàn: 3 bàn'), findsOneWidget);
        await shot(t, 'trinh_doi_nganh');
        await t.tap(find.text('Đổi ngành'));
        await settle(t);
        final put = shop.server.requests.lastWhere((r) => r.method == 'PUT');
        expect(jsonDecode(put.body), containsPair('sellProfile', 'Retail'));
        expect(jsonDecode(put.body), containsPair('applyProfileDefaults', true));
        expect(_steps(t), ['Ngành hàng', 'Món / hàng hóa', 'Máy in', 'Nhận tiền', 'Nhân viên', 'Bán thử một đơn']);
        await _tap(t, _btn('Dùng ngành này'));
        await _tap(t, _btn('Để sau'));
        expect(find.textContaining('in cả Hóa đơn và Tổng kết'), findsOneWidget, reason: 'bán lẻ không nói chuyện báo bếp');
        expect(find.textContaining('Báo bếp'), findsNothing);
      }, size: _v2s, auth: FakeAuth(modules: _modules));
    });
  });

  group('Tự mở lúc vào app', () {
    testWidgets('cửa hàng đã có món, có bàn: không mở', (t) async {
      final shop = _Shop(products: 30, resources: 12, age: 200);
      await withPosScreen(t, shop.server, const _Home(), () async {
        await _autoOpen(t);
        expect(_wizard, findsNothing);
        expect(shop.asked, 1);
        // Khung chính dựng lại (đổi chi nhánh, tải lại quyền) cũng không hỏi máy chủ nữa.
        await _autoOpen(t);
        expect(shop.asked, 1);
      }, size: _t1, auth: FakeAuth(modules: _modules));
    });

    testWidgets('đã đóng một lần thì lần mở app sau không hiện, cũng không hỏi máy chủ', (t) async {
      final shop = _Shop();
      await withPosScreen(t, shop.server, const _Home(), () async {
        await _autoOpen(t);
        expect(_wizard, findsOneWidget);
        await t.tap(_later);
        await settle(t);
        expect(_wizard, findsNothing);
        PosSetupWizardScreen.debugForget(); // tắt app, mở lại
        final before = shop.asked;
        await _autoOpen(t);
        expect(_wizard, findsNothing);
        expect(shop.asked, before);
      }, size: _t1, auth: FakeAuth(modules: _modules));
    });

    for (final (who, role, perms) in [
      ('thu ngân', 'ThuNgan', [
        {'module': 'PosSell', 'canView': true, 'canCreate': true, 'canEdit': true, 'canApprove': true},
      ]),
      ('nhân viên chỉ được xem thiết lập', 'QuanLyCa', [
        {'module': 'PosSell', 'canView': true, 'canCreate': true},
        {'module': 'SettingsHub', 'canView': true, 'canEdit': false},
      ]),
      ('bếp', 'Kitchen', [
        {'module': 'PosKds', 'canView': true, 'canEdit': true},
        {'module': 'SettingsHub', 'canView': true, 'canEdit': true},
      ]),
    ]) {
      testWidgets('tài khoản $who: không mở, không hỏi máy chủ', (t) async {
        final shop = _Shop()..permissions = perms;
        await withPosScreen(t, shop.server, const _Home(), () async {
          await _autoOpen(t);
          expect(_wizard, findsNothing);
          expect(shop.asked, 0);
        }, size: _t1, auth: FakeAuth(role: role, modules: _modules));
      });
    }

    testWidgets('quản lý được sửa thiết lập: mở', (t) async {
      final shop = _Shop()
        ..permissions = [
          {'module': 'PosSell', 'canView': true, 'canCreate': true},
          {'module': 'SettingsHub', 'canView': true, 'canEdit': true},
        ];
      await withPosScreen(t, shop.server, const _Home(), () async {
        await _autoOpen(t);
        expect(_wizard, findsOneWidget);
        // Không có quyền thêm hàng / tài khoản: nói rõ thay vì nút bấm vào báo lỗi.
        await _tap(t, _btn('Dùng ngành này'));
        expect(find.textContaining('Tài khoản chưa có quyền thêm hàng hóa'), findsOneWidget);
        await _tap(t, find.text('Nhận tiền'));
        expect(find.textContaining('Chưa mở được trang «Tài khoản nhận tiền»'), findsOneWidget);
        await _tap(t, find.text('Máy in'));
        expect(find.textContaining('Chưa mở được trang «Máy in»'), findsOneWidget);
        expect(_btn('Mở trang Máy in'), findsNothing);
        await _tap(t, find.text('Nhân viên'));
        expect(find.textContaining('Tài khoản chưa có quyền tạo tài khoản nhân viên'), findsOneWidget);
      }, size: _t1, auth: FakeAuth(role: 'Manager', modules: _modules));
    });

    testWidgets('gói không có bán hàng: không mở', (t) async {
      final shop = _Shop();
      await withPosScreen(t, shop.server, const _Home(), () async {
        await _autoOpen(t);
        expect(_wizard, findsNothing);
        expect(shop.asked, 0);
      }, size: _t1, auth: FakeAuth(modules: const ['Attendance', 'SettingsHub']));
    });

    testWidgets('mất mạng lúc mở app: thôi, lần đăng nhập sau xét lại', (t) async {
      final shop = _Shop()..down = true;
      await withPosScreen(t, shop.server, const _Home(), () async {
        await _autoOpen(t);
        expect(_wizard, findsNothing);
        shop.down = false;
        await _autoOpen(t);
        expect(_wizard, findsOneWidget);
      }, size: _t1, auth: FakeAuth(modules: _modules));
    });

    testWidgets('đang có hộp thoại (chọn chi nhánh) thì đợi đóng mới mở', (t) async {
      final shop = _Shop();
      await withPosScreen(t, shop.server, const _Home(), () async {
        unawaited(showDialog<void>(context: _home(t), builder: (_) => const AlertDialog(content: Text('Chọn chi nhánh'))));
        await settle(t, 4);
        await _autoOpen(t);
        await settle(t, 30);
        expect(_wizard, findsNothing);
        Navigator.of(_home(t)).pop();
        await settle(t, 16);
        expect(_wizard, findsOneWidget);
      }, size: _t1, auth: FakeAuth(modules: _modules));
    });

    testWidgets('đang chờ mà chủ quán tự vào trình từ Thiết lập: không bung thêm lần nữa', (t) async {
      final shop = _Shop();
      await withPosScreen(t, shop.server, const _Home(), () async {
        unawaited(PosSetupWizardScreen.maybeAutoOpen(_home(t)));
        await t.pump(const Duration(milliseconds: 200));
        unawaited(Navigator.of(_home(t)).push(MaterialPageRoute<void>(builder: (_) => const PosSetupWizardScreen())));
        await settle(t, 16);
        expect(_wizard, findsOneWidget);
        await t.tap(find.byTooltip('Đóng'));
        await settle(t, 30);
        expect(_wizard, findsNothing);
      }, size: _t1, auth: FakeAuth(modules: _modules));
    });
  });

  group('Mở lại từ Thiết lập SBOX', () {
    Future<void> openHub(WidgetTester t) async {
      unawaited(Navigator.of(_home(t)).push(MaterialPageRoute<void>(builder: (_) => const SettingsHubScreen())));
      await settle(t);
    }

    for (final (size, lite) in const [(_t1, true), (_t1, false), (_v2s, false)]) {
      testWidgets('mục «Bắt đầu bán hàng»: ${size.width.toInt()}×${size.height.toInt()}${lite ? ', Android 6' : ''}', (t) async {
        PosLiteMode.enabled = lite;
        final shop = _Shop(products: 30, resources: 12, age: 200);
        await withPosScreen(t, shop.server, const _Home(), () async {
          await openHub(t);
          await _tap(t, find.text('Bắt đầu bán hàng').first);
          expect(_wizard, findsOneWidget);
          expect(find.text('Vài bước để bán được đơn đầu tiên'), findsOneWidget);
          expect(_later, findsNothing, reason: 'nằm trong trang thì không có nút đóng riêng');
          expect(find.descendant(of: _wizard, matching: find.byType(AppBar)), findsNothing);
          await shot(t, 'trinh_tu_thiet_lap_${size.width.toInt()}${lite ? '_a6' : ''}');
          await _tap(t, find.text('Bán thử một đơn'));
          await _tap(t, _btn('Mở màn bán hàng').last);
          expect(find.byType(SettingsHubScreen), findsNothing);
          expect(find.text('MÀN CHÍNH'), findsOneWidget);
          expect(NavigationNotifier.posHubTab.value, 2);
          // Vào từ thiết lập không tính là đã đóng lời mời tự mở, và cửa hàng xong rồi thì vẫn không mời.
          await _autoOpen(t);
          expect(_wizard, findsNothing);
        }, size: size, auth: FakeAuth(modules: _modules));
      });
    }

    testWidgets('«Việc cần làm» có lối vào trình; đủ hết thì thôi', (t) async {
      final shop = _Shop()
        ..health.addAll([
          {'key': 'products', 'status': 'todo', 'text': 'Chưa có món nào'},
        ]);
      await withPosScreen(t, shop.server, const _Home(), () async {
        await openHub(t);
        await shot(t, 'trinh_viec_can_lam');
        await _tap(t, find.text('Làm theo trình «Bắt đầu bán hàng»'));
        expect(_wizard, findsOneWidget);
      }, size: _t1, auth: FakeAuth(modules: _modules));

      shop.health
        ..clear()
        ..add({'key': 'products', 'status': 'ok', 'text': '30 món'});
      shop.printers.add({
        'id': 'S1', 'name': 'Máy quầy', 'connectionType': 'Lan', 'lanHost': '192.168.1.89', 'documentTypes': ['SaleInvoice', 'KitchenSlip'], //
      });
      await withPosScreen(t, shop.server, const _Home(), () async {
        await openHub(t);
        expect(find.text('Làm theo trình «Bắt đầu bán hàng»'), findsNothing);
      }, size: _t1, auth: FakeAuth(modules: _modules));
    });

    testWidgets('từ bước ngành sang «Màn hình bán hàng» rồi quay lại: còn nguyên chỗ', (t) async {
      final shop = _Shop();
      await withPosScreen(t, shop.server, const PosSetupWizardScreen(), () async {
        await _tap(t, find.text('Màn hình bán hàng'));
        expect(find.byType(SettingsHubScreen), findsOneWidget);
        expect(SettingsHubScreen.activeSubPageTitle, 'Màn hình bán hàng');
        SettingsHubScreen.goBack(t.element(find.byType(SettingsHubScreen)));
        await settle(t);
        expect(find.byType(SettingsHubScreen), findsNothing);
        expect(_btn('Dùng ngành này'), findsOneWidget);
      }, size: _v2s, auth: FakeAuth(modules: _modules));
    });

    test('mục 37 có trên mọi máy bán hàng, tìm ra được', () {
      for (final lite in const [false, true]) {
        PosLiteMode.enabled = lite;
        expect(SettingsHubCatalog.itemsForCurrentApp.map((i) => i.code), contains('setupWizard'));
        expect(SettingsHubCatalog.webOnlyItems.map((i) => i.code), isNot(contains('setupWizard')));
        for (final q in ['bắt đầu', 'cửa hàng mới', 'thiết lập nhanh']) {
          expect(SettingsHubCatalog.search(SettingsHubCatalog.itemsForCurrentApp, q).map((i) => i.code), contains('setupWizard'),
              reason: q);
        }
      }
    });
  });

  testWidgets('Bước máy in: cắm máy in USB rồi bấm «Tự dò» là in được cả hóa đơn lẫn phiếu bếp', (t) async {
    final shop = _Shop(products: 1, resources: 1);
    await withPosScreen(t, shop.server, const PosSetupWizardScreen(), () async {
      expect(find.text('Chưa có máy in Hóa đơn'), findsOneWidget);
      expect(find.text('Chưa có máy nhận Báo bếp'), findsOneWidget);
      _usb = [
        {
          'deviceName': '/dev/bus/usb/001/002', 'vendorId': 1155, 'productId': 22304, 'deviceId': 2, 'stableId': '1155:22304:', //
          'displayName': 'POS-80', 'productName': 'POS-80', 'hasPermission': true, 'isPrinterClass': true,
        },
      ];
      await _tap(t, _btn('Tự dò máy in'));
      expect(find.text('Có máy in Hóa đơn'), findsOneWidget);
      expect(find.text('Có máy nhận Báo bếp'), findsOneWidget);
      expect(find.textContaining('Không thấy máy in'), findsNothing);
      expect(NotificationOverlayManager().notifications.single.title, 'Đã nhận máy in');
      expect(find.text('1 máy in · có máy in Hóa đơn · có máy nhận Báo bếp'), findsOneWidget);
      expect(_on(t, 'Tiếp tục'), isTrue);
      await shot(t, 'trinh_co_may_in');
    }, size: _v2s, auth: FakeAuth(modules: _modules));
  });

  group('Bước nhân viên', () {
    testWidgets('máy có trang tài khoản: vào thẳng hộp tạo tài khoản', (t) async {
      final shop = _Shop(products: 1, resources: 1);
      await withPosScreen(t, shop.server, const PosSetupWizardScreen(), () async {
        await _tap(t, find.text('Nhân viên'));
        await _tap(t, _btn('Thêm tài khoản nhân viên'));
        expect(find.byType(PosAccountsScreen), findsOneWidget);
        expect(find.byType(AlertDialog), findsOneWidget);
        await shot(t, 'trinh_tao_tai_khoan');
        await t.tap(find.descendant(of: find.byType(AlertDialog), matching: find.text('Hủy')));
        await settle(t);
        shop.staff = 1; // vừa tạo xong ở trang đó
        await t.tap(find.byType(BackButton));
        await settle(t);
        expect(find.text('1 tài khoản nhân viên'), findsOneWidget, reason: 'quay lại thì đếm lại');
        expect(_on(t, 'Tiếp tục'), isTrue);
      }, size: _v2s, auth: FakeAuth(modules: _modules));
    });

    testWidgets('Android 6: phần tài khoản làm trên web, có đường đi; vẫn bấm qua được', (t) async {
      PosLiteMode.enabled = true;
      final shop = _Shop(products: 1, resources: 1);
      await withPosScreen(t, shop.server, const PosSetupWizardScreen(), () async {
        await _tap(t, find.text('Nhân viên'));
        expect(_btn('Thêm tài khoản nhân viên'), findsNothing);
        expect(find.textContaining('Máy này không có màn tạo tài khoản'), findsOneWidget);
        await shot(t, 'trinh_a6_nhan_vien');
        await _tap(t, _btn('Xem cách thêm trên web'));
        expect(find.byType(HrmModuleUnavailableScreen), findsOneWidget);
        expect(find.text('Thiết lập SBOX › Tài khoản nhân viên'), findsOneWidget);
        await shot(t, 'trinh_a6_nhan_vien_web');
        await t.tap(find.byType(BackButton));
        await settle(t);
        await _tap(t, _btn('Tôi bán một mình'));
        expect(_btn('Tôi bán một mình'), findsNothing);
      }, size: _t1, auth: FakeAuth(modules: _modules));
    });
  });

  group('Mạng chập chờn', () {
    testWidgets('chưa tải được lần nào: báo lỗi, «Thử lại» vào được', (t) async {
      final shop = _Shop()..down = true;
      await withPosScreen(t, shop.server, const PosSetupWizardScreen(), () async {
        expect(find.text('Không tải được'), findsOneWidget);
        expect(find.text('Máy chủ đang bận'), findsOneWidget);
        shop.down = false;
        await _tap(t, _btn('Thử lại'));
        expect(_btn('Dùng ngành này'), findsOneWidget);
      }, size: _v2s, auth: FakeAuth(modules: _modules));
    });

    testWidgets('thêm món xong mà tải lại hỏng: giữ chỗ đang làm, chỉ nhắc', (t) async {
      final shop = _Shop();
      await withPosScreen(t, shop.server, const PosSetupWizardScreen(), () async {
        await _tap(t, _btn('Dùng ngành này'));
        await t.enterText(find.widgetWithText(TextField, 'Tên món'), 'Trà đào');
        shop.down = true;
        await _tap(t, _btn('Thêm'));
        expect(shop.products, 1);
        expect(find.text('Không tải được'), findsNothing);
        expect(find.widgetWithText(TextField, 'Tên món'), findsOneWidget);
        expect(NotificationOverlayManager().notifications.single.title, 'Chưa cập nhật được tình trạng');
      }, size: _v2s, auth: FakeAuth(modules: _modules));
    });
  });

  testWidgets('Tiếng Anh: không bước nào còn sót chữ Việt', (t) async {
    AppLocale.setLanguageCode('en');
    final left = <String>{};
    for (final profile in ['Restaurant', 'Retail', 'Salon', 'RoomHourly', 'Hotel', 'Gym']) {
      for (final (empty, lite) in const [(true, false), (false, true)]) {
        PosLiteMode.enabled = lite;
        SharedPreferences.setMockInitialValues({});
        final shop = empty
            ? _Shop(profile: profile)
            : _Shop(profile: profile, products: 3, resources: 2, staff: 2, banks: 1);
        if (!empty) {
          shop.printers.add({
            'id': 'S1', 'name': 'P1', 'connectionType': 'Lan', 'lanHost': '192.168.1.89', 'documentTypes': ['SaleInvoice', 'KitchenSlip'], //
          });
        }
        await withPosScreen(t, shop.server, const PosSetupWizardScreen(), () async {
          final titles = _steps(t);
          for (final title in titles) {
            final head = find.text(title).last;
            if (find.byType(ChoiceChip).evaluate().isEmpty || title != titles.first) await _tap(t, head);
            if (_btn('Tự dò máy in').evaluate().isNotEmpty) await _tap(t, _btn('Tự dò máy in'));
            for (final w in t.widgetList<Text>(find.byType(Text))) {
              // «đ» là ký hiệu tiền, giữ nguyên.
              final s = (w.data ?? '').replaceAll('(đ)', '');
              if (_dau.hasMatch(s)) left.add('$profile / $title: $s');
            }
            for (final f in t.widgetList<TextField>(find.byType(TextField))) {
              for (final s in [f.decoration?.labelText, f.decoration?.hintText]) {
                if (_dau.hasMatch((s ?? '').replaceAll('(đ)', ''))) left.add('$profile / $title: $s');
              }
            }
          }
          if (profile == 'Restaurant') await shot(t, 'trinh_en_${empty ? 'trong' : 'du'}');
        }, size: _d1, auth: FakeAuth(modules: _modules));
      }
    }
    expect(left, isEmpty, reason: left.join('\n'));
  });

  // Mở cả app như người dùng: phiên đã lưu → khung chính → tải quyền → lời mời.
  for (final (size, fresh) in const [(_t1, true), (_v2s, true), (_t1, false)]) {
    testWidgets('App thật, ${fresh ? 'cửa hàng mới' : 'cửa hàng đã xong'}, ${size.width.toInt()}×${size.height.toInt()}', (t) async {
      String part(Object o) => base64Url.encode(utf8.encode(jsonEncode(o))).replaceAll('=', '');
      const ms = 'http://schemas.microsoft.com/ws/2008/06/identity/claims/role';
      const id = 'http://schemas.xmlsoap.org/ws/2005/05/identity/claims/nameidentifier';
      SharedPreferences.setMockInitialValues({
        'access_token': '${part({'alg': 'none'})}.${part({ms: 'Admin', id: 'u1', 'storeId': 's1', 'exp': 4102444800})}.x',
        'mods_cache_v1:u1:s1': _modules,
        'pos_hub_last_tab': 4,
      });
      final shop = fresh ? _Shop() : _Shop(products: 30, resources: 12, age: 200);
      t.view.physicalSize = size;
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      t.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          const MethodChannel('plugins.it_nomads.com/flutter_secure_storage'), (_) async => null);
      final other = <String>{};
      final old = FlutterError.onError;
      FlutterError.onError = (d) {
        // Kênh gọi phần cứng (đầu đọc mã, màn phụ, máy in) không có trong bài thử.
        if (!d.exceptionAsString().contains('MissingPluginException')) other.add(d.exceptionAsString().split('\n').first);
      };
      try {
        await http.runWithClient(() async {
          try {
            await t.pumpWidget(const SboxPosApp());
            await settle(t, 30);
            expect(find.byType(PosMobileHubScreen, skipOffstage: false), findsOneWidget);
            expect(_wizard, fresh ? findsOneWidget : findsNothing);
            await shot(t, 'app_${size.width.toInt()}_${fresh ? 'moi' : 'xong'}');
            if (fresh) {
              await _tap(t, _btn('Dùng ngành này'));
              await t.enterText(find.widgetWithText(TextField, 'Tên món'), 'Cà phê sữa');
              await t.enterText(find.widgetWithText(TextField, 'Giá bán (đ)'), '29000');
              await _tap(t, _btn('Thêm'));
              await _tap(t, find.byType(Switch));
              await _tap(t, _btn('Tiếp tục'));
              await _tap(t, find.widgetWithText(ChoiceChip, '4'));
              await _tap(t, _btn('Tạo 4 bàn'));
              await _tap(t, find.text('Bán thử một đơn'));
              await _tap(t, _btn('Mở màn bán hàng'));
              expect(_wizard, findsNothing);
              final hub = t.state(find.byType(PosMobileHubScreen));
              expect(hub.mounted, isTrue);
              expect(NavigationNotifier.posHubTab.value, isNull, reason: 'khung chính đã nhận lệnh chuyển tab');
              // Bán được ngay: sơ đồ có bàn vừa tạo, thực đơn có món vừa thêm, không phải mở lại app.
              await settle(t, 100);
              await shot(t, 'app_${size.width.toInt()}_moi_ban_thu');
              for (var i = 1; i <= 4; i++) {
                expect(find.text('Bàn $i'), findsWidgets, reason: 'Bàn $i trên sơ đồ');
              }
              if (find.text('Thực đơn').evaluate().isNotEmpty) {
                await t.tap(find.text('Thực đơn').first);
                await settle(t);
                await t.tap(find.text('Chọn món'));
                await settle(t);
                await shot(t, 'app_${size.width.toInt()}_moi_thuc_don');
                // Món tồn kho 0 vẫn vào được đơn vì đã bật «Cho phép bán khi hết hàng» trong trình.
                await t.tap(find.text('Cà phê sữa'));
                await settle(t);
                await t.tap(find.widgetWithText(FilledButton, 'Chọn món'));
                await settle(t);
                await shot(t, 'app_${size.width.toInt()}_moi_da_chon');
                expect(find.text('Cà phê sữa'), findsWidgets);
                expect(find.text('Hết hàng'), findsNothing);
              }
            }
          } finally {
            // Gỡ app rồi cho hẹn giờ chạy hết, kể cả khi bài hỏng: còn sót thì bài sau treo.
            await t.pumpWidget(const SizedBox());
            unawaited(PosNetworkMonitor.instance.stop());
            await t.pump(const Duration(seconds: 60));
          }
        }, () => shop.server.client);
      } finally {
        FlutterError.onError = old;
      }
      expect(other, isEmpty);
      expect(shop.asked, greaterThan(0));
    });
  }
}
