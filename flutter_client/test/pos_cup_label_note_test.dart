import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zkteco_flutter_client/models/pos_sell_industry.dart';
import 'package:zkteco_flutter_client/screens/pos_sell_screen.dart';
import 'package:zkteco_flutter_client/services/pos_network_monitor.dart';
import 'package:zkteco_flutter_client/services/pos_offline_service.dart';
import 'package:zkteco_flutter_client/utils/navigation_notifier.dart';
import 'package:zkteco_flutter_client/utils/pos_cup_label_print.dart';
import 'package:zkteco_flutter_client/utils/pos_pending_print_sink.dart';
import 'package:zkteco_flutter_client/utils/pos_pending_print_store.dart';
import 'package:zkteco_flutter_client/utils/pos_sell_print_settings.dart';
import 'package:zkteco_flutter_client/utils/pos_sell_settings_helper.dart';
import 'package:zkteco_flutter_client/widgets/notification_overlay.dart';

import 'support/pos_screen_harness.dart';

/// Ghi chú trên tem dán ly, bấm thật trên màn bán: ghi chú món, ghi chú đơn, đổi ghi chú sau khi đã in.
/// Máy tem giả luôn từ chối lệnh nên mọi tem nằm lại ở «Phiếu chưa in» — đọc từ đó đúng chữ sẽ lên tem.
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

  /// Đơn đang mở của Bàn 1 trên máy chủ giả.
  late Map<String, Object?> order;
  late int version;

  Map<String, Object?> line({num qty = 2, num sent = 0, String? note, String? sentContent}) => {
        'id': 'l1', 'productId': 'p1', 'productName': 'Cà phê đen', 'productCode': 'CF', 'qty': qty, 'unitPrice': 25000,
        'lineTotal': 25000 * qty, 'kitchenSentQty': sent, 'lineNote': note, 'kitchenSentContent': sentContent,
      };

  void openOrder(Map<String, Object?> l, {String? note}) {
    version = 1;
    order = {
      'id': 'ot1', 'orderNo': 'HD1', 'status': 'Draft', 'lines': [l], 'items': [l], 'subTotal': 50000, 'total': 50000,
      'serviceResourceId': 't1', 'resourceSessionId': 'st1', 'serviceResourceName': 'Bàn 1', 'serviceAreaName': 'Tầng 1',
      'serviceStartedAt': startedAt, 'lockVersion': version, 'note': note,
    };
  }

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
                'lineCount': 1, 'subtotal': 50000, 'hasOpenSession': true,
              },
            ],
        '/api/pos/products': (_) => {
              'items': [
                {
                  'id': 'p1', 'productCode': 'CF', 'name': 'Cà phê đen', 'categoryId': 'c0', 'basePrice': 25000,
                  'onHandQty': 9, 'productType': '0', 'isActive': true, 'isDirectSale': true, 'units': const [],
                  'variants': const [],
                },
              ],
              'total': 1, 'totalCount': 1, 'page': 1, 'totalPages': 1,
            },
        '/api/pos/sales/ot1': (_) => order,
        '/lock': (_) => {'isLocked': true, 'isLockedByMe': true, 'lockVersion': version, 'orderId': 'ot1', 'order': order},
        '/heartbeat': (_) => {'isLocked': true, 'isLockedByMe': true, 'lockVersion': version},
        '/kitchen-send': (_) => {'sentLines': 1, 'kitchenRound': 1, 'lockVersion': ++version},
        '/complete': (_) => {...order, 'status': 'Completed'},
        '/api/pos/print-jobs/queue': (_) => {'problemCount': 0},
        '/api/pos/print-jobs': (_) => const FakeError('Máy tem đang bận'),
        '/api/pos/printers': (_) => [
              {
                'id': 'tem', 'name': 'Máy tem quầy', 'connectionType': 'Lan', 'printerBrand': 'label', 'textMode': 'tspl',
                'paperSize': 'roll_1_50x30', 'isActive': true, 'requiresAgent': true, 'documentTypes': ['KitchenLabel'],
              },
            ],
        '/api/pos/printers/routes': (_) => [
              {'documentType': 'KitchenLabel', 'printerId': 'tem', 'isActive': true},
            ],
      });

  /// Chờ cả đồng hồ giả lẫn việc đọc ghi tệp thật.
  Future<void> wait(WidgetTester t, [int n = 14]) async {
    for (var i = 0; i < n; i++) {
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 15)));
      await t.pump(const Duration(milliseconds: 120));
    }
  }

  /// Tem đang nằm ở «Phiếu chưa in», cũ trước mới sau. Vẽ tem chạy theo đồng hồ thật nên chờ tới khi đủ [want] tem.
  Future<List<CupLabelTicket>> labels(WidgetTester t, int want) async {
    for (var i = 0;; i++) {
      await wait(t, 4);
      final snap = await PosPendingPrintStore.load(storeId: 's1');
      final out = [for (final job in snap.cups.reversed) ...job.tickets];
      if (out.length >= want || i >= 40) return out;
    }
  }

  Future<void> sellScreen(WidgetTester t, PosCupLabelPrintMode mode, Future<void> Function() body) async {
    SharedPreferences.setMockInitialValues({});
    await t.runAsync(() => PosSellPrintSettings(
          cupLabelPrintMode: mode, kitchenSlipPrintMode: PosKitchenSlipPrintMode.off).save());
    await withPosScreen(t, server(), const PosSellScreen(), () async {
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

  Future<void> dishNote(WidgetTester t, String note) async {
    await t.tap(find.byIcon(Icons.more_horiz).hitTestable().first);
    await wait(t);
    await t.tap(find.textContaining('Ghi chú').hitTestable().first);
    await wait(t);
    await t.enterText(find.byType(TextField).hitTestable().last, note);
    await wait(t, 4);
    await t.tap(find.text('Xong').hitTestable().last);
    await wait(t);
  }

  Future<void> orderNote(WidgetTester t, String note) async {
    await t.enterText(find.widgetWithText(TextField, 'Ghi chú đơn hàng'), note);
    await wait(t, 4);
  }

  Future<void> sendKitchen(WidgetTester t) async {
    await t.tap(find.textContaining('Báo bếp (').hitTestable().first);
    await wait(t, 24);
  }

  const limit = Timeout(Duration(seconds: 90));

  testWidgets('báo bếp: tem có ghi chú món và ghi chú đơn', (t) async {
    openOrder(line());
    await sellScreen(t, PosCupLabelPrintMode.withKitchen, () async {
      await dishNote(t, 'Ít đá');
      await orderNote(t, 'Khách mang đi');
      await sendKitchen(t);
      final out = await labels(t, 2);
      expect(out.map((e) => (e.productName, e.qtyLabel, e.note)), [
        ('Cà phê đen', '1/2', 'Ít đá · Khách mang đi'),
        ('Cà phê đen', '2/2', 'Ít đá · Khách mang đi'),
      ]);
    });
  }, timeout: limit);

  testWidgets('thêm ghi chú sau khi đã in tem: báo bếp lại thì tem món đó in lại', (t) async {
    openOrder(line());
    await sellScreen(t, PosCupLabelPrintMode.withKitchen, () async {
      await sendKitchen(t);
      expect((await labels(t, 2)).map((e) => (e.productName, e.note)), [('Cà phê đen', null), ('Cà phê đen', null)]);
      await dishNote(t, 'Ít đá, ít ngọt');
      await sendKitchen(t);
      final again = (await labels(t, 4)).skip(2);
      expect(again.map((e) => (e.productName, e.qtyLabel, e.note)), [
        ('SỬA: Cà phê đen', '1/2', 'Ít đá, ít ngọt'),
        ('SỬA: Cà phê đen', '2/2', 'Ít đá, ít ngọt'),
      ]);
    });
  }, timeout: limit);

  testWidgets('mở lại bàn đã báo bếp: không in lại tem; ghi chú máy khác đổi mà chưa báo thì in lại', (t) async {
    openOrder(line(sent: 2, note: 'Ít đá', sentContent: '{"t":"","n":"Ít đá"}'));
    await sellScreen(t, PosCupLabelPrintMode.withKitchen, () async {
      expect(find.textContaining('Báo bếp (').hitTestable(), findsNothing);
      await wait(t, 24);
      expect(await labels(t, 0), isEmpty);
    });
    openOrder(line(sent: 2, note: 'Nhiều đá', sentContent: '{"t":"","n":"Ít đá"}'));
    await sellScreen(t, PosCupLabelPrintMode.withKitchen, () async {
      await sendKitchen(t);
      expect((await labels(t, 2)).map((e) => (e.productName, e.note)),
          [('SỬA: Cà phê đen', 'Nhiều đá'), ('SỬA: Cà phê đen', 'Nhiều đá')]);
    });
  }, timeout: limit);

  testWidgets('in tem lúc thanh toán: có ghi chú đơn, bỏ câu hệ thống tự ghi', (t) async {
    openOrder(line(sent: 2), note: 'QR online — quán gọi lại xác nhận. Không đường · GPS 10.77123,106.70123');
    await sellScreen(t, PosCupLabelPrintMode.onCheckout, () async {
      await t.sendKeyEvent(LogicalKeyboardKey.f9);
      await wait(t, 24);
      // Nút chốt tiền bỏ qua lần chạm quá sớm sau khi mở màn (chống bấm đúp, tính theo giờ thật).
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 900)));
      await t.tap(find.textContaining('HOÀN TẤT').hitTestable().last);
      await wait(t);
      final anyway = find.textContaining('Vẫn thanh toán').hitTestable();
      if (anyway.evaluate().isNotEmpty) {
        await t.tap(anyway.first);
      }
      await wait(t);
      expect((await labels(t, 2)).map((e) => (e.productName, e.note)),
          [('Cà phê đen', 'Không đường'), ('Cà phê đen', 'Không đường')]);
    });
  }, timeout: limit);
}
