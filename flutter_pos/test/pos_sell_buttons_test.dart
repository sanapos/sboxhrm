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
import 'package:sbox_pos/utils/pos_server_clock.dart';
import 'package:sbox_pos/l10n/app_locale.dart';
import 'package:sbox_pos/l10n/app_localizations.dart';
import 'package:sbox_pos/models/user.dart';
import 'package:sbox_pos/providers/auth_provider.dart';
import 'package:sbox_pos/providers/permission_provider.dart';
import 'package:sbox_pos/theme/sbox_theme.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sbox_pos/models/pos_sale_order.dart';
import 'package:sbox_pos/models/pos_sell_industry.dart';
import 'package:sbox_pos/screens/pos/pos_resource_floor_screen.dart';
import 'package:sbox_pos/screens/pos_sell_screen.dart';
import 'package:sbox_pos/services/pos_sell_catalog_cache.dart';
import 'package:sbox_pos/services/signalr_service.dart';
import 'package:sbox_pos/services/api_service.dart';
import 'package:sbox_pos/services/branch_session.dart';
import 'package:sbox_pos/services/pos_network_monitor.dart';
import 'package:sbox_pos/services/pos_offline_service.dart';
import 'package:sbox_pos/utils/navigation_notifier.dart';
import 'package:sbox_pos/utils/pos_cup_label_print.dart';
import 'package:sbox_pos/utils/pos_pending_print_sink.dart';
import 'package:sbox_pos/utils/pos_pending_print_store.dart';
import 'package:sbox_pos/utils/pos_sale_order_print.dart';
import 'package:sbox_pos/utils/pos_sell_category_layout.dart';
import 'package:sbox_pos/utils/pos_sell_settings_helper.dart';
import 'package:sbox_pos/widgets/notification_overlay.dart';
import 'package:sbox_pos/widgets/pos/pos_numeric_keypad.dart';

import 'fixtures/store_disk.dart';


/// Các nút trên màn bán thật ở nhiều cỡ máy: không tràn, Menu luôn bấm được, tên món đọc được, phím tắt có tác dụng.
/// Đặt KITCHEN_SHOT_DIR để lưu ảnh từng bước.

class _Auth extends AuthProvider {
  @override
  User? get user => User(
      id: 'u1', employeeId: 'e1', email: 'admin@comganam.vn', fullName: 'Nguyễn Văn An', role: _role, storeId: 's1',
      allowedModules: const ['PosSell', 'PosProducts', 'PosBooking', 'PosCustomers', 'PosSaleOrders']);
}

MockClient posGuideApi(Object? Function(http.Request req) handler) => MockClient((req) async => http.Response(
    jsonEncode({'isSuccess': true, 'data': handler(req) ?? const []}), 200,
    headers: {'content-type': 'application/json; charset=utf-8'}));

Widget withPosPackage(Widget child) => child;

Future<void> _loadFonts() async {
  Future<void> load(String family, List<File> files) async {
    final l = FontLoader(family);
    for (final f in files.where((f) => f.existsSync())) {
      l.addFont(Future.value(ByteData.view(f.readAsBytesSync().buffer)));
    }
    await l.load();
  }

  await load('BeVietnamPro', [
    for (final w in ['Regular', 'Medium', 'SemiBold', 'Bold', 'ExtraBold']) File('assets/fonts/BeVietnamPro-$w.ttf'),
  ]);
  await load('MaterialIcons', [
    File('${Platform.environment['FLUTTER_ROOT']}/bin/cache/artifacts/material_fonts/MaterialIcons-Regular.otf'),
  ]);
}

Future<void> guideShot(WidgetTester t,
    {required String name,
    required Widget screen,
    required MockClient api,
    required Size size,
    required Future<void> Function(WidgetTester t) act}) async {
  t.view.physicalSize = size;
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  await http.runWithClient(() async {
    await t.pumpWidget(MultiProvider(
      providers: [
        ChangeNotifierProvider<AuthProvider>(create: (_) => _Auth()),
        ChangeNotifierProvider(create: (_) => PermissionProvider()..loadPermissions(role: _role)),
      ],
      child: MaterialApp(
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
    ));
    await _settle(t);
    await act(t);
    await t.pumpWidget(const SizedBox());
    await t.pump(const Duration(seconds: 10));
  }, () => api);
}

final _startedAt = DateTime.now().toUtc().subtract(const Duration(minutes: 20)).toIso8601String();
final _line2 = {'id': 'l2', 'productId': 'p2', 'productName': 'Trà sữa trân châu đường đen', 'productCode': 'TS', 'qty': 3, 'unitPrice': 45000, 'lineTotal': 135000, 'kitchenSentQty': 1};
final _line = {
  'id': 'l1', 'productId': 'p1', 'productName': 'Cà phê đen', 'productCode': 'CF', 'qty': 2,
  'unitPrice': 25000, 'lineTotal': 50000, 'kitchenSentQty': 0,
};
List<Map<String, Object?>> _lines = [_line, _line2];
List<Map<String, Object?>> _banks = [];
String _profile = 'restaurant';

/// Tên ô của đơn ot1: karaoke, khách sạn đặt «Phòng 1», salon đặt «Ghế 1».
String _seat = 'Bàn 1';
Map<String, Object?> _sellExtra = {};

/// Bàn máy chủ nhận yêu cầu tạm tính.
final _billMarks = <String>[];

/// Máy khác vừa sửa đơn: app nạp lại giỏ liên tục, mọi dòng giỏ bị thay mới.
bool _cartKeepsReloading = false;

/// Vai trò đang đăng nhập + quyền máy chủ trả cho vai không phải quản trị.
String _role = 'Admin';
List<Map<String, Object?>> _perms = [];

/// Phần thêm vào đơn của Bàn 1; nội dung các lần lưu đơn đó.
Map<String, Object?> _orderExtra = {};
final _saveBodies = <Map<String, dynamic>>[];
Duration _saveDelay = Duration.zero;

/// Máy chủ trả lời lệnh báo bếp (null = không nhận món nào).
Map<String, Object?>? _kitchenSend;

/// Bàn 1 đang mở trên máy khác (máy này chỉ xem) / máy đó vừa thu tiền xong / hóa đơn tạm chưa gắn bàn của máy này.
bool _heldElsewhere = false;

/// «Vào bàn này» đã được máy chủ nhận; câu máy chủ từ chối (null = cho vào); số lần gia hạn kèm «đang thu tiền».
int _takeOvers = 0;
String? _takeOverRefused;
int _payingBeats = 0;
String _orderStatus = 'Draft';

/// Đơn được máy khác chuyển sang bàn này (rỗng = vẫn ở Bàn 1).
String _movedTo = '';
int _version = 1;
bool _saveFails = false;
int _orderLoads = 0;
/// Giờ máy chủ trừ giờ máy bán.
Duration _serverAhead = Duration.zero;
int _forcedLocks = 0;
/// Chi nhánh (header) của từng lần lưu đơn bàn / tải sơ đồ.
final _saveBranches = <String?>[];
/// Số lượng từng món của lần lưu đơn ot1 gần nhất (tên hàng → tổng số).
Map<String, num> _savedQty = {};
final _floorBranches = <String?>[];
/// Sơ đồ bàn không tải được (mất đường tới máy chủ).
bool _floorDown = false;
/// Bàn 1 mở ra mà chưa gọi món nào.
bool _emptySeat = false;
/// Các lần trả bàn về trống / nhả khóa đơn bàn.
final _seatCalls = <String>[];
/// Mọi lệnh khóa / gia hạn khóa gửi cho hóa đơn chưa gắn bàn tmp1.
final _looseLockCalls = <String>[];

/// Máy chủ bản mới: lệnh khóa trả kèm đơn (mở bàn một lượt gọi). OLD_SERVER=1 → chạy cả bộ như máy chủ bản cũ.
final _newServer = Platform.environment['OLD_SERVER'] == null;
bool _lockReturnsOrder = _newServer;
Duration _lockDelay = Duration.zero;
Duration _unlockDelay = Duration.zero;
var _unlockFails = false;
bool _secondTable = false;
int _sessionOpens = 0;

/// Các lệnh gửi cho đơn ot1 của Bàn 1, theo thứ tự máy chủ nhận.
final _ot1Calls = <String>[];

/// Lệnh tải lẻ từng hàng hóa (chi tiết / biến thể / ĐVT).
final _productCalls = <String>[];

/// Danh mục bán như máy chủ thật: có Trà sữa, kèm đủ ĐVT + biến thể.
bool _fullCatalog = false;

/// Tồn máy chủ trả khi hỏi đúng các món; lệnh đó bị lỗi máy chủ.
int _freshQty = 9;
bool _idsFail = false;

/// Danh mục riêng của một test (thay cho danh mục mẫu).
List<Map<String, Object?>>? _items;

/// Tồn mới của thành phần máy chủ báo khi hỏi phần thay đổi; máy có xin đúng kiểu đó không.
Map<String, num>? _stockDelta;
var _stockDeltaAsked = false;
List<Map<String, dynamic>> _itemDelta = const [];

/// Món vừa ngừng bán: lệnh hỏi gộp không trả về.
String _goneId = '';
String _freshUnit = 'Ly';

Map<String, Object?>? _looseOrder;
Map<String, Object?> get _otherLock => {
  'isLocked': true, 'isLockedByMe': false, 'tableSessionOpen': true, 'lockedByDeviceId': 'may-kia', 'lockedByDeviceName': 'SUNMI V2s',
  'lockedAt': DateTime.now().toUtc().add(_serverAhead).toIso8601String(),
  'lockExpiresAt': DateTime.now().toUtc().add(const Duration(minutes: 2)).toIso8601String(),
};
Map<String, Object?> _voucher = {'valid': false, 'message': 'Mã không tồn tại'};
Map<String, Object?> get _order => {
  'id': 'ot1', 'orderNo': 'HD1', 'status': _orderStatus, 'lines': _lines, 'items': _lines, 'subTotal': 185000, 'total': 185000,
  'serviceResourceId': _movedTo.isEmpty ? 't1' : 't9', 'resourceSessionId': 'st1',
  'serviceResourceName': _movedTo.isEmpty ? _seat : _movedTo, 'serviceAreaName': 'Tầng 1',
  'serviceStartedAt': _startedAt, 'lockVersion': _version,
  if (_heldElsewhere && _orderStatus == 'Draft') ..._otherLock,
  ..._orderExtra,
};

/// Như máy chủ thật: đơn đã đóng thì gia hạn khóa bị 409 (không ai giữ), khóa / lưu bị 400.
final _api = MockClient((req) async {
  final headers = {
    'content-type': 'application/json; charset=utf-8',
    'date': HttpDate.format(DateTime.now().toUtc().add(_serverAhead)),
  };
  final p = req.url.path;
  final branch = req.headers['X-Branch-Id'];
  if (p.endsWith('/api/pos/service-resources')) {
    _floorBranches.add(branch);
    if (_floorDown) throw const SocketException('refused');
  }
  if (req.method == 'PUT' && p.endsWith('/api/pos/sales/ot1')) {
    _saveBranches.add(branch);
    _savedQty = {};
    for (final l in ((jsonDecode(req.body) as Map)['lines'] as List? ?? const []).cast<Map>()) {
      _savedQty['${l['productId']}'] = (_savedQty['${l['productId']}'] ?? 0) + (l['qty'] as num);
    }
    _saveBodies.add(jsonDecode(req.body) as Map<String, dynamic>);
  }
  if (p.endsWith('/t1/free')) _seatCalls.add('trả trống');
  if (p.endsWith('/request-bill')) _billMarks.add(p);
  if (p.endsWith('/ot1/unlock')) _seatCalls.add('nhả khóa');
  if (p.endsWith('/resource-sessions/open')) {
    _sessionOpens++;
    return http.Response(
        jsonEncode({'isSuccess': true, 'data': {'saleOrderId': 'ot2', 'sessionId': 'st2', 'orderNo': 'HD2', 'guestCount': 1}}),
        200, headers: headers);
  }
  if (p.contains('/api/pos/sales/ot2')) {
    return http.Response(
        jsonEncode({'isSuccess': true, 'data': {'id': 'ot2', 'orderNo': 'HD2', 'status': 'Draft', 'lines': const [], 'serviceResourceId': 't2'}}),
        200, headers: headers);
  }
  if (_idsFail && req.url.queryParameters.containsKey('ids')) return http.Response('{}', 500, headers: headers);
  if (p.contains('/api/pos/products/p')) _productCalls.add(p.split('/api/pos/products/').last);
  if (p.contains('/api/pos/sales/ot1')) {
    final withOrder = p.endsWith('/lock') && req.body.contains('"withOrder":true');
    if (req.body.contains('"paying":true')) _payingBeats++;
    if (_heldElsewhere && _takeOverRefused == null && req.body.contains('"takeOver":true')) {
      _heldElsewhere = false;
      _version++;
      _takeOvers++;
    }
    final call = p.endsWith('/ot1') ? req.method : (withOrder ? 'lock+đơn' : p.split('/').last);
    _ot1Calls.add(call);
    if (call == 'unlock') {
      await Future<void>.delayed(_unlockDelay);
      _ot1Calls.add('unlock xong');
      if (_unlockFails) return http.Response('{}', 500, headers: headers);
    }
    if (withOrder) {
      await Future<void>.delayed(_lockDelay);
      if (_lockReturnsOrder && _orderStatus == 'Draft') {
        if (req.body.contains('"force":true')) _forcedLocks++;
        final held = _heldElsewhere;
        final mine = {
          'isLocked': true, 'isLockedByMe': true, 'lockVersion': _version, 'lockedByDeviceName': 'Máy này',
          'lockedByDeviceId': (jsonDecode(req.body) as Map)['deviceId'],
          'lockedAt': DateTime.now().toUtc().add(_serverAhead).toIso8601String(),
          'lockExpiresAt': DateTime.now().toUtc().add(const Duration(minutes: 2)).toIso8601String(),
        };
        final lock = held ? {..._otherLock, 'lockVersion': _version} : mine;
        return http.Response(
            jsonEncode({
              'isSuccess': !held, if (held) 'message': _takeOverRefused ?? 'Bàn đang mở bởi máy khác',
              'data': {...lock, 'orderId': 'ot1', 'order': {..._order, ...lock}},
            }),
            held ? 409 : 200, headers: headers);
      }
    }
    if (req.method == 'GET') _orderLoads++;
    if (p.endsWith('/lock') && req.body.contains('"force":true')) _forcedLocks++;
    if (req.method != 'GET' && _orderStatus != 'Draft') {
      final beat = p.endsWith('heartbeat');
      return http.Response(jsonEncode({
        'isSuccess': false, 'message': p.endsWith('lock') ? 'Chỉ khóa được đơn tạm' : 'Chỉ sửa được đơn tạm',
        if (beat) 'data': {'isLocked': false, 'lockVersion': _version},
      }), beat ? 409 : 400, headers: headers);
    }
    if (_heldElsewhere && _orderStatus == 'Draft' && (p.endsWith('/lock') || p.endsWith('/lock/heartbeat'))) {
      return http.Response(
          jsonEncode({
            'isSuccess': false, 'message': _takeOverRefused ?? 'Bàn đang mở bởi máy khác',
            'data': {..._otherLock, 'lockVersion': _version},
          }),
          409, headers: headers);
    }
    if (req.method == 'PUT' && _saveFails) return http.Response('{}', 500, headers: headers);
    if (call == 'PUT' && _saveDelay > Duration.zero) {
      await Future<void>.delayed(_saveDelay);
      _version++;
      _ot1Calls.add('PUT xong');
    }
  }
  if (p.contains('/api/pos/sales/tmp1/') && !p.endsWith('unlock')) {
    final force = req.body.contains('"force":true');
    _looseLockCalls.add('${p.split('/').last}${force ? ' force' : ''}');
    if (_looseOrder?['isLocked'] == true) {
      if (!force) {
        return http.Response(
            jsonEncode({'isSuccess': false, 'message': 'Đơn đang được mở', 'data': _looseOrder}), 409, headers: headers);
      }
      _looseOrder = {..._looseOrder!, 'isLocked': false, 'lockedByDeviceId': null, 'lockedByDeviceName': null};
    }
  }
  return http.Response(jsonEncode({'isSuccess': true, 'data': _answer(req) ?? const []}), 200, headers: headers);
});

/// Lệnh in máy chủ báo đã ra giấy.
Set<String> _printedJobs = {};

Object? _answer(http.Request req) {
  final p = req.url.path;
  if (p.endsWith('/api/pos/sell-settings')) {
    return {'id': 'ss1', 'sellProfile': _profile, 'enableResources': true, 'showFloorPlan': true, ..._sellExtra};
  }
  if (p.endsWith('/my-permissions')) return _perms;
  if (p.endsWith('/api/pos/service-areas')) {
    return [{'id': 'a1', 'name': 'Tầng 1', 'code': 'T1', 'sortOrder': 1, 'isActive': true}];
  }
  if (p.endsWith('/api/pos/service-resources')) {
    return [
      {
        'id': 't1', 'name': _seat, 'code': 'B1', 'areaId': 'a1', 'areaName': 'Tầng 1', 'sortOrder': 1, 'capacity': 4,
        'isActive': true, 'resourceKind': 'Table', 'occupancyStatus': 'Occupied', 'openOrderId': 'ot1',
        'openSessionId': 'st1', 'orderNo': 'HD1', 'sessionStartedAt': _startedAt, 'lineCount': 1, 'subtotal': 50000,
        'pendingKitchenCount': 1, 'hasOpenSession': true,
        if (_emptySeat) ...{'lineCount': 0, 'subtotal': 0, 'pendingKitchenCount': 0},
        if (_heldElsewhere) ..._otherLock,
      },
      if (_secondTable)
        {
          'id': 't2', 'name': 'Bàn 2', 'code': 'B2', 'areaId': 'a1', 'areaName': 'Tầng 1', 'sortOrder': 2, 'capacity': 4,
          'isActive': true, 'resourceKind': 'Table', 'occupancyStatus': 'Free', 'lineCount': 0, 'subtotal': 0,
        },
    ];
  }
  if (p.endsWith('/api/pos/products/p3')) {
    return {
      'id': 'p3', 'productCode': 'GH', 'name': 'Giờ hát phòng VIP', 'basePrice': 200000, 'productType': 'Service',
      'serviceBillingMode': 'PerHour', 'isActive': true, 'isDirectSale': true,
    };
  }
  if (p.endsWith('/api/pos/catalog/categories')) {
    return [for (var i = 0; i < 4; i++) {'id': 'c$i', 'name': 'Nhóm $i', 'productCount': 1}];
  }
  if (p.endsWith('/api/pos/products') || p.endsWith('/api/pos/sales/products')) {
    // Hỏi phần thay đổi: không có gì đổi thì máy chủ trả rỗng.
    if (req.url.queryParameters.containsKey('updatedSince')) {
      if (_stockDelta case final delta?) {
        _stockDeltaAsked = req.url.queryParameters['componentStocks'] == 'true';
        return {
          'items': _itemDelta, 'total': 0, 'sellableTotal': _items!.length, 'serverTime': DateTime.now().toUtc().toIso8601String(),
          'componentStocks': [for (final e in delta.entries) {'id': e.key, 'qty': e.value}],
        };
      }
      return {'items': const [], 'total': 0, 'sellableTotal': 1};
    }
    final ids = _newServer ? req.url.queryParameters['ids']?.split(',') : null;
    if (ids != null) _productCalls.add('ids ${ids.join(',')}');
    if (_items case final list?) {
      final hit = [for (final e in list) if (ids == null || ids.contains(e['id'])) e];
      return {
        'items': hit, 'total': hit.length, 'totalCount': hit.length, 'page': 1, 'totalPages': 1,
        'serverTime': DateTime.now().toUtc().toIso8601String(),
      };
    }
    if (_fullCatalog || ids != null) {
      return {
        'items': [
          for (final (id, name) in [('p1', 'Cà phê đen'), ('p2', 'Trà sữa trân châu đường đen')])
            if (ids == null || (ids.contains(id) && id != _goneId))
            {
              'id': id, 'productCode': id, 'name': name, 'categoryId': 'c0', 'basePrice': 45000, 'onHandQty': ids == null ? 9 : _freshQty,
              'productType': '0', 'isActive': true, 'isDirectSale': true, 'baseUnitName': 'Ly',
              'units': [{'id': 'u$id', 'unitName': ids == null ? 'Ly' : _freshUnit, 'conversionRate': 1, 'basePrice': 45000, 'isDirectSale': true, 'isBaseUnit': true}],
              'variants': const [],
            },
        ],
        'total': 2, 'totalCount': 2, 'page': 1, 'totalPages': 1,
      };
    }
    return {
      'items': [
        {
          'id': 'p1', 'productCode': 'CF', 'name': 'Cà phê đen', 'categoryId': 'c0', 'basePrice': 25000, 'onHandQty': 9,
          'productType': '0', 'isActive': true, 'isDirectSale': true, 'units': const [], 'variants': const [],
        },
      ],
      'total': 1, 'totalCount': 1, 'page': 1, 'totalPages': 1,
    };
  }
  if (p.contains('invoice-slots') && !_cartKeepsReloading) return {'items': [if (_looseOrder != null) _looseOrder!]};
  if (p.contains('/api/pos/sales/tmp1')) return _looseOrder;
  if (p.endsWith('/api/pos/sales/bank-accounts')) return _banks;
  if (p.endsWith('/api/pos/vouchers/validate')) return _voucher;
  if (p.contains('/api/pos/sales/ot1')) return _order;
  if (p.endsWith('/kitchen-send') && _kitchenSend != null) return {..._kitchenSend!, 'lockVersion': ++_version};
  if (p.endsWith('/api/pos/print-jobs/queue')) return {'problemCount': 0};
  if (p.contains('/api/pos/print-jobs/')) return {'status': _printedJobs.contains(p.split('/').last) ? 'Completed' : 'Queued'};
  return null;
}

void _mockDevice() {
  final m = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  m.setMockStreamHandler(
      const EventChannel('com.sboxhrm/sunmi_scanner'), MockStreamHandler.inline(onListen: (_, __) {}));
  m.setMockMethodCallHandler(const MethodChannel('plugins.flutter.io/path_provider'),
      (_) async => Directory.systemTemp.createTempSync('sbox_kitchen').path);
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

Future<void> _settle(WidgetTester t) async {
  for (var i = 0; i < 12; i++) {
    await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 25)));
    await t.pump(const Duration(milliseconds: 120));
  }
}

