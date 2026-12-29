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
import 'package:zkteco_flutter_client/providers/auth_provider.dart';
import 'package:zkteco_flutter_client/providers/permission_provider.dart';
import 'package:zkteco_flutter_client/providers/theme_provider.dart';
import 'package:zkteco_flutter_client/screens/pos/pos_qr_table_order_screen.dart';
import 'package:zkteco_flutter_client/screens/pos/pos_sell_industry_settings_screen.dart';
import 'package:zkteco_flutter_client/screens/pos/sell_setup/cash_shift_setup_screen.dart';
import 'package:zkteco_flutter_client/screens/pos/sell_setup/customer_debt_setup_screen.dart';
import 'package:zkteco_flutter_client/screens/pos/sell_setup/sell_screen_setup_screen.dart';
import 'package:zkteco_flutter_client/screens/pos/sell_setup/staff_sale_setup_screen.dart';
import 'package:zkteco_flutter_client/screens/pos/sell_setup/stock_scale_setup_screen.dart';
import 'package:zkteco_flutter_client/screens/pos/sell_setup/table_rules_setup_screen.dart';
import 'package:zkteco_flutter_client/screens/pos/sell_setup/tax_fees_setup_screen.dart';
import 'package:zkteco_flutter_client/screens/settings_hub_screen.dart';
import 'package:zkteco_flutter_client/utils/pos_sell_settings_helper.dart';
import 'package:zkteco_flutter_client/utils/pos_sell_store_settings.dart';
import 'package:zkteco_flutter_client/utils/settings_hub_catalog.dart';
import 'package:zkteco_flutter_client/widgets/settings/settings_page.dart';

/// Các trang tách từ «Ngành hàng & cách bán» cũ: gạt một công tắc chỉ đổi đúng khóa đó trên máy chủ, thiếu quyền
/// thì khóa lại. Đặt SBOX_SHOT_DIR để lưu ảnh duyệt.

const _json = {'content-type': 'application/json; charset=utf-8'};

Map<String, dynamic> _defaults() => {
      'sellProfile': 'Restaurant',
      'defaultSellMode': 'normal',
      'enableResources': true,
      'showFloorPlan': true,
      'enableHourlyBilling': false,
      'enableSessionPacks': false,
      'allowProvisionalBill': true,
      'enableMultiDeviceDraftLock': true,
      'promptGuestCountOnOpen': true,
      'allowNegativeStock': true,
      'enableCashierShift': false,
      'enableQrTableOrder': true,
      'enableQrOrderAutoPrint': true,
      'reportDayStartHour': 0,
      'enableStaffCommission': false,
      'requireStaffOnService': false,
      'extraJson': jsonEncode({'giuNguyen': 'cua-may-khac'}),
    };

/// Máy chủ giả: nhớ thiết lập, ghi lại từng lần lưu.
class _Server {
  Map<String, dynamic> settings = _defaults();
  final puts = <Map<String, dynamic>>[];

  http.Response reply(http.Request r) {
    final p = r.url.path;
    if (p.endsWith('/pos/sell-settings')) {
      if (r.method == 'PUT') {
        final body = jsonDecode(r.body) as Map<String, dynamic>;
        puts.add(body);
        settings = {...settings, ...body}..remove('applyProfileDefaults');
      }
      return _ok(settings);
    }
    if (p.endsWith('/pos/qr-order/tables')) {
      return _ok({'enabled': settings['enableQrTableOrder'], 'tables': []});
    }
    return _ok(p.contains('sessions') || p.contains('resource') || p.contains('products') ? [] : {});
  }

  /// Khóa khác với lúc đầu sau mọi lần lưu.
  Set<String> get changed {
    final base = _defaults();
    return {
      for (final k in base.keys)
        if ('${settings[k]}' != '${base[k]}') k,
    };
  }
}

http.Response _ok(Object? data) => http.Response(jsonEncode({'isSuccess': true, 'data': data}), 200, headers: _json);

