import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zkteco_flutter_client/models/pos_sell_industry.dart';
import 'package:zkteco_flutter_client/screens/pos_sell_screen.dart';
import 'package:zkteco_flutter_client/services/pos_network_monitor.dart';
import 'package:zkteco_flutter_client/services/pos_offline_service.dart';
import 'package:zkteco_flutter_client/utils/navigation_notifier.dart';
import 'package:zkteco_flutter_client/utils/pos_pending_print_sink.dart';
import 'package:zkteco_flutter_client/utils/pos_pending_print_store.dart';
import 'package:zkteco_flutter_client/utils/pos_sell_print_settings.dart';
import 'package:zkteco_flutter_client/utils/pos_sell_settings_helper.dart';
import 'package:zkteco_flutter_client/widgets/notification_overlay.dart';

import 'support/pos_screen_harness.dart';

/// Phiếu bếp phải có ghi chú đơn, số khách, lượt gọi ở mọi đường in. Thử máy thật 30/12/2026: máy in lỗi, bấm «In lại»
/// thì phiếu ra thiếu ghi chú đơn; thu tiền tự in bếp cũng thiếu, bếp làm sai ý khách.
/// Máy in bếp giả luôn từ chối lệnh nên phiếu nằm lại ở «Phiếu chưa in»; nội dung lệnh đọc ở máy chủ giả.
void main() {
  setUpAll(() async {
    await loadPosFonts();
    SharedPreferences.setMockInitialValues({});
    await PosNetworkMonitor.instance.start();
  });
  setUp(() async {
    PosPendingPrintSink.instance.resetForTest();
    PosOfflineService.instance.onLogout();
    await PosOfflineService.instance.init('s1');
    NotificationOverlayManager().clear();
    PosSellSettingsHelper.lastProfile = PosSellProfile.restaurant;
    NavigationNotifier.mainLayoutReady.value = true;
  });
  tearDown(() => NavigationNotifier.mainLayoutReady.value = false);

  final startedAt = DateTime.now().toUtc().subtract(const Duration(minutes: 20)).toIso8601String();
  var version = 1;
  final line = {
    'id': 'l1', 'productId': 'p1', 'productName': 'Lẩu Thái', 'productCode': 'LT', 'qty': 1, 'unitPrice': 350000,
    'lineTotal': 350000, 'kitchenSentQty': 0,
  };
  // Món đã báo bếp từ lượt 1: phiếu lần này không được ghi nhầm «Lượt gọi: 1».
  final sentLine = {
    'id': 'l2', 'productId': 'p2', 'productName': 'Cơm chiên', 'productCode': 'CC', 'qty': 1, 'unitPrice': 50000,
    'lineTotal': 50000, 'kitchenSentQty': 1, 'kitchenRound': 1,
  };
  final order = {
    'id': 'ot1', 'orderNo': 'HD1', 'status': 'Draft', 'lines': [line, sentLine], 'items': [line, sentLine],
    'subTotal': 400000, 'total': 400000,
    'serviceResourceId': 't1', 'resourceSessionId': 'st1', 'serviceResourceName': 'Bàn 1', 'serviceAreaName': 'Tầng 1',
    'serviceStartedAt': startedAt, 'lockVersion': 1, 'note': 'Ít cay · Cọc đã thu: 200.000đ', 'guestCount': 3,
  };

  FakePosServer server() => FakePosServer({
        '/api/pos/sell-settings': (_) =>
            {'id': 'ss1', 'sellProfile': 'restaurant', 'enableResources': true, 'showFloorPlan': true},
        '/api/pos/service-areas': (_) => [
              {'id': 'a1', 'name': 'Tầng 1', 'code': 'T1', 'sortOrder': 1, 'isActive': true},
            ],
        '/api/pos/service-resources': (_) => [
              {
                'id': 't1', 'name': 'Bàn 1', 'code': 'B1', 'areaId': 'a1', 'areaName': 'Tầng 1', 'sortOrder': 1,
                'capacity': 4, 'isActive': true, 'resourceKind': 'Table', 'occupancyStatus': 'Occupied',
                'openOrderId': 'ot1', 'openSessionId': 'st1', 'orderNo': 'HD1', 'sessionStartedAt': startedAt,
                'lineCount': 2, 'subtotal': 400000, 'hasOpenSession': true, 'guestCount': 3,
              },
            ],
        '/api/pos/products': (_) => {
              'items': [
                {
                  'id': 'p1', 'productCode': 'LT', 'name': 'Lẩu Thái', 'categoryId': 'c0', 'basePrice': 350000,
                  'onHandQty': 9, 'productType': '0', 'isActive': true, 'isDirectSale': true, 'units': const [],
                  'variants': const [],
                },
              ],
              'total': 1, 'totalCount': 1, 'page': 1, 'totalPages': 1,
            },
        '/api/pos/sales/ot1': (_) => {...order, 'lockVersion': version},
        '/lock': (_) => {'isLocked': true, 'isLockedByMe': true, 'lockVersion': version, 'orderId': 'ot1', 'order': order},
        '/heartbeat': (_) => {'isLocked': true, 'isLockedByMe': true, 'lockVersion': version},
        '/kitchen-send': (_) => {'sentLines': 1, 'kitchenRound': 2, 'lockVersion': ++version},
        '/complete': (_) => {...order, 'status': 'Completed'},
        '/api/pos/print-jobs/queue': (_) => {'problemCount': 0},
        '/api/pos/print-jobs': (_) => const FakeError('Máy in bếp đang bận'),
        '/api/pos/printers': (_) => [
              {
                'id': 'bep', 'name': 'Máy bếp', 'connectionType': 'Lan', 'paperSize': 'K80', 'isActive': true,
                'requiresAgent': true, 'documentTypes': ['KitchenSlip'],
              },
            ],
        '/api/pos/printers/routes': (_) => [
              {'documentType': 'KitchenSlip', 'printerId': 'bep', 'isActive': true},
            ],
      });

  /// Chờ cả đồng hồ giả lẫn việc đọc ghi tệp thật.
  Future<void> wait(WidgetTester t, [int n = 14]) async {
    for (var i = 0; i < n; i++) {
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 15)));
      await t.pump(const Duration(milliseconds: 120));
    }
  }

  /// Phiếu bếp đã gửi lên máy chủ, theo thứ tự gửi. Chờ tới khi đủ [want] phiếu.
  Future<List<Map<String, dynamic>>> slips(WidgetTester t, FakePosServer s, int want) async {
    for (var i = 0;; i++) {
      await wait(t, 4);
      final out = [
        for (final b in s.bodies('/api/pos/print-jobs'))
          if (b['documentType'] == 'KitchenSlip') Map<String, dynamic>.from(jsonDecode(b['payload'] as String) as Map),
      ];
      if (out.length >= want || i >= 40) return out;
    }
  }

  Future<void> sellScreen(WidgetTester t, FakePosServer s, PosKitchenSlipPrintMode mode, Future<void> Function() body) async {
    SharedPreferences.setMockInitialValues({});
    await t.runAsync(() => PosSellPrintSettings(
          cupLabelPrintMode: PosCupLabelPrintMode.off, kitchenSlipPrintMode: mode).save());
    version = 1;
    await withPosScreen(t, s, const PosSellScreen(), () async {
      await wait(t);
      await t.tap(find.text('Bàn 1').first);
      await wait(t);
      await body();
    }, size: const Size(1280, 800));
    // Đóng kho ngoại tuyến theo đồng hồ thật: lượt ghi còn theo đồng hồ giả của ca này thì ca sau chờ mãi.
    var closed = false;
    await t.runAsync(() async {
      unawaited(PosOfflineService.instance.saveCart('-', const {}).whenComplete(() => closed = true));
      unawaited(PosOfflineService.instance.onLogout());
    });
    for (var i = 0; i < 200 && !closed; i++) {
      await wait(t, 1);
    }
  }

  const limit = Timeout(Duration(seconds: 90));

  testWidgets('máy in bếp lỗi rồi «In lại»: phiếu ra đủ ghi chú đơn, số khách, lượt gọi như lần đầu', (t) async {
    final s = server();
    await sellScreen(t, s, PosKitchenSlipPrintMode.manual, () async {
      await t.tap(find.textContaining('Báo bếp (').hitTestable().first);
      final first = await slips(t, s, 1);
      expect(first.first['slipInfo'], {'round': 2, 'orderNote': 'Ít cay', 'guests': 3});
      expect(first.first['reprintTag'], isNull);

      // Phiếu treo ghi xuống máy: tắt app mở lại vẫn in đủ.
      await wait(t, 6);
      final held = (await PosPendingPrintStore.load(storeId: 's1')).kitchen;
      expect(held.map((j) => j.slipInfo?.toJson()), [first.first['slipInfo']]);

      final sentBefore = (await slips(t, s, 1)).length;
      await t.tap(find.byIcon(Icons.print_disabled_outlined).hitTestable().first);
      await wait(t);
      await t.tap(find.text('In lại').hitTestable().first);
      final again = await slips(t, s, sentBefore + 1);
      expect(again.length, greaterThan(sentBefore), reason: 'bấm «In lại» phải gửi lệnh in mới');
      expect(again.last['reprintTag'], 'IN LẠI');
      expect(again.last['slipInfo'], first.first['slipInfo']);
    });
  }, timeout: limit);

  testWidgets('thu tiền tự in phiếu bếp phần chưa báo: có ghi chú đơn và số khách', (t) async {
    final s = server();
    await sellScreen(t, s, PosKitchenSlipPrintMode.auto, () async {
      await t.sendKeyEvent(LogicalKeyboardKey.f9);
      await wait(t, 24);
      // Nút chốt tiền bỏ qua lần chạm quá sớm sau khi mở màn (chống bấm đúp, tính theo giờ thật).
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 900)));
      await t.tap(find.textContaining('HOÀN TẤT').hitTestable().last);
      final sent = await slips(t, s, 1);
      expect(sent, isNotEmpty, reason: 'chế độ tự động: thu tiền phải in phiếu bếp phần chưa báo');
      expect(sent.first['slipInfo'], {'orderNote': 'Ít cay', 'guests': 3});
      await wait(t, 6);
      final held = (await PosPendingPrintStore.load(storeId: 's1')).kitchen;
      expect(held.map((j) => j.slipInfo?.orderNote), ['Ít cay']);
    });
  }, timeout: limit);

  test('phiếu treo do bản app cũ lưu (chưa có thông tin phiếu) vẫn đọc được', () {
    final old = PendingKitchenPrintJob.fromJson({
      'id': 'kitchen_1', 'isCancel': false, 'tableName': 'Bàn 1', 'senderName': 'NV',
      'lines': [
        {'productName': 'Lẩu Thái', 'qty': 1},
      ],
    });
    expect(old.slipInfo, isNull);
    expect(old.toJson().containsKey('slipInfo'), isFalse);
    expect(old.copyWith(attemptCount: 1).lines.single.productName, 'Lẩu Thái');
  });
}
