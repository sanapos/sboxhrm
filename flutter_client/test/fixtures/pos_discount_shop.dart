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
import 'package:zkteco_flutter_client/models/pos_product.dart';
import 'package:zkteco_flutter_client/models/pos_sell_industry.dart';
import 'package:zkteco_flutter_client/models/user.dart';
import 'package:zkteco_flutter_client/providers/auth_provider.dart';
import 'package:zkteco_flutter_client/providers/permission_provider.dart';
import 'package:zkteco_flutter_client/providers/theme_provider.dart';
import 'package:zkteco_flutter_client/screens/pos_sell_screen.dart';
import 'package:zkteco_flutter_client/services/pos_network_monitor.dart';
import 'package:zkteco_flutter_client/services/pos_offline_service.dart';
import 'package:zkteco_flutter_client/services/pos_sell_catalog_cache.dart';
import 'package:zkteco_flutter_client/utils/pos_sell_settings_helper.dart';
import 'package:zkteco_flutter_client/utils/pos_sell_store_settings.dart';
import 'package:zkteco_flutter_client/widgets/notification_overlay.dart';
import 'package:zkteco_flutter_client/widgets/pos/pos_numeric_keypad.dart';

import 'store_disk.dart';

/// Quán thử của các bài giảm giá: máy bán thật trên máy chủ giả, có nhớ tiền giảm và mức % như máy chủ thật.
/// Gọi [useShop] ở đầu `main`. Đặt SBOX_SHOT_DIR để lưu ảnh từng bước.

Map<String, Object?> _product(String id, String name, double price, {bool byWeight = false}) => {
      'id': id, 'productCode': id.toUpperCase(), 'name': name, 'categoryId': 'c0', 'basePrice': price, 'onHandQty': 99,
      'productType': '0', 'isActive': true, 'isDirectSale': true, 'units': <Object>[], 'variants': <Object>[],
      'allowDecimalQty': byWeight,
    };
final _menu = {
  for (final p in [_product('p1', 'Lẩu thái', 200000), _product('p2', 'Nước ép', 100000)]) p['id']! as String: p,
};

/// Thêm vào thực đơn một món bán theo cân (bật «Bán số lẻ»); gọi trong `setUpAll`.
void addDishByWeight(String id, String name, double price) => _menu[id] = _product(id, name, price, byWeight: true);

String _num(double v) => v % 1 == 0 ? '${v.round()}' : '$v';
String _cut(double amount, double? percent) => '${amount.round()} · ${percent == null ? 'tiền' : '${_num(percent)}%'}';
double? _rate(Object? sent) => sent is num && sent > 0 ? sent.toDouble() : null;

/// Một dòng món trên đơn. [percent] trống = giảm số tiền cố định; [discount] gồm cả khuyến mãi của món.
class ShopLine {
  ShopLine(this.dish, {this.qty = 1, this.discount = 0, this.percent, this.sent = 0});
  final String dish;
  final double qty, discount;

  /// Phần đã báo bếp.
  final double sent;
  final double? percent;
  double get price => _menu[dish]!['basePrice']! as double;
  double get total => qty * price - discount;

  /// «p1 ×2», «p1 ×2 giảm 40000 · 10%».
  @override
  String toString() => '$dish ×${_num(qty)}${discount == 0 && percent == null ? '' : ' giảm ${_cut(discount, percent)}'}';
}

class ShopOrder {
  ShopOrder(this.id, this.table, this.lines, {this.discount = 0, this.percent, this.promotions});
  final String id, table;
  List<ShopLine> lines;

  /// Giảm giá cả đơn.
  double discount;
  double? percent;
  String? promotions;

  /// Tăng lên = máy khác vừa sửa đơn.
  int version = 1;

  double get goods => lines.fold(0, (a, l) => a + l.total);
  String get cut => _cut(discount, percent);
  String get dishes => lines.join(', ');
}

/// Máy chủ giả: nhớ tiền giảm và mức % của từng đơn, từng món như máy chủ thật.
class ShopServer {
  ShopServer({this.knowsPercent = true, this.promotions = const [], List<ShopOrder> orders = const []})
      : orders = {for (final o in orders) o.id: o};

  /// false = máy chủ chưa có mức %: bỏ qua lúc nhận, không trả về.
  final bool knowsPercent;
  final List<Map<String, Object?>> promotions;
  final Map<String, ShopOrder> orders;
  bool online = true;

  /// Các gói lưu đơn máy bán gửi lên; [paid] là gói thu tiền.
  final saves = <Map>[];
  Map? paid;

