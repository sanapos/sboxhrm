import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zkteco_flutter_client/models/pos_sell_industry.dart';
import 'package:zkteco_flutter_client/providers/permission_provider.dart';
import 'package:zkteco_flutter_client/screens/pos/setup_wizard/pos_setup_printers.dart';
import 'package:zkteco_flutter_client/screens/pos/setup_wizard/pos_setup_quick_tables.dart';
import 'package:zkteco_flutter_client/screens/pos/setup_wizard/pos_setup_wizard_screen.dart';
import 'package:zkteco_flutter_client/screens/pos/setup_wizard/pos_setup_wizard_state.dart';
import 'package:zkteco_flutter_client/screens/pos_sell_screen.dart';
import 'package:zkteco_flutter_client/services/pos_network_monitor.dart';
import 'package:zkteco_flutter_client/services/pos_offline_service.dart';
import 'package:zkteco_flutter_client/services/pos_sell_catalog_cache.dart';
import 'package:zkteco_flutter_client/utils/pos_sell_settings_helper.dart';
import 'package:zkteco_flutter_client/utils/screen_refresh_notifier.dart';
import 'package:zkteco_flutter_client/utils/settings_hub_catalog.dart';
import 'package:zkteco_flutter_client/widgets/notification_overlay.dart';
import 'package:zkteco_flutter_client/widgets/sbox/sbox_ui.dart';

import 'fixtures/store_disk.dart';
import 'guide_shots/guide_shot_kit.dart';
import 'guide_shots/pos_guide_common.dart';

/// Trình «Bắt đầu bán hàng»: thứ tự bước, lúc nào tự mở, và món vừa thêm phải bán thử được.
/// Đặt SBOX_SHOT_DIR để lưu ảnh duyệt.

PosSetupStatus _st({
  PosSellProfile profile = PosSellProfile.restaurant,
  bool usesFloor = true,
  int products = 0,
  int resources = 0,
  int staff = 0,
  int banks = 0,
  int age = 1,
  bool needs = true,
}) =>
    PosSetupStatus(
      profile: profile,
      usesFloor: usesFloor,
      products: products,
      resources: resources,
      staffAccounts: staff,
      bankAccounts: banks,
      cashierShift: false,
      storeAgeDays: age,
      needsSetup: needs,
    );

http.Response _reply(Object? data, {int code = 200, String? error}) =>
    http.Response(jsonEncode({'isSuccess': error == null, 'message': error, 'data': data}), code,
        headers: {'content-type': 'application/json; charset=utf-8'});

/// Cửa hàng mới: đang chặn bán khi hết hàng, món thêm từ trình có tồn kho 0 như máy chủ thật.
class _Shop {
  bool sellWhenOut = false;

  /// Máy chủ không cho tài khoản này đổi thiết lập, trả câu này.
  String? refuse;
  final menu = <Map<String, Object?>>[];

  void add(Object? name, Object? price) => menu.add({
        'id': 'p${menu.length + 1}', 'productCode': 'SP${menu.length + 1}', 'name': name, 'basePrice': price, 'onHandQty': 0,
        'productType': 'Goods', 'isActive': true, 'isDirectSale': true, 'baseUnitName': 'Ly',
        'units': const <Object?>[], 'variants': const <Object?>[],
      });

  late final api = MockClient((rq) async {
    final p = rq.url.path;
    if (p.endsWith('/api/settings-health/setup')) {
      return _reply({
        'sellProfile': 'Retail', 'usesFloor': false, 'products': menu.length, 'resources': 0, 'staffAccounts': 0,
        'bankAccounts': 0, 'cashierShift': false, 'storeAgeDays': 1, 'needsSetup': menu.isEmpty,
      });
    }
    if (p.endsWith('/api/pos/sell-settings')) {
      if (rq.method == 'PUT') {
        if (refuse != null) return _reply(null, code: 403, error: refuse);
        sellWhenOut = (jsonDecode(rq.body) as Map)['allowNegativeStock'] == true;
      }
      return _reply({'id': 'ss1', 'sellProfile': 'Retail', 'allowNegativeStock': sellWhenOut});
    }
    if (p.endsWith('/api/pos/products/quick')) {
      final b = jsonDecode(rq.body) as Map;
      add(b['name'], b['basePrice']);
      return _reply(menu.last);
    }
    if (p.endsWith('/api/pos/products') || p.endsWith('/api/pos/sales/products')) {
      return _reply({
        'items': menu, 'total': menu.length, 'totalCount': menu.length, 'sellableTotal': menu.length, 'page': 1, 'totalPages': 1,
        'serverTime': DateTime.now().toUtc().toIso8601String(),
      });
    }
    return _reply(const <Object?>[]);
  });
}

