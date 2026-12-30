import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zkteco_flutter_client/models/pos_sell_industry.dart';
import 'package:zkteco_flutter_client/screens/pos_sell_screen.dart';
import 'package:zkteco_flutter_client/services/pos_network_monitor.dart';
import 'package:zkteco_flutter_client/services/pos_offline_service.dart';
import 'package:zkteco_flutter_client/utils/navigation_notifier.dart';
import 'package:zkteco_flutter_client/utils/pos_sell_settings_helper.dart';
import 'package:zkteco_flutter_client/widgets/notification_overlay.dart';

import 'fixtures/store_disk.dart';
import 'guide_shots/guide_shot_kit.dart';
import 'guide_shots/pos_guide_common.dart';

/// Bán tại quầy (HĐ 1, không bàn): thu tiền xong mà mất câu trả lời, máy chủ đã cấp đơn mới cho ô HĐ. Giỏ phải còn để
/// bấm lại lấy kết quả và in hóa đơn; trước đây giỏ bị làm trống ngầm, màn thanh toán hiện số cũ và bấm lại im lặng.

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
      name: 'pos-counter-pay', plain: true,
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
