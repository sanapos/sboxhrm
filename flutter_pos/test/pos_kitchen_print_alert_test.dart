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
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sbox_pos/models/pos_sell_industry.dart';
import 'package:sbox_pos/models/user.dart';
import 'package:sbox_pos/providers/auth_provider.dart';
import 'package:sbox_pos/providers/permission_provider.dart';
import 'package:sbox_pos/screens/pos_sell_screen.dart';
import 'package:sbox_pos/services/pos_network_monitor.dart';
import 'package:sbox_pos/services/pos_offline_service.dart';
import 'package:sbox_pos/theme/sbox_theme.dart';
import 'package:sbox_pos/utils/navigation_notifier.dart';
import 'package:sbox_pos/utils/pos_print_orchestrator.dart';
import 'package:sbox_pos/utils/pos_sell_settings_helper.dart';
import 'package:sbox_pos/widgets/notification_overlay.dart';

/// Bấm «Báo bếp» trên màn bán thật, máy đang bán không cắm máy in nào: một lần bấm chỉ một thông báo, nói đúng tình
/// trạng máy in của quán.
enum _Printer { none, otherDeviceOff, notShared }

final _startedAt = DateTime.now().toUtc().subtract(const Duration(minutes: 20)).toIso8601String();
var _printer = _Printer.none;
var _sent = false;
final _calls = <String>[];

const _dishes = {'l1': 'Cuộn bụng cá hồi bơ', 'l2': 'Set sashimi cá hồi, cá trích ép trứng', 'l3': 'Mì udon bò Mỹ'};
const _jobId = '00000000-0000-4000-8000-000000000001';

Map<String, Object?> get _order {
  final lines = [
    for (final e in _dishes.entries)
      {
        'id': e.key, 'productId': 'p${e.key}', 'productName': e.value, 'productCode': e.key, 'qty': 1, 'unitPrice': 99000,
        'lineTotal': 99000, 'kitchenSentQty': _sent ? 1 : 0,
      },
  ];
  return {
    'id': 'ot1', 'orderNo': 'HD0042', 'status': 'Draft', 'lines': lines, 'items': lines, 'subTotal': 297000, 'total': 297000,
    'serviceResourceId': 't1', 'resourceSessionId': 'st1', 'serviceResourceName': 'Bàn 4', 'serviceAreaName': 'Trong nhà',
    'serviceStartedAt': _startedAt, 'lockVersion': _sent ? 2 : 1,
    'tableSession': {'guestCount': 2, 'accumulatedPauseMinutes': 0, 'isPaused': false},
  };
}

