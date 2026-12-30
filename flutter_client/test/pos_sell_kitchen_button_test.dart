import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zkteco_flutter_client/models/pos_sell_industry.dart';
import 'package:zkteco_flutter_client/screens/pos_sell_screen.dart';
import 'package:zkteco_flutter_client/services/pos_network_monitor.dart';
import 'package:zkteco_flutter_client/services/pos_offline_service.dart';
import 'package:zkteco_flutter_client/utils/navigation_notifier.dart';
import 'package:zkteco_flutter_client/utils/pos_sell_category_layout.dart';
import 'package:zkteco_flutter_client/utils/pos_sell_settings_helper.dart';
import 'package:zkteco_flutter_client/widgets/pos/pos_sell_category_rail.dart';

import 'fixtures/store_disk.dart';
import 'guide_shots/guide_shot_kit.dart';
import 'guide_shots/pos_guide_common.dart';

/// Nút «Báo bếp» trên màn bán thật: đổi nhóm sản phẩm ngang ↔ dọc trong Thiết lập rồi quay lại không được mất nút.
/// Đặt KITCHEN_SHOT_DIR để lưu ảnh từng bước.

final _startedAt = DateTime.now().toUtc().subtract(const Duration(minutes: 20)).toIso8601String();
final _line = {
  'id': 'l1', 'productId': 'p1', 'productName': 'Cà phê đen', 'productCode': 'CF', 'qty': 2,
  'unitPrice': 25000, 'lineTotal': 50000, 'kitchenSentQty': 0,
};
final _order = {
  'id': 'ot1', 'orderNo': 'HD1', 'status': 'Draft', 'lines': [_line], 'items': [_line], 'subTotal': 50000, 'total': 50000,
  'serviceResourceId': 't1', 'resourceSessionId': 'st1', 'serviceResourceName': 'Bàn 1', 'serviceAreaName': 'Tầng 1',
  'serviceStartedAt': _startedAt, 'lockVersion': 1,
  'tableSession': {'guestCount': 6, 'accumulatedPauseMinutes': 0, 'isPaused': false},
};

final _api = posGuideApi((req) {
  final p = req.url.path;
  if (p.endsWith('/api/pos/sell-settings')) {
    return {'id': 'ss1', 'sellProfile': 'restaurant', 'enableResources': true, 'showFloorPlan': true};
  }
  if (p.endsWith('/api/pos/service-areas')) {
    return [{'id': 'a1', 'name': 'Tầng 1', 'code': 'T1', 'sortOrder': 1, 'isActive': true}];
  }
  if (p.endsWith('/api/pos/service-resources')) {
    return [
      {
        'id': 't1', 'name': 'Bàn 1', 'code': 'B1', 'areaId': 'a1', 'areaName': 'Tầng 1', 'sortOrder': 1, 'capacity': 4,
        'isActive': true, 'resourceKind': 'Table', 'occupancyStatus': 'Occupied', 'openOrderId': 'ot1',
        'openSessionId': 'st1', 'orderNo': 'HD1', 'sessionStartedAt': _startedAt, 'lineCount': 1, 'subtotal': 50000,
        'guestCount': 6,
        'pendingKitchenCount': 1,
      },
    ];
  }
  if (p.endsWith('/api/pos/catalog/categories')) {
    return [for (var i = 0; i < 4; i++) {'id': 'c$i', 'name': 'Nhóm $i', 'productCount': 1}];
  }
  if (p.endsWith('/api/pos/products') || p.endsWith('/api/pos/sales/products')) {
    return {
      'items': [
        {
          'id': 'p1', 'productCode': 'CF', 'name': 'Cà phê đen', 'categoryId': 'c0', 'basePrice': 25000, 'onHandQty': 9,
          'productType': '0', 'isActive': true, 'isDirectSale': true,
        },
      ],
      'total': 1, 'totalCount': 1, 'page': 1, 'totalPages': 1,
    };
  }
  if (p.contains('/api/pos/sales/ot1')) return _order;
  return null;
});

void _mockDevice() {
  final m = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  m.setMockStreamHandler(
      const EventChannel('com.sboxhrm/sunmi_scanner'), MockStreamHandler.inline(onListen: (_, __) {}));
  m.setMockMethodCallHandler(const MethodChannel('plugins.flutter.io/path_provider'),
      (_) async => Directory.systemTemp.createTempSync('sbox_kitchen').path);
}

Future<void> _settle(WidgetTester t) async {
  for (var i = 0; i < 12; i++) {
    await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 25)));
    await t.pump(const Duration(milliseconds: 120));
  }
}

bool _sees(String s) => find.textContaining(s).hitTestable().evaluate().isNotEmpty;
bool get _seesRail => find.byType(PosSellCategoryRail).hitTestable().evaluate().isNotEmpty;

