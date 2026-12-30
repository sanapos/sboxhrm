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
import 'package:sbox_pos/screens/pos/pos_resource_floor_screen.dart';
import 'package:sbox_pos/screens/pos_sell_screen.dart';
import 'package:sbox_pos/services/pos_network_monitor.dart';
import 'package:sbox_pos/services/pos_offline_service.dart';
import 'package:sbox_pos/services/pos_sell_catalog_cache.dart';
import 'package:sbox_pos/theme/sbox_theme.dart';
import 'package:sbox_pos/utils/navigation_notifier.dart';
import 'package:sbox_pos/utils/pos_sell_settings_helper.dart';
import 'package:sbox_pos/widgets/notification_overlay.dart';

import 'fixtures/store_disk.dart';

/// Khách trả tiền lúc mất mạng: máy chủ chưa biết nên vẫn báo bàn có khách. Sơ đồ phải báo mất mạng, trả bàn về trống để
/// đón khách mới, có mạng lại thì gửi đơn đã thu TRƯỚC khi mở bàn, và không bao giờ mở lại đơn đã thu.
/// Đặt SBOX_SHOT_DIR để lưu ảnh từng bước.

const _why = 'Không đủ tồn kho cho món Cà phê đen';

const _coffee = {
  'id': 'p1', 'productCode': 'CF', 'name': 'Cà phê đen', 'categoryId': 'c0', 'basePrice': 25000, 'onHandQty': 9,
  'productType': '0', 'isActive': true, 'isDirectSale': true, 'units': <Object>[], 'variants': <Object>[],
};

/// Máy chủ giả: Bàn 1 đang mở hóa đơn ot1 (2 món). Trả xong mà mở lại thì ra ot2.
class _Server {
  bool online = true;

  /// Máy chủ trả lời đơn đã thu: null = nhận, số = mã lỗi.
  int? payError;
  Duration payDelay = Duration.zero;

  /// Bàn 1 còn một hóa đơn tách (ot3) khách chưa trả.
  bool splitLeft = false;
  String open = 'ot1';

  /// Thêm Bàn 2 đang có khách (hóa đơn ox2).
  bool table2 = false;
  final log = <String>[];

  Map<String, Object?> order(String id) => {
        'id': id, 'orderNo': 'HD-$id', 'status': 'Draft', 'subTotal': 50000, 'total': 50000, 'lockVersion': 1,
        'serviceResourceId': 't1', 'resourceSessionId': 's-$id', 'serviceResourceName': 'Bàn 1', 'serviceAreaName': 'Tầng 1',
        'lines': [
          if (id == 'ot1')
            {'id': 'l1', 'productId': 'p1', 'productName': 'Cà phê đen', 'productCode': 'CF', 'qty': 2, 'unitPrice': 25000, 'lineTotal': 50000},
        ],
      };