MockClient _api() => MockClient((req) async {
      final p = req.url.path;
      if (p.contains('/print-jobs')) _calls.add('${req.method} ${p.split('/api/pos/').last}');
      Object? data = const [];
      if (p.endsWith('/api/pos/sell-settings')) {
        data = {'id': 'ss1', 'sellProfile': 'restaurant', 'enableResources': true, 'showFloorPlan': true};
      } else if (p.endsWith('/api/pos/service-areas')) {
        data = [{'id': 'a1', 'name': 'Trong nhà', 'code': 'T1', 'sortOrder': 1, 'isActive': true}];
      } else if (p.endsWith('/api/pos/service-resources')) {
        data = [
          {
            'id': 't1', 'name': 'Bàn 4', 'code': 'B4', 'areaId': 'a1', 'areaName': 'Trong nhà', 'sortOrder': 1, 'capacity': 4,
            'isActive': true, 'resourceKind': 'Table', 'occupancyStatus': 'Occupied', 'openOrderId': 'ot1',
            'openSessionId': 'st1', 'orderNo': 'HD0042', 'sessionStartedAt': _startedAt, 'lineCount': 3, 'subtotal': 297000,
            'guestCount': 2, 'pendingKitchenCount': _sent ? 0 : 3,
          },
        ];
      } else if (p.endsWith('/kitchen-send')) {
        _sent = true;
        data = {
          'sentLines': 3, 'alreadyAllSent': false, 'kitchenRound': 1, 'lockVersion': 2, 'orderId': 'ot1',
          'sentItems': [for (final e in _dishes.entries) {'lineId': e.key, 'productId': 'p${e.key}', 'productName': e.value, 'qty': 1}],
        };
      } else if (p.endsWith('/api/pos/printers')) {
        data = [
          if (_printer != _Printer.none)
            {
              'id': 'xp', 'name': 'Máy in XP-80C', 'connectionType': 'Usb', 'isActive': true, 'requiresAgent': true, 'paperSize': 'K80',
              'isDeviceLocal': _printer == _Printer.notShared, 'ownerDeviceId': _printer == _Printer.notShared ? 'may-quay' : null,
              'healthStatus': 'Offline',
              'lastSeenAt': DateTime.now().toUtc().subtract(const Duration(days: 3)).toIso8601String(),
              'documentTypes': ['SaleInvoice', 'KitchenSlip', 'KitchenVoid'],
            },
        ];
      } else if (p.endsWith('/api/pos/printers/routes')) {
        data = [
          if (_printer != _Printer.none)
            for (final d in ['SaleInvoice', 'KitchenSlip', 'KitchenVoid']) {'documentType': d, 'printerId': 'xp', 'isActive': true},
        ];
      } else if (p.endsWith('/api/pos/print-jobs') && req.method == 'POST') {
        data = {
          'jobId': _jobId, 'printerId': 'xp', 'printerName': 'Máy in XP-80C', 'requiresAgent': true, 'status': 'Queued',
          'agentOnlineForPrinter': 0,
        };
      } else if (p.contains('/api/pos/print-jobs/$_jobId')) {
        data = {'jobId': _jobId, 'id': _jobId, 'status': 'Queued', 'printerId': 'xp', 'printerName': 'Máy in XP-80C'};
      } else if (p.contains('/api/pos/sales/ot1')) {
        data = _order;
      }
      return http.Response(jsonEncode({'isSuccess': true, 'data': data}), 200, headers: {'content-type': 'application/json; charset=utf-8'});
    });

void _platform() {
  final m = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  m.setMockStreamHandler(const EventChannel('com.sboxhrm/sunmi_scanner'), MockStreamHandler.inline(onListen: (_, __) {}));
  m.setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'), (_) async => Directory.systemTemp.createTempSync('sbox_alert').path);
}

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

class _Auth extends AuthProvider {
  @override
  User? get user => User(
      id: 'u1', employeeId: 'e1', email: 'admin@comganam.vn', fullName: 'Nguyễn Văn An', role: 'Admin', storeId: 's1',
      allowedModules: const ['PosSell', 'PosProducts', 'PosBooking', 'PosCustomers', 'PosSaleOrders']);
}

Future<void> _wait(WidgetTester t, [int n = 12]) async {
  for (var i = 0; i < n; i++) {
    await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 25)));
    await t.pump(const Duration(milliseconds: 120));
  }
}