Future<void> _settle(WidgetTester t, [int frames = 12]) async {
  for (var i = 0; i < frames; i++) {
    await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 25)));
    await t.pump(const Duration(milliseconds: 120));
  }
}

Future<void> _tap(WidgetTester t, Finder f) async {
  await _settle(t, 3); // ô vừa gõ còn đang tự cuộn
  await t.ensureVisible(f);
  await t.pump();
  await t.tap(f);
  await _settle(t);
}

Finder _btn(String label) => find.widgetWithText(SboxButton, label);

final _wizard = find.byType(PosSetupWizardScreen);
final _reminder = find.textContaining('Cửa hàng đang chặn bán khi hết hàng');

bool _switchOn(WidgetTester t) => t.widget<Switch>(find.byType(Switch)).value;

Future<void> _shot(WidgetTester t, String name) async {
  final dir = Platform.environment['SBOX_SHOT_DIR'];
  if (dir == null) return;
  final size = t.view.physicalSize;
  await t.runAsync(() async {
    final img = await (t.binding.renderViews.first.debugLayer! as OffsetLayer).toImage(Offset.zero & size);
    final png = await img.toByteData(format: ui.ImageByteFormat.png);
    File('$dir/$name.png').writeAsBytesSync(png!.buffer.asUint8List());
  });
}