bool _sees(String s) => find.textContaining(s).hitTestable().evaluate().isNotEmpty;

/// Kho offline sống qua các ca: món ca này chưa lưu được mà còn nằm lại thì ca sau mở bàn phải chờ gửi nó. Lần ghi cuối theo đồng
/// hồ giả của ca này thì ca sau chờ mãi → đồng bộ xong, ghi thêm một lần theo đồng hồ thật rồi mới gỡ kho.
Future<void> _clearOffline(WidgetTester t) async {
  final off = PosOfflineService.instance;
  var done = false;
  unawaited(off.syncAll().whenComplete(() => done = true));
  for (var i = 0; i < 1200 && !done; i++) {
    await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 25)));
    await t.pump(const Duration(milliseconds: 120));
  }
  expect(done, isTrue, reason: 'kho offline không trả lời');
  await _closeStore(t);
}

void main() {
  waitForStoreDisk();
  setUpAll(() async {
    await _loadFonts();
    _mockDevice();
    SharedPreferences.setMockInitialValues({});
    await PosNetworkMonitor.instance.start();
  });
  setUp(() async {
    await PosOfflineService.instance.init('s1');
    _lines = [_line, _line2];
    _banks = [];
    _profile = 'restaurant';
    _seat = 'Bàn 1';
    _sellExtra = {};
    _billMarks.clear();
    _cartKeepsReloading = false;
    _role = 'Admin';
    _perms = [];
    _orderExtra = {};
    _saveBodies.clear();
    _saveDelay = Duration.zero;
    _kitchenSend = null;
    _heldElsewhere = false;
    _takeOvers = _payingBeats = 0;
    _takeOverRefused = null;
    _orderStatus = 'Draft';
    _movedTo = '';
    _version = 1;
    _saveFails = false;
    _orderLoads = 0;
    _serverAhead = Duration.zero;
    _forcedLocks = 0;
    _looseLockCalls.clear();
    _saveBranches.clear();
    _savedQty = {};
    _seatCalls.clear();
    _lockReturnsOrder = _newServer;
    _lockDelay = _unlockDelay = Duration.zero;
    _unlockFails = false;
    _secondTable = false;
    _sessionOpens = 0;
    _ot1Calls.clear();
    _productCalls.clear();
    _fullCatalog = false;
    _freshQty = 9;
    _idsFail = false;
    _goneId = '';
    _items = null;
    _stockDelta = null;
    _stockDeltaAsked = false;
    _itemDelta = const [];
    _freshUnit = 'Ly';
    _emptySeat = false;
    _floorBranches.clear();
    _floorDown = false;
    BranchSession.instance.clear();
    resetPosServerClock();
    PosPendingPrintSink.instance.resetForTest(); // lượt ghi dở của bài trước nằm trong đồng hồ giả đã tắt: màn mới chờ mãi
    _looseOrder = null;
    NotificationOverlayManager().clear();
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
        // Chụp cả hộp thoại / bảng đang mở, không riêng màn bán.
        final img = await (t.binding.renderViews.first.debugLayer! as OffsetLayer).toImage(Offset.zero & size);
        final png = await img.toByteData(format: ui.ImageByteFormat.png);
        File('$dir/$name-$step.png').writeAsBytesSync(png!.buffer.asUint8List());
      });
    }

    await guideShot(
      t,
      name: 'pos-sell-buttons',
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
    await t.pumpWidget(const SizedBox());
    await http.runWithClient(() => _clearOffline(t), () => _api);
  }


  /// Chờ [seconds] giây đồng hồ giả; trả về tiêu đề mọi thông báo đã hiện, mỗi thông báo một lần.
  Future<List<String>> watch(WidgetTester t, int seconds) async {
    final told = <int, String>{};
    for (var i = 0; i < seconds; i++) {
      await t.pump(const Duration(seconds: 1));
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 40)));
      for (final n in NotificationOverlayManager().notifications) {
        told[identityHashCode(n)] = n.title;
      }
    }
    await _settle(t);
    return [for (final x in told.values) if (x.startsWith('Đơn ') || x.startsWith('Bàn ')) x];
  }

  Future<void> openTable(WidgetTester t) async {
    await _settle(t);
    await t.tap(find.text(_seat).first);
    await _settle(t);
    // Bàn máy khác đang mở thì app hỏi: các bài này xem chứ không vào.
    final look = find.widgetWithText(TextButton, 'Chỉ xem').hitTestable();
    if (look.evaluate().isNotEmpty) {
      await t.tap(look);
      await _settle(t);
    }
  }

  Map<String, Object?> loose({Duration? heldFor}) => {
    'id': 'tmp1', 'orderNo': 'TMP01', 'status': 'Draft', 'invoiceSlot': 1, 'lineCount': 1, 'total': 50000,
    'subTotal': 50000, 'lines': [_line], 'lockVersion': 1,
    if (heldFor != null) ...{
      ..._otherLock, 'lockedAt': DateTime.now().toUtc().subtract(heldFor).toIso8601String(),
    },
  };

  // Phải là test đầu tiên: chỉ màn bán đầu tiên của tiến trình nạp được hóa đơn tạm (đọc tệp hàng đợi in, đồng hồ giả).
  testWidgets('Khóa hóa đơn chưa gắn bàn: xem sơ đồ / phục vụ bàn không giữ; máy khác bỏ đó thì lấy lại được', (t) async {
    _looseOrder = loose();
    await run(t, const Size(1280, 800), 'tam', (visit, shot) async {
      Future<void> reopen(Duration heldFor) async {
        _looseOrder = loose(heldFor: heldFor);
        _looseLockCalls.clear();
        visit.value++;
        await _settle(t);
        visit.value++;
        await watch(t, 11);
      }

      await watch(t, 11);
      expect(_sees('TMP01'), isTrue);
      await openTable(t);
      await watch(t, 21);
      expect(_looseLockCalls, isEmpty);

      final chip = find.textContaining('Đang mở trên máy khác');
      await reopen(const Duration(seconds: 5));
      await t.tap(chip.hitTestable().first);
      await _settle(t);
      expect(_looseLockCalls, isNot(contains('lock force')), reason: 'máy kia còn đang sửa');
      expect(find.widgetWithText(FilledButton, 'Vào đơn này'), findsOneWidget);
      await t.tap(find.widgetWithText(TextButton, 'Chỉ xem'));
      await _settle(t);
      expect(chip, findsWidgets);

      await reopen(const Duration(minutes: 2));
      await t.tap(chip.hitTestable().first);
      await _settle(t);
      await shot('sau');
      expect(_looseLockCalls, contains('lock force'));
      expect(chip, findsNothing);
    });
  }, timeout: const Timeout(Duration(seconds: 90)));

  void branches(String current) {
    BranchSession.instance
      ..usesBranches = true
      ..headquarterId = 'a'
      ..branches = const [
        BranchOption(id: 'a', code: 'HQ', name: 'Trụ sở Nguyễn Văn Linh', isHeadquarter: true, isActive: true),
        BranchOption(id: 'b', code: 'B', name: 'Chi nhánh Quận Bình Thạnh', isHeadquarter: false, isActive: true),
      ]
      ..currentId = current;
    ApiService.currentBranchId = current == BranchSession.allId ? 'all' : current;
  }

  Future<String?> switchTo(WidgetTester t, String id) async {
    String? reason;
    var done = false;
    BranchSession.instance.select(id).then((r) {
      reason = r;
      done = true;
    });
    for (var i = 0; i < 20 && !done; i++) {
      await _settle(t);
    }
    expect(done, isTrue);
    return reason;
  }

  testWidgets('Đổi chi nhánh ngay sau khi sửa món: lưu vào chi nhánh cũ trước, rồi hiện sơ đồ chi nhánh mới', (t) async {
    branches('a');
    await run(t, const Size(1280, 800), 'doi-cn', (visit, shot) async {
      await openTable(t);
      _saveBranches.clear();
      await t.tap(find.byIcon(Icons.add_rounded).hitTestable().first);
      await t.pump(const Duration(milliseconds: 50));
      expect(_saveBranches, isEmpty, reason: 'chưa tới lượt tự lưu');
      _floorBranches.clear();
      expect(await switchTo(t, 'b'), isNull);
      await _settle(t);
      await shot('sau');
      expect(_saveBranches, isNotEmpty);
      expect(_saveBranches.toSet(), {'a'});
      expect(BranchSession.instance.currentId, 'b');
      expect(_floorBranches, contains('b'));
      expect(_sees('Trà sữa trân châu đường đen'), isFalse, reason: 'giỏ chi nhánh cũ không theo sang');
    });
  }, timeout: const Timeout(Duration(seconds: 90)));

  testWidgets('Mất đường tới máy chủ, đổi về chi nhánh đã xem: hiện sơ đồ đã lưu, không báo lỗi che mất', (t) async {
    branches('a');
    await run(t, const Size(1280, 800), 'doi-cn-mat-mang', (visit, shot) async {
      await _settle(t);
      expect(await switchTo(t, 'b'), isNull);
      await _settle(t);
      _floorDown = true;
      expect(await switchTo(t, 'a'), isNull);
      await _settle(t);
      await shot('sau');
      expect(_sees('Bàn 1'), isTrue);
      expect(_sees('Thử lại'), isFalse);
    });
  }, timeout: const Timeout(Duration(seconds: 90)));

  testWidgets('Đổi chi nhánh khi đơn chưa lưu được: giữ nguyên chi nhánh, không mất món', (t) async {
    branches('a');
    await run(t, const Size(1280, 800), 'doi-cn-loi', (visit, shot) async {
      await openTable(t);
      await t.tap(find.byIcon(Icons.add_rounded).hitTestable().first);
      await t.pump(const Duration(milliseconds: 50));
      _saveFails = true;
      expect(await switchTo(t, 'b'), isNotNull);
      expect(BranchSession.instance.currentId, 'a');
      expect(ApiService.currentBranchId, 'a');
      expect(_sees('Trà sữa trân châu đường đen'), isTrue);
    });
  }, timeout: const Timeout(Duration(seconds: 90)));

  for (final (name, size) in [('dien-thoai', const Size(360, 720)), ('t1', const Size(1280, 800)), ('d2', const Size(1024, 600))]) {
    testWidgets('Xem «Tất cả chi nhánh»: $name bắt chọn chi nhánh rồi mới bán, luôn thấy tên chi nhánh, không tràn', (t) async {
      branches(BranchSession.allId);
      final overflows = <String>[];
      final old = FlutterError.onError;
      FlutterError.onError = (d) {
        final x = d.exceptionAsString();
        x.contains('overflowed') ? overflows.add(x.split('\n').first) : old?.call(d);
      };
      await run(t, size, 'cn-$name', (visit, shot) async {
        await _settle(t);
        expect(find.text('Bán hàng tại chi nhánh nào?'), findsOneWidget);
        expect(find.descendant(of: find.byType(BottomSheet), matching: find.text('Tất cả chi nhánh')), findsNothing);
        await t.tapAt(const Offset(20, 20));
        await _settle(t);
        await shot('chon');
        expect(find.text('Bán hàng tại chi nhánh nào?'), findsOneWidget, reason: 'chạm ra ngoài không bỏ qua được');
        await t.tap(find.text('Chi nhánh Quận Bình Thạnh').last);
        await _settle(t);
        await _settle(t);
        await shot('da-chon');
        expect(BranchSession.instance.currentId, 'b');
        expect(find.text('Bán hàng tại chi nhánh nào?'), findsNothing);
        expect(_sees('Chi nhánh Quận Bình Thạnh'), isTrue);
        await t.tap(find.byTooltip('Menu').hitTestable());
        await _settle(t);
        await shot('menu');
        expect(_sees('Đổi chi nhánh'), isTrue);
      });
      FlutterError.onError = old;
      expect(overflows, isEmpty);
    }, timeout: const Timeout(Duration(seconds: 90)));
  }

  for (final (name, size) in [
    ('dien-thoai', const Size(360, 720)),
    ('dien-thoai-ngang', const Size(740, 360)),
    ('dien-thoai-dai-ngang', const Size(844, 390)),
    ('may-ngang-504', const Size(1024, 504)), // còn trừ thêm thanh trạng thái, thanh riêng của máy
    ('may-ngang-960', const Size(960, 540)),
    ('may-ngang-1024', const Size(1024, 600)),
    ('may-ngang-thap', const Size(1024, 552)), // 1024×600 trừ thanh điều hướng
    ('t1', const Size(1280, 800)),
    ('tablet-doc', const Size(800, 1280)),
  ]) {
    testWidgets('$name ${size.width.round()}×${size.height.round()}: đủ nút, không tràn, đọc được tên món', (t) async {
      final overflows = <String>[];
      final old = FlutterError.onError;
      FlutterError.onError = (d) {
        final s = d.exceptionAsString();
        s.contains('overflowed') ? overflows.add(s.split('\n').first) : old?.call(d);
      };
      await run(t, size, name, (visit, shot) async {
        void menuVisible(String at) => expect(find.byTooltip('Menu').hitTestable(), findsOneWidget, reason: at);
        await _settle(t);
        await shot('1-so-do');
        menuVisible('sơ đồ bàn');
        await t.tap(find.text('Bàn 1').first);
        await _settle(t);
        await shot('2-don');
        menuVisible('đang mở bàn');
        expect(_sees('Báo bếp'), isTrue);
        for (final e in find.textContaining('Bàn 1').hitTestable().evaluate()) {
          expect((e.renderObject! as RenderParagraph).didExceedMaxLines, isFalse, reason: 'tên bàn bị cắt');
        }
        final names = find.text('Trà sữa trân châu đường đen').hitTestable();
        expect(names, findsWidgets);
        expect(t.getSize(names.last).width, greaterThan(105));
        await t.tap(find.byTooltip('Thêm chức năng').hitTestable().first);
        await _settle(t);
        await shot('2b-menu-mon');
        await t.scrollUntilVisible(find.text('Trả hàng'), 60, scrollable: find.descendant(of: find.byType(BottomSheet), matching: find.byType(Scrollable)).first);
        expect(_sees('Trả hàng'), isTrue);
        Navigator.of(t.element(find.byType(BottomSheet))).pop();
        await _settle(t);
        await t.tap(find.textContaining('Thanh toán').hitTestable().last);
        await _settle(t);
        await shot('3-thanh-toan');
        expect(_sees('Hoàn thành') || _sees('HOÀN TẤT'), isTrue);
      });
      FlutterError.onError = old;
      expect(overflows, isEmpty);
    }, timeout: const Timeout(Duration(seconds: 90)));
  }

  testWidgets('Màn ngang thấp 1024×552: vào bàn rồi về sơ đồ, chỉ có một sơ đồ và thấy bàn', (t) async {
    await run(t, const Size(1024, 552), 'ngang-thap', (visit, shot) async {
      await openTable(t);
      expect(_sees('Cà phê đen'), isTrue);
      expect(find.byType(PosResourceFloorScreen, skipOffstage: false), findsOneWidget);
      await t.tap(find.text('Sơ đồ bàn').hitTestable().first);
      await _settle(t);
      await shot('ve-so-do');
      expect(find.byType(PosResourceFloorScreen, skipOffstage: false), findsOneWidget);
      expect(find.descendant(of: find.byType(PosResourceFloorScreen), matching: find.text('Bàn 1')).hitTestable(), findsWidgets);
    });
  });

  // Phục vụ (gọi món, không thu tiền) không vào được màn Thanh toán: nút «Tạm tính» phải nằm ngay dưới giỏ, đúng theo quyền.
  const order = {'module': 'PosSell', 'canView': true, 'canCreate': true, 'canEdit': true};
  const cashier = {...order, 'canApprove': true};
  Map<String, Object?> printBill(bool may) => {'module': 'PosSellPrintBill', 'canView': true, 'canApprove': may};
  void allSent() => _lines = [{..._line, 'kitchenSentQty': 2}, {..._line2, 'kitchenSentQty': 3}];

  for (final (name, size) in const [
    ('dien thoai', Size(360, 720)), ('may dung', Size(800, 1280)), ('may ngang', Size(1280, 800)),
  ]) {
    testWidgets('Tam tinh: phuc vu duoc cap quyen thi co nut va bam duoc, $name', (t) async {
      _role = 'Waiter';
      _perms = [order, printBill(true)];
      _sellExtra = {'allowProvisionalBill': true};
      allSent();
      await run(t, size, 'tam-tinh-${size.width.round()}', (visit, shot) async {
        await openTable(t);
        await shot('don');
        expect(_sees('Gửi thu ngân') || _sees('Thanh toán'), isTrue);
        expect(find.text('Tạm tính').hitTestable(), findsOneWidget);
        await t.tap(find.text('Tạm tính').hitTestable());
        await _settle(t);
        expect(_billMarks, isNotEmpty, reason: 'máy chủ phải nhận yêu cầu tạm tính của bàn');
      });
    }, timeout: const Timeout(Duration(seconds: 90)));
  }

  for (final (name, may, shop) in const [('chua duoc cap quyen', false, true), ('cua hang tat tam tinh', true, false)]) {
    testWidgets('Tam tinh: phuc vu $name thi khong co nut', (t) async {
      _role = 'Waiter';
      _perms = [order, printBill(may)];
      _sellExtra = {'allowProvisionalBill': shop};
      allSent();
      await run(t, const Size(360, 720), 'khong-tam-tinh-$may', (visit, shot) async {
        await openTable(t);
        await shot('don');
        expect(_sees('Báo bếp') || _sees('Thanh toán') || _sees('Gửi thu ngân'), isTrue);
        expect(find.text('Tạm tính'), findsNothing);
      });
    }, timeout: const Timeout(Duration(seconds: 90)));
  }

  for (final may in const [true, false]) {
    testWidgets('Tam tinh: thu ngan ${may ? 'duoc' : 'khong duoc'} in, nut chi nam o man thanh toan', (t) async {
      _role = 'Cashier';
      _perms = [cashier, printBill(may)];
      _sellExtra = {'allowProvisionalBill': true};
      allSent();
      await run(t, const Size(360, 720), 'thu-ngan-tam-tinh-$may', (visit, shot) async {
        await openTable(t);
        expect(find.text('Tạm tính'), findsNothing, reason: 'dưới giỏ giữ như cũ với người thu tiền');
        await t.tap(find.textContaining('Thanh toán').hitTestable().last);
        await _settle(t);
        await shot('thanh-toan');
        expect(_sees('Hoàn thành') || _sees('HOÀN TẤT'), isTrue);
        expect(find.text('Tạm tính').hitTestable(), may ? findsOneWidget : findsNothing);
      });
    }, timeout: const Timeout(Duration(seconds: 90)));
  }

  testWidgets('F3 ở sơ đồ bàn vào ô tìm bàn; F4 khi đang bán mở bảng chọn khách', (t) async {
    await run(t, const Size(1280, 800), 'phim-tat', (visit, shot) async {
      await _settle(t);
      await t.sendKeyEvent(LogicalKeyboardKey.f3);
      await _settle(t);
      final field = t.widget<TextField>(find.ancestor(of: find.text('Tìm bàn'), matching: find.byType(TextField)).first);
      expect(field.focusNode!.hasFocus, isTrue);
      await t.tap(find.text('Bàn 1').first);
      await _settle(t);
      await t.sendKeyEvent(LogicalKeyboardKey.f4);
      await _settle(t);
      expect(find.text('Chọn khách hàng'), findsOneWidget);
    });
  }, timeout: const Timeout(Duration(seconds: 90)));

  List<String> notes() => [for (final n in NotificationOverlayManager().notifications) n.title];
  Map<String, Object?> one(int i) => {
        'id': 'x$i', 'productId': 'q$i', 'productName': 'Món số $i', 'productCode': 'M$i', 'qty': 1,
        'unitPrice': 10000, 'lineTotal': 10000, 'kitchenSentQty': 0,
      };

  for (final (device, size) in [('T1', const Size(1280, 800)), ('điện thoại', const Size(360, 720))]) {
    testWidgets('Đang giữ bàn, nơi khác sửa đơn: $device tự cập nhật món và tổng tiền, báo một lần', (t) async {
      await run(t, size, 'giu-sua-${size.width.toInt()}', (visit, shot) async {
        await openTable(t);
        _lines = [_line, _line2, one(9)];
        _version = 2;
        expect(await watch(t, 11), ['Bàn vừa có thay đổi']);
        await shot('them');
        expect(_sees('Món số 9'), isTrue);
        expect(_sees('195.000'), isTrue);
        _lines = [_line, one(9)];
        _version = 3;
        expect(await watch(t, 11), ['Bàn vừa có thay đổi']);
        expect(find.textContaining('Trà sữa trân châu'), findsNothing);
        // Chỉ nhả / lấy lại khóa (số phiên bản đổi, món giữ nguyên): không báo, không tải đi tải lại.
        _version = 4;
        _orderLoads = 0;
        expect(await watch(t, 21), isEmpty);
        expect(_orderLoads, lessThanOrEqualTo(1));
      });
    }, timeout: const Timeout(Duration(seconds: 90)));

    for (final status in ['Completed', 'Cancelled']) {
      testWidgets('Đang giữ bàn và mở màn thanh toán, nơi khác kết thúc đơn ($status): $device đóng đơn', (t) async {
        await run(t, size, 'giu-ket-thuc-$status-${size.width.toInt()}', (visit, shot) async {
          await openTable(t);
          await t.tap(find.textContaining('Thanh toán').hitTestable().last);
          await _settle(t);
          expect(_sees('Hoàn thành') || _sees('HOÀN TẤT'), isTrue);
          _orderStatus = status;
          expect(await watch(t, 11), [status == 'Completed' ? 'Đơn đã thanh toán' : 'Đơn không còn tạm']);
          await shot('sau');
          expect(find.textContaining('Trà sữa trân châu'), findsNothing);
          expect(_sees('Hoàn thành') || _sees('HOÀN TẤT'), isFalse);
        });
      }, timeout: const Timeout(Duration(seconds: 90)));
    }
  }

  testWidgets('Món đang nhập chưa lưu được thì không bị bản trên máy chủ đè mất', (t) async {
    await run(t, const Size(1280, 800), 'giu-dang-nhap', (visit, shot) async {
      await openTable(t);
      _saveFails = true;
      await t.tap(find.text('Thực đơn').hitTestable().first);
      await _settle(t);
      await t.tap(find.text('Cà phê đen').hitTestable().first);
      await _settle(t);
      expect(_sees('210.000'), isTrue);
      _lines = [_line2];
      _version = 2;
      await watch(t, 11);
      expect(_sees('210.000'), isTrue);
    });
  }, timeout: const Timeout(Duration(seconds: 90)));

  testWidgets('Đồng hồ máy bán nhanh 5 phút: bàn máy khác đang mở không bị giành quyền', (t) async {
    _heldElsewhere = true;
    _serverAhead = const Duration(minutes: -5);
    await run(t, const Size(1280, 800), 'lech-gio', (visit, shot) async {
      await openTable(t);
      await watch(t, 11);
      expect(_sees('Đang mở trên máy khác'), isTrue);
      expect(_forcedLocks, 0);
    });
  }, timeout: const Timeout(Duration(seconds: 90)));

  testWidgets('Thêm món vào đơn vừa được thu ở máy khác: báo món chưa lưu, không im lặng', (t) async {
    await run(t, const Size(1280, 800), 'them-sau-thu', (visit, shot) async {
      await openTable(t);
      await t.tap(find.text('Thực đơn').hitTestable().first);
      await watch(t, 47); // hết 45 giây ân hạn khóa bàn: lượt lưu sau phải xin khóa lại
      _orderStatus = 'Completed';
      await t.tap(find.text('Cà phê đen').hitTestable().first);
      final said = <String>{};
      for (var i = 0; i < 5; i++) {
        await t.pump(const Duration(seconds: 1));
        await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 40)));
        said.addAll([for (final n in NotificationOverlayManager().notifications) n.message]);
      }
      await _settle(t);
      expect(said.join(' | '), contains('chưa được lưu'));
      expect(find.textContaining('Trà sữa trân châu'), findsNothing);
    });
  }, timeout: const Timeout(Duration(seconds: 90)));

  testWidgets('Đã rời bàn rồi máy khác vào sửa: ghi rõ đang mở trên máy khác, không phải «Tạm rời»', (t) async {
    await run(t, const Size(1280, 800), 'roi-roi-khac-vao', (visit, shot) async {
      await openTable(t);
      await t.tap(find.text('Sơ đồ bàn').hitTestable().first);
      await _settle(t);
      expect(find.text('Tạm rời · bấm để mở lại'), findsOneWidget);
      _heldElsewhere = true;
      await watch(t, 11);
      await shot('sau');
      expect(find.text('Tạm rời · bấm để mở lại'), findsNothing);
      expect(find.text('Đang mở trên máy khác'), findsOneWidget);
      expect(find.text('Chọn bàn khác'), findsNothing);
    });
  }, timeout: const Timeout(Duration(seconds: 90)));

  testWidgets('Bấm đúp «Hoàn tất» khi còn món chưa báo bếp: hộp nhắc không bị cú chạm thứ hai đóng mất', (t) async {
    await run(t, const Size(1280, 800), 'bam-dup', (visit, shot) async {
      await openTable(t);
      await t.tap(find.textContaining('Thanh toán').hitTestable().last);
      await _settle(t);
      // App bỏ qua lần bấm trong 0,7 giây đầu của màn thanh toán.
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 800)));
      final done = t.getCenter(find.textContaining('HOÀN TẤT').hitTestable().first);
      await t.tapAt(done);
      await _settle(t);
      await shot('hop');
      expect(find.text('Vẫn thanh toán'), findsOneWidget);
      await t.tapAt(done);
      await _settle(t);
      await shot('sau');
      expect(find.text('Vẫn thanh toán'), findsOneWidget);
      await t.tap(find.text('Quay lại'));
      await _settle(t);
    });
  }, timeout: const Timeout(Duration(seconds: 90)));

  testWidgets('Mở bàn chưa gọi món rồi rời thẳng màn bán: bàn về trống; bàn có món thì chỉ nhả khóa', (t) async {
    await run(t, const Size(1280, 800), 've-trang-chu', (visit, shot) async {
      _emptySeat = true;
      _lines = [];
      await openTable(t);
      _seatCalls.clear();
      visit.value++;
      await _settle(t);
      expect(_seatCalls, ['trả trống']);

      _emptySeat = false;
      _lines = [_line, _line2];
      visit.value++;
      await openTable(t);
      expect(_sees('Trà sữa trân châu'), isTrue);
      _seatCalls.clear();
      visit.value++;
      await _settle(t);
      expect(_seatCalls, ['nhả khóa']);
    });
  }, timeout: const Timeout(Duration(seconds: 90)));

  testWidgets('App bị tắt ngang lúc bàn chưa có món: mở lại thì bàn về trống, trừ khi có món hoặc máy khác giữ', (t) async {
    await run(t, const Size(1280, 800), 'tat-ngang', (visit, shot) async {
      await _settle(t);
      Future<List<String>> reopen() async {
        visit.value++;
        await _settle(t);
        (await SharedPreferences.getInstance()).setString('pos_last_open_seat_v1', 't1');
        _seatCalls.clear();
        visit.value++;
        await _settle(t);
        return List.of(_seatCalls);
      }

      expect(await reopen(), isEmpty, reason: 'bàn còn món');
      _emptySeat = true;
      _lines = [];
      _heldElsewhere = true;
      expect(await reopen(), isEmpty, reason: 'máy khác đang giữ');
      _heldElsewhere = false;
      expect(await reopen(), ['trả trống']);
    });
  }, timeout: const Timeout(Duration(seconds: 90)));

  testWidgets('Đơn đang hiện được máy khác chuyển bàn: đầu đơn đổi sang bàn mới, món giữ nguyên', (t) async {
    await run(t, const Size(1280, 800), 'chuyen-ban', (visit, shot) async {
      await openTable(t);
      await t.tap(find.text('Sơ đồ bàn').hitTestable().first);
      await _settle(t);
      _movedTo = 'Bàn 99';
      await watch(t, 11);
      await shot('sau');
      expect(find.textContaining('Bàn 99'), findsWidgets);
      expect(_sees('Trà sữa trân châu'), isTrue);
    });
  }, timeout: const Timeout(Duration(seconds: 90)));

  testWidgets('Vào lại bàn từng rời, máy khác thu tiền: về sơ đồ thì sơ đồ tải lại ngay, không giữ số cũ', (t) async {
    await run(t, const Size(1280, 800), 'vao-lai-roi-thu', (visit, shot) async {
      await openTable(t);
      await t.tap(find.text('Sơ đồ bàn').hitTestable().first);
      await _settle(t);
      _heldElsewhere = true;
      await watch(t, 2);
      await openTable(t);
      expect(find.text('Đang mở trên máy khác'), findsOneWidget);
      // Máy kia thu xong; vòng đồng bộ đưa máy này về sơ đồ.
      final before = _floorBranches.length;
      _orderStatus = 'Completed';
      await watch(t, 12);
      expect(find.text('Đang mở trên máy khác'), findsNothing);
      expect(_floorBranches.length, greaterThan(before), reason: 'sơ đồ đang hiện phải tự tải lại');
    });
  }, timeout: const Timeout(Duration(seconds: 90)));

  testWidgets('Đã rời bàn về sơ đồ: đơn được thu ở máy khác thì cột đơn tự dọn, không báo', (t) async {
    await run(t, const Size(1280, 800), 'roi-ban', (visit, shot) async {
      await openTable(t);
      expect(find.text('Chọn bàn khác'), findsOneWidget);
      await t.tap(find.text('Sơ đồ bàn').hitTestable().first);
      await _settle(t);
      expect(_sees('Trà sữa trân châu'), isTrue);
      // Rời rồi: chỉ còn lối mở lại, không còn nút rời bàn bấm vào không có gì xảy ra.
      expect(find.text('Chọn bàn khác'), findsNothing);
      expect(find.text('Tạm rời · bấm để mở lại'), findsOneWidget);
      _orderStatus = 'Completed';
      expect(await watch(t, 11), isEmpty);
      await shot('sau');
      expect(find.textContaining('Trà sữa trân châu'), findsNothing);
    });
  }, timeout: const Timeout(Duration(seconds: 90)));

  for (final (device, size) in [('T1', const Size(1280, 800)), ('điện thoại', const Size(360, 720))]) {
    for (final status in ['Completed', 'Cancelled']) {
      testWidgets('Đang xem bàn mở trên máy khác, máy đó kết thúc đơn ($status): $device tự đóng đơn', (t) async {
        _heldElsewhere = true;
        await run(t, size, 'xem-roi-ket-thuc-$status-${size.width.toInt()}', (visit, shot) async {
          await openTable(t);
          expect(_sees('Trà sữa trân châu'), isTrue);
          expect(_sees(size.width > 700 ? 'Đang mở trên máy khác' : 'Chỉ xem'), isTrue);

          _orderStatus = status;
          _looseOrder = {
            'id': 'tmp1', 'orderNo': 'TMP01', 'status': 'Draft', 'invoiceSlot': 1, 'lineCount': 1, 'total': 10000,
            'subTotal': 10000, 'lines': [_line], 'lockVersion': 1,
          };
          final told = <String>{};
          Future<void> wait11s() async {
            for (var i = 0; i < 11; i++) {
              await t.pump(const Duration(seconds: 1));
              await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 40)));
              told.addAll([for (final n in NotificationOverlayManager().notifications) '${identityHashCode(n)} ${n.title}']);
            }
            await _settle(t);
          }

          await wait11s();
          await shot('sau');
          expect(find.textContaining('Trà sữa trân châu'), findsNothing);
          // Về sơ đồ, không ở lại màn chọn món của một hóa đơn khác.
          expect(find.text('Trống').hitTestable().evaluate().isNotEmpty || find.textContaining('Bàn 1').hitTestable().evaluate().isNotEmpty, isTrue);
          expect(find.text('Chọn món').hitTestable(), findsNothing);
          expect(find.textContaining('Đang mở trên máy khác'), findsNothing);
          // Vòng sau nạp lại hóa đơn tạm máy này đang làm dở trước khi mở bàn.
          await wait11s();
          await shot('tam');
          if (size.width > 700) expect(_sees('TMP01'), isTrue);
          expect([for (final x in told) x.substring(x.indexOf(' ') + 1)].where((x) => x.startsWith('Đơn ')).toList(),
              [status == 'Completed' ? 'Đơn đã thanh toán' : 'Đơn không còn tạm'], reason: 'báo rõ, chỉ một lần');
        });
      }, timeout: const Timeout(Duration(seconds: 90)));
    }
  }

  // Điện thoại xoay ngang vẫn là bố cục điện thoại, phiếu chọn giữ nguyên; máy màn dài (ngang từ 1.024) thì sang bố cục chia đôi.
  for (final (how, doc, ngang, twice) in [
    ('xoay ngang điện thoại màn dài', const Size(540, 1200), const Size(1200, 540), false),
    ('bấm đúp «Thêm vào bàn»', const Size(390, 844), const Size(844, 390), true),
  ]) {
    testWidgets('Đang chọn món mà $how: món vào đơn đúng một lần, vẫn ở bàn đó', (t) async {
      _fullCatalog = true;
      await run(t, doc, 'chon-mon', (visit, shot) async {
        await openTable(t);
        await t.tap(find.text('Chọn món').hitTestable().first);
        await _settle(t);
        for (var i = 0; i < 2; i++) {
          await t.tap(find.text('Cà phê đen').hitTestable().last);
          await _settle(t);
        }
        expect(_sees('Thêm vào bàn'), isTrue);
        if (twice) {
          final add = t.getCenter(find.text('Thêm vào bàn').hitTestable());
          await t.tapAt(add);
          await t.tapAt(add);
        } else {
          t.view.physicalSize = ngang;
        }
        await _settle(t);
        await _settle(t);
        expect(_sees('Thêm vào bàn'), isFalse);
        expect(_sees('Bàn 1'), isTrue, reason: 'bị đưa về sơ đồ bàn');
        expect(_savedQty['p1'], 4, reason: 'đơn có sẵn 2, chọn thêm 2');
        if (twice) return;
        t.view.physicalSize = doc;
        await _settle(t);
        expect(_sees('Thêm vào bàn'), isFalse, reason: 'xoay lại thì không còn phiếu chọn cũ');
        expect(_sees('Bàn 1') && _sees('Cà phê đen'), isTrue);
        expect(_savedQty['p1'], 4);
      });
    }, timeout: const Timeout(Duration(seconds: 90)));
  }

  testWidgets('Bấm đúp thùng rác chỉ xóa một món, chạm thông báo thì món quay lại đúng chỗ', (t) async {
    _lines = [one(1), one(2), one(3)];
    await run(t, const Size(1280, 800), 'xoa', (visit, shot) async {
      await openTable(t);
      int left() => find.textContaining('Món số').hitTestable().evaluate().length;
      double top(int i) => t.getTopLeft(find.text('Món số $i').hitTestable()).dy;
      expect(left(), 3);
      final before = [for (var i = 1; i <= 3; i++) top(i)];
      final spot = t.getCenter(find.byIcon(Icons.delete_rounded).hitTestable().first);
      await t.tapAt(spot);
      await t.pump(const Duration(milliseconds: 60));
      await t.tapAt(spot);
      await t.pump(const Duration(milliseconds: 60));
      expect(left(), 2);
      final n = NotificationOverlayManager().notifications.first;
      expect(n.title, startsWith('Đã xóa'));
      n.onTap!();
      await _settle(t);
      expect([for (var i = 1; i <= 3; i++) top(i)], before);
    });
  }, timeout: const Timeout(Duration(seconds: 90)));

  testWidgets('Trả hàng từ nút ⋯: trả 1 trong 2 phần, món chưa báo bếp không nói tới phiếu', (t) async {
    await run(t, const Size(1280, 800), 'tra-hang', (visit, shot) async {
      await openTable(t);
      final row = t.getCenter(find.text('Cà phê đen').hitTestable().last).dy;
      final dots = find.byTooltip('Thêm chức năng').hitTestable();
      final i = [for (final e in dots.evaluate()) (t.getCenter(find.byWidget(e.widget)).dy - row).abs()];
      await t.tap(dots.at(i.indexOf(i.reduce((a, b) => a < b ? a : b))));
      await _settle(t);
      await t.tap(find.text('Trả hàng'));
      await _settle(t);
      await shot('hop-tra-hang');
      expect(find.text('Xác nhận in phiếu'), findsNothing);
      await t.tap(find.widgetWithText(FilledButton, 'Trả hàng'));
      await _settle(t);
      expect(notes(), contains('Đã trả hàng'));
      expect(_sees('160.000'), isTrue, reason: '185.000 trừ một ly 25.000');
    });
  }, timeout: const Timeout(Duration(seconds: 90)));

  for (final (name, extra, labels) in [
    ('không báo bếp thì không dòng nào mang nhãn bếp', const <String, Object?>{}, 0),
    ('bật báo bếp thì chỉ món mang nhãn, giờ hát thì không', const <String, Object?>{'extraJson': '{"invoiceActionButton":"kitchen"}'}, 1),
  ]) {
    testWidgets('Karaoke: $name', (t) async {
      _profile = 'roomHourly';
      _sellExtra = extra;
      _lines = [
        _line,
        {'id': 'l3', 'productId': 'p3', 'productName': 'Giờ hát phòng VIP', 'productCode': 'GH', 'qty': 1, 'unitPrice': 200000, 'lineTotal': 200000, 'kitchenSentQty': 0},
      ];
      for (final size in const [Size(1280, 800), Size(360, 780)]) {
        await run(t, size, 'karaoke-${size.width.round()}-$labels', (visit, shot) async {
          await openTable(t);
          await shot('gio');
          expect(_sees('Giờ hát phòng VIP'), isTrue);
          expect(find.text('Chưa báo bếp').evaluate().length, labels, reason: '$size');
          expect(find.text('Đã báo bếp'), findsNothing);
        });
      }
    }, timeout: const Timeout(Duration(seconds: 90)));
  }

  testWidgets('Nhãn báo bếp dài hơn tiếng Việt vẫn nằm gọn trong cột tên món', (t) async {
    addTearDown(() => AppLocale.setLanguageCode('vi'));
    _sellExtra = const {'extraJson': '{"invoiceActionButton":"kitchen"}'};
    for (final (lang, label) in const [('en', 'Not sent to kitchen')]) {
      AppLocale.setLanguageCode(lang);
      for (final size in const [Size(1280, 800), Size(1024, 600), Size(960, 540)]) {
        // Có hàng tràn khung thì lượt dựng tự báo hỏng.
        await run(t, size, 'nhan-bep-$lang-${size.width.round()}', (visit, shot) async {
          await _settle(t);
          await t.tap(find.textContaining(RegExp(r'^(Bàn|Table) 1$')).first);
          await _settle(t);
          await shot('gio');
          expect(find.text(label), findsWidgets, reason: '$lang $size');
        });
      }
    }
  }, timeout: const Timeout(Duration(seconds: 120)));

  /// Chữ «bàn» đang hiện trên màn: chữ, gợi ý nút, thông báo.
  Set<String> tableWords() {
    final word = RegExp(r'(?<!\p{L})bàn(?!\p{L}| phím)', unicode: true, caseSensitive: false);
    return {
      for (final e in find.byType(RichText).evaluate()) (e.widget as RichText).text.toPlainText(),
      for (final e in find.byType(Tooltip).evaluate()) (e.widget as Tooltip).message ?? '',
      for (final n in NotificationOverlayManager().notifications) ...[n.title, n.message],
    }.where(word.hasMatch).toSet();
  }

  for (final (profile, seat) in [
    ('roomHourly', 'Phòng 1'), ('hotel', 'Phòng 1'), ('salon', 'Ghế 1'),
    ('restaurant', 'Bàn 1'), // đối chứng: đúng các màn này ở quán ăn có chữ «bàn»
  ]) {
    for (final (device, size) in [('T1', const Size(1280, 800)), ('điện thoại', const Size(360, 720))]) {
      testWidgets('Gọi tên ô: ngành $profile trên $device, từ sơ đồ tới lúc máy khác giữ', (t) async {
        _profile = profile;
        _seat = seat;
        final said = <String, Set<String>>{};
        await run(t, size, 'goi-ten-$profile-${size.width.toInt()}', (visit, shot) async {
          Future<void> look(String at) async {
            await shot(at);
            said[at] = tableWords();
          }

          await _settle(t);
          await look('1-so-do');
          await openTable(t);
          await look('2-don');
          await t.tap(find.byTooltip('Menu').hitTestable().first);
          await _settle(t);
          await look('3-menu');
          Navigator.of(t.element(find.byTooltip('Menu').first), rootNavigator: true).maybePop();
          await _settle(t);
          _lines = [_line, _line2, one(9)];
          _version = 2;
          for (var i = 0; i < 11 && said['4-noi-khac-sua'] == null; i++) {
            await t.pump(const Duration(seconds: 1));
            await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 40)));
            if (NotificationOverlayManager().notifications.isNotEmpty) await look('4-noi-khac-sua');
          }
          expect(said['4-noi-khac-sua'], isNotNull, reason: 'phải báo đơn vừa đổi');
          await _settle(t);

          _heldElsewhere = true;
          visit.value++;
          await _settle(t);
          visit.value++;
          await openTable(t);
          await look('5-chi-xem');
          final chip = find.textContaining(size.width > 700 ? 'Đang mở trên máy khác' : 'Chỉ xem').hitTestable();
          expect(chip, findsWidgets);
          await t.tap(chip.first);
          await _settle(t);
          await look('6-hoi-may-khac');
        });
        if (profile == 'restaurant') {
          expect([for (final e in said.entries) if (e.value.isEmpty) e.key], isEmpty, reason: 'mọi bước ở quán ăn đều có chữ «bàn»');
        } else {
          expect({for (final e in said.entries) if (e.value.isNotEmpty) e.key: e.value}, isEmpty);
        }
      }, timeout: const Timeout(Duration(seconds: 90)));
    }
  }

  for (final (device, size) in [('máy 1024×600', const Size(1024, 552)), ('T1', const Size(1280, 800))]) {
    testWidgets('Xem bàn máy khác đang giữ trên $device: đầu giỏ vẫn đọc trọn tên bàn', (t) async {
      await run(t, size, 'ten-ban-bi-giu-${size.width.toInt()}', (visit, shot) async {
        _heldElsewhere = true;
        visit.value++;
        await _settle(t);
        visit.value++;
        await openTable(t);
        await shot('chi-xem');
        final chip = find.textContaining('Đang mở trên máy khác').hitTestable();
        expect(chip, findsOneWidget);
        final name = find.descendant(
          of: find.ancestor(of: chip, matching: find.byType(LayoutBuilder)).first,
          matching: find.textContaining('Bàn 1'),
        );
        expect(name, findsOneWidget);
        final line = t.renderObject<RenderParagraph>(find.descendant(of: name, matching: find.byType(RichText)));
        expect(line.didExceedMaxLines, isFalse, reason: 'tên bàn bị cắt, chỉ còn ${line.size.width.round()} px');
      });
    });
  }

  for (final (profile, seat, word) in const [
    ('restaurant', 'Bàn 1', 'bàn'), ('roomHourly', 'Phòng 1', 'phòng'), ('salon', 'Ghế 1', 'ghế'),
  ]) {
    testWidgets('Rời $word mà chưa nhả được khóa, rồi muốn sửa tiếp: làm đúng lời nhắc là sửa được', (t) async {
      _profile = profile;
      _seat = seat;
      _unlockFails = true;
      await run(t, const Size(1280, 800), 'roi-nhac-$profile', (visit, shot) async {
        await openTable(t);
        await t.tap(find.text('Sơ đồ $word').hitTestable().first);
        final said = <String>{};
        for (var i = 0; i < 12 && said.isEmpty; i++) {
          await t.pump(const Duration(seconds: 1));
          await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 40)));
          said.addAll([for (final n in NotificationOverlayManager().notifications) n.message]);
        }
        await shot('chua-nha-khoa');
        expect(said, {'Đã về sơ đồ — máy khác vẫn báo đang sửa thì đợi khoảng 1 phút rồi chạm lại vào $word'});

        NotificationOverlayManager().clear();
        await t.tap(find.widgetWithText(TextField, 'Ghi chú đơn hàng'));
        await _settle(t);
        await shot('cham-ghi-chu');
        expect([for (final n in NotificationOverlayManager().notifications) n.message], ['Chạm lại vào $word trên sơ đồ để sửa']);

        NotificationOverlayManager().clear();
        await openTable(t);
        await t.tap(find.byIcon(Icons.add_rounded).hitTestable().first);
        await _settle(t);
        await shot('sua-tiep');
        expect(find.text('Tạm rời · bấm để mở lại'), findsNothing);
        expect([for (final n in NotificationOverlayManager().notifications) n.title], isNot(contains('Chỉ xem')));
      });
    }, timeout: const Timeout(Duration(seconds: 90)));
  }

  testWidgets('F9 mở thanh toán; F4 khi hộp thoại đang mở không mở chồng; voucher trống có nhắc', (t) async {
    await run(t, const Size(1280, 800), 'phim-f9', (visit, shot) async {
      await openTable(t);
      await t.sendKeyEvent(LogicalKeyboardKey.f4);
      await _settle(t);
      await t.sendKeyEvent(LogicalKeyboardKey.f4);
      await _settle(t);
      expect(find.text('Chọn khách hàng'), findsOneWidget);
      Navigator.of(t.element(find.text('Chọn khách hàng'))).pop();
      await _settle(t);
      await t.sendKeyEvent(LogicalKeyboardKey.f9);
      await _settle(t);
      expect(_sees('HOÀN TẤT'), isTrue);
      await t.tap(find.text('Áp dụng').hitTestable().first);
      await t.pump();
      expect(notes(), contains('Voucher'));
      await t.pump(const Duration(seconds: 1));
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 500)));
      await t.tap(find.textContaining('HOÀN TẤT').hitTestable().last);
      await _settle(t);
      await shot('chua-bao-bep');
      expect(_sees('chưa báo bếp'), isTrue, reason: 'phải hỏi trước khi thanh toán');
      expect(find.text('Quay lại'), findsOneWidget);
    });
  }, timeout: const Timeout(Duration(seconds: 90)));

  /// Bấm «Thanh toán» → «Hoàn tất» → «Vẫn thanh toán» (món chưa báo bếp).
  Future<void> payNow(WidgetTester t) async {
    await t.sendKeyEvent(LogicalKeyboardKey.f9);
    await _settle(t);
    await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 800)));
    await t.tap(find.textContaining('HOÀN TẤT').hitTestable().last);
    await _settle(t);
    _productCalls.clear();
    _ot1Calls.clear();
    await t.tap(find.text('Vẫn thanh toán').hitTestable());
    await _settle(t);
  }

  testWidgets('Thu tiền: xem lại tồn cả giỏ bằng một lệnh, không hỏi từng món rồi mới ghi đơn', (t) async {
    _sellExtra = {'allowNegativeStock': false};
    _fullCatalog = true;
    await run(t, const Size(1280, 800), 'thu-mot-lenh', (visit, shot) async {
      await openTable(t);
      await payNow(t);
      final single = [for (final c in _productCalls) if (!c.startsWith('ids ')) c];
      if (_newServer) {
        expect([for (final c in _productCalls) if (c.startsWith('ids ')) (c.substring(4).split(',')..sort()).join(',')], ['p1,p2']);
        expect(single, isEmpty);
      } else {
        // Máy chủ bản cũ: đã biết không có lệnh gộp thì hỏi riêng, mỗi món đúng một lệnh.
        expect(single.toSet().length, single.length);
        expect([for (final c in single) if (c.contains('/')) c], isEmpty);
      }
      expect(_ot1Calls, contains('PUT'));
    });
  }, timeout: const Timeout(Duration(seconds: 90)));

  testWidgets('Thu tiền khi máy khác vừa bán hết món: chặn lại, báo hết hàng, không ghi đơn', (t) async {
    if (!_newServer) return;
    _sellExtra = {'allowNegativeStock': false};
    _fullCatalog = true;
    await run(t, const Size(1280, 800), 'thu-het-hang', (visit, shot) async {
      await openTable(t);
      _freshQty = 0;
      await payNow(t);
      expect(_ot1Calls, isNot(contains('PUT')));
      expect(notes(), contains('Hết hàng'));
    });
  }, timeout: const Timeout(Duration(seconds: 90)));

  testWidgets('Thu tiền khi đơn vị tính vừa đổi tên: vẫn một lệnh, không hỏi lẻ món đó', (t) async {
    if (!_newServer) return;
    _sellExtra = {'allowNegativeStock': false};
    _fullCatalog = true;
    await run(t, const Size(1280, 800), 'thu-doi-dvt', (visit, shot) async {
      await openTable(t);
      _freshUnit = 'Cốc';
      await payNow(t);
      expect([for (final c in _productCalls) if (!c.startsWith('ids ')) c], isEmpty);
      expect(_ot1Calls, contains('PUT'));
    });
  }, timeout: const Timeout(Duration(seconds: 90)));

  testWidgets('Thu tiền có món vừa ngừng bán: chỉ hỏi riêng món đó, vẫn ghi đơn', (t) async {
    if (!_newServer) return;
    _sellExtra = {'allowNegativeStock': false};
    _fullCatalog = true;
    await run(t, const Size(1280, 800), 'thu-ngung-ban', (visit, shot) async {
      await openTable(t);
      _goneId = 'p2';
      await payNow(t);
      expect([for (final c in _productCalls) if (!c.startsWith('ids ')) c], ['p2']);
      expect(_ot1Calls, contains('PUT'));
    });
  }, timeout: const Timeout(Duration(seconds: 90)));

  testWidgets('Thu tiền mà lệnh xem lại tồn hỏng: không hỏi lại từng món, vẫn ghi đơn', (t) async {
    if (!_newServer) return;
    _sellExtra = {'allowNegativeStock': false};
    _fullCatalog = true;
    await run(t, const Size(1280, 800), 'thu-hong-lenh', (visit, shot) async {
      await openTable(t);
      _idsFail = true;
      await payNow(t);
      expect([for (final c in _productCalls) if (!c.startsWith('ids ')) c], isEmpty);
      expect(_ot1Calls, contains('PUT'));
    });
  }, timeout: const Timeout(Duration(seconds: 90)));

  /// Kho [stock] lon bia. Đơn đã lưu lên bàn (máy chủ giữ chỗ cả phần trong combo) gồm bia bán theo [unit]
  /// và một combo có 1 lon.
  void beerOrder(String unit, {required int stock, required int held}) {
    _sellExtra = {'allowNegativeStock': false};
    _items = [
      {
        'id': 'b1', 'productCode': 'BIA', 'name': 'Bia lon', 'categoryId': 'c0', 'basePrice': 15000, 'onHandQty': stock,
        'reservedQty': held, 'productType': 'Goods', 'isActive': true, 'isDirectSale': true, 'baseUnitName': 'Lon',
        'units': [
          {'id': 'lon', 'unitName': 'Lon', 'conversionRate': 1, 'basePrice': 15000, 'isDirectSale': true, 'isBaseUnit': true},
          {'id': 'thung', 'unitName': 'Thùng', 'conversionRate': 24, 'basePrice': 330000, 'isDirectSale': true, 'isBaseUnit': false},
        ],
        'variants': const [],
      },
      {
        'id': 'k1', 'productCode': 'KM', 'name': 'Combo nhậu', 'categoryId': 'c0', 'basePrice': 40000, 'onHandQty': 0,
        'sellableQty': stock, 'productType': 'Combo', 'isActive': true, 'isDirectSale': true, 'baseUnitName': 'Phần',
        'units': const [], 'variants': const [],
        'comboLines': [
          {'componentProductId': 'b1', 'componentProductName': 'Bia lon', 'qty': 1, 'componentOnHandQty': stock, 'componentProductType': 'Goods', 'trackStock': true},
        ],
      },
    ];
    _lines = [
      {'id': 'l1', 'productId': 'b1', 'productName': 'Bia lon', 'productCode': 'BIA', 'qty': 1, 'unitId': unit == 'Lon' ? 'lon' : 'thung', 'unitName': unit, 'unitPrice': 15000, 'lineTotal': 15000, 'kitchenSentQty': 0},
      {'id': 'l2', 'productId': 'k1', 'productName': 'Combo nhậu', 'productCode': 'KM', 'qty': 1, 'unitName': 'Phần', 'unitPrice': 40000, 'lineTotal': 40000, 'kitchenSentQty': 0},
    ];
  }

  for (final (name, unit, stock, held, ok) in const [
    ('thung vua du 25 lon', 'Thùng', 25, 25, true),
    ('thung chi con 24 lon', 'Thùng', 24, 24, false),
    ('thung khi ban khac giu 3 lon', 'Thùng', 27, 28, false),
    ('le vua du 2 lon', 'Lon', 2, 2, true),
    ('le chi con 1 lon', 'Lon', 1, 1, false),
  ]) {
    testWidgets('Ton combo: $name', (t) async {
      if (!_newServer) return;
      beerOrder(unit, stock: stock, held: held);
      await t.runAsync(PosSellCatalogCache.instance.invalidateLast);
      await run(t, const Size(1280, 800), 'ton-combo-$unit-$stock', (visit, shot) async {
        await openTable(t);
        expect(_sees('Combo nhậu'), isTrue);
        await payNow(t);
        await shot('thu');
        expect(_ot1Calls.contains('PUT'), ok, reason: '${notes()}');
        if (!ok) expect(notes().any((n) => n.startsWith('Không đủ tồn') || n == 'Hết hàng'), isTrue, reason: '${notes()}');
      });
    }, timeout: const Timeout(Duration(seconds: 90)));
  }

  for (final (name, tracks, ok) in const [
    ('mon che bien ton 0 thi may chu tru nguyen lieu, van thu duoc', false, true),
    ('hang thuong ton 0 thi chan', true, false),
  ]) {
    testWidgets('Ton combo: thanh phan la $name', (t) async {
      if (!_newServer) return;
      beerOrder('Lon', stock: 0, held: 0);
      _lines = [_lines.last];
      final combo = _items!.last;
      (combo['comboLines'] as List).single['trackStock'] = tracks;
      combo['sellableQty'] = tracks ? 0 : 999999999;
      await t.runAsync(PosSellCatalogCache.instance.invalidateLast);
      await run(t, const Size(1280, 800), 'combo-che-bien-$tracks', (visit, shot) async {
        await openTable(t);
        await payNow(t);
        await shot('thu');
        expect(_ot1Calls.contains('PUT'), ok, reason: '${notes()}');
        expect(notes().contains('Không đủ tồn combo'), !ok, reason: '${notes()}');
      });
    }, timeout: const Timeout(Duration(seconds: 90)));
  }

  for (final stock in const [0, 5]) {
    testWidgets('Ton combo: the combo tren thuc don ghi ton theo thanh phan, con $stock', (t) async {
      if (!_newServer) return;
      beerOrder('Lon', stock: stock, held: 0);
      _lines = [_lines.first];
      await t.runAsync(PosSellCatalogCache.instance.invalidateLast);
      await run(t, const Size(1280, 800), 'the-combo-$stock', (visit, shot) async {
        await openTable(t);
        await shot('luoi');
        // Bia và combo (cửa hàng không giữ tồn riêng cho combo): hết bia thì cả hai thẻ cùng báo hết.
        expect(find.text('Tồn $stock'), findsNWidgets(2));
      });
    }, timeout: const Timeout(Duration(seconds: 90)));
  }

  /// Kho đổi tồn bia / bột (máy khác bán, nhập hàng, kiểm kho): máy chủ chỉ báo tồn mới của thành phần.
  for (final (name, from, to) in const [('het roi nhap lai', 0, 5), ('dang con roi het', 5, 0)]) {
    testWidgets('Ton combo: thanh phan $name thi combo va mon dinh luong doi theo', (t) async {
      if (!_newServer) return;
      beerOrder('Lon', stock: from, held: 0);
      _lines = [_lines.first];
      _items!.add({
        'id': 'm1', 'productCode': 'BANH', 'name': 'Bánh mì', 'categoryId': 'c0', 'basePrice': 30000, 'onHandQty': 0,
        'sellableQty': from, 'productType': 'Goods', 'isActive': true, 'isDirectSale': true, 'baseUnitName': 'Cái',
        'units': const [], 'variants': const [],
        'recipeLines': [
          {'componentProductId': 'bot', 'componentProductName': 'Bột', 'qty': 100, 'componentOnHandQty': from * 100},
        ],
      });
      _items!.add({
        'id': 'k2', 'productCode': 'KM2', 'name': 'Combo sáng', 'categoryId': 'c0', 'basePrice': 50000, 'onHandQty': 0,
        'sellableQty': from, 'productType': 'Combo', 'isActive': true, 'isDirectSale': true, 'baseUnitName': 'Phần',
        'units': const [], 'variants': const [],
        'comboLines': [
          {'componentProductId': 'm1', 'componentProductName': 'Bánh mì', 'qty': 1, 'componentOnHandQty': 0, 'componentProductType': 'Goods', 'trackStock': false},
        ],
        'stockNeeds': [
          {'componentProductId': 'bot', 'componentProductName': 'Bột', 'qty': 100, 'componentOnHandQty': from * 100, 'componentProductType': 'Material'},
        ],
      });
      _stockDelta = {'b1': to, 'bot': to * 100};
      await t.runAsync(PosSellCatalogCache.instance.invalidateLast);
      await run(t, const Size(1280, 800), 'kho-doi-$from-$to', (visit, shot) async {
        await openTable(t);
        await t.pump(const Duration(seconds: 2));
        await _settle(t);
        await shot('luoi');
        expect(_stockDeltaAsked, isTrue);
        expect(find.text('Tồn $to'), findsNWidgets(3)); // hai combo + bánh; thẻ bia đổi theo chính nó
        for (final name in const ['Combo nhậu', 'Bánh mì', 'Combo sáng']) {
          await t.tap(find.text(name).hitTestable().first);
          await _settle(t);
          expect(find.text(name).evaluate().length > 1, to > 0, reason: '$name ${notes()}');
        }
        await t.runAsync(PosSellCatalogCache.instance.invalidateLast); // bỏ hẹn giờ ghi danh mục xuống máy
      });
    }, timeout: const Timeout(Duration(seconds: 90)));
  }

  testWidgets('Ton combo: mon dang trong gio cung theo kho vua nhap them', (t) async {
    if (!_newServer) return;
    beerOrder('Lon', stock: 2, held: 0); // 1 lon + 1 combo: vừa hết bia
    _stockDelta = {};
    await t.runAsync(PosSellCatalogCache.instance.invalidateLast);
    await run(t, const Size(1280, 800), 'gio-theo-kho', (visit, shot) async {
      await openTable(t);
      await t.pump(const Duration(seconds: 2));
      await _settle(t);
      final plus = find.byIcon(Icons.add_rounded).hitTestable();
      expect(plus, findsNWidgets(2));
      await t.tap(plus.first);
      await _settle(t);
      expect(notes().any((n) => n.startsWith('Không đủ tồn')), isTrue, reason: '${notes()}');
      await t.pump(const Duration(seconds: 8)); // báo lỗi tự tắt
      await _settle(t);

      _stockDelta = {'b1': 5};
      _itemDelta = [{..._items!.first, 'onHandQty': 5}];
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive); // mở lại app: lưới hỏi phần thay đổi
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await t.pump(const Duration(seconds: 2));
      await _settle(t);
      expect(find.text('Tồn 5'), findsWidgets);
      for (var i = 0; i < 2; i++) {
        await t.tap(plus.at(i));
        await _settle(t);
      }
      await shot('cong');
      expect(notes().where((n) => n.startsWith('Không đủ tồn') || n == 'Hết hàng'), isEmpty, reason: '${notes()}');
      expect(_sees('4 món'), isTrue);
      await t.runAsync(PosSellCatalogCache.instance.invalidateLast); // bỏ hẹn giờ ghi danh mục xuống máy
    });
  }, timeout: const Timeout(Duration(seconds: 90)));

  testWidgets('Ton combo: gio da co ca thung, kho het lon thi khong them duoc combo', (t) async {
    if (!_newServer) return;
    beerOrder('Thùng', stock: 24, held: 24);
    _lines = [_lines.first];
    await t.runAsync(PosSellCatalogCache.instance.invalidateLast);
    await run(t, const Size(1280, 800), 'them-combo', (visit, shot) async {
      await openTable(t);
      expect(find.text('Combo nhậu'), findsOneWidget); // chỉ có trên thực đơn
      await t.tap(find.text('Combo nhậu').hitTestable());
      await _settle(t);
      await shot('them');
      expect(notes(), contains('Không đủ tồn combo'));
      expect(find.text('Combo nhậu'), findsOneWidget);
    });
  }, timeout: const Timeout(Duration(seconds: 90)));

  /// Gõ bằng bàn phím số của app (như thu ngân), rồi «Xong».
  Future<void> type(WidgetTester t, Finder field, String keys) async {
    await t.tap(field);
    await _settle(t);
    expect(find.byType(BottomSheet), findsOneWidget, reason: 'bàn phím số phải mở');
    for (final k in keys.split('')) {
      await t.tap(find.descendant(of: find.byType(BottomSheet), matching: find.text(k)).last);
      await t.pump();
    }
    await t.tap(find.descendant(of: find.byType(BottomSheet), matching: find.text('Xong')));
    await _settle(t);
  }

  Finder pad(String title) =>
      find.byWidgetPredicate((w) => w is PosNoSoftKeyboardField && w.keypadTitle == title).hitTestable();
  List<String> paid(WidgetTester t) =>
      [for (final w in t.widgetList<PosNoSoftKeyboardField>(pad('Số tiền thanh toán'))) w.controller.text];

  testWidgets('Luồng tiền: chia nguồn tiền: CK tự nhận phần còn lại, trừ nguồn thứ ba; xóa nguồn thì tiền dồn về CK', (t) async {
    _banks = [
      for (final b in ['VCB', 'ACB'])
        {'id': b, 'accountName': 'AN', 'accountNumber': '00012345', 'bankCode': b, 'bankName': b, 'bankShortName': b},
    ];
    await run(t, const Size(1280, 800), 'chia-tien', (visit, shot) async {
      await openTable(t);
      await t.sendKeyEvent(LogicalKeyboardKey.f9);
      await _settle(t);
      expect(paid(t), ['185.000']);
      await t.tap(find.text('Tiền mặt + CK').hitTestable());
      await _settle(t);
      expect(paid(t), ['', '185.000']);
      await type(t, pad('Số tiền thanh toán').first, '50000');
      expect(paid(t), ['50.000', '135.000']);
      await t.tap(find.text('Thêm').hitTestable());
      await _settle(t);
      final keys = [
        for (final d in t.widgetList<DropdownButton<String>>(find.byType(DropdownButton<String>).hitTestable()))
          if (d.items!.any((i) => i.value == 'cash')) d.value,
      ];
      expect(keys.toSet().length, keys.length, reason: 'nguồn mới không trùng nguồn đang dùng: $keys');
      await type(t, pad('Số tiền thanh toán').last, '35000');
      await type(t, pad('Số tiền thanh toán').first, '60000');
      expect(paid(t), ['60.000', '90.000', '35.000']);
      await shot('ba-nguon');
      await t.tap(find.byIcon(Icons.close).hitTestable().last);
      await _settle(t);
      expect(paid(t), ['60.000', '125.000']);
      // Bỏ dòng CK: 60.000 là số khách đưa thật thu ngân vừa gõ, không được tự nâng lên.
      await t.tap(find.byIcon(Icons.close).hitTestable().last);
      await _settle(t);
      expect(paid(t), ['60.000']);
    });
  }, timeout: const Timeout(Duration(seconds: 90)));

  testWidgets('Luồng tiền: giảm 7,5% là 7,5% chứ không phải 75%', (t) async {
    await run(t, const Size(1280, 800), 'giam-le', (visit, shot) async {
      await openTable(t);
      await t.sendKeyEvent(LogicalKeyboardKey.f9);
      await _settle(t);
      await t.tap(find.text('%').hitTestable().first);
      await _settle(t);
      await shot('chon-phan-tram');
      await type(t, pad('Giảm giá đơn'), '7,5');
      await shot('sau-giam');
      expect(paid(t), ['171.125']);
    });
  }, timeout: const Timeout(Duration(seconds: 90)));

  testWidgets('Luồng tiền: đơn giá có phần lẻ: mở rồi đóng hộp giá không đổi tiền; chiết khấu dòng 2,5%', (t) async {
    _lines = [
      {'id': 'x1', 'productId': 'q1', 'productName': 'Thịt bò', 'productCode': 'TB', 'qty': 2, 'unitPrice': 23250.5, 'lineTotal': 46501, 'kitchenSentQty': 0},
    ];
    _cartKeepsReloading = true;
    await run(t, const Size(1280, 800), 'gia-le', (visit, shot) async {
      await openTable(t);
      expect(_sees('46.501'), isTrue);
      Future<void> open() async {
        await t.tap(find.textContaining('23.25').hitTestable().first);
        await _settle(t);
        expect(find.text('Giá & chiết khấu'), findsOneWidget);
      }

      Future<void> close() async {
        Navigator.of(t.element(find.text('Giá & chiết khấu'))).pop();
        await _settle(t);
      }

      await open();
      await shot('hop-gia');
      await close();
      expect(_sees('46.501'), isTrue, reason: 'chỉ mở rồi đóng');
      await open();
      await t.tap(find.descendant(of: find.byType(Dialog), matching: find.text('%')).first);
      await _settle(t);
      await type(t, pad('Chiết khấu dòng'), '2,5');
      await close();
      await shot('sau-giam');
      expect(_sees('45.338'), isTrue, reason: '46.501 trừ 2,5%');
    });
  }, timeout: const Timeout(Duration(seconds: 90)));

  testWidgets('Luồng tiền: voucher áp dụng thì ô tiền giảm theo, mã sau không hợp lệ thì ô tiền về đủ', (t) async {
    await run(t, const Size(1280, 800), 'voucher', (visit, shot) async {
      await openTable(t);
      await t.sendKeyEvent(LogicalKeyboardKey.f9);
      await _settle(t);
      Future<void> apply(String code, Map<String, Object?> answer) async {
        _voucher = answer;
        await t.enterText(find.widgetWithText(TextField, 'Mã voucher').hitTestable().first, code);
        await t.tap(find.text('Áp dụng').hitTestable().first);
        await _settle(t);
      }

      await apply('GIAM20', {'valid': true, 'discountAmount': 20000, 'name': 'Giảm 20k'});
      expect(paid(t), ['165.000']);
      await apply('SAI', {'valid': false, 'message': 'Mã không tồn tại'});
      expect(paid(t), ['185.000']);
    });
  }, timeout: const Timeout(Duration(seconds: 90)));

  // ── Bàn máy khác đang mở / máy mở bàn rồi để yên ──
  Finder enter() => find.widgetWithText(FilledButton, 'Vào bàn này').hitTestable();
  bool viewOnly() => _sees('Đang mở trên máy khác') || _sees('Chỉ xem');
  List<String> told() => [for (final n in NotificationOverlayManager().notifications) '${n.title} · ${n.message}'];

  for (final (name, size) in [('T1', const Size(1280, 800)), ('điện thoại', const Size(360, 720))]) {
    testWidgets('Chạm bàn máy khác đang mở trên $name: hỏi, bấm «Vào bàn này» là sửa được ngay', (t) async {
      _heldElsewhere = true;
      await run(t, size, 'vao-ban-${size.width.toInt()}', (visit, shot) async {
        await _settle(t);
        await t.tap(find.text('Bàn 1').first);
        await _settle(t);
        await shot('hoi');
        expect(_sees('SUNMI V2s đang mở bàn này'), isTrue);
        expect(_sees('Trà sữa trân châu'), isFalse, reason: 'chưa chọn thì chưa mở');
        await t.tap(enter());
        await _settle(t);
        await shot('sau');
        expect(_takeOvers, 1);
        expect(_sees('Trà sữa trân châu'), isTrue);
        expect(viewOnly(), isFalse);
        _ot1Calls.clear();
        await t.tap(find.byWidgetPredicate((w) => w is Icon && (w.icon == Icons.add_rounded || w.icon == Icons.add)).hitTestable().first);
        await watch(t, 3);
        expect(_ot1Calls, contains('PUT'));
      });
    }, timeout: const Timeout(Duration(seconds: 90)));
  }

  testWidgets('Máy kia đang thu tiền: bấm «Vào bàn này» thì báo lý do rồi mở chỉ xem', (t) async {
    _heldElsewhere = true;
    _takeOverRefused = 'SUNMI V2s đang thu tiền bàn này — đợi thu xong rồi thử lại';
    await run(t, const Size(1280, 800), 'dang-thu', (visit, shot) async {
      await _settle(t);
      await t.tap(find.text('Bàn 1').first);
      await _settle(t);
      await t.tap(enter());
      await _settle(t);
      await shot('sau');
      expect(told().join(), contains(_takeOverRefused!));
      expect(_sees('Trà sữa trân châu'), isTrue);
      expect(viewOnly(), isTrue);
    });
  }, timeout: const Timeout(Duration(seconds: 90)));

  testWidgets('Đang chỉ xem: bấm «+» hoặc Thanh toán cũng hỏi vào bàn, đồng ý thì làm tiếp được', (t) async {
    _heldElsewhere = true;
    await run(t, const Size(1280, 800), 'xem-roi-vao', (visit, shot) async {
      await openTable(t);
      expect(viewOnly(), isTrue);
      await t.tap(find.textContaining('Thanh toán').hitTestable().last);
      await _settle(t);
      expect(enter(), findsOneWidget);
      await t.tap(find.widgetWithText(TextButton, 'Chỉ xem').hitTestable());
      await _settle(t);
      expect(_takeOvers, 0);
      expect(find.textContaining('HOÀN TẤT').hitTestable(), findsNothing);

      await t.tap(find.textContaining('Thanh toán').hitTestable().last);
      await _settle(t);
      await t.tap(enter());
      await _settle(t);
      await shot('sau');
      expect(_takeOvers, 1);
      expect(viewOnly(), isFalse);
      expect(find.textContaining('HOÀN TẤT').hitTestable(), findsWidgets);
    });
  }, timeout: const Timeout(Duration(seconds: 90)));

  testWidgets('Vào bàn mà món đã đổi ở máy kia: nạp món mới và báo, không ghi đè', (t) async {
    _heldElsewhere = true;
    await run(t, const Size(1280, 800), 'vao-mon-doi', (visit, shot) async {
      await openTable(t);
      _lines = [_line2];
      _version++;
      await t.tap(find.textContaining('Đang mở trên máy khác').hitTestable().first);
      await _settle(t);
      await t.tap(enter());
      await _settle(t);
      await shot('sau');
      expect(viewOnly(), isFalse);
      expect(told().join(), contains('Món vừa thay đổi ở máy kia'));
      expect(_ot1Calls, isNot(contains('PUT')));
    });
  }, timeout: const Timeout(Duration(seconds: 90)));

  testWidgets('Vừa mở bàn thì máy khác vào: chuyển sang chỉ xem và báo máy nào, không giành lại', (t) async {
    await run(t, const Size(1280, 800), 'bi-lay-ban', (visit, shot) async {
      await openTable(t);
      expect(viewOnly(), isFalse);
      _forcedLocks = 0;
      _heldElsewhere = true;
      _version++;
      final said = <String>{};
      for (var i = 0; i < 11; i++) {
        await t.pump(const Duration(seconds: 1));
        await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 40)));
        said.addAll(told());
      }
      await shot('sau');
      expect(viewOnly(), isTrue);
      expect(said.where((x) => x.startsWith('Bàn vừa chuyển sang máy khác · SUNMI V2s')), hasLength(1), reason: '$said');
      expect(_forcedLocks, 0);
    });
  }, timeout: const Timeout(Duration(seconds: 90)));

  testWidgets('Mở bàn rồi để yên 1 phút: tự nhường bàn, màn hình giữ nguyên, chạm lại là giữ bàn như cũ', (t) async {
    _sellExtra = {'enableMultiDeviceDraftLock': true};
    await run(t, const Size(1280, 800), 'de-yen', (visit, shot) async {
      await openTable(t);
      _seatCalls.clear();
      await watch(t, 50);
      expect(_seatCalls, isEmpty, reason: 'chưa đủ 1 phút');
      await watch(t, 12);
      expect(_seatCalls, ['nhả khóa']);
      _ot1Calls.clear();
      await watch(t, 25);
      await shot('de-yen');
      expect(_ot1Calls.where((c) => c == 'heartbeat' || c.startsWith('lock')), isEmpty, reason: 'không giữ lại khi chưa ai chạm');
      expect(_sees('Trà sữa trân châu'), isTrue);
      expect(viewOnly(), isFalse);

      await t.tap(find.byIcon(Icons.add_rounded).hitTestable().first);
      await watch(t, 3);
      expect(_ot1Calls, containsAllInOrder(['lock', 'PUT']));
      expect(viewOnly(), isFalse);
    });
  }, timeout: const Timeout(Duration(seconds: 90)));

  testWidgets('Để yên rồi máy khác vào bàn: chạm lại không giành bàn, chỉ báo đang mở ở đâu', (t) async {
    _sellExtra = {'enableMultiDeviceDraftLock': true};
    await run(t, const Size(1280, 800), 'de-yen-khac-vao', (visit, shot) async {
      await openTable(t);
      await watch(t, 62);
      _forcedLocks = 0;
      _heldElsewhere = true;
      _version += 2;
      await t.tap(find.byIcon(Icons.add_rounded).hitTestable().first);
      await _settle(t);
      await shot('sau');
      // Cú chạm «+» đó hỏi vào bàn luôn, món không tự thêm khi chưa có quyền.
      expect(enter(), findsOneWidget);
      expect(told().join(), contains('SUNMI V2s vừa vào bàn này'));
      expect(_sees('230.000'), isFalse);
      expect(_forcedLocks, 0);
      expect(_savedQty, isEmpty);
      await t.tap(find.widgetWithText(TextButton, 'Chỉ xem').hitTestable());
      await _settle(t);
      expect(viewOnly(), isTrue);
    });
  }, timeout: const Timeout(Duration(seconds: 90)));

  testWidgets('Đang ở màn thanh toán: báo máy chủ đang thu tiền, 3 phút không ai chạm mới nhường bàn', (t) async {
    _sellExtra = {'enableMultiDeviceDraftLock': true};
    await run(t, const Size(1280, 800), 'thu-tien-de-yen', (visit, shot) async {
      await openTable(t);
      await t.tap(find.textContaining('Thanh toán').hitTestable().last);
      await _settle(t);
      _seatCalls.clear();
      await watch(t, 170);
      expect(_seatCalls, isEmpty);
      expect(_payingBeats, greaterThan(5));
      await watch(t, 15);
      expect(_seatCalls, ['nhả khóa']);
    });
  }, timeout: const Timeout(Duration(seconds: 120)));

  testWidgets('Còn món chưa lưu được thì không nhường bàn', (t) async {
    _saveFails = true;
    _sellExtra = {'enableMultiDeviceDraftLock': true};
    await run(t, const Size(1280, 800), 'chua-luu', (visit, shot) async {
      await openTable(t);
      _seatCalls.clear();
      await t.tap(find.byIcon(Icons.add_rounded).hitTestable().first);
      await watch(t, 80);
      expect(_seatCalls, isEmpty);
      _saveFails = false;
      await watch(t, 40);
      expect(_seatCalls, ['nhả khóa'], reason: 'lưu xong thì nhường');
    });
  }, timeout: const Timeout(Duration(seconds: 90)));

  testWidgets('Tắt màn hình lúc đang mở bàn: nhường bàn ngay; mở lại, chạm vào là giữ bàn', (t) async {
    _sellExtra = {'enableMultiDeviceDraftLock': true};
    await run(t, const Size(360, 720), 'tat-man-hinh', (visit, shot) async {
      await openTable(t);
      _seatCalls.clear();
      for (final s in [AppLifecycleState.inactive, AppLifecycleState.hidden, AppLifecycleState.paused]) {
        t.binding.handleAppLifecycleStateChanged(s);
      }
      await _settle(t);
      expect(_seatCalls, ['nhả khóa']);
      for (final s in [AppLifecycleState.hidden, AppLifecycleState.inactive, AppLifecycleState.resumed]) {
        t.binding.handleAppLifecycleStateChanged(s);
      }
      _ot1Calls.clear();
      await watch(t, 6);
      expect(_ot1Calls.where((c) => c == 'heartbeat' || c.startsWith('lock')), isEmpty);
      await t.tap(find.textContaining('Trà sữa trân châu').hitTestable().first);
      await watch(t, 2);
      expect(_ot1Calls, contains('lock'));
      expect(viewOnly(), isFalse);
    });
  }, timeout: const Timeout(Duration(seconds: 90)));

  testWidgets('Cửa hàng không bật khóa nhiều máy: để yên bao lâu cũng không gửi lệnh nhả bàn', (t) async {
    _sellExtra = {'enableMultiDeviceDraftLock': false};
    await run(t, const Size(1280, 800), 'khong-khoa', (visit, shot) async {
      await openTable(t);
      _seatCalls.clear();
      await watch(t, 70);
      expect(_seatCalls, isEmpty);
    });
  }, timeout: const Timeout(Duration(seconds: 90)));

  // ── Mở bàn đang dùng: một lượt gọi ──
  for (final (name, size) in [('T1', const Size(1280, 800)), ('điện thoại', const Size(412, 915))]) {
    testWidgets('Mở bàn đang dùng trên $name: một lượt gọi là có món, sửa được ngay', (t) async {
      _lockReturnsOrder = true;
      await run(t, size, 'mo-mot-luot-${size.width.toInt()}', (visit, shot) async {
        await _settle(t);
        _ot1Calls.clear();
        await t.tap(find.text('Bàn 1').first);
        await _settle(t);
        expect(_ot1Calls.take(1), ['lock+đơn'], reason: '$_ot1Calls');
        expect(_ot1Calls.where((c) => c == 'GET' || c == 'lock'), isEmpty, reason: 'không tải lại đơn: $_ot1Calls');
        expect(_sees('Trà sữa trân châu'), isTrue);
        expect(_sees('Chỉ xem') || _sees('Đang mở trên máy khác'), isFalse);
        await shot('sau');
      });
    }, timeout: const Timeout(Duration(seconds: 90)));

    testWidgets('Bàn máy khác đang sửa trên $name: một lượt gọi, vào chế độ chỉ xem', (t) async {
      _lockReturnsOrder = true;
      _heldElsewhere = true;
      await run(t, size, 'xem-mot-luot-${size.width.toInt()}', (visit, shot) async {
        await _settle(t);
        _ot1Calls.clear();
        await openTable(t);
        await _settle(t);
        expect(_ot1Calls.where((c) => c == 'GET').length, lessThanOrEqualTo(1), reason: '$_ot1Calls');
        expect(_ot1Calls.first, 'lock+đơn');
        expect(_sees('Trà sữa trân châu'), isTrue);
        expect(_sees(size.width > 700 ? 'Đang mở trên máy khác' : 'Chỉ xem'), isTrue);
        expect(_forcedLocks, 0, reason: 'sơ đồ đã biết máy khác đang sửa');
        expect(_sees('Chỉ xem · bàn mở trên máy khác'), isTrue, reason: 'nút thanh toán xám phải ghi lý do');
        await shot('sau');
      });
    }, timeout: const Timeout(Duration(seconds: 90)));
  }

  testWidgets('Máy khác vừa vào bàn mà sơ đồ chưa kịp biết: bị từ chối thì vào chỉ xem, không báo lỗi', (t) async {
    _lockReturnsOrder = true;
    await run(t, const Size(1280, 800), 'vua-vao', (visit, shot) async {
      await _settle(t);
      _heldElsewhere = true;
      NotificationOverlayManager().clear();
      await openTable(t);
      await _settle(t);
      expect(_sees('Trà sữa trân châu'), isTrue);
      expect(_sees('Đang mở trên máy khác'), isTrue);
      expect([for (final n in NotificationOverlayManager().notifications) n.title], isNot(contains(startsWith('Không'))));
    });
  }, timeout: const Timeout(Duration(seconds: 90)));

  testWidgets('Máy chủ bản cũ không trả kèm đơn: vẫn mở được bàn như trước', (t) async {
    _lockReturnsOrder = false;
    await run(t, const Size(1280, 800), 'may-chu-cu', (visit, shot) async {
      await _settle(t);
      _ot1Calls.clear();
      await t.tap(find.text('Bàn 1').first);
      await _settle(t);
      expect(_ot1Calls, contains('GET'));
      expect(_sees('Trà sữa trân châu'), isTrue);
      expect(_sees('Đang mở trên máy khác'), isFalse);
    });
  }, timeout: const Timeout(Duration(seconds: 90)));

  testWidgets('Đơn vừa được thu ở máy khác, sơ đồ chưa kịp biết: bấm bàn thì ở lại sơ đồ, không hiện món cũ', (t) async {
    _lockReturnsOrder = true;
    await run(t, const Size(1280, 800), 'vua-thu', (visit, shot) async {
      await _settle(t);
      _orderStatus = 'Completed';
      _ot1Calls.clear();
      await t.tap(find.text('Bàn 1').first);
      await _settle(t);
      expect(_ot1Calls.first, 'lock+đơn');
      expect(_sees('Trà sữa trân châu'), isFalse);
      expect(find.text('Bàn 1').hitTestable(), findsWidgets);
    });
  }, timeout: const Timeout(Duration(seconds: 90)));

  testWidgets('Rời bàn rồi bấm mở lại ngay: lệnh nhả khóa xong trước, quyền sửa mới không bị nhả mất', (t) async {
    _lockReturnsOrder = true;
    await run(t, const Size(1280, 800), 'mo-lai-ngay', (visit, shot) async {
      await openTable(t);
      _unlockDelay = const Duration(milliseconds: 900);
      _ot1Calls.clear();
      await t.tap(find.text('Sơ đồ bàn').hitTestable().first);
      for (var i = 0; i < 3; i++) {
        await t.pump(const Duration(milliseconds: 120));
      }
      await t.tap(find.text('Bàn 1').hitTestable().first);
      await _settle(t);
      await _settle(t);
      final own = _ot1Calls.where((c) => c.startsWith('unlock') || c.startsWith('lock')).toList();
      expect(own, ['unlock', 'unlock xong', 'lock+đơn'], reason: '$_ot1Calls');
      expect(_sees('Trà sữa trân châu'), isTrue);
      expect(find.text('Tạm rời · bấm để mở lại'), findsNothing);
    });
  }, timeout: const Timeout(Duration(seconds: 90)));

  testWidgets('Bấm nhầm bàn rồi bấm sang bàn khác khi mạng chậm: bàn bấm nhầm được nhả khóa', (t) async {
    _lockReturnsOrder = true;
    _secondTable = true;
    await run(t, const Size(1280, 800), 'bam-nham', (visit, shot) async {
      await _settle(t);
      _ot1Calls.clear();
      _lockDelay = const Duration(milliseconds: 600);
      await t.tap(find.text('Bàn 1').first);
      await t.pump(const Duration(milliseconds: 100));
      await t.tap(find.text('Bàn 2').first);
      await _settle(t);
      await _settle(t);
      expect(_ot1Calls.where((c) => c.startsWith('unlock') || c.startsWith('lock')).toList(),
          ['lock+đơn', 'unlock', 'unlock xong']);
      expect(_sessionOpens, 1);
      expect(_sees('Trà sữa trân châu'), isFalse);
    });
  }, timeout: const Timeout(Duration(seconds: 90)));

  testWidgets('Mở lại bàn khi danh mục đã có trên máy: không hỏi lại từng món', (t) async {
    _lockReturnsOrder = true;
    _fullCatalog = true;
    await t.runAsync(PosSellCatalogCache.instance.invalidateLast); // bỏ danh mục của test trước
    await run(t, const Size(1280, 800), 'khong-tai-le', (visit, shot) async {
      _productCalls.clear();
      await openTable(t);
      await _settle(t);
      expect(_productCalls, isEmpty);
      await t.tap(find.text('Sơ đồ bàn').hitTestable().first);
      await _settle(t);
      _productCalls.clear();
      _ot1Calls.clear();
      await t.tap(find.text('Bàn 1').hitTestable().first);
      await _settle(t);
      expect(_ot1Calls.first, 'lock+đơn');
      expect(_productCalls, isEmpty);
      expect(_sees('Trà sữa trân châu'), isTrue);
      expect(find.text('Thanh toán (F9)').hitTestable(), findsWidgets);
    });
  }, timeout: const Timeout(Duration(seconds: 90)));

  testWidgets('Món trong đơn chưa có ở danh mục trên máy: hỏi gộp một lệnh, mở lại không hỏi nữa', (t) async {
    if (!_newServer) return;
    _lockReturnsOrder = true;
    await t.runAsync(PosSellCatalogCache.instance.invalidateLast);
    await run(t, const Size(1280, 800), 'hoi-gop', (visit, shot) async {
      _productCalls.clear();
      await openTable(t);
      await _settle(t);
      expect(_productCalls, ['ids p2']);
      expect(_sees('Trà sữa trân châu'), isTrue);
      await t.tap(find.text('Sơ đồ bàn').hitTestable().first);
      await _settle(t);
      await t.tap(find.text('Bàn 1').hitTestable().first);
      await _settle(t);
      expect(_productCalls, ['ids p2']);
      expect(_sees('Trà sữa trân châu'), isTrue);
    });
  }, timeout: const Timeout(Duration(seconds: 90)));

  testWidgets('Bấm đúp vào bàn: chỉ vào một lần, không tự nhả khóa', (t) async {
    _lockReturnsOrder = true;
    await run(t, const Size(1280, 800), 'bam-dup-ban', (visit, shot) async {
      await _settle(t);
      _ot1Calls.clear();
      _lockDelay = const Duration(milliseconds: 300);
      await t.tap(find.text('Bàn 1').first);
      await t.pump(const Duration(milliseconds: 80));
      await t.tap(find.text('Bàn 1').first);
      await _settle(t);
      await _settle(t);
      expect(_ot1Calls.where((c) => c.startsWith('unlock')), isEmpty);
      expect(_sees('Trà sữa trân châu'), isTrue);
      expect(find.text('Tạm rời · bấm để mở lại'), findsNothing);
    });
  }, timeout: const Timeout(Duration(seconds: 90)));

  testWidgets('Phiếu treo mà trạm in đã in xong sau đó: tự gỡ hóa đơn và tem, phiếu chưa in thì giữ', (t) async {
    _printedJobs = {'j-hd', 'j-tem'};
    PendingSalePrintJob bill(String id, [String? job]) => PendingSalePrintJob(
        order: PosSaleOrder(id: id, orderNo: id, status: 'Completed', total: 1000, lines: const []), sourceJobId: job);
    PendingCupLabelPrintJob cup(String id, String job) =>
        PendingCupLabelPrintJob(id: id, sourceJobId: job, tickets: const [CupLabelTicket(productName: 'Trà sữa')]);
    await run(t, const Size(1280, 800), 'phieu-da-in', (visit, shot) async {
      await _settle(t);
      final sink = PosPendingPrintSink.instance;
      for (final j in [bill('hd1', 'j-hd'), bill('hd2', 'j-cho'), bill('hd3')]) {
        await sink.addSale(j, storeId: 's1');
      }
      for (final j in [cup('tem1', 'j-tem'), cup('tem2', 'j-cho')]) {
        await sink.addCup(j, storeId: 's1');
      }
      await _settle(t);
      expect((await PosPendingPrintStore.load(storeId: 's1')).totalCount, 5);
      await t.pump(const Duration(seconds: 31)); // lượt hỏi máy chủ kế tiếp
      await _settle(t);
      final left = await PosPendingPrintStore.load(storeId: 's1');
      expect(left.sales.map((j) => j.id).toSet(), {'hd2', 'hd3'});
      expect(left.cups.map((j) => j.id), ['tem2']);
    });
    await PosPendingPrintStore.clear(storeId: 's1');
  }, timeout: const Timeout(Duration(seconds: 90)));

  // ── Các sửa của app chính 10–21/12 đưa sang ──
  for (final (name, size) in [('T1', const Size(1280, 800)), ('điện thoại', const Size(360, 780))]) {
    testWidgets('Món đã báo bếp trên $name: hiện tiến độ của màn bếp, bếp bấm là đổi ngay', (t) async {
      Map<String, Object?> sent(Map<String, Object?> line, num done, String status) =>
          {...line, 'kitchenSentQty': line['qty'], 'kitchenDoneQty': done, 'kitchenPrepStatus': status};
      _lines = [sent(_line, 1, 'cooking'), sent(_line2, 0, 'queued')];
      await run(t, size, 'bep-${size.width.round()}', (visit, shot) async {
        await openTable(t);
        await shot('dang-lam');
        expect(_sees('Xong 1/2'), isTrue);
        expect(_sees('Đã báo bếp'), isTrue, reason: 'bếp chưa nhận thì như cũ');
        _lines = [sent(_line, 2, 'done'), sent(_line2, 0, 'cooking')];
        _orderLoads = 0;
        SignalRService().debugPosFloorChanged('kds');
        await _settle(t);
        await shot('sau');
        expect(_sees('Đã ra'), isTrue);
        expect(_sees('Đang làm'), isTrue);
        expect(_sees('Xong 1/2') || _sees('Đã báo bếp'), isFalse);
      });
    }, timeout: const Timeout(Duration(seconds: 90)));

    testWidgets('Đơn đang có giảm giá trên $name: ghi rõ dòng «Giảm giá đơn», tổng không tự nhỏ đi', (t) async {
      _orderExtra = {'discount': 15000, 'total': 170000};
      await run(t, size, 'giam-don-${size.width.round()}', (visit, shot) async {
        await openTable(t);
        await shot('gio');
        expect(_sees('170.000'), isTrue);
        expect(_sees('Giảm giá đơn'), isTrue);
        expect(_sees('-15.000'), isTrue);
      });
    }, timeout: const Timeout(Duration(seconds: 90)));

    testWidgets('Bấm thông báo «món đã xong» trên $name: mở đúng bàn; đơn đã thu thì chỉ báo', (t) async {
      _orderExtra = {'tableSession': {'guestCount': 4, 'accumulatedPauseMinutes': 0}};
      await run(t, size, 'thong-bao-${size.width.round()}', (visit, shot) async {
        await _settle(t);
        expect(_sees('Trà sữa trân châu'), isFalse);
        _orderStatus = 'Completed';
        NavigationNotifier.pendingOpenTableOrderId.value = 'ot1';
        await _settle(t);
        expect(notes(), contains('Đơn đã đóng'));
        expect(_sees('Trà sữa trân châu'), isFalse);
        _orderStatus = 'Draft';
        NavigationNotifier.pendingOpenTableOrderId.value = 'ot1';
        await _settle(t);
        await shot('sau');
        expect(_sees('Trà sữa trân châu'), isTrue);
        expect(NavigationNotifier.pendingOpenTableOrderId.value, isNull);
      });
    }, timeout: const Timeout(Duration(seconds: 90)));
  }

  testWidgets('«Sắp xếp menu» chỉ hiện với người sửa được hàng hóa', (t) async {
    Future<bool> shown(String role, bool canEdit) async {
      _role = role;
      _perms = [
        {'module': 'PosSell', 'canView': true, 'canCreate': true, 'canEdit': true},
        {'module': 'PosProducts', 'canView': true, 'canEdit': canEdit},
      ];
      late bool r;
      await run(t, const Size(1280, 800), 'sap-xep-$role-$canEdit', (visit, shot) async {
        await openTable(t);
        expect(_sees('Trà sữa trân châu'), isTrue);
        r = find.byTooltip('Sắp xếp menu').evaluate().isNotEmpty;
      });
      return r;
    }

    expect(await shown('Admin', false), isTrue);
    expect(await shown('Cashier', false), isFalse);
    expect(await shown('Cashier', true), isTrue);
  }, timeout: const Timeout(Duration(seconds: 120)));

  testWidgets('Thuế trên tổng đơn: «Không VAT» của đơn đi theo đơn khi mở lại và khi lưu', (t) async {
    _sellExtra = {'extraJson': '{"sellTax":{"mode":"order_total","defaultVatRate":10,"rate":10}}'};
    for (final (exempt, total) in [(false, '203.500'), (true, '185.000')]) {
      _orderExtra = {'orderVatExempt': exempt, 'orderVatRate': 10};
      _saveBodies.clear();
      await run(t, const Size(1280, 800), 'thue-$exempt', (visit, shot) async {
        await openTable(t);
        await shot('gio');
        expect(_sees(total), isTrue, reason: 'không VAT: $exempt');
        await t.tap(find.byIcon(Icons.add_rounded).hitTestable().first);
        await watch(t, 5);
        expect(_saveBodies.last['orderVatExempt'], exempt);
        expect(_saveBodies.last['orderVatRate'], 10);
      });
    }
  }, timeout: const Timeout(Duration(seconds: 90)));

  testWidgets('Luồng tiền: khách đưa dư thì ghi «Khách đưa», đưa vừa đủ thì «Tổng thanh toán»', (t) async {
    await run(t, const Size(1280, 800), 'khach-dua', (visit, shot) async {
      await openTable(t);
      await t.sendKeyEvent(LogicalKeyboardKey.f9);
      await _settle(t);
      expect(_sees('Tổng thanh toán'), isTrue);
      await type(t, pad('Số tiền thanh toán').first, '200000');
      await shot('du');
      expect(_sees('Khách đưa'), isTrue);
      expect(_sees('Tổng thanh toán'), isFalse);
      expect(_sees('Tiền trả khách'), isTrue);
    });
  }, timeout: const Timeout(Duration(seconds: 90)));

  testWidgets('«Báo bếp rồi thanh toán»: chờ lượt lưu sau báo bếp xong mới ghi thu tiền, đúng số phiên bản đơn', (t) async {
    _kitchenSend = {'sentLines': 2, 'kitchenRound': 1};
    await run(t, const Size(1280, 800), 'bao-bep-thu', (visit, shot) async {
      await openTable(t);
      _saveDelay = const Duration(milliseconds: 600);
      await t.sendKeyEvent(LogicalKeyboardKey.f9);
      await _settle(t);
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 800)));
      await t.tap(find.textContaining('HOÀN TẤT').hitTestable().last);
      await _settle(t);
      await shot('hoi');
      _ot1Calls.clear();
      _saveBodies.clear();
      await t.tap(find.textContaining('rồi thanh toán').hitTestable());
      for (var i = 0; i < 4; i++) {
        await _settle(t);
      }
      final puts = [for (final c in _ot1Calls) if (c.startsWith('PUT')) c];
      expect(puts.length.isEven && puts.length >= 6, isTrue, reason: '$puts');
      for (var i = 0; i < puts.length; i++) {
        expect(puts[i], i.isEven ? 'PUT' : 'PUT xong', reason: 'hai lượt lưu chồng nhau: $puts');
      }
      expect([for (final b in _saveBodies) b['complete'] == true], [for (var i = 1; i < _saveBodies.length; i++) false, true]);
    });
  }, timeout: const Timeout(Duration(seconds: 90)));

  testWidgets('Phòng giờ: dòng mở sau lúc bàn tạm dừng không bị trừ lại phần dừng', (t) async {
    _profile = 'roomHourly';
    final now = DateTime.now().toUtc();
    String at(int minAgo) => now.subtract(Duration(minutes: minAgo)).toIso8601String();
    int sec(int minAgo) => now.subtract(Duration(minutes: minAgo)).millisecondsSinceEpoch ~/ 1000;
    _lines = [
      {
        'id': 'l3', 'productId': 'p3', 'productName': 'Giờ hát phòng VIP', 'productCode': 'GH', 'qty': 1, 'unitPrice': 60000,
        'lineTotal': 60000, 'kitchenSentQty': 0, 'serviceStartedAt': at(60), 'timerStartedAt': at(60),
      },
    ];
    // Bàn dừng 30 phút, từ 120 tới 90 phút trước — trước khi dòng này bắt đầu.
    _orderExtra = {
      'serviceStartedAt': at(150),
      'tableSession': {'guestCount': 1, 'accumulatedPauseMinutes': 30, 'pauseLog': '${sec(120)}-${sec(90)}'},
    };
    await run(t, const Size(1280, 800), 'tam-dung', (visit, shot) async {
      await _settle(t);
      NavigationNotifier.pendingOpenTableOrderId.value = 'ot1';
      await _settle(t);
      await shot('gio');
      expect(find.textContaining(RegExp(r'· 1:0\d:\d\d$')), findsWidgets, reason: 'đã hát 60 phút, không phải 30');
      expect(find.textContaining(RegExp(r'^6[0-2]\.000$')), findsWidgets);
      expect(_sees('31.000'), isFalse);
    });
  }, timeout: const Timeout(Duration(seconds: 90)));

  for (final (profile, title) in [('salon', 'Gói buổi / liệu trình phải gắn với khách'), ('gym', 'Thẻ tập / gói buổi phải gắn với khách')]) {
    testWidgets('Bán gói cho khách lẻ ($profile): nhắc đúng tên gọi của ngành', (t) async {
      _profile = profile;
      _sellExtra = {'enableSessionPacks': true, 'enableResources': false, 'showFloorPlan': false};
      _items = [
        {
          'id': 'g1', 'productCode': 'G1', 'name': 'Gói 10 buổi', 'categoryId': 'c0', 'basePrice': 900000, 'productType': 'Service',
          'sessionPackCount': 10, 'isActive': true, 'isDirectSale': true, 'units': const [], 'variants': const [],
        },
      ];
      await t.runAsync(PosSellCatalogCache.instance.invalidateLast); // bỏ danh mục của test trước
      await run(t, const Size(1280, 800), 'goi-$profile', (visit, shot) async {
        await _settle(t);
        await shot('dau');
        await t.tap(find.text('Gói 10 buổi').hitTestable().first);
        await _settle(t);
        await t.sendKeyEvent(LogicalKeyboardKey.f9);
        await _settle(t);
        await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 800)));
        await shot('thanh-toan');
        await t.tap(find.textContaining('HOÀN TẤT').hitTestable().last);
        await t.pump(const Duration(milliseconds: 300));
        final said = [for (final n in NotificationOverlayManager().notifications) n.message];
        expect(said.join('|'), contains(title));
        await _settle(t);
      });
      await t.runAsync(PosSellCatalogCache.instance.invalidateLast);
    }, timeout: const Timeout(Duration(seconds: 90)));
  }
}
