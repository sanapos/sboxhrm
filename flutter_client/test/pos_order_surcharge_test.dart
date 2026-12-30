import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zkteco_flutter_client/l10n/app_localizations.dart';
import 'package:zkteco_flutter_client/models/pos_print_template.dart';
import 'package:zkteco_flutter_client/models/pos_print_template_v2.dart';
import 'package:zkteco_flutter_client/models/pos_product.dart';
import 'package:zkteco_flutter_client/models/pos_sale_order.dart';
import 'package:zkteco_flutter_client/models/pos_sell_industry.dart';
import 'package:zkteco_flutter_client/models/user.dart';
import 'package:zkteco_flutter_client/providers/auth_provider.dart';
import 'package:zkteco_flutter_client/providers/permission_provider.dart';
import 'package:zkteco_flutter_client/providers/theme_provider.dart';
import 'package:zkteco_flutter_client/screens/pos/sell_setup/tax_fees_setup_screen.dart';
import 'package:zkteco_flutter_client/screens/pos_sell_screen.dart';
import 'package:zkteco_flutter_client/screens/settings_hub_screen.dart';
import 'package:zkteco_flutter_client/services/pos_network_monitor.dart';
import 'package:zkteco_flutter_client/services/pos_offline_service.dart';
import 'package:zkteco_flutter_client/services/pos_sell_catalog_cache.dart';
import 'package:zkteco_flutter_client/utils/pos_order_surcharge.dart';
import 'package:zkteco_flutter_client/utils/pos_print_template_compiler.dart';
import 'package:zkteco_flutter_client/utils/pos_print_template_runtime.dart';
import 'package:zkteco_flutter_client/utils/pos_print_template_v2_presets.dart';
import 'package:zkteco_flutter_client/utils/pos_sell_settings_helper.dart';
import 'package:zkteco_flutter_client/utils/pos_sell_store_settings.dart';
import 'package:zkteco_flutter_client/widgets/notification_overlay.dart';
import 'package:zkteco_flutter_client/widgets/settings/settings_page.dart';

import 'fixtures/store_disk.dart';

/// Phụ thu / phí dịch vụ. Chủ quán bật 5% mà nhân viên đăng nhập không thấy: thiết lập chỉ ghi trên máy chủ quán, và bàn
/// vừa mở thì phí về 0, phí 5% mở lại thành số tiền cứng. Đặt SBOX_SHOT_DIR để lưu ảnh từng bước.

const _five = {
  'enableSurcharge': true, 'surchargeLabel': 'Phí dịch vụ', 'surchargeIsPercent': true, 'surchargeDefault': 5,
  'enableDeliveryFee': false, 'deliveryFeeDefault': 0,
};
const _off = {'enableSurcharge': false, 'enableDeliveryFee': false};

String _extra(Object? fees, {String tax = 'included'}) => jsonEncode({
      'receiptStore': {'name': 'Cà phê Mộc', 'address': '12 Nguyễn Huệ', 'phone': '0909123456'},
      'sellTax': {'mode': tax, 'vatRate': 8},
      if (fees != null) 'fees': fees,
    });

Map<String, Object?> _product(String id, String name, double price) => {
      'id': id, 'productCode': id.toUpperCase(), 'name': name, 'categoryId': 'c0', 'basePrice': price, 'onHandQty': 99,
      'productType': '0', 'isActive': true, 'isDirectSale': true, 'units': <Object>[], 'variants': <Object>[],
    };
final _menu = {
  for (final p in [_product('p1', 'Cà phê đen', 25000), _product('p2', 'Trà đào', 30000)]) p['id']! as String: p,
};

class _Order {
  _Order(this.id, this.table, {Map<String, double>? qty, this.amount = 0, this.percent}) : qty = {...?qty};
  final String id, table;
  final Map<String, double> qty;
  double amount;
  double? percent;
  double ship = 0;
  double get goods => qty.entries.fold(0, (a, e) => a + e.value * (_menu[e.key]!['basePrice']! as double));
  String get fee => '${amount.round()} · ${percent == null ? 'chưa đặt' : '${percent!.round()}%'}';
}