  late final client = MockClient((rq) async {
    if (!online) throw const SocketException('mất mạng');
    final p = rq.url.path;
    http.Response json(Object? data, {int code = 200, String? error}) => http.Response(
        jsonEncode({'isSuccess': error == null, 'message': error, 'data': data}), code,
        headers: {'content-type': 'application/json; charset=utf-8', 'date': HttpDate.format(DateTime.now().toUtc())});
    final body = rq.body.isEmpty || !rq.body.startsWith('{') ? const {} : jsonDecode(rq.body) as Map;

    if (rq.method == 'PUT' && p.contains('/api/pos/sales/ot')) {
      final id = p.split('/').last;
      if (body['complete'] != true) {
        log.add('lưu $id ${(body['lines'] as List).length} món');
        return json(order(id));
      }
      log.add('thu $id');
      await Future<void>.delayed(payDelay);
      if (payError != null) return json(null, code: payError!, error: _why);
      if (open == id) open = splitLeft ? 'ot3' : '';
      return json({'id': id, 'orderNo': 'HD-$id', 'status': 'Completed'});
    }
    if (rq.method == 'POST' && p.endsWith('/api/pos/sales')) {
      log.add(body['splitOfTableBill'] == true ? 'tạo hóa đơn tách' : 'tạo đơn');
      return json({'id': 'moi', 'orderNo': 'HD-moi', 'status': 'Draft'});
    }
    if (rq.method == 'POST' && p.endsWith('/api/pos/resource-sessions/open')) {
      log.add('mở bàn');
      if (open.isNotEmpty && body['requireFree'] == true) return json(null, code: 400, error: 'Bàn/phòng đang được sử dụng');
      if (open.isEmpty) open = 'ot2';
      return json({'saleOrderId': open, 'sessionId': 's-$open', 'orderNo': 'HD-$open', 'guestCount': 1});
    }
    if (p.contains('/api/pos/sales/ot')) {
      final id = p.split('/api/pos/sales/').last.split('/').first;
      if (p.endsWith('/lock')) {
        log.add('khóa $id');
        final now = DateTime.now().toUtc();
        final lock = {
          'isLocked': true, 'isLockedByMe': true, 'lockVersion': 1, 'lockedByDeviceId': body['deviceId'],
          'lockedAt': now.toIso8601String(), 'lockExpiresAt': now.add(const Duration(minutes: 2)).toIso8601String(),
        };
        return json({...lock, 'orderId': id, if (body['withOrder'] == true) 'order': {...order(id), ...lock}});
      }
      return json(order(id));
    }
    if (p.endsWith('/api/pos/offline/install')) {
      return json({'offlineEnabled': true, 'maxHours': 8, 'blocks': [{'fromSeq': 1, 'toSeq': 50}]});
    }
    if (p.endsWith('/api/pos/sell-settings')) {
      return json({'id': 'ss1', 'sellProfile': 'restaurant', 'enableResources': true, 'showFloorPlan': true});
    }
    if (p.endsWith('/api/pos/service-areas')) {
      return json([{'id': 'a1', 'name': 'Tầng 1', 'code': 'T1', 'sortOrder': 1, 'isActive': true}]);
    }
    if (p.endsWith('/api/pos/service-resources')) {
      final busy = open.isNotEmpty;
      return json([
        {
          'id': 't1', 'name': 'Bàn 1', 'code': 'B1', 'areaId': 'a1', 'areaName': 'Tầng 1', 'sortOrder': 1, 'capacity': 4,
          'isActive': true, 'resourceKind': 'Table', 'occupancyStatus': busy ? 'Occupied' : 'Free',
          'lineCount': busy ? 1 : 0, 'subtotal': busy ? 50000 : 0,
          if (busy) ...{
            'openOrderId': open, 'openSessionId': 's-$open', 'orderNo': 'HD-$open', 'hasOpenSession': true,
            'sessionStartedAt': DateTime.now().toUtc().subtract(const Duration(minutes: 20)).toIso8601String(),
            'draftBills': [
              if (open == 'ot1') {'id': 'ot1', 'orderNo': 'HD-ot1', 'lineCount': 1, 'subtotal': 50000, 'isSplit': false},
              if (splitLeft) {'id': 'ot3', 'orderNo': 'HD-ot3', 'lineCount': 1, 'subtotal': 30000, 'isSplit': true},
            ],
          },
        },
        if (table2)
          {
            'id': 't2', 'name': 'Bàn 2', 'code': 'B2', 'areaId': 'a1', 'areaName': 'Tầng 1', 'sortOrder': 2, 'capacity': 4,
            'isActive': true, 'resourceKind': 'Table', 'occupancyStatus': 'Occupied', 'lineCount': 1, 'subtotal': 70000,
            'openOrderId': 'ox2', 'openSessionId': 's-ox2', 'orderNo': 'HD-ox2', 'hasOpenSession': true,
            'sessionStartedAt': DateTime.now().toUtc().toIso8601String(),
          },
      ]);
    }
    if (p.endsWith('/api/pos/catalog/categories')) return json([{'id': 'c0', 'name': 'Đồ uống', 'productCount': 1}]);
    if (p.endsWith('/api/pos/products') || p.endsWith('/api/pos/sales/products')) {
      return json({'items': [_coffee], 'total': 1, 'totalCount': 1, 'page': 1, 'totalPages': 1});
    }
    return json(const []);
  });
}

class _Auth extends AuthProvider {
  _Auth(this.storeId);
  final String storeId;
  @override
  User? get user => User(
      id: 'u1', employeeId: 'e1', email: 'admin@caphemoc.vn', fullName: 'Nguyễn Văn An', role: 'Admin', storeId: storeId,
      allowedModules: const ['PosSell', 'PosProducts', 'PosBooking', 'PosCustomers', 'PosSaleOrders']);
}