void main() {
  waitForStoreDisk();
  test('Bước «Bàn» chỉ hiện với ngành có sơ đồ', () {
    expect(PosSetupRules.visibleSteps(_st()), contains(PosSetupStep.tables));
    expect(PosSetupRules.visibleSteps(_st(profile: PosSellProfile.retail, usesFloor: false)),
        isNot(contains(PosSetupStep.tables)));
  });

  test('Tự đánh dấu xong khi đã có dữ liệu; bước đầu chưa xong / chưa để sau', () {
    final prefs = PosSetupWizardPrefs();
    const none = PosSetupPrinterSummary();
    final s = _st(products: 3, resources: 0, banks: 1);
    expect(PosSetupRules.isDone(PosSetupStep.industry, s, none, prefs), isTrue); // cửa hàng có hàng
    expect(PosSetupRules.isDone(PosSetupStep.products, s, none, prefs), isTrue);
    expect(PosSetupRules.isDone(PosSetupStep.tables, s, none, prefs), isFalse);
    expect(PosSetupRules.isDone(PosSetupStep.payment, s, none, prefs), isTrue);
    expect(PosSetupRules.isDone(PosSetupStep.printers, s, const PosSetupPrinterSummary(hasInvoice: true), prefs), isTrue);
    expect(PosSetupRules.isDone(PosSetupStep.printers, s, const PosSetupPrinterSummary(anyInStore: 2), prefs, web: true),
        isTrue);
    final steps = PosSetupRules.visibleSteps(s);
    bool done(PosSetupStep x) => PosSetupRules.isDone(x, s, none, prefs);
    expect(PosSetupRules.firstOpen(steps, done, prefs), PosSetupStep.tables);
    prefs.skipped.add('tables');
    expect(PosSetupRules.firstOpen(steps, done, prefs), PosSetupStep.printers);
    prefs.done.add('printers');
    expect(PosSetupRules.firstOpen(steps, (x) => PosSetupRules.isDone(x, s, none, prefs), prefs), PosSetupStep.staff);
  });

  test('Tự mở: chỉ khi thiếu dữ liệu, chưa đóng; app HRM chỉ cửa hàng mới', () {
    final prefs = PosSetupWizardPrefs();
    expect(PosSetupRules.shouldAutoOpen(status: _st(), prefs: prefs, posProduct: true), isTrue);
    expect(PosSetupRules.shouldAutoOpen(status: _st(needs: false), prefs: prefs, posProduct: true), isFalse);
    expect(PosSetupRules.shouldAutoOpen(status: _st(age: 400), prefs: prefs, posProduct: true), isTrue);
    expect(PosSetupRules.shouldAutoOpen(status: _st(age: 400), prefs: prefs, posProduct: false), isFalse);
    prefs.dismissed = true;
    expect(PosSetupRules.shouldAutoOpen(status: _st(), prefs: prefs, posProduct: true), isFalse);
  });

  test('Mã bàn tạo nhanh không trùng', () {
    expect(PosSetupQuickTables.codePrefix('Tầng 1'), 'T1');
    final plan = PosSetupQuickTables.plan(
        areaName: 'Tầng 1', count: 3, kind: PosResourceKind.table, usedCodes: {'t101', 'T103'});
    expect(plan.map((e) => e.code), ['T102', 'T104', 'T105']);
    expect(plan.first.name, 'Bàn 2');
  });

  test('Mục máy in trong «Việc cần làm»', () {
    const none = PosSetupPrinterSummary();
    expect(posPrinterHealthItem(none, posChecks: false, kitchenNeeded: true, web: false)['status'], 'info');
    expect(posPrinterHealthItem(none, posChecks: true, kitchenNeeded: false, web: false)['status'], 'todo');
    expect(
        posPrinterHealthItem(const PosSetupPrinterSummary(local: 1, hasInvoice: true),
            posChecks: true, kitchenNeeded: true, web: false)['status'],
        'tip');
    expect(
        posPrinterHealthItem(const PosSetupPrinterSummary(local: 1, hasInvoice: true, hasKitchen: true),
            posChecks: true, kitchenNeeded: true, web: false)['status'],
        'ok');
  });

  test('Đổi ngành không ghi đè tùy chọn đã tự chỉnh', () {
    final base = PosStoreSellSettingsDto.fromJson({
      'sellProfile': 'Restaurant',
      'enableResources': true,
      'showFloorPlan': true,
      'allowProvisionalBill': true,
      'enableMultiDeviceDraftLock': true,
      'promptGuestCountOnOpen': true,
    });
    final gym = base.withProfileDefaults(PosSellProfile.gym);
    expect(gym.allowProvisionalBill, isFalse); // chưa chỉnh tay → theo gym
    expect(gym.showFloorPlan, isFalse);

    final manual = base.copyWith(allowProvisionalBill: false).withProfileDefaults(PosSellProfile.retail);
    expect(manual.allowProvisionalBill, isFalse); // khác mặc định F&B = đã tự chỉnh → giữ

    final flagged = base.copyWith(extraJson: '{"manualFlags":["enableMultiDeviceDraftLock"]}').withProfileDefaults(
        PosSellProfile.gym);
    expect(flagged.enableMultiDeviceDraftLock, isTrue);
  });

  test('Tìm «thuế», «VAT» ra trang thuế khi bán; trình Bắt đầu bán hàng có trong Thiết lập', () {
    final all = SettingsHubCatalog.allItems;
    expect(SettingsHubCatalog.search(all, 'vat').map((e) => e.code), ['taxFees']);
    expect(SettingsHubCatalog.search(all, 'thuế gtgt').map((e) => e.code), ['taxFees']);
    expect(SettingsHubCatalog.search(all, 'thuế').first.code, 'taxFees');
    expect(SettingsHubCatalog.search(all, 'hóa đơn đỏ').first.code, 'einvoice');
    expect(SettingsHubCatalog.byCode('setupWizard')?.index, 37);
  });

  group('món vừa thêm có tồn kho 0', () {
    setUpAll(() async {
      final m = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      m.setMockStreamHandler(
          const EventChannel('com.sboxhrm/sunmi_scanner'), MockStreamHandler.inline(onListen: (_, __) {}));
      m.setMockMethodCallHandler(const MethodChannel('plugins.flutter.io/path_provider'),
          (_) async => Directory.systemTemp.createTempSync('sbox_trinh').path);
      await PosNetworkMonitor.instance.start();
    });
    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      await PosOfflineService.instance.init('s1');
      await PosSellCatalogCache.instance.invalidateLast();
      ScreenRefreshNotifier.posSellProductGrid.value = 0;
      PosSellSettingsHelper.lastProfile = null;
      NotificationOverlayManager().clear();
    });
    tearDown(PosOfflineService.instance.onLogout);

    for (final (name, size) in const [('máy ngang', Size(1280, 800)), ('điện thoại', Size(390, 844))]) {
      final phone = size.width < 600;

      testWidgets('$name: còn chặn thì nhắc trước và không vào đơn; bật công tắc trong trình là bán thử được', (t) async {
        final shop = _Shop();
        final pic = 'trinh_${size.width.round()}';

        /// Từ bước bán thử sang màn bán, chạm món vừa thêm: máy báo gì, và món có nằm trong đơn không.
        Future<(List<String>, bool)> trySale() async {
          await _tap(t, _btn('Mở màn bán hàng'));
          expect(_wizard, findsNothing);
          if (phone) await _tap(t, find.text('Chọn hàng'));
          NotificationOverlayManager().clear();
          await _tap(t, find.text('Cà phê sữa'));
          final said = [for (final n in NotificationOverlayManager().notifications) n.title];
          if (phone) {
            // Chưa chọn được món nào thì nút «Chọn hàng» dưới cùng khóa, chỉ đóng lại được.
            final none = find.text('Chưa chọn hàng').evaluate().isNotEmpty;
            await _tap(t, none ? find.byIcon(Icons.close) : find.text('Chọn hàng').last);
          }
          return (said, find.text('Tìm và thêm hàng hóa vào hóa đơn').evaluate().isEmpty);
        }

        Future<void> openWizard() async {
          unawaited(PosSetupWizardScreen.open(t.element(find.byType(PosSellScreen))));
          await _settle(t);
        }

        await guideShot(t, name: pic, plain: true, size: size, api: shop.api, screen: withPosPackage(const PosSellScreen()),
            act: (_) async {
          // Trình mở đè lên màn bán như ở cửa hàng mới. Không có tin báo từ máy chủ: lưới bán phải tự tải lại.
          await openWizard();
          await _tap(t, _btn('Dùng ngành này'));
          expect(find.textContaining('Chưa có món nào để bán'), findsOneWidget);
          expect(find.byType(Switch), findsNothing, reason: 'chưa có món thì chưa cần hỏi');

          await t.enterText(find.widgetWithText(TextField, 'Tên món'), 'Cà phê sữa');
          await t.enterText(find.widgetWithText(TextField, 'Giá bán (đ)'), '25.000');
          await _tap(t, _btn('Thêm'));
          expect(shop.menu.single['name'], 'Cà phê sữa');
          expect(_switchOn(t), isFalse);
          expect(find.textContaining('sẽ báo «Hết hàng», không bán được'), findsOneWidget);
          await _shot(t, '${pic}_1_cong_tac_tat');

          await _tap(t, find.text('Bán thử một đơn'));
          expect(_reminder, findsOneWidget);
          await _shot(t, '${pic}_2_nhac');
          var (said, sold) = await trySale();
          expect(said, ['Cà phê sữa: hết hàng']);
          expect(sold, isFalse, reason: 'còn chặn bán khi hết hàng');

          await openWizard();
          await _tap(t, find.text('Món / hàng hóa'));
          await _tap(t, find.byType(Switch));
          expect(shop.sellWhenOut, isTrue);
          expect(_switchOn(t), isTrue);
          expect(find.text('Đang bật: món chưa nhập tồn kho vẫn bán được.'), findsOneWidget);
          await _shot(t, '${pic}_3_cong_tac_bat');

          await _tap(t, find.text('Bán thử một đơn'));
          expect(_reminder, findsNothing);
          (said, sold) = await trySale();
          expect(said, isEmpty);
          expect(sold, isTrue, reason: 'đã cho bán khi hết hàng');
          expect(find.text('Cà phê sữa').hitTestable(), findsWidgets);
          await _shot(t, '${pic}_4_da_vao_don');
        });
        await t.runAsync(PosSellCatalogCache.instance.invalidateLast); // bỏ hẹn ghi đĩa còn treo
      });
    }

    testWidgets('máy chủ không cho đổi: báo đúng câu của máy chủ, công tắc về chỗ cũ, bước bán thử vẫn nhắc', (t) async {
      const no = 'Tài khoản không có quyền sửa cho bán âm kho / cân điện tử.';
      final shop = _Shop()
        ..add('Cà phê sữa', 25000)
        ..refuse = no;
      await guideShot(t, name: 'trinh_tu_choi', plain: true, size: mobileSize, api: shop.api,
          screen: withPosPackage(const PosSetupWizardScreen()), act: (_) async {
        await _tap(t, find.text('Món / hàng hóa'));
        await _tap(t, find.byType(Switch));
        final said = NotificationOverlayManager().notifications.single;
        expect((said.title, said.message), ('Không có quyền', no));
        expect(_switchOn(t), isFalse);
        expect(find.textContaining('Đang tắt: món chưa nhập tồn kho'), findsOneWidget);
        await _shot(t, 'trinh_tu_choi');
        await _tap(t, find.text('Bán thử một đơn'));
        expect(_reminder, findsOneWidget);
      });
    });

    testWidgets('tài khoản không được thêm hàng vẫn thấy công tắc mà bước bán thử chỉ tới', (t) async {
      final shop = _Shop()..add('Cà phê sữa', 25000);
      final perm = PermissionProvider();
      await http.runWithClient(
          () => perm.loadPermissions(role: 'Manager', freshSession: true),
          () => MockClient((_) async => _reply([
                {'module': 'PosSell', 'canView': true, 'canEdit': true},
                {'module': 'SettingsHub', 'canView': true, 'canEdit': true},
              ])));
      await guideShot(t, name: 'trinh_khong_them_hang', plain: true, size: mobileSize, api: shop.api,
          screen: ChangeNotifierProvider<PermissionProvider>.value(
              value: perm, child: withPosPackage(const PosSetupWizardScreen())), act: (_) async {
        await _tap(t, find.text('Món / hàng hóa'));
        expect(find.textContaining('Tài khoản chưa có quyền thêm hàng hóa'), findsOneWidget);
        expect(_btn('Thêm'), findsNothing);
        await _tap(t, find.byType(Switch));
        expect(shop.sellWhenOut, isTrue);
        await _shot(t, 'trinh_khong_them_hang');
      });
      perm.dispose(); // còn đồng hồ tải lại quyền
    });
  });
}