/// Máy chủ giả: nhớ thiết lập và phí của từng đơn như máy chủ thật.
class _Server {
  _Server(this.extra);
  String? extra;

  /// Lưu thiết lập: null = nhận, số = mã lỗi, -1 = đứt mạng.
  int? refuseSettings;
  int settingsSaved = 0;

  /// Bàn mở ra mang sẵn mức % của cửa hàng (máy chủ mới).
  bool seeds = true;

  /// Máy đang bán (giữ mọi bàn nó mở).
  String? device;
  final orders = <String, _Order>{};
  _Order? at(String t) => orders.values.where((o) => o.table == t).firstOrNull;

  Map<String, Object?> _json(_Order o) {
    final now = DateTime.now().toUtc();
    return {
      'id': o.id, 'orderNo': 'HD-${o.id}', 'status': 'Draft', 'subTotal': o.goods, 'total': o.goods, 'lockVersion': 1,
      'surchargeAmount': o.amount, 'surchargePercent': o.percent, 'deliveryFee': o.ship,
      'serviceResourceId': o.table, 'resourceSessionId': 's-${o.id}', 'serviceResourceName': 'Bàn ${o.table.substring(1)}',
      'serviceAreaName': 'Tầng 1', 'isLocked': device != null, 'isLockedByMe': device != null, 'lockedByDeviceId': device,
      'lockedAt': now.toIso8601String(), 'lockExpiresAt': now.add(const Duration(minutes: 2)).toIso8601String(),
      'lines': [
        for (final e in o.qty.entries)
          {
            'id': 'l-${o.id}-${e.key}', 'productId': e.key, 'productName': _menu[e.key]!['name'], 'productCode': e.key,
            'qty': e.value, 'unitPrice': _menu[e.key]!['basePrice'],
            'lineTotal': e.value * (_menu[e.key]!['basePrice']! as double),
          },
      ],
    };
  }

