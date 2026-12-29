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
import 'package:sbox_pos/l10n/app_localizations.dart';
import 'package:sbox_pos/models/pos_product.dart';
import 'package:sbox_pos/models/pos_sell_industry.dart';
import 'package:sbox_pos/models/user.dart';
import 'package:sbox_pos/providers/auth_provider.dart';
import 'package:sbox_pos/providers/permission_provider.dart';
import 'package:sbox_pos/screens/pos_sell_screen.dart';
import 'package:sbox_pos/services/api_service.dart';
import 'package:sbox_pos/services/pos_network_monitor.dart';
import 'package:sbox_pos/services/pos_offline_service.dart';
import 'package:sbox_pos/services/pos_sell_catalog_cache.dart';
import 'package:sbox_pos/services/pos_sell_catalog_pull.dart';
import 'package:sbox_pos/services/signalr_service.dart';
import 'package:sbox_pos/theme/sbox_theme.dart';
import 'package:sbox_pos/utils/pos_device_identity.dart';
import 'package:sbox_pos/utils/pos_local_stock.dart';
import 'package:sbox_pos/utils/pos_sell_settings_helper.dart';
import 'package:sbox_pos/utils/pos_sell_stock_patch.dart';
import 'package:sbox_pos/widgets/notification_overlay.dart';

/// Phục vụ rời bàn lúc mất mạng rồi sang bàn khác: món của bàn nào ở lại bàn đó, không hỏi «món sẽ mất», có mạng thì gửi đúng một
/// lần và nhả bàn cho máy khác. Đặt SBOX_SHOT_DIR để lưu ảnh từng bước.

Map<String, Object?> _product(String id, String name, double price) => {
      'id': id, 'productCode': id.toUpperCase(), 'name': name, 'categoryId': 'c0', 'basePrice': price, 'onHandQty': 99,
      'productType': '0', 'isActive': true, 'isDirectSale': true, 'units': <Object>[], 'variants': <Object>[],
    };
final _menu = {
  for (final p in [_product('p1', 'Cà phê đen', 25000), _product('p2', 'Trà đào', 30000)]) p['id']! as String: p,
};

/// Máy đã đồng bộ đủ danh mục.
Future<void> _catalog(String store, List<PosProduct> items) => PosSellCatalogCache.instance.write(store, items: items);

/// Hóa đơn tạm trên máy chủ giả: món (mã → số lượng), máy đang giữ quyền sửa.
class _Order {
  _Order(this.id, this.table, [Map<String, double>? qty]) : qty = {...?qty};
  final String id, table;
  final Map<String, double> qty;
  bool draft = true, split = false;
  String? holder;
}

/// Máy chủ giả đủ luật của máy chủ thật: khóa bàn theo máy, gộp món 3 chiều, bàn đã có món thì không mở đè.
class _Server {
  bool online = true;

  /// Mã lỗi khi lưu món (null = lưu được), và mất phản hồi sau khi đã lưu.
  int? saveError;
  bool loseReply = false;
  Duration saveDelay = Duration.zero;

  /// Chạy lúc máy chủ đã lưu xong mà chưa trả lời.
  Future<void> Function()? onSaved;

  /// Lệnh không tới được máy chủ dù mạng vừa báo có (mạng chập chờn).
  bool Function(http.Request rq)? drop;
  final log = <String>[];

  /// Tổng số món cửa hàng khai (null = đúng số món trong [menu]).
  int? shopSize;

  /// Các lần hỏi tồn: của đúng vài món, hay phần thay đổi của danh mục («đổi»).
  final asked = <String>[];

  /// Danh mục không trả lời: đơn, món vừa gửi tới nơi thì mạng rớt, chưa kịp hỏi lại tồn.
  bool catalogDown = false;

  /// Tồn kho (không khai = 99). Tồn đổi thì giờ cập nhật của món cũng đổi, như máy chủ thật.
  final stock = <String, int>{};

  /// Kiểm tồn như máy chủ thật: món trên hóa đơn tạm được giữ chỗ, lưu quá số còn lại thì từ chối cả giỏ, thu tiền thì trừ kho.
  bool strict = false;
  int held(Object? id) => orders.values.where((o) => o.draft).fold(0, (a, o) => a + (o.qty[id] ?? 0).round());

  List<Map<String, Object?>> get menu => [
        for (final p in _menu.values)
          {
            ...p,
            if (stock[p['id']] case final q?) ...{
              'onHandQty': q,
              if (strict) 'reservedQty': held(p['id']),
              'updatedAt': DateTime.utc(2026, 12, 27, q, strict ? held(p['id']) : 0).toIso8601String(),
            },
          },
      ];

  void _sell(Map<String, double> qty) {
    for (final e in strict ? qty.entries : const <MapEntry<String, double>>[]) {
      if (stock[e.key] case final q?) stock[e.key] = q - e.value.round();
    }
  }

  /// Lý do từ chối nếu hóa đơn [o] thành [next].
  String? short(_Order o, Map<String, double> next) {
    if (!strict) return null;
    for (final e in next.entries) {
      final more = e.value.round() - (o.qty[e.key] ?? 0).round(), free = (stock[e.key] ?? 99) - held(e.key);
      if (more > free) return 'Không đủ tồn kho: ${_menu[e.key]!['name']} (cần thêm $more, còn khả dụng $free)';
    }
    return null;
  }
  final orders = <String, _Order>{'o1': _Order('o1', 't1', {'p1': 2})};

  _Order? at(String table) => orders.values.where((o) => o.table == table && o.draft && !o.split).firstOrNull;
  String items(_Order? o) => o == null ? 'trống' : [for (final e in o.qty.entries) '${_menu[e.key]!['name']} ${e.value.round()}'].join(', ');

  Map<String, Object?> lockOf(_Order o, String? me) {
    final now = DateTime.now().toUtc();
    return {
      'isLocked': o.holder != null, 'isLockedByMe': o.holder != null && o.holder == me, 'lockVersion': 1,
      'lockedByDeviceId': o.holder,
      if (o.holder == 'quay2') ...{'lockedByDeviceName': 'Quầy 2', 'lockedByDisplayName': 'Thu ngân Lan'},
      if (o.holder != null) ...{
        'lockedAt': now.toIso8601String(), 'lockExpiresAt': now.add(const Duration(minutes: 2)).toIso8601String(),
      },
    };
  }

  Map<String, Object?> json(_Order o, String? me) => {
        'id': o.id, 'orderNo': 'HD-${o.id}', 'status': o.draft ? 'Draft' : 'Completed',
        'subTotal': total(o), 'total': total(o),
        'serviceResourceId': o.table, 'resourceSessionId': 's-${o.id}', 'serviceResourceName': 'Bàn ${o.table.substring(1)}',
        'serviceAreaName': 'Tầng 1',
        'lines': [
          for (final e in o.qty.entries)
            {
              'id': 'l-${o.id}-${e.key}', 'productId': e.key, 'productName': _menu[e.key]!['name'], 'productCode': e.key,
              'qty': e.value, 'unitPrice': _menu[e.key]!['basePrice'],
              'lineTotal': e.value * (_menu[e.key]!['basePrice']! as double),
            },
        ],
        ...lockOf(o, me),
      };

  double total(_Order o) => o.qty.entries.fold(0, (a, e) => a + e.value * (_menu[e.key]!['basePrice']! as double));

  static Map<String, double> _sum(Object? lines) {
    final out = <String, double>{};
    for (final l in (lines as List? ?? const []).whereType<Map>()) {
      out['${l['productId']}'] = (out['${l['productId']}'] ?? 0) + (l['qty'] as num).toDouble();
    }
    return out;
  }

  /// Món trên hóa đơn [o] sau khi gộp giỏ gửi lên.
  Map<String, double> merge(_Order o, Map body) {
    final c = _sum(body['lines']), s = o.qty;
    if (body['baseLines'] is! List) return c;
    final b = _sum(body['baseLines']), out = <String, double>{};
    for (final k in {...s.keys, ...c.keys, ...b.keys}) {
      final sq = s[k] ?? 0, cq = c[k] ?? 0, bq = b[k] ?? 0;
      final q = sq == bq || sq == cq ? cq : sq + cq - bq;
      if (q > 0) out[k] = q;
    }
    return out;
  }