/// Chờ tới khi [ok]: máy đang nặng thì ghi tệp, gửi đơn lâu hơn hẳn số nhịp cố định của [_settle].
Future<void> _until(WidgetTester t, bool Function() ok) async {
  for (var i = 0; i < 400 && !ok(); i++) {
    await _settle(t, 1);
  }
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

/// Chờ [text] hiện ra và bấm được rồi mới bấm.
Future<void> _tapText(WidgetTester t, String text) async {
  final target = find.text(text).hitTestable();
  await _until(t, () => target.evaluate().isNotEmpty);
  await t.tap(target.first);
  await _settle(t);
}

void main() {
  waitForStoreDisk();
  final off = PosOfflineService.instance;
  final mon = PosNetworkMonitor.instance;
  late _Server srv;
  late Directory dir;
  late String store;
  var shops = 0;
  const table = {'serviceResourceId': 't1', 'complete': true, 'lines': [{'productId': 'p1', 'qty': 2}]};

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
    store = '0c907904-b73e-4509-b7c8-0000000001${(++shops).toString().padLeft(2, '0')}'
        .replaceFirst('0c907904', shops.toString().padLeft(8, '7'));
    dir = await Directory.systemTemp.createTemp('pos_floor_paid');
    final m = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    m.setMockMethodCallHandler(const MethodChannel('plugins.flutter.io/path_provider'), (_) async => dir.path);
    m.setMockStreamHandler(const EventChannel('com.sboxhrm/sunmi_scanner'), MockStreamHandler.inline(onListen: (_, __) {}));
    SharedPreferences.setMockInitialValues({});
    mon.reachable.value = true;
    NotificationOverlayManager().clear();
    PosSellSettingsHelper.lastProfile = PosSellProfile.restaurant;
  });

  Future<void> start() async {
    await off.init(store);
    await off.syncAll();
    srv.log.clear();
  }

  /// Khách ở Bàn 1 trả tiền mặt lúc mất mạng.
  Future<void> payOffline({int seq = 1, String? order = 'ot1', Map<String, Object?> body = table}) => off.addSale(OfflineSaleRecord(
        offlineNo: 'OFF-${'$seq'.padLeft(6, '0')}',
        seq: seq,
        createdAt: DateTime(2026, 12, 27, 14, 5),
        draftOrderId: order,
        body: {...body},
        total: 50000,
        tableLabel: 'Tầng 1 · Bàn 1',
      ));

  /// Gọi kho offline trong test giao diện: theo đồng hồ giả như app, vừa chờ vừa cho đồng hồ thật chạy (đọc ghi tệp).
  Future<void> act(WidgetTester t, Future<void> Function() fn) async {
    var done = false;
    unawaited(fn().whenComplete(() => done = true));
    for (var i = 0; i < 1200 && !done; i++) {
      await _settle(t, 1); // ổ đĩa bận có lúc đứng cả chục giây
    }
    expect(done, isTrue, reason: 'kho offline không trả lời');
  }

  void network(bool on) {
    srv.online = on;
    mon.reachable.value = on;
  }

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

  /// Dựng [screen] cỡ màn Sunmi V2s, kho offline đã sẵn sàng.
  Future<void> run(WidgetTester t, Widget screen, Future<void> Function() body) async {
    t.view.physicalSize = const Size(360, 760);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await http.runWithClient(() async {
      await t.runAsync(start);
      await t.pumpWidget(MultiProvider(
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
            home: screen,
          ),
        ),
      ));
      await _settle(t);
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

  /// Sơ đồ bàn đứng riêng: ghi lại hóa đơn nào được mở ra màn bán.
  Future<void> floor(WidgetTester t, Future<void> Function(List<Map<String, dynamic>> opened) body) async {
    final opened = <Map<String, dynamic>>[];
    await run(
      t,
      Scaffold(
        body: PosResourceFloorScreen(
            embedded: true, showAppBar: false, manageMode: false, paneActive: true, onSelect: opened.add),
      ),
      () => body(opened),
    );
  }

  /// Số tiền trên ô bàn chỉ có khi bàn đang có khách.
  final busy = find.textContaining('50.000').hitTestable();
  final tile = find.text('Bàn 1').hitTestable();

  testWidgets('Đơn đã thu còn đang gửi: bàn hiện trống, bấm vào chờ gửi xong rồi mở hóa đơn mới', (t) async {
    await floor(t, (opened) async {
      expect(busy, findsWidgets);
      network(false);
      await act(t, payOffline);
      await _settle(t, 3);
      expect(busy, findsNothing);
      await shot(t, 'soban-1-vua-thu');

      srv.payDelay = const Duration(milliseconds: 600);
      network(true);
      await t.pump();
      await t.tap(tile.first);
      await _until(t, () => opened.isNotEmpty);
      await _settle(t, 4);
      expect(srv.log.take(2), ['thu ot1', 'mở bàn'], reason: 'mở bàn trước thì máy chủ đưa lại đơn đã thu');
      expect([for (final o in opened) o['saleOrderId']], ['ot2']);
      expect(off.pendingSales.value, 0);
    });
  });

  testWidgets('Máy chủ đang lỗi, đơn đã thu chưa gửi được: chưa mở bàn, báo thử lại', (t) async {
    await floor(t, (opened) async {
      srv.payError = 503;
      await act(t, payOffline);
      await _settle(t, 3);
      expect(busy, findsNothing);
      await t.tap(tile.first);
      await _settle(t);
      expect(opened, isEmpty);
      expect(srv.log, isNot(contains('mở bàn')));
      List<String> titles() => [for (final n in NotificationOverlayManager().notifications) n.title];
      await _until(t, () => titles().contains('Chưa mở được Bàn 1'));
      expect(titles(), ['Chưa mở được Bàn 1']);
      expect([...opened, ...srv.log.where((e) => e == 'mở bàn')], isEmpty);
    });
  });

  testWidgets('Đơn đã thu bị máy chủ từ chối: bấm bàn thì nói rõ lý do, không mở lại đơn; gửi lại được thì bàn về trống', (t) async {
    await floor(t, (opened) async {
      srv.payError = 400;
      await act(t, () async {
        await payOffline();
        await off.syncAll();
      });
      await _settle(t);
      expect(off.errorSales.value, 1);
      expect(busy, findsWidgets, reason: 'đơn kẹt: hiện đúng như máy chủ và các máy khác');
      for (final online in [true, false]) {
        network(online);
        srv.log.clear();
        await t.tap(tile.first);
        await _settle(t, 4);
        expect(find.text('Hóa đơn này đã thu tiền'), findsOneWidget);
        expect(find.textContaining(_why), findsOneWidget);
        if (online) await shot(t, 'soban-2-don-ket');
        await t.tap(find.text('Đóng'));
        await _settle(t, 4);
        expect([...opened, ...srv.log], isEmpty);
      }

      network(true);
      srv.payError = null;
      await act(t, off.retryErrors);
      await _settle(t);
      expect(busy, findsNothing);
      await t.tap(tile.first);
      await _settle(t);
      expect([for (final o in opened) o['saleOrderId']], ['ot2']);
    });
  });

  testWidgets('Hóa đơn đã thu đang kẹt: không tách món, không gộp bàn khác vào, bàn khác cũng không gộp được nó', (t) async {
    srv.table2 = true;
    await floor(t, (opened) async {
      Future<void> menu(int table, String item) async {
        await t.tap(find.byIcon(Icons.more_horiz).hitTestable().at(table));
        await _settle(t, 4);
        await t.ensureVisible(find.text(item));
        await t.tap(find.text(item));
        await _settle(t, 4);
      }

      await menu(1, 'Gộp bàn vào đây');
      expect(find.text('Gộp bàn nào vào đây?'), findsOneWidget, reason: 'chưa thu tiền thì vẫn gộp được');
      await t.tapAt(const Offset(5, 5));
      await _settle(t, 4);

      srv.payError = 400;
      await act(t, () async {
        await payOffline();
        await off.syncAll();
      });
      await _settle(t);
      srv.log.clear();
      for (final item in ['Tách hóa đơn', 'Tách bàn', 'Gộp bàn vào đây']) {
        await menu(0, item);
        expect(find.text('Hóa đơn này đã thu tiền'), findsOneWidget, reason: item);
        await t.tap(find.text('Đóng'));
        await _settle(t, 4);
      }
      await menu(1, 'Gộp bàn vào đây');
      expect([for (final n in NotificationOverlayManager().notifications) n.title], contains('Không có bàn khác'));
      expect([...opened, ...srv.log], isEmpty);
    });
  });

  testWidgets('Bàn còn hóa đơn tách chưa thu: không về trống, bấm vào mở đúng hóa đơn còn lại', (t) async {
    srv.splitLeft = true;
    await floor(t, (opened) async {
      srv.payError = 400;
      await act(t, () async {
        await payOffline();
        await off.syncAll();
      });
      await _settle(t);
      expect(busy, findsWidgets);
      await t.tap(tile.first);
      await _settle(t);
      expect([for (final o in opened) o['saleOrderId']], ['ot3']);
      expect(srv.log, isNot(contains('khóa ot1')));
    });
  });

  testWidgets('Màn bán trên điện thoại: mất mạng thu xong, bàn mở lại được; có mạng thì gửi đơn đã thu rồi mới mở bàn', (t) async {
    // Máy đã dùng qua: danh mục có sẵn trên máy.
    await t.runAsync(() => PosSellCatalogCache.instance.write(store, items: [PosProduct.fromJson({..._coffee})]));
    await run(t, const PosSellScreen(), () async {
      expect(tile, findsWidgets);
      network(false);
      await act(t, payOffline);
      await _settle(t, 4);
      expect(find.textContaining('Mất kết nối máy chủ').hitTestable(), findsOneWidget, reason: 'sơ đồ cũng phải báo');
      expect(find.textContaining('1 đơn offline chờ gửi').hitTestable(), findsOneWidget);
      expect(busy, findsNothing);
      await shot(t, 'soban-3-dien-thoai');

      await t.tap(tile.first);
      await _until(t, () => find.text('Chọn món').hitTestable().evaluate().isNotEmpty);
      await shot(t, 'soban-4-mo-lai');
      expect(off.offlineTable('t1'), isNotNull);
      await _tapText(t, 'Chọn món');
      await _tapText(t, 'Cà phê đen');
      await _tapText(t, 'Thêm vào bàn');
      await shot(t, 'soban-5-them-mon');

      srv.log.clear();
      network(true);
      await _until(t, () => off.offlineTable('t1') == null && srv.log.any((e) => e.startsWith('lưu')));
      await _settle(t, 10);
      expect(srv.log.where((e) => !e.startsWith('khóa')).take(3), ['thu ot1', 'mở bàn', 'lưu ot2 1 món']);
      expect(srv.log, isNot(contains('tạo hóa đơn tách')));
      expect((off.pendingSales.value, off.offlineTable('t1')), (0, null));
    });
  });

  testWidgets('Mở đơn đã thu đang kẹt từ đơn QR: cũng không mở lại', (t) async {
    await run(t, const PosSellScreen(), () async {
      srv.payError = 400;
      await act(t, () async {
        await payOffline();
        await off.syncAll();
      });
      srv.log.clear();
      for (final open in [NavigationNotifier.pendingOpenQrOnlineDraftId]) {
        open.value = 'ot1';
        await _until(t, () => find.text('Hóa đơn này đã thu tiền').evaluate().isNotEmpty);
        await _settle(t, 4);
        expect(find.text('Hóa đơn này đã thu tiền'), findsOneWidget);
        await t.tap(find.text('Đóng'));
        await _settle(t, 4);
      }
      expect(srv.log, isEmpty);
    });
  });

  test('Bấm gửi lại lúc máy đang tự gửi: chờ xong rồi gửi thêm một lượt; đơn của bàn xong là báo ngay', () async {
    await http.runWithClient(() async {
      await start();
      srv.payDelay = const Duration(milliseconds: 80);
      await payOffline();
      final first = off.syncAll();
      await payOffline(seq: 2, order: 'ot8', body: {...table, 'serviceResourceId': 't8'});
      await payOffline(seq: 3, order: 'ot9', body: {...table, 'serviceResourceId': 't9'});
      expect((off.waitingSaleOf('T8')?.offlineNo, off.paidOffline('OT8')?.offlineNo), ('OFF-000002', 'OFF-000002'));
      expect(await off.sendPaidSalesOf('t8'), isTrue);
      expect(off.waitingSaleOf('t9'), isNotNull, reason: 'không bắt bàn 8 chờ đơn của bàn 9');
      await first;
      await off.syncAll();
      expect(srv.log, ['thu ot1', 'thu ot8', 'thu ot9']);
      expect((off.pendingSales.value, off.paidOffline('ot8')), (0, null));
      await off.onLogout();
    }, () => srv.client);
  });
}