  late final client = MockClient((rq) async {
    final p = rq.url.path;
    http.Response json(Object? data, {int code = 200, String? error}) => http.Response(
        jsonEncode({'isSuccess': error == null, 'message': error, 'data': data}), code,
        headers: {'content-type': 'application/json; charset=utf-8', 'date': HttpDate.format(DateTime.now().toUtc())});
    final body = rq.body.isEmpty || !rq.body.startsWith('{') ? const {} : jsonDecode(rq.body) as Map;
    device = body['deviceId']?.toString() ?? device;

    if (p.endsWith('/api/pos/sell-settings')) {
      if (rq.method != 'GET') {
        if (refuseSettings == -1) throw const SocketException('mất mạng');
        if (refuseSettings != null) return json(null, code: refuseSettings!, error: 'Bạn không có quyền sửa thiết lập');
        extra = '${body['extraJson']}';
        settingsSaved++;
      }
      return json({'id': 'ss1', 'sellProfile': 'restaurant', 'enableResources': true, 'showFloorPlan': true, 'extraJson': extra});
    }
    if (p.endsWith('/api/pos/commercial-profile')) return json({'companyName': 'Công ty Mộc'});
    if (rq.method == 'POST' && p.endsWith('/api/pos/resource-sessions/open')) {
      final t = '${body['resourceId']}';
      final fees = extra == null ? null : (jsonDecode(extra!) as Map)['fees'] as Map?;
      final o = at(t) ??
          (orders['o$t'] = _Order('o$t', t,
              percent: seeds && fees?['enableSurcharge'] == true && fees?['surchargeIsPercent'] == true
                  ? (fees!['surchargeDefault'] as num).toDouble()
                  : null));
      return json({'saleOrderId': o.id, 'sessionId': 's-${o.id}', 'orderNo': 'HD-${o.id}', 'guestCount': 1});
    }
    final m = RegExp(r'/api/pos/sales/([^/]+)(/.*)?$').firstMatch(p);
    final o = orders[m?.group(1)];
    if (o != null) {
      if (rq.method == 'PUT') {
        o.qty.clear();
        for (final l in (body['lines'] as List).cast<Map>()) {
          o.qty['${l['productId']}'] = (o.qty['${l['productId']}'] ?? 0) + (l['qty'] as num);
        }
        final sent = (body['surchargeAmount'] as num).toDouble();
        if (body['surchargePercent'] != null) {
          o.percent = (body['surchargePercent'] as num).toDouble();
        } else if (sent != o.amount) {
          o.percent = null;
        }
        o.amount = sent;
        o.ship = (body['deliveryFee'] as num).toDouble();
      }
      final whole = _json(o);
      return json(p.endsWith('/lock') ? {...whole, 'orderId': o.id, if (body['withOrder'] == true) 'order': whole} : whole);
    }
    if (p.endsWith('/api/pos/offline/install')) {
      return json({'offlineEnabled': true, 'maxHours': 8, 'blocks': [{'fromSeq': 1, 'toSeq': 50}]});
    }
    if (p.endsWith('/api/pos/service-areas')) {
      return json([{'id': 'a1', 'name': 'Tầng 1', 'code': 'T1', 'sortOrder': 1, 'isActive': true}]);
    }
    if (p.endsWith('/api/pos/service-resources')) {
      return json([
        for (final t in ['t1', 't2'])
          {
            'id': t, 'name': 'Bàn ${t.substring(1)}', 'code': 'B${t.substring(1)}', 'areaId': 'a1', 'areaName': 'Tầng 1',
            'sortOrder': int.parse(t.substring(1)), 'capacity': 4, 'isActive': true, 'resourceKind': 'Table',
            'occupancyStatus': at(t) == null ? 'Free' : 'Occupied', 'lineCount': at(t)?.qty.length ?? 0,
            'subtotal': at(t)?.goods ?? 0,
            if (at(t) case final o?) ...{
              'openOrderId': o.id, 'openSessionId': 's-${o.id}', 'orderNo': 'HD-${o.id}', 'hasOpenSession': true,
              'sessionStartedAt': DateTime.now().toUtc().subtract(const Duration(minutes: 20)).toIso8601String(),
            },
          },
      ]);
    }
    if (p.endsWith('/api/pos/catalog/categories')) return json([{'id': 'c0', 'name': 'Đồ uống', 'productCount': 2}]);
    if (p.endsWith('/api/pos/products') || p.endsWith('/api/pos/sales/products')) {
      return json({'items': [..._menu.values], 'total': 2, 'totalCount': 2, 'page': 1, 'totalPages': 1});
    }
    return json(const []);
  });
}

class _Auth extends AuthProvider {
  _Auth(this.storeId);
  final String storeId;
  @override
  User? get user => User(
      id: 'u1', employeeId: 'e1', email: 'thungan@caphemoc.vn', fullName: 'Nguyễn Văn An', role: 'Admin', storeId: storeId,
      allowedModules: const ['PosSell', 'PosProducts', 'PosBooking', 'PosCustomers', 'PosSaleOrders']);
}

Future<void> _settle(WidgetTester t, [int n = 14]) async {
  for (var i = 0; i < n; i++) {
    await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 25)));
    await t.pump(const Duration(milliseconds: 120));
  }
}

Future<void> _until(WidgetTester t, bool Function() ok, String why) async {
  for (var i = 0; i < 240 && !ok(); i++) {
    await _settle(t, 1);
  }
  expect(ok(), isTrue, reason: why);
}