Future<void> _loadFonts() async {
  final fl = FontLoader('BeVietnamPro');
  for (final f in ['Regular', 'Medium', 'SemiBold', 'Bold', 'ExtraBold']) {
    fl.addFont(Future.value(ByteData.view(File('assets/fonts/BeVietnamPro-$f.ttf').readAsBytesSync().buffer)));
  }
  await fl.load();
  final root = Platform.environment['FLUTTER_ROOT'];
  if (root != null) {
    final icons = File('$root/bin/cache/artifacts/material_fonts/MaterialIcons-Regular.otf');
    if (icons.existsSync()) {
      await (FontLoader('MaterialIcons')..addFont(Future.value(ByteData.view(icons.readAsBytesSync().buffer)))).load();
    }
  }
}

/// Mở [page], chạy [act]. [modules] = quyền của tài khoản (null = chủ cửa hàng).
Future<void> _open(
  WidgetTester t,
  _Server server,
  Widget page, {
  List<Map<String, Object>>? modules,
  Future<void> Function(Future<void> Function() wait)? act,
  String? shot,
  Size size = const Size(390, 900),
}) async {
  await t.binding.setSurfaceSize(size);
  t.view.physicalSize = size;
  t.view.devicePixelRatio = 1;
  addTearDown(() {
    t.view.resetPhysicalSize();
    t.view.resetDevicePixelRatio();
  });
  final perm = PermissionProvider();
  final key = GlobalKey();
  Future<void> wait() async {
    for (var i = 0; i < 8; i++) {
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
      await t.pump(const Duration(milliseconds: 80));
    }
  }

  await http.runWithClient(
      () => perm.loadPermissions(role: modules == null ? 'Admin' : 'ThuNgan', freshSession: true),
      () => MockClient((_) async => _ok(modules ?? [])));
  await http.runWithClient(() async {
    await t.pumpWidget(MultiProvider(
      providers: [
        ChangeNotifierProvider(create: (_) => AuthProvider()),
        ChangeNotifierProvider.value(value: perm),
      ],
      child: RepaintBoundary(
        key: key,
        child: MaterialApp(debugShowCheckedModeBanner: false, theme: ThemeProvider().lightTheme, home: page),
      ),
    ));
    await wait();
    if (act != null) await act(wait);
    expect(t.takeException(), isNull);
    final dir = Platform.environment['SBOX_SHOT_DIR'];
    if (dir != null && shot != null) {
      await t.runAsync(() async {
        final img = await (key.currentContext!.findRenderObject()! as RenderRepaintBoundary).toImage(pixelRatio: 2);
        final data = await img.toByteData(format: ui.ImageByteFormat.png);
        File('$dir/$shot.png').writeAsBytesSync(data!.buffer.asUint8List());
      });
    }
    await t.pumpWidget(const SizedBox());
    await t.pump(const Duration(seconds: 6)); // thẻ báo «Đã lưu» tự tắt
  }, () => MockClient((r) async => server.reply(r)));
  perm.dispose();
}

Finder _switchOf(String label) =>
    find.descendant(of: find.ancestor(of: find.text(label), matching: find.byType(SettingsTile)).first, matching: find.byType(Switch));

/// Cuộn tới dòng [label] rồi gạt công tắc của nó.
Future<void> _toggle(WidgetTester t, String label) async {
  await t.ensureVisible(_switchOf(label));
  await t.pump();
  await t.tap(_switchOf(label));
}

const _readOnly = [
  {'module': 'SettingsHub', 'canView': true, 'canEdit': false},
  {'module': 'PosSell', 'canView': true, 'canEdit': true},
];