  /// Số lần máy bán tải lại đơn.
  int reads = 0;

  /// Máy đang bán (giữ mọi bàn nó mở).
  String? device;
  ShopOrder? at(String t) => orders.values.where((o) => o.table == t).firstOrNull;

  Map<String, Object?> _json(ShopOrder o) {
    final now = DateTime.now().toUtc();
    return {
      'id': o.id, 'orderNo': 'HD-${o.id}', 'status': 'Draft', 'subTotal': o.goods, 'total': o.goods - o.discount,
      'lockVersion': o.version,
      'discount': o.discount, if (knowsPercent) 'discountPercent': o.percent, 'promotionsJson': o.promotions,
      'serviceResourceId': o.table, 'resourceSessionId': 's-${o.id}', 'serviceResourceName': 'Bàn ${o.table.substring(1)}',
      'serviceAreaName': 'Tầng 1', 'isLocked': device != null, 'isLockedByMe': device != null, 'lockedByDeviceId': device,
      'lockedAt': now.toIso8601String(), 'lockExpiresAt': now.add(const Duration(minutes: 2)).toIso8601String(),
      'lines': [
        for (final (i, l) in o.lines.indexed)
          {
            'id': 'l-${o.id}-$i', 'productId': l.dish, 'productName': _menu[l.dish]!['name'], 'productCode': l.dish,
            'qty': l.qty, 'unitPrice': l.price, 'discountAmount': l.discount, if (knowsPercent) 'discountPercent': l.percent,
            'lineTotal': l.total, 'kitchenSentQty': l.sent,
          },
      ],
    };
  }

  late final client = MockClient((rq) async {
    if (!online) throw const SocketException('mất mạng');
    final p = rq.url.path;
    http.Response json(Object? data) => http.Response(jsonEncode({'isSuccess': true, 'data': data}), 200,
        headers: {'content-type': 'application/json; charset=utf-8', 'date': HttpDate.format(DateTime.now().toUtc())});
    final body = rq.body.isEmpty || !rq.body.startsWith('{') ? const {} : jsonDecode(rq.body) as Map;
    device = body['deviceId']?.toString() ?? device;

    final m = RegExp(r'/api/pos/sales/([^/]+)(/.*)?$').firstMatch(p);
    final o = orders[m?.group(1)];
    if (o != null) {
      if (rq.method == 'PUT') {
        body['complete'] == true ? paid = body : saves.add(body);
        o.lines = [
          for (final l in (body['lines'] as List).cast<Map>())
            ShopLine('${l['productId']}',
                qty: (l['qty'] as num).toDouble(),
                discount: ((l['discountAmount'] ?? 0) as num).toDouble(),
                percent: knowsPercent ? _rate(l['discountPercent']) : null,
                sent: ((l['kitchenSentQty'] ?? 0) as num).toDouble()),
        ];
        o.promotions = body['promotionsJson'] as String?;
        final sent = (body['discount'] as num).toDouble();
        if (knowsPercent && (body['discountPercent'] != null || sent != o.discount)) o.percent = _rate(body['discountPercent']);
        o.discount = sent;
      }
      if (rq.method == 'GET') reads++;
      final whole = _json(o);
      return json(p.endsWith('/lock') ? {...whole, 'orderId': o.id, if (body['withOrder'] == true) 'order': whole} : whole);
    }
    if (p.endsWith('/api/pos/sell-settings')) {
      return json({'id': 'ss1', 'sellProfile': 'restaurant', 'enableResources': true, 'showFloorPlan': true});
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
            'occupancyStatus': at(t) == null ? 'Free' : 'Occupied', 'lineCount': at(t)?.lines.length ?? 0,
            'subtotal': at(t)?.goods ?? 0,
            if (at(t) case final o?) ...{
              'openOrderId': o.id, 'openSessionId': 's-${o.id}', 'orderNo': 'HD-${o.id}', 'hasOpenSession': true,
              'sessionStartedAt': DateTime.now().toUtc().subtract(const Duration(minutes: 20)).toIso8601String(),
            },
          },
      ]);
    }
    if (p.contains('/api/pos/promotions')) return json(promotions);
    if (p.endsWith('/api/pos/catalog/categories')) return json([{'id': 'c0', 'name': 'Món', 'productCount': _menu.length}]);
    if (p.endsWith('/api/pos/products') || p.endsWith('/api/pos/sales/products')) {
      return json({'items': [..._menu.values], 'total': _menu.length, 'totalCount': _menu.length, 'page': 1, 'totalPages': 1});
    }
    return json(const []);
  });
}

