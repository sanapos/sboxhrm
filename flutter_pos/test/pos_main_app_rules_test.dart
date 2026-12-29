import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:sbox_pos/models/pos_price_list.dart';
import 'package:sbox_pos/models/pos_product.dart';
import 'package:sbox_pos/models/pos_sale_order.dart';
import 'package:sbox_pos/models/pos_sell_industry.dart';
import 'package:sbox_pos/providers/permission_provider.dart';
import 'package:sbox_pos/utils/navigation_notifier.dart';
import 'package:sbox_pos/utils/notification_navigation.dart';
import 'package:sbox_pos/utils/permission_role_options.dart';
import 'package:sbox_pos/utils/pos_price_list_resolver.dart';
import 'package:sbox_pos/utils/pos_sell_store_settings.dart';
import 'package:sbox_pos/utils/store_role_helper.dart';
import 'package:sbox_pos/widgets/pos/pos_product_unit_view.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/pos_screen_harness.dart';

/// Quy tắc bán hàng app chính sửa từ 10/12 tới 21/12, đưa sang app Android 6: hai app phải ra cùng số tiền.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Topping bật / tắt quản lý tồn', () {
    PosProduct topping({Object? track, bool send = true}) => PosProduct.fromJson({
          'id': 't1', 'productCode': 'TP1', 'name': 'Trân châu', 'productType': 'Topping', 'basePrice': 5000,
          'sortOrder': 7, if (send) 'toppingTrackStock': track,
        });

    test('tắt → không giữ tồn; bật hoặc máy chủ cũ không gửi → giữ như trước', () {
      expect(topping(track: false).tracksStock, isFalse);
      expect(topping(track: true).tracksStock, isTrue);
      expect(topping(send: false).tracksStock, isTrue);
      final goods = PosProduct.fromJson(const {'id': 'g', 'productCode': 'G', 'name': 'Bánh', 'productType': 'Goods', 'toppingTrackStock': false});
      expect(goods.tracksStock, isTrue, reason: 'công tắc chỉ áp cho topping');
    });

    test('mở lại app (danh mục đọc từ máy) vẫn giữ công tắc và số thứ tự món', () {
      final back = PosProduct.fromJson(jsonDecode(jsonEncode(topping(track: false).toSellCacheJson())) as Map<String, dynamic>);
      expect(back.tracksStock, isFalse);
      expect(back.sortOrder, 7);
    });

    test('lưu món gửi kèm công tắc', () {
      expect(topping(track: false).toUpsertJson()['toppingTrackStock'], isFalse);
    });
  });

  group('Bảng giá', () {
    final day = DateTime(2026, 12, 20);
    test('chỉ tự chọn bảng đánh dấu mặc định và còn hạn; không có → giá niêm yết', () {
      const wholesale = PosPriceList(id: 'si', name: 'Giá sỉ');
      final expired = PosPriceList(id: 'cu', name: 'Tết cũ', isDefault: true, validTo: DateTime(2026, 2, 1));
      const second = PosPriceList(id: 'b', name: 'Mặc định 2', isDefault: true, sortOrder: 5);
      const first = PosPriceList(id: 'a', name: 'Mặc định 1', isDefault: true, sortOrder: 1);
      expect(pickDefaultPosPriceList([wholesale], at: day), isNull, reason: 'cửa hàng chỉ có «Giá sỉ»: khách lẻ vẫn theo giá niêm yết');
      expect(pickDefaultPosPriceList([expired], at: day), isNull, reason: 'bảng hết hạn thì máy chủ từ chối thanh toán');
      expect(pickDefaultPosPriceList([wholesale, expired, second, first], at: day)?.id, 'a');
    });

    test('ĐVT lớn không có dòng giá riêng: giữ giá thùng của danh mục, không lấy giá 1 lon', () {
      final beer = PosProduct.fromJson({
        'id': 'bia', 'productCode': 'BIA', 'name': 'Bia', 'productType': 'Goods', 'basePrice': 12000,
        'variants': [
          {'id': 'thung', 'variantName': 'Thùng', 'basePrice': 280000, 'attributeJson': '{"_unit":"Thùng","_rate":24}'},
        ],
      });
      PosProductUnitView view({String? variantId, String? unitId, required double price}) => PosProductUnitView(
          viewKey: variantId ?? unitId ?? 'bia', label: '', displayCode: 'BIA', basePrice: price, costPrice: 0, onHandQty: 10,
          variantId: variantId, unitId: unitId);
      final base = {posPriceListItemKey(productId: 'bia'): 11000.0};
      List<double> prices(Map<String, double> o) => [
            for (final v in applyPosPriceListToViews(
                [view(price: 12000), view(unitId: 'loc', price: 70000), view(variantId: 'thung', price: 280000)], beer, o))
              v.basePrice,
          ];
      expect(prices(base), [11000, 70000, 280000]);
      expect(prices({...base, posPriceListItemKey(productId: 'bia', unitId: 'loc'): 65000}), [11000, 65000, 280000]);
      expect(prices({...base, posPriceListItemKey(productId: 'bia', variantId: 'thung'): 260000}), [11000, 70000, 260000]);
    });
  });

  group('Đổi ngành bán', () {
    final base = PosStoreSellSettingsDto.fromJson(const {
      'sellProfile': 'Restaurant', 'enableResources': true, 'showFloorPlan': true, 'allowProvisionalBill': true,
      'enableMultiDeviceDraftLock': true, 'promptGuestCountOnOpen': true,
    });

    test('không ghi đè tùy chọn cửa hàng đã tự chỉnh', () {
      final gym = base.withProfileDefaults(PosSellProfile.gym);
      expect(gym.allowProvisionalBill, isFalse, reason: 'chưa chỉnh tay → theo phòng gym');
      expect(gym.showFloorPlan, isFalse);
      final manual = base.copyWith(allowProvisionalBill: false).withProfileDefaults(PosSellProfile.retail);
      expect(manual.allowProvisionalBill, isFalse, reason: 'khác mặc định nhà hàng = đã tự chỉnh → giữ');
      final flagged = base
          .copyWith(extraJson: '{"manualFlags":["enableMultiDeviceDraftLock"]}')
          .withProfileDefaults(PosSellProfile.gym);
      expect(flagged.enableMultiDeviceDraftLock, isTrue);
    });

    test('sang khách sạn: giờ chốt ngày 12h, trừ khi cửa hàng đã đặt giờ khác', () {
      expect(base.withProfileDefaults(PosSellProfile.hotel).reportDayStartHour, 12);
      expect(base.copyWith(reportDayStartHour: 5).withProfileDefaults(PosSellProfile.hotel).reportDayStartHour, 5);
    });
  });

  group('Tiền phòng, tiền giờ', () {
    test('tính theo đêm chỉ cho khách sạn hoặc cửa hàng đã lưu quy tắc nhận / trả phòng', () {
      expect(PosHotelStayPolicy.forStore(true, null).nightMode, isTrue);
      expect(PosHotelStayPolicy.forStore(false, null).nightMode, isFalse);
      expect(PosHotelStayPolicy.forStore(false, '{"receiptStore":{}}').nightMode, isFalse);
      expect(PosHotelStayPolicy.forStore(false, '{"hotel":{"checkInHour":14}}').nightMode, isTrue);
      expect(PosHotelStayPolicy.forStore(false, 'không phải json').nightMode, isFalse);
    });

    test('dòng giờ chỉ trừ phần bàn tạm dừng nằm trong giờ của chính nó', () {
      final t0 = DateTime.utc(2026, 12, 20, 10);
      DateTime at(int min) => t0.add(Duration(minutes: min));
      String log(List<(int, int)> xs) => xs
          .map((x) => '${at(x.$1).millisecondsSinceEpoch ~/ 1000}-${at(x.$2).millisecondsSinceEpoch ~/ 1000}')
          .join(';');
      int? pause(String? l, int total, int from, int to) =>
          PosServiceBillingCalc.sessionPauseOverlapMinutes(l, total, at(from), at(to));
      // Dừng phút 10–30; dòng thứ hai mở lúc phút 40 → không trừ gì.
      expect(pause(log([(10, 30)]), 20, 0, 60), 20);
      expect(pause(log([(10, 30)]), 20, 40, 60), 0);
      expect(pause(log([(10, 30), (50, 55)]), 25, 20, 52), 12);
      expect(pause(null, 0, 0, 60), 0);
      // Phiên cũ không có nhật ký, hoặc nhật ký lệch tổng (gộp bàn) → dùng tổng phút dừng như trước.
      expect(pause(null, 20, 0, 60), isNull);
      expect(pause(log([(10, 30)]), 45, 0, 60), isNull);
      expect(pause('hỏng', 20, 0, 60), isNull);
    });

    test('bàn đang tạm dừng, dòng mở sau lúc dừng: không trừ phần dừng trước khi dòng bắt đầu', () {
      final start = DateTime.utc(2026, 12, 20, 11);
      expect(
          PosServiceBillingCalc.elapsedMinutes(start, start.add(const Duration(minutes: 30)),
              pausedAt: start.subtract(const Duration(hours: 1))),
          0);
      expect(
          PosServiceBillingCalc.elapsedMinutes(start, start.add(const Duration(minutes: 30)),
              pausedAt: start.add(const Duration(minutes: 20))),
          20);
    });

    test('bàn quên đóng hiện theo ngày', () {
      PosServiceResourceDto table(Duration open) => PosServiceResourceDto.fromJson({
            'id': 'r1', 'code': 'B1', 'name': 'Bàn 1', 'lineCount': 1,
            'sessionStartedAt': DateTime.now().toUtc().subtract(open).toIso8601String(),
          });
      expect(table(const Duration(days: 13, hours: 13, minutes: 12)).elapsedLabel, '13 ngày 13h');
      expect(table(const Duration(hours: 22, minutes: 9, seconds: 30)).elapsedLabel, '22h10p');
    });
  });

  test('Món trong đơn đọc được tiến độ bếp', () {
    final l = PosSaleOrderLine.fromJson(const {
      'id': 'l1', 'productId': 'p1', 'productName': 'Phở', 'qty': 3, 'kitchenSentQty': 3, 'kitchenDoneQty': 2, 'kitchenPrepStatus': 'cooking',
    });
    expect((l.kitchenDoneQty, l.kitchenPrepStatus), (2, 'cooking'));
    expect(PosSaleOrderLine.fromJson(const {'id': 'l2', 'productId': 'p1', 'productName': 'Phở', 'qty': 1}).kitchenPrepStatus, isNull);
  });

  group('Cách tính thuế', () {
    Future<PosSellStoreSettings> load(Object? settings) {
      SharedPreferences.setMockInitialValues({'pos_sell_tax_mode': PosSellTaxMode.orderTotal.key, 'pos_sell_default_vat_rate': 10.0});
      PosSellStoreSettings.invalidateServerCache();
      return http.runWithClient(
          () => PosSellStoreSettings.load(),
          () => FakePosServer({'/api/pos/sell-settings': (_) => settings}).client);
    }

    test('máy chủ chưa đặt thuế = giá đã gồm thuế, không lấy bản lưu riêng trên máy', () async {
      final s = await load({'id': 'ss', 'sellProfile': 'Retail', 'extraJson': ''});
      expect((s.taxMode, s.defaultVatRate), (PosSellTaxMode.includedInPrice, 8));
    });

    test('mất mạng thì mới dùng bản trên máy', () async {
      final s = await load(const FakeError('Không kết nối được', 503));
      expect((s.taxMode, s.defaultVatRate), (PosSellTaxMode.orderTotal, 10));
    });
  });

  group('Bấm thông báo mở đúng bàn', () {
    setUp(() {
      NavigationNotifier.pendingOpenTableOrderId.value = null;
      NavigationNotifier.posHubTab.value = 0;
    });

    test('món đã xong / gửi thu ngân / đơn QR bàn → sang tab Bán, mở đơn của bàn', () {
      for (final type in ['PosKitchenReady', 'PosPaymentRequest', 'pos_qr_table_order']) {
        NavigationNotifier.pendingOpenTableOrderId.value = null;
        final key = normalizeNotificationEntityType(type);
        expect(isPosTableNotification(key), isTrue, reason: type);
        requestOpenPosTableFromNotification(key, 'd1');
        expect((NavigationNotifier.posHubTab.value, NavigationNotifier.pendingOpenTableOrderId.value), (2, 'd1'), reason: type);
      }
    });

    test('khách QR gọi nhân viên: mã kèm theo là bàn, chỉ mở màn bán', () {
      requestOpenPosTableFromNotification(normalizeNotificationEntityType('PosTableCall'), 'ban-1');
      expect((NavigationNotifier.posHubTab.value, NavigationNotifier.pendingOpenTableOrderId.value), (2, null));
    });

    test('thông báo khác giữ nguyên chỗ đang đứng', () {
      for (final type in ['PosSaleOrder', 'Leave', 'Notification', '', null]) {
        expect(isPosTableNotification(normalizeNotificationEntityType(type)), isFalse, reason: '$type');
      }
    });
  });

  group('Quyền', () {
    Future<PermissionProvider> load(String role, http.Response Function() reply) async {
      SharedPreferences.setMockInitialValues({});
      final p = PermissionProvider();
      await http.runWithClient(() => p.loadPermissions(role: role, freshSession: true, cacheKey: 'u:s'),
          () => MockClient((_) async => reply()));
      return p;
    }

    http.Response json(Object data) => http.Response.bytes(utf8.encode(jsonEncode({'isSuccess': true, 'data': data})), 200,
        headers: {'content-type': 'application/json; charset=utf-8'});

    test('máy chủ trả rỗng / lỗi mạng: nhân viên mọi vai vẫn bán được', () async {
      for (final role in ['Employee', 'Cashier', 'Waiter']) {
        expect((await load(role, () => json(const []))).canView('PosSell'), isTrue, reason: role);
        expect((await load(role, () => throw http.ClientException('mất mạng'))).canView('PosSell'), isTrue, reason: role);
      }
    });

    test('máy chủ nói «không được bán» thì giữ đúng «không»', () async {
      final p = await load('Cashier', () => json([
            {'module': 'PosSell', 'canView': false},
            {'module': 'PosProducts', 'canView': true},
          ]));
      expect((p.canView('PosSell'), p.canView('PosProducts')), (false, true));
    });

    test('có vai Bếp / Bar', () {
      expect(StoreRoleHelper.isKitchenRole('Kitchen'), isTrue);
      expect(StoreRoleHelper.isKitchenRole('Cashier'), isFalse);
      expect(PermissionRoleOptions.displayNameOf('kitchen'), 'Bếp / Bar');
    });
  });
}