  late final client = MockClient((rq) async {
    if (!online || drop?.call(rq) == true) throw const SocketException('mất mạng');
    final p = rq.url.path;
    http.Response json(Object? data, {int code = 200, String? error}) => http.Response(
        jsonEncode({'isSuccess': error == null, 'message': error, 'data': data}), code,
        headers: {'content-type': 'application/json; charset=utf-8', 'date': HttpDate.format(DateTime.now().toUtc())});
    final body = rq.body.isEmpty || !rq.body.startsWith('{') ? const {} : jsonDecode(rq.body) as Map;
    final me = body['deviceId']?.toString();

    if (rq.method == 'POST' && p.endsWith('/api/pos/resource-sessions/open')) {
      final t = '${body['resourceId']}';
      final now = at(t);
      if (now != null && now.qty.isNotEmpty) {
        return json(null, code: 400, error: 'Bàn/phòng đang được sử dụng');
      }
      final o = now ?? (orders['o$t'] = _Order('o$t', t));
      log.add('mở $t');
      o.holder = me;
      return json({'saleOrderId': o.id, 'sessionId': 's-${o.id}', 'orderNo': 'HD-${o.id}', 'guestCount': 1});
    }
    if (rq.method == 'POST' && p.contains('/api/pos/resource-sessions/') && p.endsWith('/close')) log.add('đóng phiên');
    if (rq.method == 'POST' && p.endsWith('/api/pos/sales')) {
      final paid = body['complete'] == true;
      final o = orders['tach${orders.length}'] = _Order('tach${orders.length}', '${body['serviceResourceId']}', _sum(body['lines']))
        ..split = body['splitOfTableBill'] == true
        ..draft = !paid;
      if (paid) _sell(o.qty);
      log.add('${paid ? 'thu' : 'tạo'} ${o.id}: ${items(o)}');
      return json(this.json(o, me));
    }
    final m = RegExp(r'/api/pos/sales/([^/]+)(/.*)?$').firstMatch(p);
    final o = orders[m?.group(1)];
    if (o != null) {
      final other = o.holder != null && o.holder != me;
      switch ('${rq.method} ${m!.group(2) ?? ''}') {
        case 'GET ':
          return json(this.json(o, me));
        case 'POST /unlock':
          if (other) return json(null, code: 409, error: 'Máy khác đang giữ');
          log.add('nhả ${o.id}');
          o.holder = null;
          return json(lockOf(o, me));
        case 'POST /lock' || 'POST /lock/heartbeat':
          if (!o.draft) return json(null, code: 400, error: 'Chỉ sửa được đơn tạm');
          if (other) return json(this.json(o, me), code: 409, error: 'Đơn đang được mở bởi Thu ngân Lan');
          if (p.endsWith('/lock')) log.add('khóa ${o.id}');
          o.holder = me;
          return json({...lockOf(o, me), 'orderId': o.id, if (body['withOrder'] == true) 'order': this.json(o, me)});
        case 'PUT ':
          if (!o.draft) return json(null, code: 400, error: 'Chỉ sửa được đơn tạm');
          if (other) return json(this.json(o, me), code: 409, error: 'Đơn đang được mở bởi Thu ngân Lan');
          await Future<void>.delayed(saveDelay);
          if (saveError != null) return json(null, code: saveError!, error: 'Máy chủ đang lỗi');
          final next = merge(o, body);
          // Đơn đã thu lúc mất mạng thì luôn nhận, kho âm cũng nhận.
          if (body['complete'] != true) {
            if (short(o, next) case final why?) {
              log.add('từ chối ${o.id}');
              return json(null, code: 400, error: why);
            }
          }
          o.qty
            ..clear()
            ..addAll(next);
          o.holder = me;
          if (body['complete'] == true) {
            _sell(_sum(body['lines']));
            // Hóa đơn thu lúc mất mạng: món trên bàn mà hóa đơn không có là «máy khác gọi thêm» → tách ra, chưa thu.
            o.draft = false;
            final paid = _Order(o.id, o.table, _sum(body['lines']));
            log.add('thu ${o.id}: ${items(paid)}${items(o) == items(paid) ? '' : ' (còn món chưa thu)'}');
          } else {
            log.add('lưu ${o.id}: ${items(o)}');
          }
          await onSaved?.call();
          if (loseReply) {
            online = false;
            throw const SocketException('đứt giữa chừng');
          }
          return json(this.json(o, me));
      }
    }
    if (p.endsWith('/api/pos/offline/install')) {
      return json({'offlineEnabled': true, 'maxHours': 8, 'blocks': [{'fromSeq': 1, 'toSeq': 50}]});
    }
    if (p.endsWith('/api/pos/sell-settings')) {
      return json({'id': 'ss1', 'sellProfile': 'restaurant', 'enableResources': true, 'showFloorPlan': true, 'allowNegativeStock': false});
    }
    if (p.endsWith('/api/pos/service-areas')) {
      return json([{'id': 'a1', 'name': 'Tầng 1', 'code': 'T1', 'sortOrder': 1, 'isActive': true}]);
    }
    if (p.endsWith('/api/pos/service-resources')) {
      return json([
        for (final t in ['t1', 't2']) _tile(t, at(t)),
      ]);
    }
    if (p.endsWith('/api/pos/catalog/categories')) return json([{'id': 'c0', 'name': 'Đồ uống', 'productCount': 2}]);
    if (p.endsWith('/api/pos/products') || p.endsWith('/api/pos/sales/products')) {
      if (catalogDown) return json(null, code: 503, error: 'Máy chủ đang bận');
      final ids = rq.url.queryParameters['ids']?.split(',');
      if (ids != null || rq.url.queryParameters.containsKey('updatedSince')) asked.add(ids?.join(',') ?? 'đổi');
      final items = [for (final p in menu) if (ids == null || ids.contains(p['id'])) p];
      final n = shopSize ?? items.length;
      final now = DateTime.now().toUtc().toIso8601String();
      return json({'items': items, 'total': n, 'totalCount': n, 'page': 1, 'totalPages': 1, 'serverTime': now});
    }
    return json(const []);
  });

  Map<String, Object?> _tile(String t, _Order? o) => {
        'id': t, 'name': 'Bàn ${t.substring(1)}', 'code': 'B${t.substring(1)}', 'areaId': 'a1', 'areaName': 'Tầng 1',
        'sortOrder': int.parse(t.substring(1)), 'capacity': 4, 'isActive': true, 'resourceKind': 'Table',
        'occupancyStatus': o == null ? 'Free' : 'Occupied', 'lineCount': o?.qty.length ?? 0, 'subtotal': o == null ? 0 : total(o),
        if (o != null) ...{
          'openOrderId': o.id, 'openSessionId': 's-${o.id}', 'orderNo': 'HD-${o.id}', 'hasOpenSession': true,
          'sessionStartedAt': DateTime.now().toUtc().subtract(const Duration(minutes: 20)).toIso8601String(),
          ...lockOf(o, null), 'tableSessionOpen': o.holder != null, 'hasParkedBill': o.holder == null,
        },
      };
}

class _Auth extends AuthProvider {
  _Auth(this.storeId);
  final String storeId;
  @override
  User? get user => User(
      id: 'u1', employeeId: 'e1', email: 'admin@caphemoc.vn', fullName: 'Nguyễn Văn An', role: 'Admin', storeId: storeId,
      allowedModules: const ['PosSell', 'PosProducts', 'PosBooking', 'PosCustomers', 'PosSaleOrders']);
}

/// Đóng kho offline cuối mỗi test. Kho sống qua các test, các lần ghi nối đuôi nhau: lần ghi cuối mà theo đồng hồ giả của
/// test này thì test sau chờ mãi → ghi thêm một lần theo đồng hồ thật, đăng xuất ngay để không lượt ghi nào chen vào sau
/// nó, rồi đợi nó XONG (chờ theo giờ cố định thì máy nặng, ghi tệp chậm là treo ngẫu nhiên).
Future<void> _closeStore(WidgetTester t) async {
  final off = PosOfflineService.instance;
  var done = false;
  await t.runAsync(() async {
    unawaited(off.saveCart('-', const {}).whenComplete(() => done = true));
    unawaited(off.onLogout());
  });
  for (var i = 0; i < 400 && !done; i++) {
    await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 25)));
    await t.pump(const Duration(milliseconds: 120));
  }
  expect(done, isTrue, reason: 'lần ghi cuối của kho offline chưa xong');
}

Future<void> _settle(WidgetTester t, [int n = 14]) async {
  for (var i = 0; i < n; i++) {
    await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 25)));
    await t.pump(const Duration(milliseconds: 120));
  }
}