void main() {
  setUpAll(_loadFonts);
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    SettingsHubScreen.debugPermittedItems = SettingsHubCatalog.allItems;
    PosSellStoreSettings.invalidateServerCache();
  });
  tearDown(() {
    SettingsHubScreen.debugPermittedItems = null;
    PosSellSettingsHelper.lastProfile = null;
    PosSellSettingsHelper.lastUsage = null;
    SettingsLeaveGuard.set(null);
  });

  // Trang, nhãn dòng, khóa duy nhất phải đổi, giá trị mới, tên ảnh.
  const toggles = <(Widget, String, String, Object, String)>[
    (SellScreenSetupScreen(), 'Cho phép tạm tính', 'allowProvisionalBill', false, 'page_sell_screen'),
    (SellScreenSetupScreen(), 'Khóa đơn tạm đa máy', 'enableMultiDeviceDraftLock', false, ''),
    (TableRulesSetupScreen(), 'Hỏi số khách khi mở bàn', 'promptGuestCountOnOpen', false, 'page_table_rules'),
    (TableRulesSetupScreen(), 'Dịch vụ tính giờ / block / ngày', 'enableHourlyBilling', true, ''),
    (CashShiftSetupScreen(), 'Ca thu ngân (mở ca / đóng két)', 'enableCashierShift', true, 'page_cash_shift'),
    (CashShiftSetupScreen(), 'Bán qua nửa đêm', 'reportDayStartHour', 6, ''),
    (StaffSaleSetupScreen(), 'Chọn nhân viên làm dịch vụ khi bán', 'enableStaffCommission', true, 'page_staff_sale'),
    (StaffSaleSetupScreen(), 'Bán gói nhiều buổi', 'enableSessionPacks', true, ''),
    (StockScaleSetupScreen(), 'Cho phép bán khi hết hàng / tồn âm', 'allowNegativeStock', false, 'page_stock_scale'),
  ];
  for (final (page, label, key, value, shot) in toggles) {
    testWidgets('Gạt «$label» chỉ đổi $key', (t) async {
      final server = _Server();
      await _open(t, server, page, shot: shot.isEmpty ? null : shot, act: (wait) async {
        expect(find.text('Tự lưu khi đổi'), findsOneWidget);
        await _toggle(t, label);
        await wait();
      });
      expect(server.puts, hasLength(1));
      expect(server.settings[key], value);
      expect(server.changed, {key});
      expect(jsonDecode(server.settings['extraJson'] as String), {'giuNguyen': 'cua-may-khac'});
    });
  }

  testWidgets('Đọc mã vạch cân, bán offline ghi vào phần mở rộng, giữ phần của máy khác', (t) async {
    final server = _Server();
    await _open(t, server, const StockScaleSetupScreen(), act: (wait) async {
      await t.tap(_switchOf('Đọc mã vạch cân điện tử'));
      await wait();
      expect(find.text('Đầu mã của cân'), findsOneWidget);
    });
    await _open(t, server, const SellScreenSetupScreen(), act: (wait) async {
      await _toggle(t, 'Cho bán offline khi mất mạng');
      await wait();
    });
    expect(server.changed, {'extraJson'});
    final extra = jsonDecode(server.settings['extraJson'] as String) as Map;
    expect(extra['giuNguyen'], 'cua-may-khac');
    expect(extra.keys.length, 3);
  });

  testWidgets('Không có quyền sửa: xem được, không gạt được', (t) async {
    for (final (page, label) in [
      (const SellScreenSetupScreen(), 'Cho phép tạm tính'),
      (const CashShiftSetupScreen(), 'Ca thu ngân (mở ca / đóng két)'),
      (const StockScaleSetupScreen(), 'Cho phép bán khi hết hàng / tồn âm'),
    ]) {
      final server = _Server();
      await _open(t, server, page, modules: _readOnly, act: (wait) async {
        expect(t.widget<Switch>(_switchOf(label)).onChanged, isNull, reason: label);
        await t.tap(_switchOf(label), warnIfMissed: false);
        await wait();
      });
      expect(server.puts, isEmpty, reason: label);
    }
  });

  testWidgets('Thủ kho sửa được tồn kho dù không sửa được thiết lập khác', (t) async {
    final server = _Server();
    await _open(t, server, const StockScaleSetupScreen(), modules: [
      {'module': 'SettingsHub', 'canView': true, 'canEdit': false},
      {'module': 'PosProducts', 'canView': true, 'canEdit': true},
    ], act: (wait) async {
      await t.tap(_switchOf('Cho phép bán khi hết hàng / tồn âm'));
      await wait();
    });
    expect(server.changed, {'allowNegativeStock'});
  });

  testWidgets('Công nợ khách hàng: sửa xong phải bấm Lưu', (t) async {
    final server = _Server();
    await _open(t, server, const CustomerDebtSetupScreen(), shot: 'page_customer_debt', act: (wait) async {
      await t.tap(_switchOf('Chặn bán nợ khi vượt hạn mức'));
      await wait();
      expect(server.puts, isEmpty);
      expect(SettingsLeaveGuard.active, isTrue);
      await t.tap(find.text('Lưu').last);
      await wait();
      expect(SettingsLeaveGuard.active, isFalse);
    });
    expect(server.changed, {'extraJson'});
    expect(jsonDecode(server.settings['extraJson'] as String)['giuNguyen'], 'cua-may-khac');
  });

  testWidgets('Thuế VAT & phụ thu: lưu thuế không đụng phần khác', (t) async {
    final server = _Server();
    await _open(t, server, const TaxFeesSetupScreen(canEditOverride: true), shot: 'page_tax_fees', act: (wait) async {
      expect(find.text('Hóa đơn điện tử'), findsOneWidget); // dẫn sang chỗ xuất hóa đơn
      await _toggle(t, 'Phí giao hàng');
      await wait();
      expect(server.puts, isEmpty);
      await t.tap(find.text('Lưu').last);
      await wait();
    });
    expect(server.changed, {'extraJson'});
    final extra = jsonDecode(server.settings['extraJson'] as String) as Map;
    expect(extra['giuNguyen'], 'cua-may-khac');
    expect(extra.containsKey('sellTax'), isFalse); // chưa sửa thuế thì không ghi thuế
  });

  testWidgets('Bán lẻ: trang bàn phòng nói rõ không dùng và chỉ sang Ngành hàng', (t) async {
    final server = _Server()..settings['sellProfile'] = 'Retail';
    await _open(t, server, const TableRulesSetupScreen(), act: (wait) async {
      expect(find.text('Không dùng bàn / phòng'), findsOneWidget);
      expect(find.text('Đổi ngành hàng'), findsOneWidget);
      expect(find.text('Hỏi số khách khi mở bàn'), findsNothing);
    });
  });

  testWidgets('Còn bàn đang mở thì không cho tắt bàn', (t) async {
    final server = _Server();
    await http.runWithClient(() async {}, () => MockClient((r) async => server.reply(r)));
    var openTables = true;
    await t.binding.setSurfaceSize(const Size(390, 900));
    final perm = PermissionProvider();
    await perm.loadPermissions(role: 'Admin', freshSession: true);
    await http.runWithClient(() async {
      await t.pumpWidget(MultiProvider(providers: [
        ChangeNotifierProvider(create: (_) => AuthProvider()),
        ChangeNotifierProvider.value(value: perm),
      ], child: MaterialApp(theme: ThemeProvider().lightTheme, home: const TableRulesSetupScreen())));
      Future<void> wait() async {
        for (var i = 0; i < 8; i++) {
          await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
          await t.pump(const Duration(milliseconds: 80));
        }
      }

      await wait();
      await t.tap(_switchOf('Bật bàn phục vụ'));
      await wait();
      expect(server.puts, isEmpty);
      openTables = false;
      await t.tap(_switchOf('Bật bàn phục vụ'));
      await wait();
      expect(server.changed, contains('enableResources'));
      await t.pumpWidget(const SizedBox());
      await t.pump(const Duration(seconds: 8));
    }, () => MockClient((r) async => r.url.path.contains('session') && openTables
        ? _ok([
            {'id': 'p1'},
          ])
        : server.reply(r)));
    perm.dispose();
  });

  testWidgets('Tắt QR order ngay trên trang QR (có hỏi lại), quy tắc khác giữ nguyên', (t) async {
    final server = _Server();
    await _open(t, server, const Scaffold(body: PosQrTableOrderScreen()), shot: 'page_qr_order', act: (wait) async {
      await t.tap(find.widgetWithText(SwitchListTile, 'QR order tại bàn'));
      await wait();
      expect(find.text('Tắt QR order tại bàn?'), findsOneWidget);
      expect(server.puts, isEmpty);
      await t.tap(find.text('Tắt'));
      await wait();
    });
    expect(server.changed, {'enableQrTableOrder'});
  });

  testWidgets('Ngành hàng: chỉ còn chọn ngành và đường dẫn sang các trang chi tiết', (t) async {
    final server = _Server();
    await _open(t, server, const PosSellIndustrySettingsScreen(), shot: 'page_industry', size: const Size(390, 1500), act: (wait) async {
      expect(find.byType(Switch), findsNothing);
      for (final p in PosSellProfile.values) {
        expect(find.text(p.label), findsWidgets, reason: p.label);
      }
      for (final page in ['Màn hình bán hàng', 'Bàn, phòng & tính giờ', 'Ca thu ngân & ngày bán', 'Hoa hồng & gói buổi']) {
        expect(find.text(page), findsOneWidget, reason: page);
      }
    });
  });
}