void main() {
  setUpAll(() async {
    await _loadFonts();
    _platform();
    SharedPreferences.setMockInitialValues({});
    await PosNetworkMonitor.instance.start();
    await PosOfflineService.instance.init('s1');
  });
  setUp(() {
    _platform();
    PosSellSettingsHelper.lastProfile = PosSellProfile.restaurant;
    NavigationNotifier.mainLayoutReady.value = true;
    PosPrintOrchestrator.instance.debugPrinters = [];
    _sent = false;
    _calls.clear();
    NotificationOverlayManager().clear();
  });
  tearDown(() => NavigationNotifier.mainLayoutReady.value = false);

  /// Mở Bàn 4 rồi bấm Báo bếp; trả mọi thông báo đã hiện trong 15 giây sau đó.
  Future<List<NotificationOverlayItem>> sendToKitchen(WidgetTester t) async {
    await _wait(t);
    await t.tap(find.text('Bàn 4').first);
    await _wait(t);
    await t.tap(find.textContaining('Báo bếp').hitTestable().first);
    final seen = <String, NotificationOverlayItem>{};
    for (var i = 0; i < 125; i++) {
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 5)));
      await t.pump(const Duration(milliseconds: 120));
      for (final n in NotificationOverlayManager().notifications) {
        seen[n.id] = n;
      }
    }
    return seen.values.toList();
  }

  Future<void> onSellScreen(WidgetTester t, _Printer printer, Future<void> Function() act) async {
    _printer = printer;
    t.view.physicalSize = const Size(390, 844);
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
          home: const NotificationOverlay(child: PosSellScreen()),
        ),
      ));
      await _wait(t);
      await act();
      await t.pumpWidget(const SizedBox());
      await t.pump(const Duration(seconds: 15));
    }, _api);
  }

  testWidgets('quán chưa có máy in bếp: báo xong việc, không cảnh báo, không giữ phiếu', (t) async {
    await onSellScreen(t, _Printer.none, () async {
      final n = (await sendToKitchen(t)).single;
      expect(n.type, NotificationType.success);
      expect(n.title, 'Đã báo bếp 3 món');
      expect(n.message, 'Quán chưa có máy in bếp nên không in phiếu giấy.');
      expect(n.compact, isFalse, reason: 'thẻ, để đọc trọn câu');
      expect(find.byIcon(Icons.print_disabled_outlined), findsNothing);
      expect(_calls.where((c) => c.startsWith('POST')), isEmpty);
    });
  });

  testWidgets('máy in cắm ở thiết bị khác đang tắt: một thẻ nói cả hai ý, in lại đúng lệnh cũ', (t) async {
    await onSellScreen(t, _Printer.otherDeviceOff, () async {
      final n = (await sendToKitchen(t)).single;
      expect(n.type, NotificationType.warning);
      expect(n.title, 'Đã báo bếp 3 món, chưa in phiếu giấy');
      expect(n.message, 'Máy in XP-80C cắm ở thiết bị khác của quán đang tắt hoặc mất mạng.');
      expect(n.actionLabel, 'Xem phiếu');

      n.onTap!();
      await _wait(t);
      expect(find.text('Phiếu chưa in (1)'), findsOneWidget);
      expect(find.text('Máy in XP-80C đang tắt hoặc mất mạng'), findsOneWidget);
      _calls.clear();
      await t.tap(find.text('In lại'));
      await _wait(t);
      expect(_calls, contains('POST print-jobs/$_jobId/retry'));
      expect(_calls, isNot(contains('POST print-jobs')), reason: 'gửi lệnh mới là bếp nhận hai phiếu khi máy in mở lại');
      expect(NotificationOverlayManager().notifications.single.title, 'Phiếu vẫn chưa in');
      expect(find.text('Phiếu chưa in (1)'), findsOneWidget);

      NotificationOverlayManager().clear();
      await t.tap(find.byTooltip('Bỏ phiếu'));
      await _wait(t, 4);
      await t.tap(find.widgetWithText(FilledButton, 'Bỏ phiếu'));
      await _wait(t);
      expect(_calls, contains('POST print-jobs/$_jobId/cancel'));
      expect(find.textContaining('Phiếu chưa in'), findsNothing);
      expect(find.byIcon(Icons.print_disabled_outlined), findsNothing);
    });
  });

  testWidgets('máy in riêng của thiết bị khác, chưa chia sẻ: nói đúng lý do, không gửi lệnh lên máy chủ', (t) async {
    await onSellScreen(t, _Printer.notShared, () async {
      final n = (await sendToKitchen(t)).single;
      expect(n.title, 'Đã báo bếp 3 món, chưa in phiếu giấy');
      expect(n.message, 'Máy in XP-80C cắm ở thiết bị khác của quán và chưa được chia sẻ.');
      expect(_calls.where((c) => c.startsWith('POST')), isEmpty);
      n.onTap!();
      await _wait(t);
      expect(find.textContaining('bật «Dùng cho máy khác»'), findsOneWidget);
    });
  });
}