class _Auth extends AuthProvider {
  _Auth(this.storeId);
  final String storeId;
  @override
  User? get user => User(
      id: 'u1', employeeId: 'e1', email: 'thungan@laumoc.vn', fullName: 'Nguyễn Văn An', role: 'Admin', storeId: storeId,
      allowedModules: const ['PosSell', 'PosProducts', 'PosBooking', 'PosCustomers', 'PosSaleOrders']);
}

const phone = Size(360, 760);
const landscape = Size(1280, 800);

final _view = GlobalKey();
final _off = PosOfflineService.instance;
final _mon = PosNetworkMonitor.instance;
late Directory _dir;
late String _store;
var _shops = 0;

/// Mỗi bài thử một cửa hàng mới, thư mục dữ liệu mới, đang có mạng.
void useShop() {
  waitForStoreDisk();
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

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    PosSellStoreSettings.invalidateServerCache();
    _store = '${(++_shops).toString().padLeft(8, '6')}-b73e-4509-b7c8-000000000300';
    _dir = await Directory.systemTemp.createTemp('pos_discount');
    final m = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    m.setMockMethodCallHandler(const MethodChannel('plugins.flutter.io/path_provider'), (_) async => _dir.path);
    m.setMockStreamHandler(const EventChannel('com.sboxhrm/sunmi_scanner'), MockStreamHandler.inline(onListen: (_, __) {}));
    _mon.debugMarkOk();
    NotificationOverlayManager().clear();
    PosSellSettingsHelper.lastProfile = PosSellProfile.restaurant;
  });
}

Widget shopApp(Widget home, {GlobalKey<NavigatorState>? nav}) => MultiProvider(
      providers: [
        ChangeNotifierProvider<AuthProvider>(create: (_) => _Auth(_store)),
        ChangeNotifierProvider(create: (_) => PermissionProvider()..loadPermissions(role: 'Admin')),
      ],
      child: RepaintBoundary(
        key: _view,
        child: MaterialApp(
          navigatorKey: nav,
          debugShowCheckedModeBanner: false,
          theme: ThemeProvider().lightTheme,
          localizationsDelegates: const [
            AppLocalizations.delegate,
            GlobalMaterialLocalizations.delegate,
            GlobalWidgetsLocalizations.delegate,
            GlobalCupertinoLocalizations.delegate,
          ],
          supportedLocales: const [Locale('vi')],
          home: home,
        ),
      ),
    );

/// Máy bán đang ở sơ đồ bàn, đã có sẵn danh mục.
Future<void> sell(WidgetTester t, ShopServer srv, Future<void> Function() body,
    {Size size = phone, Widget home = const PosSellScreen()}) async {
  t.view.physicalSize = size;
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  await t.runAsync(() => PosSellCatalogCache.instance.write(_store,
      items: [for (final p in _menu.values) PosProduct.fromJson(p)],
      complete: true, syncedAt: DateTime.now().toUtc(), fullSyncedAt: DateTime.now()));
  await http.runWithClient(() async {
    await t.runAsync(() async {
      await _off.init(_store);
      await _off.syncAll();
    });
    await t.pumpWidget(shopApp(home));
    await settle(t);
    try {
      await body();
    } finally {
      await t.pumpWidget(const SizedBox());
      await t.runAsync(PosSellCatalogCache.instance.invalidateLast); // bỏ hẹn giờ ghi danh mục xuống máy
      _mon.debugMarkFail(force: true);
      await _closeStore(t);
      _mon.debugMarkOk(); // tắt nhịp dò mạng
      await t.pump(const Duration(seconds: 12));
    }
  }, () => srv.client);
  try {
    if (_dir.existsSync()) _dir.deleteSync(recursive: true);
  } on FileSystemException catch (_) {
    // Windows chưa nhả tệp vừa ghi: để đó, máy tự dọn thư mục tạm.
  }
}

/// Đóng kho offline cuối mỗi test: chờ lần ghi cuối XONG theo đồng hồ thật, không thì test sau treo ngẫu nhiên.
Future<void> _closeStore(WidgetTester t) async {
  var done = false;
  await t.runAsync(() async {
    unawaited(_off.saveCart('-', const {}).whenComplete(() => done = true));
    unawaited(_off.onLogout());
  });
  await until(t, () => done, () => 'lần ghi cuối của kho offline chưa xong');
}

void network(ShopServer srv, bool on) {
  srv.online = on;
  on ? _mon.debugMarkOk() : _mon.debugMarkFail(force: true);
}