void main() {
  waitForStoreDisk();
  setUpAll(() async {
    _mockDevice();
    SharedPreferences.setMockInitialValues({});
    await PosNetworkMonitor.instance.start();
    await PosOfflineService.instance.init('s1');
  });
  setUp(() {
    _mockDevice();
    PosSellSettingsHelper.lastProfile = PosSellProfile.restaurant;
    NavigationNotifier.mainLayoutReady.value = true;
    NavigationNotifier.navigateToModule.value = null;
  });
  tearDown(() {
    NavigationNotifier.mainLayoutReady.value = false;
    NavigationNotifier.navigateToModule.value = null;
    PosSellCategoryLayoutPrefs.current.value = PosSellCategoryLayout.top;
  });

  /// Khung chính thu nhỏ: sang Thiết lập là đóng hẳn màn bán, quay lại dựng màn mới (như MainLayout).
  Future<void> run(WidgetTester t, Size size, String name,
      Future<void> Function(ValueNotifier<int> visit, Future<void> Function(String) shot) body) async {
    final visit = ValueNotifier(0);
    final boundary = GlobalKey();
    Future<void> shot(String step) async {
      final dir = Platform.environment['KITCHEN_SHOT_DIR'];
      if (dir == null) return;
      await t.runAsync(() async {
        final img = await (boundary.currentContext!.findRenderObject()! as RenderRepaintBoundary).toImage();
        final png = await img.toByteData(format: ui.ImageByteFormat.png);
        File('$dir/$name-$step.png').writeAsBytesSync(png!.buffer.asUint8List());
      });
    }

    await guideShot(
      t,
      name: 'pos-kitchen-button',
      size: size,
      api: _api,
      screen: withPosPackage(RepaintBoundary(
        key: boundary,
        child: ValueListenableBuilder(
          valueListenable: visit,
          builder: (_, v, __) => v.isOdd ? const Text('Trang thiết lập') : PosSellScreen(key: ValueKey(v)),
        ),
      )),
      act: (_) => body(visit, shot),
    );
  }

  const tablet = Size(1280, 800);
  const phone = Size(390, 844);

  for (final (from, to) in [
    (PosSellCategoryLayout.top, PosSellCategoryLayout.left),
    (PosSellCategoryLayout.left, PosSellCategoryLayout.top),
  ]) {
    testWidgets('đang mở bàn, đổi nhóm ${from.key} → ${to.key} trong Thiết lập: quay lại đúng bàn, còn nút Báo bếp',
        (t) async {
      await run(t, tablet, 'doi-${to.key}', (visit, shot) async {
        await PosSellCategoryLayoutPrefs.save(from);
        await t.tap(find.text('Bàn 1').first);
        await _settle(t);
        expect(_sees('Báo bếp'), isTrue);
        expect(find.byTooltip('6 khách'), findsOneWidget);
        await shot('1-truoc');

        await t.tap(find.byTooltip('Menu').hitTestable().first);
        await _settle(t);
        await t.ensureVisible(find.text('Thiết lập SBOX'));
        await t.pump();
        await t.tap(find.text('Thiết lập SBOX'));
        await _settle(t);
        expect(NavigationNotifier.navigateToModule.value, 'SettingsHub');

        visit.value = 1;
        await _settle(t);
        await PosSellCategoryLayoutPrefs.save(to);
        visit.value = 2;
        await _settle(t);
        await _settle(t);

        await shot('2-sau');
        expect(_seesRail, to == PosSellCategoryLayout.left);
        expect(_sees('Bàn 1'), isTrue);
        expect(_sees('Báo bếp'), isTrue);
        // Bàn mở lại từ hóa đơn, không qua sơ đồ: trước đây mất số khách trên nút và trên phiếu bếp.
        expect(find.byTooltip('6 khách'), findsOneWidget);
      });
    }, timeout: const Timeout(Duration(seconds: 90)));
  }

  testWidgets('chưa chọn bàn, sang «Thực đơn» kiểu dọc: vẫn có nút Báo bếp, bấm thì về sơ đồ chọn bàn', (t) async {
    await run(t, tablet, 'chua-ban', (visit, shot) async {
      await PosSellCategoryLayoutPrefs.save(PosSellCategoryLayout.left);
      await t.tap(find.text('Thực đơn').first);
      await _settle(t);
      await shot('1');
      expect(_seesRail, isTrue);
      expect(_sees('Báo bếp'), isTrue);

      await t.tap(find.textContaining('Báo bếp').hitTestable().first);
      await _settle(t);
      expect(find.text('Bàn 1').hitTestable(), findsWidgets);
      expect(_seesRail, isFalse);
    });
  }, timeout: const Timeout(Duration(seconds: 90)));

  testWidgets('điện thoại: thanh trên sơ đồ bàn không còn nút «Mang về»; vào bàn có nút Báo bếp', (t) async {
    await run(t, phone, 'dien-thoai', (visit, shot) async {
      await shot('1-so-do');
      expect(find.byTooltip('Mang về'), findsNothing);
      expect(find.byIcon(Icons.takeout_dining_outlined), findsNothing);
      await t.tap(find.text('Bàn 1').first);
      await _settle(t);
      await shot('2-ban');
      expect(_sees('Báo bếp'), isTrue);
    });
  }, timeout: const Timeout(Duration(seconds: 90)));
}