/// Đóng kho offline cuối mỗi test: chờ lần ghi cuối XONG theo đồng hồ thật, không thì test sau treo ngẫu nhiên.
Future<void> _closeStore(WidgetTester t) async {
  final off = PosOfflineService.instance;
  var done = false;
  await t.runAsync(() async {
    unawaited(off.saveCart('-', const {}).whenComplete(() => done = true));
    unawaited(off.onLogout());
  });
  await _until(t, () => done, 'lần ghi cuối của kho offline chưa xong');
}

void main() {
  waitForStoreDisk();
  final key = GlobalKey();

  Future<void> shot(WidgetTester t, String name) async {
    final out = Platform.environment['SBOX_SHOT_DIR'];
    if (out == null) return;
    await t.runAsync(() async {
      final b = key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
      final png = await (await b.toImage(pixelRatio: 2)).toByteData(format: ui.ImageByteFormat.png);
      File('$out/$name.png').writeAsBytesSync(png!.buffer.asUint8List());
    });
  }

  setUpAll(() async {
    final font = FontLoader('BeVietnamPro');
    for (final f in ['Regular', 'Medium', 'SemiBold', 'Bold', 'ExtraBold']) {
      font.addFont(Future.value(ByteData.view(File('assets/fonts/BeVietnamPro-$f.ttf').readAsBytesSync().buffer)));
    }
    await font.load();
    final icons = File('${Platform.environment['FLUTTER_ROOT']}/bin/cache/artifacts/material_fonts/MaterialIcons-Regular.otf');
    if (icons.existsSync()) {
      await (FontLoader('MaterialIcons')..addFont(Future.value(ByteData.view(icons.readAsBytesSync().buffer)))).load();
    }
  });

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    PosSellStoreSettings.invalidateServerCache();
    PosSellStoreSettings.billSurchargeName = 'Phụ thu';
  });
  tearDown(() => SettingsLeaveGuard.set(null));

  group('đọc phí của một đơn', () {
    const shop = PosSellStoreSettings(enableSurcharge: true, surchargeIsPercent: true, surchargeDefault: 5);
    String read(double amount, double? percent, {double goods = 100000, PosSellStoreSettings store = shop}) {
      final s = PosOrderSurcharge.read(amount: amount, percent: percent, goods: goods, store: store);
      return PosOrderSurcharge.mark(isPercent: s.isPercent, input: s.input, settled: s.settled);
    }

    test('phân biệt phí theo %, số tiền cố định, đã bỏ phí và chưa ai đặt', () {
      expect(read(5000, 5), 'p5.0000');
      expect(read(12000, 0), 'a12000');
      expect(read(0, 0), 'a0', reason: 'thu ngân đã bỏ phí: không tự điền lại');
      expect(read(0, null), '?');
      expect(read(0, 5, goods: 0), 'p5.0000', reason: 'bàn vừa mở');
    });

    test('đơn lưu bằng bản cũ: đúng mức % của cửa hàng thì vẫn là phí theo %', () {
      expect(read(5000, null), 'p5.0000');
      expect(read(8000, null), 'a8000');
      expect(read(5000, null, store: const PosSellStoreSettings()), 'a5000');
    });

    test('lưu: chưa ai đặt thì không gửi mức, bỏ phí thì gửi 0', () {
      double? save(bool isPercent, double input, bool settled) =>
          PosOrderSurcharge.percentToSave(isPercent: isPercent, input: input, settled: settled);
      expect([save(true, 5, false), save(false, 10000, true), save(false, 0, true), save(false, 0, false)], [5, 0, 0, null]);
    });
  });

  group('lưu thiết lập phụ thu', () {
    const next = PosSellStoreSettings(
        storeName: 'Tên cũ trên máy', enableSurcharge: true, surchargeLabel: 'Phí dịch vụ', surchargeIsPercent: true, surchargeDefault: 5);

    for (final (why, code) in [('không có quyền', 403), ('mất mạng', -1)]) {
      test('máy chủ không nhận ($why): máy này cũng không bật', () async {
        final srv = _Server(_extra(_off))..refuseSettings = code;
        var told = 0;
        void hear() => told++;
        PosSellStoreSettings.saved.addListener(hear);
        addTearDown(() => PosSellStoreSettings.saved.removeListener(hear));
        final err = await http.runWithClient(() => next.save(sections: {PosSellStoreSection.fees}), () => srv.client);
        expect(err, isNotEmpty);
        final prefs = await SharedPreferences.getInstance();
        expect((prefs.getBool('pos_sell_enable_surcharge'), told), (null, 0),
            reason: 'trước đây máy này vẫn thu phí còn tài khoản khác thì không');
      });
    }

    test('máy chủ nhận: tài khoản khác đọc ra đúng, phần máy khác vừa sửa giữ nguyên', () async {
      final srv = _Server(_extra(_off));
      await http.runWithClient(() async {
        expect(await next.save(sections: {PosSellStoreSection.fees}), isNull);
        expect(PosSellStoreSettings.saved.value!.storeName, 'Cà phê Mộc');
        SharedPreferences.setMockInitialValues({}); // máy của nhân viên
        PosSellStoreSettings.invalidateServerCache();
        final staff = await PosSellStoreSettings.load();
        expect((staff.enableSurcharge, staff.surchargeIsPercent, staff.surchargeDefault, staff.storeName), (true, true, 5, 'Cà phê Mộc'));
        expect(PosSellStoreSettings.billSurchargeName, 'Phí dịch vụ');
      }, () => srv.client);
    });

    test('chỉ báo «mới bật trên máy này» khi máy chủ thật sự chưa có', () async {
      const onDevice = {'pos_sell_enable_surcharge': true, 'pos_sell_surcharge_default': 5.0};
      Future<bool> only(Map<String, Object> device, Object? fees) async {
        SharedPreferences.setMockInitialValues(device);
        final srv = _Server(_extra(fees));
        return (await http.runWithClient(PosSellStoreSettings.loadFresh, () => srv.client)).feesOnThisDeviceOnly;
      }

      expect([await only(onDevice, null), await only(onDevice, _off), await only(const {}, null)], [true, false, false]);
    });

    testWidgets('trang thiết lập nhắc và cho bấm Lưu, lưu xong thì cả cửa hàng có', (t) async {
      SharedPreferences.setMockInitialValues(
          {'pos_sell_enable_surcharge': true, 'pos_sell_surcharge_is_percent': true, 'pos_sell_surcharge_default': 5.0});
      final srv = _Server(_extra(null));
      SettingsHubScreen.debugPermittedItems = const []; // không cần dòng dẫn sang trang khác
      addTearDown(() => SettingsHubScreen.debugPermittedItems = null);
      t.view.physicalSize = const Size(1200, 2600);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      await http.runWithClient(() async {
        Future<void> open() async {
          await t.pumpWidget(const SizedBox());
          await t.pumpWidget(RepaintBoundary(
            key: key,
            child: MaterialApp(
              debugShowCheckedModeBanner: false,
              theme: ThemeProvider().lightTheme,
              home: const TaxFeesSetupScreen(canEditOverride: true),
            ),
          ));
          await _settle(t);
        }

        await open();
        final note = find.textContaining('mới bật riêng trên máy này');
        expect(note, findsOneWidget);
        await t.tap(find.text('Hủy').hitTestable());
        await _settle(t);
        expect(note, findsNothing);
        expect(find.text('Có thay đổi chưa lưu').hitTestable(), findsNothing, reason: 'đã bấm bỏ mà trang vẫn báo chưa lưu');

        await open();
        expect(note, findsOneWidget, reason: 'máy chủ vẫn chưa có thì lần sau vào phải nhắc lại');
        await shot(t, 'phi-1-nhac-luu');
        await t.tap(find.textContaining('Lưu').hitTestable().last);
        await _until(t, () => srv.settingsSaved == 1, 'nút Lưu phải bấm được dù chưa sửa gì');
        await _settle(t);
        expect(note, findsNothing);
        expect((jsonDecode(srv.extra!) as Map)['fees'], containsPair('surchargeDefault', 5));
        await t.pumpWidget(const SizedBox());
        await t.pump(const Duration(seconds: 12));
      }, () => srv.client);
    });
  });

  test('hóa đơn in đúng tên phí của cửa hàng, mẫu đã tự đổi tên thì giữ tên của mẫu', () {
    final order = PosSaleOrder.fromJson({
      'id': 'o', 'orderNo': 'HD1', 'saleDate': '2026-12-29T11:38:00Z', 'total': 100000, 'subTotal': 100000,
      'surchargeAmount': 5000, 'surchargePercent': 5, 'paidAmount': 105000,
      'lines': [{'productId': 'p1', 'productName': 'Cà phê đen', 'qty': 4, 'unitPrice': 25000, 'lineTotal': 100000}],
    });
    final standard = PosPrintTemplateV2Presets.build(
        documentType: PosPrintDocumentTypes.saleInvoice, paperSize: 'K80', printerProfile: 'generic');
    String label(PosPrintTemplateV2 t) => PosPrintTemplateRuntime.compileSaleOrder(template: t, order: order)
        .steps
        .whereType<PosPrintCompiledPair>()
        .singleWhere((p) => p.right == '5.000')
        .left;
    expect(label(standard), 'Phụ thu');
    PosSellStoreSettings.billSurchargeName = 'Phí dịch vụ';
    expect(label(standard), 'Phí dịch vụ');
    final own = standard.copyWith(blocks: [
      for (final b in standard.blocks)
        b.fieldLabels?.containsKey('Phu_Thu') == true
            ? b.copyWith(fieldLabels: {...b.fieldLabels!, 'Phu_Thu': 'Service charge'})
            : b,
    ]);
    expect(label(own), 'Service charge');
  });

  group('màn bán', () {
    final off = PosOfflineService.instance;
    final mon = PosNetworkMonitor.instance;
    late Directory dir;
    late String store;
    var shops = 0;

    setUp(() async {
      store = '${(++shops).toString().padLeft(8, '5')}-b73e-4509-b7c8-000000000300';
      dir = await Directory.systemTemp.createTemp('pos_order_surcharge');
      final m = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      m.setMockMethodCallHandler(const MethodChannel('plugins.flutter.io/path_provider'), (_) async => dir.path);
      m.setMockStreamHandler(const EventChannel('com.sboxhrm/sunmi_scanner'), MockStreamHandler.inline(onListen: (_, __) {}));
      mon.debugMarkOk();
      NotificationOverlayManager().clear();
      PosSellSettingsHelper.lastProfile = PosSellProfile.restaurant;
    });

    /// Máy của nhân viên (mới cài, trên máy không có thiết lập phí nào), đang ở sơ đồ bàn.
    Future<void> staff(WidgetTester t, _Server srv, Future<void> Function() body, {Size size = const Size(360, 760)}) async {
      t.view.physicalSize = size;
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      await t.runAsync(() => PosSellCatalogCache.instance.write(store, items: [for (final p in _menu.values) PosProduct.fromJson(p)]));
      await http.runWithClient(() async {
        await t.runAsync(() async {
          await off.init(store);
          await off.syncAll();
        });
        await t.pumpWidget(MultiProvider(
          providers: [
            ChangeNotifierProvider<AuthProvider>(create: (_) => _Auth(store)),
            ChangeNotifierProvider(create: (_) => PermissionProvider()..loadPermissions(role: 'Admin')),
          ],
          child: RepaintBoundary(
            key: key,
            child: MaterialApp(
              debugShowCheckedModeBanner: false,
              theme: ThemeProvider().lightTheme,
              localizationsDelegates: const [
                AppLocalizations.delegate,
                GlobalMaterialLocalizations.delegate,
                GlobalWidgetsLocalizations.delegate,
                GlobalCupertinoLocalizations.delegate,
              ],
              supportedLocales: const [Locale('vi')],
              home: const PosSellScreen(),
            ),
          ),
        ));
        await _settle(t);
        try {
          await body();
        } finally {
          await t.pumpWidget(const SizedBox());
          await t.runAsync(PosSellCatalogCache.instance.invalidateLast); // bỏ hẹn giờ ghi danh mục xuống máy
          mon.debugMarkFail(force: true);
          await _closeStore(t);
          mon.debugMarkOk(); // tắt nhịp dò mạng
          await t.pump(const Duration(seconds: 12));
        }
      }, () => srv.client);
      try {
        if (dir.existsSync()) dir.deleteSync(recursive: true);
      } on FileSystemException catch (_) {
        // Windows chưa nhả tệp vừa ghi: để đó, máy tự dọn thư mục tạm.
      }
    }

    Finder see(String text) => find.textContaining(text).hitTestable();

    Future<void> open(WidgetTester t, String table) async {
      await t.tap(find.text(table).hitTestable().first);
      await _settle(t, 20);
    }

    Future<void> add(WidgetTester t, String dish) async {
      await t.tap(find.text('Chọn món').hitTestable().first);
      await _settle(t, 8);
      await t.tap(find.text(dish).hitTestable().first);
      await _settle(t, 4);
      await t.tap(find.text('Thêm vào bàn').hitTestable().first);
      await _settle(t, 8);
    }

    Future<void> leave(WidgetTester t) async {
      await t.tap(find.byKey(const ValueKey('pos-mobile-back-to-floor')).hitTestable());
      await _settle(t, 8);
    }

    testWidgets('bàn vừa mở có sẵn phí 5%, gọi thêm thì tính thêm, vào lại vẫn là 5%', (t) async {
      final srv = _Server(_extra(_five));
      await staff(t, srv, () async {
        await open(t, 'Bàn 2');
        expect(see('Phí dịch vụ'), findsNothing, reason: 'chưa gọi món thì chưa có gì để thu');
        await add(t, 'Trà đào');
        expect(see('+1.500 đ'), findsOneWidget);
        expect(see('31.500'), findsWidgets);
        await shot(t, 'phi-2-gio-hang');
        await _until(t, () => srv.at('t2')!.fee == '1500 · 5%', 'máy chủ phải nhận mức %');
        await leave(t);
        await open(t, 'Bàn 2');
        await add(t, 'Trà đào');
        await _until(t, () => srv.at('t2')!.fee == '3000 · 5%', 'trước đây vào lại là phí thành số cứng 1.500');
        expect(see('63.000'), findsWidgets);
      });
    });

    testWidgets('bàn mở trước khi chủ quán bật phí: nhân viên vào là thấy phí', (t) async {
      final srv = _Server(_extra(_five))..orders['o1'] = _Order('o1', 't1', qty: {'p1': 2});
      await staff(t, srv, () async {
        await open(t, 'Bàn 1');
        expect([see('Phí dịch vụ'), see('+2.500 đ')], everyElement(findsOneWidget));
        expect(see('Thuế VAT'), findsNothing, reason: 'giá đã gồm thuế thì không cộng thêm');
        expect(see('52.500'), findsWidgets);
        await add(t, 'Trà đào');
        await _until(t, () => srv.at('t1')!.fee == '4000 · 5%', 'lưu món là lưu luôn phí');
      });
    });

    for (final size in const [Size(360, 760), Size(1280, 800)]) {
      testWidgets('thuế tính trên cả đơn: chân giỏ ghi đủ phí và thuế, cộng lại đúng bằng tổng (${size.width.round()})', (t) async {
        final srv = _Server(_extra(_five, tax: 'order_total'))..orders['o1'] = _Order('o1', 't1', qty: {'p1': 2});
        await staff(t, srv, () async {
          await open(t, 'Bàn 1');
          // Trước đây 50.000 tiền món + 2.500 phí mà tổng 56.500, không ghi 4.000 là gì.
          expect([see('Phí dịch vụ'), see('+2.500'), see('Thuế VAT'), see('+4.000')], everyElement(findsOneWidget));
          expect(see('56.500'), findsWidgets);
          await shot(t, 'thue-chan-gio-${size.width.round()}');
        }, size: size);
      });
    }

    testWidgets('thu ngân đã bỏ phí thì không tự thu lại; đơn của app cũ vẫn là 5%', (t) async {
      final srv = _Server(_extra(_five))
        ..orders['o1'] = _Order('o1', 't1', qty: {'p1': 2}, percent: 0)
        ..orders['o2'] = _Order('o2', 't2', qty: {'p1': 2}, amount: 2500);
      await staff(t, srv, () async {
        await open(t, 'Bàn 1');
        expect(see('Phí dịch vụ'), findsNothing);
        await add(t, 'Trà đào');
        await _until(t, () => srv.at('t1')!.qty.length == 2, 'món phải lưu');
        expect(srv.at('t1')!.fee, '0 · 0%');
        await leave(t);
        await open(t, 'Bàn 2');
        await add(t, 'Trà đào');
        await _until(t, () => srv.at('t2')!.fee == '4000 · 5%', 'app cũ chỉ nhớ 2.500 đ');
      });
    });

    testWidgets('phí cố định thu một lần, chưa có món thì chưa thu; khách tại bàn không có phí giao hàng', (t) async {
      final srv = _Server(_extra(const {
        'enableSurcharge': true, 'surchargeLabel': '', 'surchargeIsPercent': false, 'surchargeDefault': 10000,
        'enableDeliveryFee': true, 'deliveryFeeDefault': 15000,
      }));
      await staff(t, srv, () async {
        await open(t, 'Bàn 2');
        expect(see('10.000'), findsNothing);
        await add(t, 'Trà đào');
        await add(t, 'Trà đào');
        expect([see('Phụ thu'), see('+10.000 đ')], everyElement(findsOneWidget));
        expect(see('70.000'), findsWidgets);
        await _until(t, () => srv.at('t2')!.fee == '10000 · 0%' && srv.at('t2')!.qty['p2'] == 2, 'lưu phí cố định');
        expect(srv.at('t2')!.ship, 0);
      });
    });

    testWidgets('chủ quán đổi mức lúc bàn đang mở: hóa đơn chưa ai đặt phí theo ngay, hóa đơn đã có phí thì giữ', (t) async {
      final srv = _Server(_extra(_off))
        ..orders['o1'] = _Order('o1', 't1', qty: {'p1': 2})
        ..orders['o2'] = _Order('o2', 't2', qty: {'p1': 2}, amount: 2500, percent: 5);
      Future<void> owner(WidgetTester t, PosSellStoreSettings s) async {
        PosSellStoreSettings.saved.value = s;
        await _settle(t, 3);
      }

      const ten = PosSellStoreSettings(enableSurcharge: true, surchargeLabel: 'Phí dịch vụ', surchargeIsPercent: true, surchargeDefault: 10);
      await staff(t, srv, () async {
        await open(t, 'Bàn 1');
        expect(see('Phí dịch vụ'), findsNothing);
        await owner(t, ten);
        expect(see('+5.000 đ'), findsOneWidget);
        expect(see('55.000'), findsWidgets);
        await owner(t, const PosSellStoreSettings());
        expect(see('55.000'), findsNothing);
        await leave(t);
        await open(t, 'Bàn 2');
        await owner(t, ten);
        expect(see('+2.500 đ'), findsOneWidget, reason: 'đơn này đã chốt 5%');
        await owner(t, const PosSellStoreSettings());
        expect(see('+2.500 đ'), findsOneWidget, reason: 'tắt thiết lập không xóa phí đơn đang mở');
      });
    });
  });
}