/// Tắt app rồi mở lại: chỉ còn những gì đã ghi xuống máy.
Future<void> restart(WidgetTester t) async {
  await t.pumpWidget(const SizedBox());
  // Theo đồng hồ giả như app, vừa chờ vừa cho đồng hồ thật chạy (đọc ghi tệp).
  Future<void> store(Future<void> Function() job) async {
    var done = false;
    unawaited(job().whenComplete(() => done = true));
    await until(t, () => done, () => 'kho offline không trả lời');
  }

  await store(_off.onLogout);
  await store(() => _off.init(_store));
  await t.pumpWidget(shopApp(const PosSellScreen()));
  await settle(t);
}

Future<void> settle(WidgetTester t, [int n = 14]) async {
  for (var i = 0; i < n; i++) {
    await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 25)));
    await t.pump(const Duration(milliseconds: 120));
  }
}

Future<void> until(WidgetTester t, bool Function() ok, String Function() why) async {
  for (var i = 0; i < 240 && !ok(); i++) {
    await settle(t, 1);
  }
  expect(ok(), isTrue, reason: why());
}

Future<void> shot(WidgetTester t, String name) async {
  final out = Platform.environment['SBOX_SHOT_DIR'];
  if (out == null) return;
  await t.runAsync(() async {
    final b = _view.currentContext!.findRenderObject()! as RenderRepaintBoundary;
    final png = await (await b.toImage(pixelRatio: 2)).toByteData(format: ui.ImageByteFormat.png);
    File('$out/$name.png').writeAsBytesSync(png!.buffer.asUint8List());
  });
}

Finder see(String text) => find.textContaining(text).hitTestable();
bool wide(WidgetTester t) => t.view.physicalSize == landscape;

Future<void> tap(WidgetTester t, Finder what, [int wait = 8]) async {
  await t.tap(what.hitTestable().first);
  await settle(t, wait);
}

Future<void> open(WidgetTester t, String table) => tap(t, find.text(table), 20);

Future<void> add(WidgetTester t, String dish) async {
  if (!wide(t)) await tap(t, find.text('Chọn món'));
  await tap(t, find.text(dish));
  if (!wide(t)) await tap(t, find.text('Thêm vào bàn'));
}

Future<void> leave(WidgetTester t) =>
    tap(t, wide(t) ? find.text('Sơ đồ bàn') : find.byKey(const ValueKey('pos-mobile-back-to-floor')));

/// Mở phần thanh toán, tới chỗ có ô giảm giá.
Future<void> pay(WidgetTester t) async {
  if (wide(t)) {
    await t.sendKeyEvent(LogicalKeyboardKey.f9);
    await settle(t);
  } else {
    await t.tap(find.textContaining('Thanh toán').hitTestable().last);
    await settle(t);
    if (find.text('%').hitTestable().evaluate().isEmpty) await tap(t, find.text('Giảm giá · Voucher'));
  }
}

Future<void> closePay(WidgetTester t) async {
  wide(t) ? await t.sendKeyEvent(LogicalKeyboardKey.escape) : await t.binding.handlePopRoute();
  await settle(t);
}

/// Thu tiền đơn đang mở phần thanh toán.
Future<void> complete(WidgetTester t, ShopServer srv) async {
  await t.tap(see('Hoàn thành').last);
  await settle(t);
  if (find.text('Vẫn thanh toán').evaluate().isNotEmpty) await tap(t, find.text('Vẫn thanh toán'), 14);
  await until(t, () => srv.paid != null, () => 'phải thu được tiền');
}

/// Ô nhập số có bàn phím mang tên [title].
Finder _box(String title) =>
    find.byWidgetPredicate((w) => w is PosNoSoftKeyboardField && w.keypadTitle == title).hitTestable();

/// Ô [title] đang hiện gì: «10 %», «20000 đ».
String shownIn(WidgetTester t, String title) {
  final f = t.widget<PosNoSoftKeyboardField>(_box(title));
  return '${f.controller.text} ${f.decoration?.suffixText}';
}

Future<void> typeIn(WidgetTester t, String title, String keys) async {
  await tap(t, _box(title), 14);
  final pad = find.byType(BottomSheet);
  expect(pad, findsOneWidget, reason: 'bàn phím số phải mở');
  for (final k in keys.split('')) {
    await t.tap(find.descendant(of: pad, matching: find.text(k)).last);
    await t.pump();
  }
  await t.tap(find.descendant(of: pad, matching: find.text('Xong')));
  await settle(t);
}