void main() {
  final off = PosOfflineService.instance;
  final mon = PosNetworkMonitor.instance;
  late _Server srv;
  late Directory dir;
  late String store;
  var shops = 0;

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
    srv = _Server();
    store = '${(++shops).toString().padLeft(8, '6')}-b73e-4509-b7c8-000000000200';
    dir = await Directory.systemTemp.createTemp('pos_leave_table');
    final m = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    m.setMockMethodCallHandler(const MethodChannel('plugins.flutter.io/path_provider'), (_) async => dir.path);
    m.setMockStreamHandler(const EventChannel('com.sboxhrm/sunmi_scanner'), MockStreamHandler.inline(onListen: (_, __) {}));
    SharedPreferences.setMockInitialValues({});
    mon.debugMarkOk();
    NotificationOverlayManager().clear();
    PosSellSettingsHelper.lastProfile = PosSellProfile.restaurant;
  });

  /// Gọi kho offline trong test giao diện: theo đồng hồ giả như app, vừa chờ vừa cho đồng hồ thật chạy (đọc ghi tệp).
  /// Ổ đĩa bận có lúc đứng cả chục giây nên giới hạn để rộng; [tick] là bước của đồng hồ giả sau mỗi 25 ms thật.
  Future<void> act(WidgetTester t, Future<void> Function() fn, {int tick = 120}) async {
    var done = false;
    unawaited(fn().whenComplete(() => done = true));
    for (var i = 0; i < 1200 && !done; i++) {
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 25)));
      await t.pump(Duration(milliseconds: tick));
    }
    expect(done, isTrue, reason: 'kho offline không trả lời');
  }

  void network(bool on) {
    srv.online = on;
    on ? mon.debugMarkOk() : mon.debugMarkFail(force: true);
  }

  /// Tắt app rồi mở lại (đăng nhập lại cửa hàng đó): chỉ còn những gì đã ghi xuống máy.
  late Future<void> Function() restart;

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

  /// Màn bán (mặc định trên điện thoại Sunmi V2s), đang ở sơ đồ bàn, máy đã dùng qua nên có sẵn danh mục.
  Future<void> phone(WidgetTester t, Future<void> Function() body, {Size size = const Size(360, 760)}) async {
    t.view.physicalSize = size;
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await t.runAsync(() => _catalog(store, [for (final p in srv.menu) PosProduct.fromJson(p)]));
    await http.runWithClient(() async {
      await t.runAsync(() async {
        await off.init(store);
        await off.syncAll();
      });
      Future<void> show() => t.pumpWidget(MultiProvider(
        providers: [
          ChangeNotifierProvider<AuthProvider>(create: (_) => _Auth(store)),
          ChangeNotifierProvider(create: (_) => PermissionProvider()..loadPermissions(role: 'Admin')),
        ],
        child: RepaintBoundary(
          key: key,
          child: MaterialApp(
            debugShowCheckedModeBanner: false,
            theme: SboxTheme.light(),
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
      restart = () async {
        await t.pumpWidget(const SizedBox());
        await act(t, off.onLogout);
        // Kho chờ lượt ghi cũ tối đa 3 giây: đồng hồ giả chạy nhanh hơn thật thì hết giờ sớm, nạp phải bản cũ.
        await act(t, () => off.init(store), tick: 20);
        await show();
        await _settle(t);
      };
      await show();
      await _settle(t);
      srv.log.clear();
      try {
        await body();
      } finally {
        await t.pumpWidget(const SizedBox());
        await t.runAsync(PosSellCatalogCache.instance.invalidateLast); // bỏ hẹn giờ ghi danh mục xuống máy
        // Đồng bộ xong, ngắt mạng cho thôi tự gửi rồi mới đóng kho.
        await act(t, off.syncAll);
        network(false);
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

  /// Chờ tới khi [ok] rồi chạy thêm một chút: máy bận thì ghi tệp lâu, chờ một số nhịp cố định là lúc đạt lúc không.
  Future<void> until(WidgetTester t, bool Function() ok, [int extra = 6]) async {
    for (var i = 0; i < 1200 && !ok(); i++) {
      await _settle(t, 1);
    }
    await _settle(t, extra);
  }

  /// Số giỏ đang giữ trong bộ nhớ, kể cả giỏ đang mở trên màn bán. [PosOfflineService.pendingCarts] thì ghi xong tệp mới đổi:
  /// ổ đĩa bận là còn số cũ.
  int kept() {
    final live = off.isLiveCart;
    off.isLiveCart = null;
    try {
      return ['t1', 't2'].where(off.hasUnsentCart).length;
    } finally {
      off.isLiveCart = live;
    }
  }

  bool written() => off.pendingCarts.value == kept();
  bool sent() => off.pendingCarts.value == 0 && kept() == 0;

  Finder see(String text) => find.textContaining(text).hitTestable();
  final back = find.byKey(const ValueKey('pos-mobile-back-to-floor')).hitTestable();

  Future<void> open(WidgetTester t, String table, [int wait = 20]) async {
    await t.tap(find.text(table).hitTestable().first);
    await _settle(t, wait);
  }

  Future<void> add(WidgetTester t, String dish, [int times = 1]) async {
    await t.tap(find.text('Chọn món').hitTestable().first);
    await _settle(t, 8);
    for (var i = 0; i < times; i++) {
      await t.tap(find.text(dish).hitTestable().first);
      await _settle(t, 4);
    }
    await t.tap(find.text('Thêm vào bàn').hitTestable().first);
    await _settle(t, 8);
  }

  /// «Thoát bàn». Không được hỏi gì, về thẳng sơ đồ.
  Future<void> leave(WidgetTester t) async {
    await t.tap(back);
    await _settle(t, 6);
    await until(t, written, 0);
    expect(find.byType(AlertDialog), findsNothing, reason: 'rời bàn lúc mất mạng không phải hỏi: món giữ trên máy');
    expect(back, findsNothing, reason: 'phải về tới sơ đồ');
  }

  /// Chữ nằm trên ô bàn [table] ở sơ đồ.
  Finder tile(String table, String text) => find
      .descendant(of: find.ancestor(of: find.text(table), matching: find.byType(InkWell)).first, matching: find.textContaining(text))
      .hitTestable();

  List<String> told() => [for (final n in NotificationOverlayManager().notifications) n.title];

  testWidgets('Rời bàn có hóa đơn lúc mất mạng rồi mở bàn trống: món bàn nào ở bàn đó, có mạng gửi đúng một lần', (t) async {
    await phone(t, () async {
      await open(t, 'Bàn 1');
      expect(see('Cà phê đen'), findsWidgets);
      network(false);
      await add(t, 'Trà đào');
      await leave(t);
      await shot(t, 'roiban-1-so-do');

      await open(t, 'Bàn 2');
      await shot(t, 'roiban-2-ban-trong');
      expect([see('Cà phê đen'), see('Trà đào')], everyElement(findsNothing), reason: 'bàn trống không được có món của bàn 1');
      await add(t, 'Trà đào');
      await leave(t);

      await open(t, 'Bàn 1');
      await shot(t, 'roiban-3-vao-lai');
      expect([see('Cà phê đen'), see('Trà đào')], everyElement(findsWidgets), reason: 'vào lại còn đủ món vừa gọi');
      await add(t, 'Trà đào');
      await leave(t);

      srv.log.clear();
      network(true);
      await until(t, sent);
      expect((srv.items(srv.at('t1')), srv.items(srv.at('t2'))), ('Cà phê đen 2, Trà đào 2', 'Trà đào 1'));
      expect(srv.log.where((e) => e.startsWith('lưu') || e.startsWith('tạo')), hasLength(2), reason: srv.log.join(' · '));
      expect((srv.at('t1')!.holder, srv.at('t2')!.holder), (null, null), reason: 'đã rời thì máy khác vào sửa được ngay');
      expect((off.pendingCarts.value, off.offlineTable('t2')), (0, null));
    });
  });

  testWidgets('Sơ đồ lúc mất mạng: bàn vừa mở hiện đang có khách, tiền bàn tính cả món gọi thêm', (t) async {
    await phone(t, () async {
      // Sơ đồ tải lần cuối lúc bàn 2 còn trống: mở bàn, gọi món xong thì đứt mạng.
      await open(t, 'Bàn 2');
      await add(t, 'Trà đào');
      await until(t, () => srv.at('t2')?.qty['p2'] == 1);
      network(false);
      await add(t, 'Trà đào');
      await leave(t);
      await shot(t, 'sodo-1-ban-vua-mo');
      expect(tile('Bàn 2', 'Trống'), findsNothing, reason: 'bàn đang có khách mà ghi «Trống» thì khách mới bị xếp vào');
      expect(tile('Bàn 2', '60.000'), findsOneWidget);
      expect(tile('Bàn 1', '50.000'), findsOneWidget, reason: 'bàn máy này không giữ thì để theo lần tải cuối');

      // Bấm lại vào thẳng hóa đơn, không mở bàn mới.
      await open(t, 'Bàn 2');
      expect(back, findsOneWidget);
      expect(see('Trà đào'), findsWidgets);
      await add(t, 'Cà phê đen');
      await leave(t);
      expect(tile('Bàn 2', '85.000'), findsOneWidget);

      srv.log.clear();
      network(true);
      await until(t, sent);
      expect(srv.items(srv.at('t2')), 'Trà đào 2, Cà phê đen 1');
      expect(srv.log.where((e) => e.startsWith('mở')), isEmpty);
    });
  });

  testWidgets('Rời bàn lúc mất mạng mà không gọi thêm gì: không ghi gì, có mạng thì nhả bàn', (t) async {
    await phone(t, () async {
      await open(t, 'Bàn 1');
      network(false);
      await leave(t);
      await open(t, 'Bàn 2');
      expect(see('Cà phê đen'), findsNothing);
      await leave(t);
      expect(off.offlineTable('t2'), isNull, reason: 'bàn trống, chưa gọi gì: trả về trống');

      expect(srv.at('t1')!.holder, isNotNull);
      srv.log.clear();
      network(true);
      await until(t, () => srv.log.isNotEmpty);
      expect(srv.log, ['nhả o1']);
      expect(srv.at('t2'), isNull);
    });
  });

  testWidgets('Bấm bàn ngay lúc vừa có mạng: gửi món xong mới mở, hóa đơn mở ra đã đủ món', (t) async {
    await phone(t, () async {
      await open(t, 'Bàn 1');
      network(false);
      await add(t, 'Trà đào');
      await leave(t);

      srv.log.clear();
      srv.saveDelay = const Duration(milliseconds: 1500);
      network(true);
      await t.pump();
      await open(t, 'Bàn 1', 10);
      expect(srv.log, isEmpty, reason: 'chưa gửi xong thì chưa mở');
      expect(told(), contains('Đang gửi món gọi lúc mất mạng'));
      await until(t, () => back.evaluate().isNotEmpty);
      expect(srv.log.take(3), ['lưu o1: Cà phê đen 2, Trà đào 1', 'nhả o1', 'khóa o1']);
      expect(srv.at('t1')!.holder, isNotNull, reason: 'lệnh nhả không được tới sau, làm mất quyền vừa lấy');
      expect([see('Cà phê đen'), see('Trà đào')], everyElement(findsWidgets));
      expect(back, findsOneWidget);
    });
  });

  testWidgets('Máy chủ nhận mà không trả lời: bấm bàn thì 20 giây sau báo chưa mở được, không bắt chờ mãi', (t) async {
    await phone(t, () async {
      await open(t, 'Bàn 1');
      network(false);
      await add(t, 'Trà đào');
      await leave(t);

      srv.saveDelay = const Duration(minutes: 2);
      network(true);
      await t.pump();
      await open(t, 'Bàn 1', 10);
      expect(told(), contains('Đang gửi món gọi lúc mất mạng'));
      await t.pump(const Duration(seconds: 20));
      await _settle(t, 4);
      expect(told(), contains('Chưa mở được Bàn 1'));
      expect(back, findsNothing);

      srv.saveDelay = Duration.zero;
      await t.pump(const Duration(minutes: 2));
      await until(t, sent);
      await open(t, 'Bàn 1');
      expect([see('Cà phê đen'), see('Trà đào')], everyElement(findsWidgets));
      expect(srv.items(srv.at('t1')), 'Cà phê đen 2, Trà đào 1', reason: srv.log.join(' · '));
    });
  });

  for (final left in [true, false]) {
    testWidgets(
        'Máy khác đã thu tiền bàn trước khi món gọi lúc mất mạng lên tới (${left ? 'đã rời bàn' : 'còn đứng ở bàn'}): '
        'báo món chưa thu, phải bấm mới tắt', (t) async {
      await phone(t, () async {
        await open(t, 'Bàn 1');
        network(false);
        await add(t, 'Trà đào');
        if (left) await leave(t);
        srv.at('t1')!.draft = false;
        network(true);
        final box = find.byType(AlertDialog);
        await until(t, () => box.evaluate().isNotEmpty);
        await shot(t, 'roiban-4-chua-thu-$left');
        expect(box, findsOneWidget);
        expect(find.descendant(of: box, matching: find.textContaining('Trà đào ×1')), findsOneWidget);
        expect(find.descendant(of: box, matching: find.textContaining('Cà phê đen')), findsNothing, reason: 'cà phê đã thu rồi');
        await t.tap(find.text('Đã hiểu'));
        await _settle(t, 6);
        await act(t, off.syncAll);
        await until(t, written, 0);
        expect((box.evaluate().length, off.pendingCarts.value), (0, 0));
      });
    });
  }

  testWidgets('Có mạng lại mà máy khác đang mở bàn: không hỏi, báo giỏ chưa lưu, máy kia thoát thì gộp vào', (t) async {
    await phone(t, () async {
      await open(t, 'Bàn 1');
      network(false);
      await add(t, 'Trà đào');
      await leave(t);
      srv.at('t1')!
        ..holder = 'quay2'
        ..qty['p2'] = 3;
      network(true);
      await until(t, () => see('Giỏ chưa lưu: ').evaluate().isNotEmpty);
      await shot(t, 'roiban-5-may-khac-giu');
      expect(see('Giỏ chưa lưu: '), findsOneWidget);
      expect(see('Quầy 2'), findsWidgets);
      expect(srv.items(srv.at('t1')), 'Cà phê đen 2, Trà đào 3');

      srv.at('t1')!.holder = null;
      await act(t, off.syncAll);
      expect(srv.items(srv.at('t1')), 'Cà phê đen 2, Trà đào 4', reason: 'món của hai máy cùng giữ');
      await until(t, written, 0);
      expect((off.pendingCarts.value, srv.at('t1')!.holder), (0, null));
    });
  });

  testWidgets('Máy chủ lỗi, chọn «Bỏ món chưa lưu»: bỏ thật, sau này không tự gửi lên', (t) async {
    await phone(t, () async {
      await open(t, 'Bàn 1');
      srv.saveError = 500;
      await add(t, 'Trà đào');
      await t.tap(back);
      await until(t, () => find.text('Món chưa lưu lên máy chủ').evaluate().isNotEmpty);
      expect(find.text('Món chưa lưu lên máy chủ'), findsOneWidget);
      await t.tap(find.textContaining('Bỏ món').hitTestable().first);
      await _settle(t, 10);
      expect(back, findsNothing);

      srv.saveError = null;
      srv.log.clear();
      await act(t, off.syncAll);
      await _settle(t, 30);
      await until(t, written, 0);
      expect((srv.items(srv.at('t1')), off.pendingCarts.value), ('Cà phê đen 2', 0), reason: srv.log.join(' · '));
      await open(t, 'Bàn 1');
      expect(see('Cà phê đen'), findsWidgets);
      expect(see('Trà đào'), findsNothing);
    });
  });

  testWidgets('Mạng đứt đúng lúc lưu món mà máy chủ đã nhận: gọi thêm đúng món đó không bị cộng hai lần', (t) async {
    await phone(t, () async {
      await open(t, 'Bàn 1');
      srv.loseReply = true;
      await add(t, 'Trà đào');
      await _settle(t, 10);
      expect(srv.items(srv.at('t1')), 'Cà phê đen 2, Trà đào 1', reason: 'máy chủ đã nhận, máy bán không biết');
      network(false);
      await add(t, 'Trà đào');
      await leave(t);
      srv.loseReply = false;
      network(true);
      await until(t, sent);
      expect(srv.items(srv.at('t1')), 'Cà phê đen 2, Trà đào 2', reason: srv.log.join(' · '));
      expect((off.pendingCarts.value, srv.at('t1')!.holder), (0, null));
    });
  });

  /// Mạng lóe lên rồi mất tiếp: [drop] là những lệnh không tới được máy chủ trong lúc đó.
  Future<void> flicker(WidgetTester t, bool Function(http.Request rq) drop, {bool Function()? wait}) async {
    srv.drop = drop;
    network(true);
    wait == null ? await _settle(t, 12) : await until(t, wait);
    network(false);
    srv.drop = null;
    await _settle(t, 4);
    await until(t, written, 0);
  }

  testWidgets('Mạng chập chờn: có lại chốc lát rồi mất tiếp thì bàn đã rời vẫn vào lại được, đủ món, gửi đúng một lần', (t) async {
    await phone(t, () async {
      await open(t, 'Bàn 1');
      network(false);
      await add(t, 'Trà đào');
      await leave(t);
      await open(t, 'Bàn 2');
      await add(t, 'Trà đào');
      await leave(t);

      for (var lan = 0; lan < 2; lan++) {
        await flicker(t, (rq) => rq.method == 'PUT');
        expect(off.pendingCarts.value, 2, reason: 'lệnh lưu món không tới nơi thì món vẫn giữ trên máy');
        await open(t, 'Bàn 1');
        expect([see('Cà phê đen'), see('Trà đào')], everyElement(findsWidgets), reason: '${told()}');
        await add(t, 'Trà đào');
        await leave(t);
        await open(t, 'Bàn 2');
        expect(see('Trà đào'), findsWidgets, reason: '${told()}');
        expect(see('Cà phê đen'), findsNothing);
        await add(t, 'Trà đào');
        await leave(t);
      }

      srv.log.clear();
      network(true);
      await until(t, sent);
      expect((srv.items(srv.at('t1')), srv.items(srv.at('t2'))), ('Cà phê đen 2, Trà đào 3', 'Trà đào 3'), reason: srv.log.join(' · '));
      expect(srv.orders, hasLength(2), reason: 'không thành hóa đơn tách');
      expect((srv.at('t1')!.holder, srv.at('t2')!.holder, off.offlineTable('t2')), (null, null, null));
    });
  });

  testWidgets('Mạng chập chờn: món đã gửi xong rồi mới mất tiếp thì không mở lại bằng bản cũ, bàn có khách không hiện trống', (t) async {
    await phone(t, () async {
      await open(t, 'Bàn 1');
      network(false);
      await add(t, 'Trà đào');
      await leave(t);
      await open(t, 'Bàn 2');
      await add(t, 'Trà đào');
      await leave(t);

      await flicker(t, (rq) => rq.url.path.endsWith('/service-resources'), wait: sent);
      expect((off.pendingCarts.value, srv.items(srv.at('t1')), srv.items(srv.at('t2'))), (0, 'Cà phê đen 2, Trà đào 1', 'Trà đào 1'));
      expect(find.text('Trống').hitTestable(), findsNothing, reason: 'khách bàn 2 còn ngồi đó, hóa đơn đã nằm trên máy chủ');
      for (final table in ['Bàn 1', 'Bàn 2']) {
        NotificationOverlayManager().clear();
        await open(t, table);
        expect(told(), ['Mất mạng — chưa mở được bàn này']);
        expect(back, findsNothing);
      }

      network(true);
      await _settle(t, 12);
      await open(t, 'Bàn 2');
      expect(see('Trà đào'), findsWidgets);
      expect(srv.orders, hasLength(2));
    });
  });

  testWidgets('Mạng chập chờn, bàn đã rời không gọi thêm: chưa nhả được bàn thì vào lại được, nhả rồi thì phải chờ có mạng', (t) async {
    await phone(t, () async {
      await open(t, 'Bàn 1');
      network(false);
      await leave(t);
      await flicker(t, (rq) => rq.url.path.endsWith('/unlock'));
      expect(srv.at('t1')!.holder, isNotNull);
      await open(t, 'Bàn 1');
      expect(see('Cà phê đen'), findsWidgets, reason: '${told()}');
      await add(t, 'Trà đào');
      await leave(t);
      network(true);
      await until(t, sent);
      expect((srv.items(srv.at('t1')), srv.at('t1')!.holder), ('Cà phê đen 2, Trà đào 1', null));

      await open(t, 'Bàn 1');
      network(false);
      await leave(t);
      await flicker(t, (rq) => false, wait: () => srv.at('t1')!.holder == null);
      expect(srv.at('t1')!.holder, isNull);
      NotificationOverlayManager().clear();
      await open(t, 'Bàn 1');
      expect(told(), ['Mất mạng — chưa mở được bàn này'], reason: 'đã nhả thì máy khác sửa được: bản cất có thể đã cũ');
    });
  });

  testWidgets('Mạng mất tiếp giữa lúc đang gửi món: chưa biết tới nơi hay chưa thì chưa cho sửa', (t) async {
    await phone(t, () async {
      await open(t, 'Bàn 1');
      network(false);
      await add(t, 'Trà đào');
      await leave(t);
      srv.saveDelay = const Duration(seconds: 40);
      network(true);
      await _settle(t, 6);
      mon.debugMarkFail(force: true);
      NotificationOverlayManager().clear();
      await open(t, 'Bàn 1');
      expect(told(), contains('Chưa mở được Bàn 1'));
      expect(back, findsNothing);

      srv.saveDelay = Duration.zero;
      await t.pump(const Duration(seconds: 40));
      await until(t, sent);
      network(true);
      await _settle(t, 8);
      await open(t, 'Bàn 1');
      expect([see('Cà phê đen'), see('Trà đào')], everyElement(findsWidgets));
      expect(srv.items(srv.at('t1')), 'Cà phê đen 2, Trà đào 1', reason: srv.log.join(' · '));
    });
  });

  testWidgets('Máy ngang, mạng chập chờn: kho vừa nhập thêm thì bàn đã rời cũng nhận tồn mới, bấm «+» trong giỏ được', (t) async {
    srv.stock['p1'] = 2; // hóa đơn bàn 1 đang có đúng 2 ly
    await phone(t, size: const Size(1280, 800), () async {
      Future<void> tap(Finder what, [int wait = 8]) async {
        await t.tap(what.hitTestable());
        await _settle(t, wait);
      }

      final plusCoffee = find.byIcon(Icons.add_rounded).last; // món gọi sau nằm trên cùng
      await open(t, 'Bàn 1');
      network(false);
      await tap(find.text('Trà đào').first);
      await tap(plusCoffee, 4);
      expect(told(), contains('Không đủ tồn'));
      await tap(find.text('Sơ đồ bàn'));
      await open(t, 'Bàn 2');

      // Mạng lóe lên: lưới món hỏi được tồn mới, lệnh lưu món thì không tới nơi.
      srv
        ..stock['p1'] = 5
        ..drop = (rq) => rq.method != 'GET';
      network(true);
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await _settle(t, 24);
      network(false);
      srv.drop = null;
      await _settle(t, 4);
      NotificationOverlayManager().clear();

      await tap(find.text('Sơ đồ bàn'));
      await open(t, 'Bàn 1');
      expect(find.text('Tồn 5'), findsOneWidget);
      await tap(plusCoffee, 4);
      await shot(t, 'roiban-ngang-ton-moi');
      expect(told(), isNot(contains('Không đủ tồn')));
      await tap(find.text('Sơ đồ bàn'));
      network(true);
      await until(t, sent);
      expect(srv.items(srv.at('t1')), 'Cà phê đen 3, Trà đào 1', reason: srv.log.join(' · '));
    });
  });

  testWidgets('Mạng rớt đúng lúc bấm bàn có khách: không đóng phiên của bàn', (t) async {
    // App bị tắt ngang lúc đang mở bàn: máy chủ vẫn tính máy này giữ bàn.
    srv.at('t1')!.holder = (await t.runAsync(PosDeviceIdentity.get))!.id;
    await phone(t, () async {
      // Lệnh tải hóa đơn hỏng vì mạng, còn lệnh đóng phiên thì lại tới nơi.
      srv.drop = (rq) => rq.url.path.contains('/api/pos/sales/o1');
      await open(t, 'Bàn 1', 30);
      expect(srv.log, isEmpty, reason: srv.log.join(' · '));
      expect(back, findsNothing);
      expect(told(), contains('Mất mạng — chưa mở được bàn này'));
      srv.drop = null;
      network(true);
      await _settle(t, 6);
      await open(t, 'Bàn 1');
      expect(see('Cà phê đen'), findsWidgets);
      expect(srv.log, ['khóa o1']);
    });
  });

  /// Trà đào còn 3 phần trên máy này, quầy khác bán mất 2 trong lúc mất mạng: gọi thêm 3 là máy chủ từ chối.
  Future<void> soldElsewhere(WidgetTester t, {String table = 'Bàn 1', bool stay = false}) async {
    await open(t, table);
    network(false);
    for (var i = 0; i < 3; i++) {
      await add(t, 'Trà đào');
    }
    if (!stay) await leave(t);
    srv.stock['p2'] = 1;
    srv.log.clear();
    network(true);
  }

  final minusTea = find.byIcon(Icons.remove).hitTestable();
  final box = find.byType(AlertDialog);
  const short3 = 'Không đủ tồn kho: Trà đào (cần thêm 3, còn khả dụng 1)';

  testWidgets('Món gọi lúc mất mạng mà hết hàng: báo rõ bàn nào, món gì; mở bàn thì món nằm sẵn trong giỏ, sửa xong là vào hóa đơn', (t) async {
    srv
      ..strict = true
      ..stock['p2'] = 3;
    await phone(t, () async {
      await soldElsewhere(t);
      await until(t, () => box.evaluate().isNotEmpty);
      await shot(t, 'tuchoi-1-hop-thoai');
      for (final text in ['Tầng 1 · Bàn 1: món chưa vào hóa đơn', short3, 'Trà đào ×3']) {
        expect(find.descendant(of: box, matching: find.textContaining(text)), findsOneWidget);
      }
      expect(find.descendant(of: box, matching: find.textContaining('Cà phê')), findsNothing, reason: 'cà phê đã nằm trên hóa đơn');
      await t.tap(find.text('Đã hiểu'));
      await _settle(t, 6);
      expect(see('Tầng 1 · Bàn 1 có món chưa vào hóa đơn: $short3'), findsOneWidget);
      await shot(t, 'tuchoi-2-dai-bao');

      // Quầy kia bán nốt: số còn lại đổi nhưng vẫn là một chuyện, không hỏi lại; hóa đơn chỉ nhả một lần.
      srv.stock['p2'] = 0;
      await act(t, off.syncAll);
      await _settle(t, 4);
      expect((box.evaluate().length, srv.log.where((e) => e == 'nhả o1').length), (0, 1), reason: srv.log.join(' · '));
      expect(see('còn khả dụng 0'), findsOneWidget);
      srv.stock['p2'] = 1;

      await open(t, 'Bàn 1', 0);
      await until(t, () => told().contains('Món chưa vào hóa đơn'));
      await shot(t, 'tuchoi-3-mon-ve-gio');
      expect([see('Cà phê đen'), see('Trà đào')], everyElement(findsWidgets));
      expect((srv.items(srv.at('t1')), srv.at('t1')!.holder != null), ('Cà phê đen 2', true));

      await t.tap(minusTea.first);
      await _settle(t, 2);
      await t.tap(minusTea.first);
      await until(t, sent);
      expect((srv.items(srv.at('t1')), off.refusedCarts.value.length), ('Cà phê đen 2, Trà đào 1', 0), reason: srv.log.join(' · '));
      expect(see('chưa vào hóa đơn'), findsNothing);
      await leave(t);
      await until(t, () => srv.at('t1')!.holder == null);
      expect((srv.items(srv.at('t1')), srv.orders.length), ('Cà phê đen 2, Trà đào 1', 1));
    });
  });

  testWidgets('Nhiều bàn cùng có món bị từ chối khi có mạng lại: dồn vào một hộp, chạm ra ngoài không tắt, bấm một lần là xong', (t) async {
    srv
      ..strict = true
      ..stock['p2'] = 3;
    await phone(t, () async {
      await open(t, 'Bàn 1');
      network(false);
      await add(t, 'Trà đào');
      await leave(t);
      await open(t, 'Bàn 2');
      await add(t, 'Trà đào');
      await leave(t);
      srv.stock['p2'] = 0;
      network(true);
      await until(t, () => off.refusedCarts.value.length == 2);
      await shot(t, 'tuchoi-5-hai-ban');
      expect(box, findsOneWidget, reason: srv.log.join(' · '));
      for (final text in ['Món chưa vào hóa đơn (2)', 'Tầng 1 · Bàn 1: món chưa vào hóa đơn', 'Tầng 1 · Bàn 2: món chưa vào hóa đơn']) {
        expect(find.descendant(of: box, matching: find.text(text)), findsOneWidget);
      }
      await t.tapAt(const Offset(4, 4));
      await _settle(t, 4);
      expect(box, findsOneWidget, reason: 'đang bấm món mà hộp bật lên thì cú chạm kế tiếp không được làm mất lời nhắc');
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 750)));
      await t.tap(find.text('Đã hiểu'));
      await _settle(t, 6);
      expect((box.evaluate().length, off.refusedCartList.length), (0, 2));
    });
  });

  testWidgets('Đứng ở bàn lúc có mạng lại mà món hết hàng: rời bàn không bị giữ lại, nhập thêm hàng thì món tự vào hóa đơn', (t) async {
    srv
      ..strict = true
      ..stock['p2'] = 3;
    await phone(t, () async {
      await soldElsewhere(t, stay: true);
      await until(t, () => off.refusedCarts.value.isNotEmpty);
      expect(see('có món chưa vào hóa đơn'), findsOneWidget);
      expect(box, findsNothing, reason: 'món vẫn trong giỏ đang mở, không cần hộp thoại');
      await leave(t);
      await until(t, () => srv.at('t1')!.holder == null);
      expect((srv.at('t1')!.holder, box.evaluate().length), (null, 0));
      expect(see('có món chưa vào hóa đơn'), findsOneWidget);

      // Vào rồi ra mà không sửa gì: món vẫn giữ trên máy.
      await open(t, 'Bàn 1', 30);
      expect(see('Trà đào'), findsWidgets);
      await leave(t);
      await until(t, () => srv.at('t1')!.holder == null);
      expect((off.refusedCartList.single.items, srv.items(srv.at('t1'))), ('Trà đào ×3', 'Cà phê đen 2'));

      srv.stock['p2'] = 10;
      await act(t, off.syncAll);
      await _settle(t, 6);
      expect((srv.items(srv.at('t1')), srv.at('t1')!.holder), ('Cà phê đen 2, Trà đào 3', null), reason: srv.log.join(' · '));
      expect(see('chưa vào hóa đơn'), findsNothing);
    });
  });

  testWidgets('Bàn mở lúc mất mạng mà món hết hàng, app tắt rồi mở lại: vào đúng hóa đơn máy chủ vừa cấp, đủ món để sửa', (t) async {
    srv
      ..strict = true
      ..stock['p2'] = 3;
    await phone(t, () async {
      await soldElsewhere(t, table: 'Bàn 2');
      await until(t, () => box.evaluate().isNotEmpty);
      await t.tap(find.text('Đã hiểu'));
      await _settle(t, 4);
      await restart();
      await until(t, () => see('có món chưa vào hóa đơn').evaluate().isNotEmpty);
      expect(see('có món chưa vào hóa đơn'), findsOneWidget);
      srv.log.clear();
      await open(t, 'Bàn 2', 40);
      expect(see('Trà đào'), findsWidgets, reason: '${told()} · ${srv.log.join(' · ')}');
      expect(off.offlineTable('t2'), isNull, reason: 'bàn đã có hóa đơn trên máy chủ');
      await t.tap(minusTea.first);
      await _settle(t, 2);
      await t.tap(minusTea.first);
      await until(t, sent);
      expect((srv.items(srv.at('t2')), srv.orders.length), ('Trà đào 1', 2), reason: srv.log.join(' · '));
    });
  });

  testWidgets('Khách không dùng món hết hàng nữa: bỏ ở màn «Bán offline», không tự gửi lên sau này', (t) async {
    srv
      ..strict = true
      ..stock['p2'] = 3;
    await phone(t, () async {
      await soldElsewhere(t);
      await until(t, () => box.evaluate().isNotEmpty);
      await t.tap(find.text('Đã hiểu'));
      await _settle(t, 4);
      await t.tap(see('có món chưa vào hóa đơn'));
      await _settle(t, 10);
      await shot(t, 'tuchoi-4-man-kiem-soat');
      expect(find.text('Món chưa vào hóa đơn (1)'), findsOneWidget);
      expect(find.text('Tầng 1 · Bàn 1: Trà đào ×3'), findsOneWidget);
      await t.tap(find.text('Bỏ'));
      await _settle(t, 4);
      await t.tap(find.text('Bỏ món'));
      await until(t, sent);
      expect(find.text('Món chưa vào hóa đơn (1)'), findsNothing);
      srv.stock['p2'] = 10;
      await act(t, off.syncAll);
      expect(srv.items(srv.at('t1')), 'Cà phê đen 2');
    });
  });

  /// Thu tiền mặt hóa đơn đang mở lúc mất mạng, về sơ đồ bàn.
  Future<void> payOffline(WidgetTester t, {bool wide = false}) async {
    final before = off.pendingSales.value;
    wide ? await t.sendKeyEvent(LogicalKeyboardKey.f9) : await t.tap(find.textContaining('Thanh toán').hitTestable().last);
    await _settle(t);
    if (wide) await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 800))); // màn vừa mở chưa nhận chạm
    await t.tap(find.textContaining(wide ? 'HOÀN TẤT' : 'Hoàn thành').hitTestable().last);
    await _settle(t);
    if (find.text('Vẫn thanh toán').evaluate().isNotEmpty) {
      await t.tap(find.text('Vẫn thanh toán')); // món chưa báo bếp
      await _settle(t);
    }
    await t.tap(find.widgetWithText(FilledButton, 'Thanh toán offline'));
    await until(t, () => off.pendingSales.value > before);
    await _settle(t);
  }

  /// Số còn bán của từng món trên màn «Chọn món» (điện thoại); mở ra xem rồi đóng lại.
  Future<List<String>> left(WidgetTester t, [String? name]) async {
    await t.tap(find.text('Chọn món').hitTestable().first);
    await _settle(t, 24); // lưới hỏi máy chủ sau 1,5 giây
    if (name != null) await shot(t, name);
    final out = [
      for (final e in find.textContaining(RegExp(r'^(Còn bán )?\d+ Cái$|^Hết hàng$')).hitTestable().evaluate())
        (e.widget as Text).data!.replaceAll(RegExp('Còn bán | Cái'), ''),
    ];
    await t.tap(find.byIcon(Icons.close).hitTestable().first);
    await _settle(t, 6);
    return out;
  }

  final plus = find.byIcon(Icons.add).hitTestable();

  testWidgets('Thu tiền lúc mất mạng: số còn bán trên máy trừ ngay, bàn khác không gọi quá được, gửi lên không bị từ chối', (t) async {
    srv
      ..strict = true
      ..stock['p2'] = 5;
    await phone(t, () async {
      network(false);
      await open(t, 'Bàn 2');
      await add(t, 'Trà đào', 4);
      await payOffline(t);
      await open(t, 'Bàn 2');
      expect(await left(t, 'ton-1-sau-khi-thu'), ['99', '1']);
      NotificationOverlayManager().clear();
      await add(t, 'Trà đào', 2);
      expect(told(), contains('Không đủ tồn'));
      NotificationOverlayManager().clear();
      await t.tap(plus.first);
      await _settle(t, 4);
      await shot(t, 'ton-2-khong-cong-them');
      expect(told(), contains('Không đủ tồn'));
      await leave(t);

      network(true);
      await until(t, () => sent() && off.pendingSales.value == 0);
      expect((srv.stock['p2'], srv.items(srv.at('t2')), off.refusedCarts.value.length), (1, 'Trà đào 1', 0), reason: srv.log.join(' · '));
      await open(t, 'Bàn 1');
      expect(await left(t), ['99', 'Hết hàng'], reason: 'phần cuối bàn 2 đang giữ');
    });
  });

  testWidgets('Bàn mở lúc mất mạng: ô bàn có đủ tiền món, tắt app mở lại vẫn đúng, thu tiền xong thì trống', (t) async {
    await phone(t, () async {
      network(false);
      await open(t, 'Bàn 2');
      await add(t, 'Trà đào', 2);
      await leave(t);
      expect(tile('Bàn 2', '60.000'), findsOneWidget);
      await restart();
      await until(t, () => tile('Bàn 2', '60.000').evaluate().isNotEmpty);
      await shot(t, 'sodo-2-mo-lai-app');
      expect(tile('Bàn 2', '60.000'), findsOneWidget);
      await open(t, 'Bàn 2');
      await payOffline(t);
      expect(tile('Bàn 2', 'Trống'), findsOneWidget);
    });
  });

  testWidgets('Bàn mở sau lần tải sơ đồ cuối, khách trả tiền lúc mất mạng: ô bàn về trống', (t) async {
    await phone(t, () async {
      await open(t, 'Bàn 2');
      await add(t, 'Trà đào');
      await until(t, () => srv.at('t2')?.qty['p2'] == 1);
      network(false);
      await leave(t);
      expect(tile('Bàn 2', '30.000'), findsOneWidget);
      await open(t, 'Bàn 2');
      await payOffline(t);
      expect(tile('Bàn 2', 'Trống'), findsOneWidget);
      network(true);
      await until(t, () => off.pendingSales.value == 0);
      expect(srv.log.last, 'thu ot2: Trà đào 1');
    });
  });

  testWidgets('Món gọi thêm ở bàn đã rời cũng trừ; thu hóa đơn máy chủ đã giữ chỗ thì không trừ hai lần', (t) async {
    srv
      ..strict = true
      ..stock['p1'] = 6; // bàn 1 đang giữ 2 ly
    await phone(t, () async {
      await open(t, 'Bàn 1');
      expect(await left(t), ['4', '99']);
      network(false);
      await add(t, 'Cà phê đen');
      await leave(t);
      await open(t, 'Bàn 2');
      expect(await left(t), ['3', '99']);
      await leave(t);

      await open(t, 'Bàn 1');
      await payOffline(t);
      await open(t, 'Bàn 2');
      expect(await left(t, 'ton-3-hoa-don-da-giu-cho'), ['3', '99'], reason: 'đã thu 3 ly trong 6');
      await leave(t);

      network(true);
      await until(t, () => off.pendingSales.value == 0);
      expect((srv.stock['p1'], off.localStock().isEmpty), (3, true), reason: srv.log.join(' · '));
      await open(t, 'Bàn 2');
      expect(await left(t), ['3', '99']);
    });
  });

  testWidgets('Máy ngang: thu tiền lúc mất mạng thì thẻ món trừ ngay, có mạng lại về đúng số máy chủ', (t) async {
    srv
      ..strict = true
      ..stock['p2'] = 5;
    Finder card(int n) => find.textContaining(RegExp('^(Còn bán|Tồn) $n\$')).hitTestable();
    await phone(t, size: const Size(1280, 800), () async {
      network(false);
      await open(t, 'Bàn 2');
      expect(card(5), findsOneWidget);
      for (var i = 0; i < 4; i++) {
        await t.tap(find.text('Trà đào').hitTestable().first);
        await _settle(t, 4);
      }
      await payOffline(t, wide: true);
      await open(t, 'Bàn 2');
      await shot(t, 'ton-ngang-1');
      expect(card(1), findsOneWidget);

      // Lưới món đang mở lúc đơn gửi xong: phần trừ trên máy hết, số máy chủ phải tới ngay sau đó.
      network(true);
      await until(t, () => off.pendingSales.value == 0);
      await _settle(t, 20);
      await shot(t, 'ton-ngang-2');
      expect((srv.stock['p2'], off.localStock().isEmpty), (1, true), reason: srv.log.join(' · '));
      expect(card(1), findsOneWidget);
    });
  });

  testWidgets('Mạng lóe lên vừa đủ gửi món rồi rớt tiếp: số còn bán trên điện thoại không nhảy cao lại', (t) async {
    srv
      ..strict = true
      ..stock['p2'] = 6;
    await phone(t, () async {
      await open(t, 'Bàn 1');
      network(false);
      await add(t, 'Trà đào');
      await leave(t);
      await open(t, 'Bàn 2');
      await add(t, 'Trà đào', 3);
      await payOffline(t);

      srv.catalogDown = true;
      network(true);
      await until(t, () => sent() && off.pendingSales.value == 0);
      network(false);
      expect((srv.stock['p2'], srv.items(srv.at('t1')), off.localStock().isEmpty), (3, 'Cà phê đen 2, Trà đào 1', true),
          reason: srv.log.join(' · '));
      await open(t, 'Bàn 2');
      expect(await left(t, 'ton-4-mang-loe'), ['99', '2'], reason: 'còn 3 trong kho, bàn 1 giữ 1');

      srv.catalogDown = false;
      network(true);
      await _settle(t, 20);
      expect(await left(t), ['99', '2']);
    });
  });

  testWidgets('Máy ngang, mạng lóe lên vừa đủ gửi đơn rồi rớt tiếp: thẻ món đang hiện không nhảy số cao lại', (t) async {
    srv
      ..strict = true
      ..stock['p2'] = 5;
    Finder card(int n) => find.textContaining(RegExp('^(Còn bán|Tồn) $n\$')).hitTestable();
    await phone(t, size: const Size(1280, 800), () async {
      network(false);
      await open(t, 'Bàn 2');
      for (var i = 0; i < 4; i++) {
        await t.tap(find.text('Trà đào').hitTestable().first);
        await _settle(t, 4);
      }
      await payOffline(t, wide: true);
      await open(t, 'Bàn 2');
      expect(card(1), findsOneWidget);

      srv.catalogDown = true;
      network(true);
      await until(t, () => off.pendingSales.value == 0);
      network(false);
      await _settle(t);
      expect((srv.stock['p2'], off.localStock().isEmpty), (1, true));
      expect((card(1).evaluate().length, card(5).evaluate().length), (1, 0));
    });
  });

  testWidgets('Đóng «Chọn món» rồi kho mới đổi: mất mạng mở lại vẫn thấy số mới nhất, kể cả món máy này vừa gọi', (t) async {
    srv
      ..strict = true
      ..stock['p2'] = 8;
    await phone(t, () async {
      await open(t, 'Bàn 1');
      await add(t, 'Trà đào', 3);
      await until(t, () => srv.items(srv.at('t1')) == 'Cà phê đen 2, Trà đào 3');
      await leave(t);
      srv
        ..stock['p2'] = 6 // máy khác bán 2
        ..asked.clear();
      SignalRService().debugPosFloorChanged('saleCompleted');
      await _settle(t, 20);
      expect(srv.asked, ['đổi']);
      network(false);
      await open(t, 'Bàn 2');
      expect(await left(t, 'ton-5-dong-chon-mon'), ['99', '3'], reason: 'còn 6 trong kho, bàn 1 giữ 3');
    });
  });

  testWidgets('Món vừa bấm «+» trong giỏ, kho đổi lúc app đang tắt: mất mạng sau đó «Chọn món» vẫn đúng số còn bán', (t) async {
    srv
      ..strict = true
      ..stock['p2'] = 9;
    await phone(t, () async {
      await open(t, 'Bàn 1');
      await add(t, 'Trà đào');
      await until(t, () => srv.items(srv.at('t1')) == 'Cà phê đen 2, Trà đào 1');
      await _settle(t);
      await t.tap(plus.first); // món mới gọi nằm trên đầu giỏ
      await until(t, () => srv.items(srv.at('t1')) == 'Cà phê đen 2, Trà đào 2');
      await leave(t);
      await _settle(t);
      network(false);
      await open(t, 'Bàn 2');
      expect(await left(t), ['99', '7'], reason: 'bàn 1 giữ 2');
      await leave(t);

      network(true);
      await _settle(t, 20);
      srv.stock['p2'] = 5;
      await restart();
      await _settle(t, 10);
      network(false);
      await open(t, 'Bàn 2');
      expect(await left(t), ['99', '3']);
    });
  });

  testWidgets('Điện thoại đang ở giỏ hàng: kho vừa nhập thêm là bấm «+» được, không phải mở «Chọn món»', (t) async {
    srv
      ..strict = true
      ..stock['p1'] = 2; // bàn 1 đang có đúng 2 ly
    await phone(t, () async {
      await open(t, 'Bàn 1');
      await _settle(t, 16);
      await t.tap(plus.first);
      await _settle(t, 4);
      expect(told(), contains('Không đủ tồn'));
      NotificationOverlayManager().clear();

      srv
        ..stock['p1'] = 5
        ..asked.clear();
      for (final reason in ['kitchenchanged', 'catalogChanged', 'saleCompleted', 'catalogChanged']) {
        SignalRService().debugPosFloorChanged(reason);
      }
      await _settle(t, 20);
      expect(srv.asked, ['đổi'], reason: 'ba tín hiệu dồn dập chỉ hỏi một lần, chỉ hỏi phần thay đổi');
      await t.tap(plus.first);
      await until(t, () => srv.items(srv.at('t1')) == 'Cà phê đen 3');
      expect((srv.items(srv.at('t1')), told().contains('Không đủ tồn')), ('Cà phê đen 3', false));
      await _settle(t);
      srv.asked.clear();

      // Máy khác bán hết trong lúc máy này tắt màn hình / mất mạng: mở lên là biết.
      srv.stock['p1'] = 3;
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await _settle(t, 20);
      await t.tap(plus.first);
      await _settle(t, 4);
      expect(srv.asked, ['đổi']);
      expect(told(), contains('Không đủ tồn'));
      await leave(t);
    });
  });

  testWidgets('Máy ngang, cửa hàng quá nhiều món (lưới hỏi máy chủ từng trang): kho vừa nhập thêm thì giỏ cũng nhận', (t) async {
    srv
      ..stock['p1'] = 2
      ..shopSize = 6000;
    await phone(t, size: const Size(1280, 800), () async {
      await open(t, 'Bàn 1');
      final add = find.byIcon(Icons.add_rounded).hitTestable();
      await t.tap(add.last);
      await _settle(t, 4);
      expect(told(), contains('Không đủ tồn'));
      NotificationOverlayManager().clear();
      srv.stock['p1'] = 5;
      SignalRService().debugPosFloorChanged('catalogChanged');
      await _settle(t, 20);
      await t.tap(add.last);
      await until(t, () => srv.items(srv.at('t1')) == 'Cà phê đen 3');
      expect(srv.items(srv.at('t1')), 'Cà phê đen 3', reason: '${told()}');
    });
  });

  test('Lưới món đóng: vá món đổi và combo dùng hàng đó, lần sau hỏi từ mốc mới; nhiều thay đổi quá thì để lưới tải lại', () async {
    final cache = PosSellCatalogCache.instance;
    addTearDown(cache.invalidateLast);
    final since = <DateTime>[];
    var code = 200;
    Object? data;
    Future<void> Function()? meanwhile;
    await http.runWithClient(() async {
      final pull = PosSellCatalogPull(ApiService());
      Future<List<String>?> run() async =>
          (await pull.run(store))?.map((p) => '${p.id} ${p.onHandQty.round()}/${p.sellableQty?.round()}').toList();
      expect((await run(), since.length), (null, 0), reason: 'máy chưa có danh mục');

      await _catalog(store, [
        PosProduct.fromJson(_menu['p1']!),
        PosProduct.fromJson(_menu['p2']!),
        PosProduct.fromJson({
          ..._product('c1', 'Combo sáng', 50000), 'productType': 'Combo', 'sellableQty': 49,
          'comboLines': [{'componentProductId': 'p2', 'componentProductName': 'Trà đào', 'qty': 2, 'componentOnHandQty': 99}],
        }),
      ]);
      final at = DateTime.now().toUtc().add(const Duration(minutes: 1));
      data = {
        'items': [{..._menu['p2']!, 'onHandQty': 7}, {'id': 5, 'name': []}],
        'componentStocks': [{'id': 'P2', 'qty': 7}],
        'serverTime': at.toIso8601String(),
      };
      expect(await run(), ['p1 99/null', 'p2 7/null', 'c1 99/3']);
      expect((await cache.read(store))!.items[1].onHandQty, 7);

      data = {'items': <Object>[], 'serverTime': at.toIso8601String()};
      expect(await run(), ['p1 99/null', 'p2 7/null', 'c1 99/3']);
      expect((since.last.isAfter(since.first), at.difference(since.last)), (true, const Duration(seconds: 5)));

      // Bán ở chi nhánh khác rồi quay lại: bản nạp từ máy có thể chưa có phần vừa vá, phải hỏi lại từ mốc của chính nó.
      // Ghi xuống máy xong mới đổi: ổ đĩa bận thì lâu hơn hẳn nhịp gom ghi.
      final prefs = await SharedPreferences.getInstance();
      for (var i = 0; i < 800 && !prefs.getKeys().any((k) => k.contains(store) && k.endsWith('_at')); i++) {
        await Future<void>.delayed(const Duration(milliseconds: 25));
      }
      await _catalog('$store-khac', [PosProduct.fromJson(_menu['p1']!)]);
      await pull.run('$store-khac');
      await run();
      expect(since.last.difference(since.first).inMilliseconds, 0);

      // Lưới món mở và tải xong trong lúc đang hỏi: giữ bản của lưới.
      data = {'items': [_menu['p2']!], 'serverTime': at.toIso8601String()};
      meanwhile = () => _catalog(store, [PosProduct.fromJson({..._menu['p2']!, 'onHandQty': 3})]);
      expect(await run(), ['p2 3/null']);
      meanwhile = null;

      code = 503;
      expect(await run(), isEmpty, reason: 'không hỏi được: giỏ giữ nguyên số đang có');
      code = 200;
      data = {'items': List.filled(500, _menu['p2']!)};
      expect(await run(), isNull);
      final asked = since.length;
      expect((await run(), since.length), (null, asked), reason: 'không tải lại 500 món ở mỗi lần kho đổi');
    }, () => MockClient((rq) async {
          since.add(DateTime.parse(rq.url.queryParameters['updatedSince']!));
          await meanwhile?.call();
          return http.Response(jsonEncode({'isSuccess': code == 200, 'data': data}), code,
              headers: {'content-type': 'application/json; charset=utf-8'});
        }));
  });

  group('Dịch vụ giữ giỏ', () {
    late String me;
    Map<String, Object?> line(String id, double qty) => {'productId': id, 'productName': _menu[id]!['name'], 'qty': qty};
    Map<String, Object?> cart(List<Map<String, Object?>> lines,
            {String? order = 'o1', String table = 't1', List<Map<String, Object?>>? base, bool offlineTable = false, bool payUnknown = false}) =>
        {
          'draftOrderId': order, 'tableLabel': 'Tầng 1 · Bàn ${table.substring(1)}', 'lines': lines.length,
          if (payUnknown) 'payUnknown': true,
          'body': {'lines': lines, 'serviceResourceId': table, 'complete': false, 'deviceId': me, if (base != null) 'baseLines': base},
          'order': {'lines': lines},
          if (offlineTable) 'offlineTable': {'resourceId': table, 'guests': 2, 'label': 'Bàn ${table.substring(1)}'},
        };

    Future<void> service(Future<void> Function(List<String> told) body) => http.runWithClient(() async {
          final told = <String>[];
          me = (await PosDeviceIdentity.get()).id;
          await off.init(store);
          await off.syncAll();
          srv.log.clear();
          off.onCartNotice = ({required title, required message, uncollected = false}) =>
              told.add('$title${uncollected ? ' (chưa thu)' : ''}: $message');
          try {
            await body(told);
          } finally {
            off.onCartNotice = null;
            await off.onLogout();
          }
        }, () => srv.client);

    test('Đăng xuất, đổi cửa hàng lúc kho còn đang ghi: đơn đã thu và giỏ không mất, không lẫn sang cửa hàng khác', () async {
      await service((told) async {
        srv.online = false;
        final other = store.replaceFirst('-b73e-', '-b73f-').replaceFirst(store[0], '9');
        unawaited(off.addSale(OfflineSaleRecord(
          offlineNo: 'OFF-000001', seq: 1, createdAt: DateTime(2026, 12, 28, 9), draftOrderId: null, total: 30000,
          body: {'lines': [line('p2', 1)], 'complete': true, 'deviceId': me},
        )));
        unawaited(off.saveCart('k', cart([line('p2', 2)], order: null, table: 't2', offlineTable: true)));
        await off.onLogout();
        await off.init(other);
        expect((off.pendingSales.value, off.pendingCarts.value), (0, 0));
        unawaited(off.saveCart('cua-hang-khac', cart([line('p1', 1)])));
        await off.onLogout();
        await off.init(store);
        expect((off.sales.map((s) => s.offlineNo).join(), off.hasCart('k'), off.pendingCarts.value), ('OFF-000001', true, 1));
        await off.onLogout();
        await off.init(other);
        expect((off.pendingSales.value, off.hasCart('cua-hang-khac'), off.pendingCarts.value), (0, true, 1));
      });
    });

    test('Bàn mở lúc mất mạng, máy chủ đã lưu mà mất phản hồi: gửi lại vào đúng hóa đơn đó, không thành hóa đơn tách', () async {
      await service((told) async {
        await off.markTable('t2', {'cartKey': 'k', 'sessionId': 'offline-1'});
        await off.saveCart('k', cart([line('p2', 2)], order: null, table: 't2', offlineTable: true));
        srv.loseReply = true;
        await off.syncAll();
        expect((srv.items(srv.at('t2')), off.pendingCarts.value), ('Trà đào 2', 1));
        srv
          ..loseReply = false
          ..online = true;
        // Khách gọi thêm một trà nữa trong lúc đó: giỏ chụp lại từ đầu, không mang theo mã hóa đơn máy chủ đã cấp.
        await off.saveCart('k', cart([line('p2', 3)], order: null, table: 't2', offlineTable: true));
        await off.syncAll();
        expect((srv.items(srv.at('t2')), off.pendingCarts.value, srv.orders.length), ('Trà đào 3', 0, 2), reason: srv.log.join(' · '));
        expect(told, isEmpty);
      });
    });

    test('Bàn mở lúc mất mạng mà máy khác đã mở bàn đó: thành hóa đơn tách và báo cho nhân viên', () async {
      srv.orders['ot2'] = _Order('ot2', 't2', {'p1': 1});
      await service((told) async {
        await off.saveCart('k', cart([line('p2', 2)], order: null, table: 't2', offlineTable: true));
        await off.syncAll();
        expect(srv.items(srv.at('t2')), 'Cà phê đen 1');
        expect(srv.log, ['tạo tach2: Trà đào 2', 'nhả tach2']);
        expect(told.single, startsWith('Tầng 1 · Bàn 2 đã có khách ở máy khác: '));
      });
    });

    test('Lần thu trước của máy này chưa rõ kết quả: hóa đơn đã chốt đủ món thì không báo «chưa thu»', () async {
      srv.at('t1')!
        ..qty['p2'] = 1
        ..draft = false;
      await service((told) async {
        final lines = [line('p1', 2), line('p2', 1)], base = [line('p1', 2)];
        await off.saveCart('k', cart(lines, base: base, payUnknown: true));
        await off.syncAll();
        expect((told.length, off.pendingCarts.value), (0, 0));
        await off.saveCart('k', cart(lines, base: base));
        await off.syncAll();
        expect(told.single, 'Món chưa vào hóa đơn (chưa thu): Tầng 1 · Bàn 1 đã thanh toán / đóng trên máy khác. '
            'Món gọi lúc mất mạng chưa được thu: Trà đào ×1');
      });
    });

    test('Chưa có màn bán để báo thì giữ giỏ; máy chủ bận thì gửi lại; bị từ chối hẳn thì không chặn mở bàn', () async {
      await service((told) async {
        await off.saveCart('k', cart([line('p1', 2), line('p2', 1)], base: [line('p1', 2)]));
        srv.saveError = 503;
        expect(await off.sendCartOf('T1', 'O1'), isFalse, reason: 'còn trên đường: nên chờ');
        srv.saveError = 500;
        expect((await off.sendCartOf('t1'), off.pendingCarts.value, told.length), (true, 1, 1));
        await off.syncAll();
        expect(told, hasLength(1), reason: 'cùng một lý do chỉ báo một lần');

        srv
          ..saveError = null
          ..at('t1')!.draft = false;
        off.onCartNotice = null;
        await off.syncAll();
        expect((off.pendingCarts.value, off.hasUnsentCart('t1')), (1, true));
      });
    });

    test('Máy chủ từ chối vì hết hàng: nói rõ món chưa vào hóa đơn, cùng chuyện chỉ báo một lần; giỏ trả về màn bán không mất gì', () async {
      srv
        ..strict = true
        ..stock['p2'] = 1;
      final tea = {
        ...line('p2', 3), 'serialNumbers': ['S1'], 'staffAssignments': [{'assignedEmployeeId': 'nv1', 'assignedEmployeeName': 'Hoa'}],
      };
      final base = [line('p1', 2)];
      await service((told) async {
        final held = cart([line('p1', 2), line('p2', 3)], base: base);
        held['body'] = {...held['body']! as Map, 'lines': [line('p1', 2), tea], 'customerId': 'kh1', 'promotionsJson': '{"bill":5000}'};
        srv.at('t1')!.holder = me;
        await off.saveCart('k', held);
        await off.syncAll();
        srv.stock['p2'] = 0;
        await off.syncAll();
        expect(told, [
          'Tầng 1 · Bàn 1: món chưa vào hóa đơn (chưa thu): Không đủ tồn kho: Trà đào (cần thêm 3, còn khả dụng 1)\n'
              'Món gọi lúc mất mạng: Trà đào ×3\n'
              'Mở lại hóa đơn để sửa số lượng hoặc bỏ món, kẻo quên thu tiền.\n'
              'Nhập thêm hàng thì món tự vào hóa đơn.',
        ]);
        expect(srv.log, ['từ chối o1', 'nhả o1', 'từ chối o1'], reason: 'máy khác phải vào được bàn; mỗi bản giữ nhả một lần');
        final now = off.refusedCartList.single;
        expect((now.place, now.orderId, now.items), ('Tầng 1 · Bàn 1', 'o1', 'Trà đào ×3'));
        expect(now.why, contains('còn khả dụng 0'), reason: 'số trên dải báo luôn là số mới nhất');
        expect((off.cartsOnTheWay, off.pendingCarts.value), (0, 1), reason: 'không phải «đang gửi»');

        final back = off.refusedCartOf('O1')!;
        expect(back.base, base);
        expect((back.order['customerId'], back.order['promotionsJson']), ('kh1', '{"bill":5000}'));
        final dish = (back.order['lines'] as List).last as Map;
        expect((dish['qty'], dish['serialNumbers'].toString(), dish['staffAssignmentsJson'].toString().contains('Hoa')), (3, '[S1]', true));

        // Hết món khác là chuyện khác: phải báo.
        srv
          ..stock['p1'] = 2
          ..stock['p2'] = 9;
        await off.saveCart('k', cart([line('p1', 3), line('p2', 3)], base: base));
        await off.syncAll();
        expect((told.length, told.last.contains('Cà phê đen (cần thêm 1')), (2, true), reason: told.last);

        await off.removeCart('k');
        expect((off.refusedCarts.value.length, off.refusedCartOf('o1')), (0, null));
      });
    });

    test('Hàng máy này đã lấy: trừ theo chi nhánh đang bán, mở lại app vẫn còn, máy chủ nhận đơn rồi thì thôi trừ', () async {
      final branch = ApiService.currentBranchId;
      addTearDown(() => ApiService.currentBranchId = branch);
      Map<String, Object?> stock(double tea) => PosLocalStock(taken: [PosSellStockLineDelta(productId: 'p2', qty: tea)]).toJson();
      double tea([String? except]) => off.localStock(except: except).taken.fold(0, (a, l) => a + l.qty);
      OfflineSaleRecord sale(int seq, {Map<String, Object?>? stock}) => OfflineSaleRecord(
            offlineNo: 'OFF-00000$seq', seq: seq, createdAt: DateTime(2026, 12, 28, 9, seq), draftOrderId: null, total: 120000,
            stock: stock,
            body: {'lines': [line('p2', 4)], 'serviceResourceId': 't2', 'offlineBranchId': 'CN-A', 'complete': true, 'deviceId': me},
          );
      await service((told) async {
        srv.online = false;
        expect(off.localStock().isEmpty, isTrue);
        await off.addSale(sale(1, stock: stock(4)));
        await off.addSale(sale(2)); // đơn lưu từ bản app cũ
        await off.saveCart('k', {...cart([line('p1', 2), line('p2', 2)], base: [line('p1', 2)]), 'stock': stock(2)});
        expect((tea(), tea('k')), (6, 4), reason: 'giỏ đang mở thì màn bán tự cộng');
        ApiService.currentBranchId = 'cn-b';
        expect(tea(), 2, reason: 'kho chi nhánh khác');
        ApiService.currentBranchId = 'cn-a';
        expect(tea(), 6);

        await off.onLogout();
        expect(off.localStock().isEmpty, isTrue);
        await off.init(store);
        expect(tea(), 6);

        final before = off.localStockVersion.value;
        srv.online = true;
        await off.syncAll();
        expect((off.pendingSales.value, off.pendingCarts.value, off.localStock().isEmpty), (0, 0, true), reason: srv.log.join(' · '));
        expect(off.localStockVersion.value, greaterThan(before));
      });
    });

    test('Máy chủ nhận đơn, nhận giỏ thì danh mục trên máy trừ luôn; lần trước mất phản hồi thì danh mục đã đúng, không trừ nữa', () async {
      final branch = ApiService.currentBranchId, cache = PosSellCatalogCache.instance;
      ApiService.currentBranchId = 'cn-a';
      final taken = <String>[];
      off.onStockTaken = (s) => taken.add(s.signature);
      addTearDown(() async {
        off.onStockTaken = null;
        await cache.invalidateLast();
        ApiService.currentBranchId = branch;
      });
      PosSellStockLineDelta tea(double qty) => PosSellStockLineDelta(productId: 'p2', qty: qty);
      Future<void> has(double onHand, double reserved) =>
          _catalog(store, [PosProduct.fromJson({..._menu['p2']!, 'onHandQty': onHand, 'reservedQty': reserved})]);
      Future<(double, double)> now() async {
        final p = (await cache.read(store))!.items.single;
        return (p.onHandQty, p.reservedQty);
      }

      /// Đợi danh mục còn [onHand] nằm hẳn trong tệp trên máy: app gom một nhịp mới ghi, ổ đĩa bận còn lâu hơn.
      Future<void> onDisk(double onHand) async {
        bool there() {
          try {
            return dir.listSync().whereType<File>().where((f) => f.path.contains('pos_sell_catalog_')).any((f) =>
                ((jsonDecode(f.readAsStringSync()) as Map)['items'] as List).any((p) => (p as Map)['onHandQty'] == onHand));
          } catch (_) {
            return false; // đang ghi dở
          }
        }

        for (var i = 0; i < 800 && !there(); i++) {
          await Future<void>.delayed(const Duration(milliseconds: 25));
        }
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }

      OfflineSaleRecord sale(int seq, String soldAt) => OfflineSaleRecord(
            offlineNo: 'OFF-00000$seq', seq: seq, createdAt: DateTime(2026, 12, 28, 9, seq), draftOrderId: null, total: 120000,
            stock: PosLocalStock(taken: [tea(4)], freed: [tea(1)]).toJson(),
            body: {'lines': [line('p2', 4)], 'offlineBranchId': soldAt, 'complete': true, 'deviceId': me},
          );
      Map<String, Object?> held(double was, double qty) => {
            ...cart([line('p1', 2), line('p2', qty)], base: [line('p1', 2), if (was > 0) line('p2', was)]),
            'stock': PosLocalStock(taken: [tea(qty - was)]).toJson(),
          };
      await service((told) async {
        await has(10, 1);
        await onDisk(10);
        // Mạng chập chờn: gửi hỏng vài lần rồi mới tới nơi. Từ đó danh mục chưa hỏi lại lần nào nên phần này chắc chắn chưa trừ.
        Future<void> sentAtLast() async {
          srv.online = false;
          await off.syncAll();
          network(true);
          await off.syncAll();
        }

        srv.online = false;
        await off.addSale(sale(1, 'CN-A'));
        await sentAtLast();
        expect((await now(), off.localStock().isEmpty, taken.length), ((6, 0), true, 1), reason: srv.log.join(' · '));
        await onDisk(6);
        await _catalog('$store-khac', [PosProduct.fromJson(_menu['p1']!)]);
        expect(await now(), (6, 0), reason: 'đã ghi xuống máy, app bị tắt cũng không mất');

        await off.addSale(sale(2, 'CN-B'));
        await off.syncAll();
        expect((await now(), off.pendingSales.value, taken.last), ((6, 0), 0, '/'), reason: 'kho chi nhánh khác');

        await off.saveCart('k', held(0, 2));
        await sentAtLast();
        expect((await now(), off.pendingCarts.value), ((4, 0), 0));

        // Máy chủ đã giữ thêm 1 phần nhưng máy bán không biết; danh mục hỏi về sau đó đã tính phần này.
        srv.loseReply = true;
        await off.saveCart('k', held(2, 3));
        await off.syncAll();
        expect((srv.items(srv.at('t1')), off.pendingCarts.value), ('Cà phê đen 2, Trà đào 3', 1));
        await has(4, 1);
        srv
          ..loseReply = false
          ..online = true;
        await off.syncAll();
        expect((await now(), off.pendingCarts.value, taken.last), ((4, 1), 0, '/'), reason: srv.log.join(' · '));

        // Danh mục hỏi về đúng lúc máy chủ đã lưu mà chưa trả lời: đã gồm phần này, dù lần đó có phản hồi hay không.
        srv.onSaved = () => has(3, 1);
        await off.saveCart('k', held(3, 4));
        await off.syncAll();
        expect((await now(), off.pendingCarts.value, taken.last), ((3, 1), 0, '/'), reason: srv.log.join(' · '));
        srv
          ..onSaved = (() => has(2, 1))
          ..loseReply = true;
        await off.saveCart('k', held(4, 5));
        await off.syncAll();
        srv
          ..onSaved = null
          ..loseReply = false;
        network(true);
        await off.syncAll();
        expect((await now(), off.pendingCarts.value, taken.last), ((2, 1), 0, '/'), reason: srv.log.join(' · '));
        await has(4, 1);

        // Bàn mở lúc mất mạng (giỏ không mang mã hóa đơn): tắt app mở lại rồi gọi thêm, gửi lại vẫn nhớ lần trước chưa rõ.
        Map<String, Object?> fresh(double qty) => {
              ...cart([line('p2', qty)], order: null, table: 't2', offlineTable: true),
              'stock': PosLocalStock(taken: [tea(qty)]).toJson(),
            };
        await off.markTable('t2', {'cartKey': 't', 'sessionId': 'offline-1'});
        await off.saveCart('t', fresh(1));
        srv.loseReply = true;
        await off.syncAll();
        await off.onLogout();
        await off.init(store);
        await off.syncAll();
        await off.saveCart('t', fresh(2));
        await has(4, 2);
        srv.loseReply = false;
        network(true);
        await off.syncAll();
        expect((await now(), srv.items(srv.at('t2')), off.pendingCarts.value, taken.last), ((4, 2), 'Trà đào 2', 0, '/'),
            reason: srv.log.join(' · '));
      });
    });

    test('Lưu mất phản hồi rồi khách trả tiền lúc mất mạng: món đã nhận không bị tính là máy khác gọi thêm', () async {
      final base = [line('p1', 2)];
      Map<String, Object?> body(double tea, {bool pay = false}) =>
          {'lines': [line('p1', 2), line('p2', tea)], 'baseLines': base, 'deviceId': me, 'complete': pay};
      await service((told) async {
        srv.loseReply = true;
        await off.updateDraft('o1', body(2));
        srv
          ..loseReply = false
          ..online = true;
        await off.addSale(OfflineSaleRecord(
            offlineNo: 'OFF-000001', seq: 1, createdAt: DateTime(2026, 12, 27, 14, 5), draftOrderId: 'o1',
            body: body(3, pay: true), total: 140000, tableLabel: 'Tầng 1 · Bàn 1'));
        await off.syncAll();
        expect(srv.log.last, 'thu o1: Cà phê đen 2, Trà đào 3', reason: srv.log.join(' · '));
      });
    });

    test('Lưu mất phản hồi, máy khác gọi thêm món khác rồi máy này lưu tiếp: giữ món máy kia, lần đó chỉ tính một lần', () async {
      Map<String, Object?> body(double tea, {double coffee = 0, required double was}) => {
            'lines': [line('p2', tea), if (coffee > 0) line('p1', coffee)],
            'baseLines': [line('p2', was), if (coffee > 0) line('p1', coffee)],
            'deviceId': me,
          };
      Future<void> lost(Map<String, Object?> body) async {
        srv.loseReply = true;
        await off.updateDraft('o1', body);
        srv
          ..loseReply = false
          ..online = true
          ..log.clear();
      }

      srv.orders['o1'] = _Order('o1', 't1', {'p2': 1});
      await service((told) async {
        await lost(body(2, was: 1));
        srv.at('t1')!.qty['p1'] = 1;
        await off.updateDraft('o1', body(4, was: 1));
        expect(srv.log, ['lưu o1: Trà đào 2, Cà phê đen 1', 'lưu o1: Trà đào 4, Cà phê đen 1']);

        // Giỏ không đổi: gửi lại là đủ. Giỏ đã nạp lại từ máy chủ (nền mới): không còn gì phải gửi lại.
        await lost(body(5, coffee: 1, was: 4));
        await off.updateDraft('o1', body(5, coffee: 1, was: 4));
        expect(srv.log, ['lưu o1: Trà đào 5, Cà phê đen 1']);
        await lost(body(6, coffee: 1, was: 5));
        await off.updateDraft('o1', body(7, coffee: 1, was: 6));
        expect(srv.log, ['lưu o1: Trà đào 7, Cà phê đen 1']);
      });
    });
  });
}
