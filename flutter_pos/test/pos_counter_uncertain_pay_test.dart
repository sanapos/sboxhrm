import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:provider/provider.dart';
import 'package:sbox_pos/l10n/app_localizations.dart';
import 'package:sbox_pos/models/pos_sell_industry.dart';
import 'package:sbox_pos/models/user.dart';
import 'package:sbox_pos/providers/auth_provider.dart';
import 'package:sbox_pos/providers/permission_provider.dart';
import 'package:sbox_pos/screens/pos_sell_screen.dart';
import 'package:sbox_pos/services/pos_network_monitor.dart';
import 'package:sbox_pos/services/pos_offline_service.dart';
import 'package:sbox_pos/theme/sbox_theme.dart';
import 'package:sbox_pos/utils/navigation_notifier.dart';
import 'package:sbox_pos/utils/pos_sell_settings_helper.dart';
import 'package:sbox_pos/widgets/notification_overlay.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'fixtures/store_disk.dart';

/// Bán tại quầy (HĐ 1, không bàn): thu tiền xong mà mất câu trả lời, máy chủ đã cấp đơn mới cho ô HĐ. Giỏ phải còn để
/// bấm lại lấy kết quả và in hóa đơn; trước đây giỏ bị làm trống ngầm, màn thanh toán hiện số cũ và bấm lại im lặng.

class _Auth extends AuthProvider {
  @override
  User? get user => User(
      id: 'u1', employeeId: 'e1', email: 'admin@comganam.vn', fullName: 'Nguyễn Văn An', role: 'Admin', storeId: 's1',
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
        ChangeNotifierProvider(create: (_) => PermissionProvider()..loadPermissions(role: 'Admin')),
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

final _line = {
  'id': 'l1', 'productId': 'p1', 'productName': 'Nước suối', 'productCode': 'NS', 'qty': 2,
  'unitPrice': 25000, 'lineTotal': 50000, 'kitchenSentQty': 0,
};
Map<String, Object?> _draft(String id, {bool empty = false}) => {
      'id': id, 'orderNo': id.toUpperCase(), 'status': 'Draft', 'invoiceSlot': 1, 'lineCount': empty ? 0 : 1,
      'total': empty ? 0 : 50000, 'subTotal': empty ? 0 : 50000, 'lines': empty ? const [] : [_line], 'lockVersion': 1,
    };

Map<String, Object?> _slot = _draft('tmp1');
final _completed = <String>{};
final _pays = <String>[];

final _api = MockClient((req) async {
  const headers = {'content-type': 'application/json; charset=utf-8'};
  final p = req.url.path;
  Object? data = const [];
  if (p.endsWith('/api/pos/sell-settings')) {
    data = {'id': 'ss1', 'sellProfile': 'retail', 'enableResources': false, 'showFloorPlan': false};
  } else if (p.contains('invoice-slots')) {
    data = {'items': [_slot]};
  } else if (RegExp(r'/api/pos/sales/tmp\d$').hasMatch(p)) {
    final id = p.split('/').last;
    if (req.method == 'PUT' && RegExp('"complete[^"]*":true').hasMatch(req.body)) {
      _pays.add(id);
      if (_completed.add(id)) {
        _slot = _draft('tmp2', empty: true);
        throw http.ClientException('Connection closed before full header was received');
      }
      data = {..._draft(id), 'status': 'Completed', 'orderNo': 'HD9', 'alreadyCompleted': true};
    } else {
      data = _completed.contains(id) ? {..._draft(id), 'status': 'Completed'} : (_slot['id'] == id ? _slot : _draft(id, empty: true));
    }
  }
  return http.Response(jsonEncode({'isSuccess': true, 'data': data}), 200, headers: headers);
});

void _mockDevice() {
  final m = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  m.setMockStreamHandler(
      const EventChannel('com.sboxhrm/sunmi_scanner'), MockStreamHandler.inline(onListen: (_, __) {}));
  m.setMockMethodCallHandler(const MethodChannel('plugins.flutter.io/path_provider'),
      (_) async => Directory.systemTemp.createTempSync('sbox_pay').path);
}

Future<void> _settle(WidgetTester t) async {
  for (var i = 0; i < 12; i++) {
    await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 25)));
    await t.pump(const Duration(milliseconds: 120));
  }
}

bool _sees(String s) => find.textContaining(s).hitTestable().evaluate().isNotEmpty;

void main() {
  waitForStoreDisk();
  setUpAll(() async {
    _mockDevice();
    SharedPreferences.setMockInitialValues({});
    await PosNetworkMonitor.instance.start();
    await PosOfflineService.instance.init('s1');
  });
  setUp(() {
    NotificationOverlayManager().clear();
    PosSellSettingsHelper.lastProfile = PosSellProfile.retail;
    NavigationNotifier.mainLayoutReady.value = true;
    NavigationNotifier.navigateToModule.value = null;
  });
  tearDown(() => NavigationNotifier.mainLayoutReady.value = false);

  testWidgets('Đơn quầy mất câu trả lời lúc thu: giữ giỏ, bấm lại là xong; máy khác thu thì hạ màn thanh toán', (t) async {
    final told = <String>{};
    Future<void> watch(int seconds) async {
      for (var i = 0; i < seconds; i++) {
        await t.pump(const Duration(seconds: 1));
        await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 40)));
        told.addAll(NotificationOverlayManager().notifications.map((n) => n.title));
      }
      await _settle(t);
    }

    await guideShot(
      t,
      name: 'pos-counter-pay',
      size: const Size(390, 844),
      api: _api,
      screen: withPosPackage(const PosSellScreen()),
      act: (_) async {
        await watch(11);
        expect(_sees('Nước suối'), isTrue);
        await t.tap(find.textContaining('Thanh toán').hitTestable().last);
        await _settle(t);
        await t.tap(find.text('Hoàn thành').hitTestable().last);
        await _settle(t);
        expect(_pays, ['tmp1']);
        expect(_sees('Chưa rõ kết quả thanh toán'), isTrue);
        expect(_sees('«Hoàn thành» lại'), isTrue, reason: 'gọi đúng tên nút đang có trên màn');

        // Máy chủ đã cấp đơn mới cho HĐ 1; vài vòng đồng bộ trôi qua rồi thu ngân mới bấm lại.
        await watch(25);
        await t.tap(find.text('Đóng').hitTestable().last);
        await _settle(t);
        expect(_sees('50.000'), isTrue);
        await t.tap(find.text('Hoàn thành').hitTestable().last);
        await _settle(t);
        expect(_pays, ['tmp1', 'tmp1'], reason: 'phải hỏi lại đúng đơn cũ');
        expect(_sees('Chưa rõ kết quả'), isFalse);
        expect(_sees('Hoàn thành'), isFalse);
        await watch(12);
        expect(_sees('Nước suối'), isFalse, reason: 'thu xong thì giỏ trống');

        // Đơn mới đang ở màn thanh toán, máy khác thu đúng đơn đó.
        _slot = _draft('tmp3');
        await watch(12);
        expect(_sees('Nước suối'), isTrue);
        await t.tap(find.textContaining('Thanh toán').hitTestable().last);
        await _settle(t);
        expect(_sees('Hoàn thành'), isTrue);
        told.clear();
        _slot = _draft('tmp4', empty: true);
        await watch(12);
        expect(_sees('Hoàn thành'), isFalse);
        expect(told, contains('Hóa đơn đã xong ở máy khác'));
      },
    );
  }, timeout: const Timeout(Duration(seconds: 120)));
}
