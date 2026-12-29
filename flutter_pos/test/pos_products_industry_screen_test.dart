import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:sbox_pos/models/pos_product.dart';
import 'package:sbox_pos/screens/pos/pos_product_editor_page.dart';
import 'package:sbox_pos/screens/pos/pos_sell_industry_settings_screen.dart';
import 'package:sbox_pos/screens/pos/pos_split_report_screens.dart';
import 'package:sbox_pos/screens/pos_products_screen.dart';
import 'package:sbox_pos/utils/pos_sell_settings_helper.dart';
import 'package:sbox_pos/widgets/notification_overlay.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/pos_screen_harness.dart';

/// Hàng hóa (topping bật / tắt tồn, đổi nhóm hàng loạt), thiết lập ngành bán, danh mục báo cáo theo dữ liệu đang có.
void main() {
  setUpAll(() async {
    await initializeDateFormatting('vi_VN');
    await loadPosFonts();
  });
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    NotificationOverlayManager().clear();
    PosSellSettingsHelper.lastProfile = null;
    PosSellSettingsHelper.lastUsage = null;
  });

  Map<String, Object?> product(int i, {Map<String, Object?> extra = const {}}) => {
        'id': 'p$i', 'productCode': 'SP$i', 'name': 'Món số $i', 'categoryId': 'c1', 'categoryName': 'Cà phê', 'basePrice': 25000,
        'onHandQty': 9, 'productType': 'Goods', 'isActive': true, 'isDirectSale': true, 'baseUnitName': 'Ly',
        'units': const [], 'variants': const [], ...extra,
      };
  Object? page(List<Map<String, Object?>> items) => {
        'items': items, 'total': items.length, 'totalCount': items.length, 'sellableTotal': items.length, 'page': 1, 'totalPages': 1,
      };
  const categories = [
    {'id': 'c1', 'name': 'Cà phê', 'sortOrder': 0},
    {'id': 'c2', 'name': 'Nước ngọt', 'sortOrder': 1},
  ];

  group('Đổi nhóm hàng loạt', () {
    FakePosServer server(bool canEdit) => FakePosServer({
          '/api/pos/products': (_) => page([product(1), product(2), product(3)]),
          '/api/pos/catalog/categories': (_) => categories,
          '/api/pos/products/bulk-category': (_) => {'updated': 2},
          '/my-permissions': (_) => [
                {'module': 'PosProducts', 'canView': true, 'canEdit': canEdit},
              ],
        });

    testWidgets('chọn 2 món → chuyển nhóm một lần', (t) async {
      final srv = server(true);
      await withPosScreen(t, srv, const PosProductsScreen(), () async {
        final boxes = find.byType(Checkbox).hitTestable();
        expect(boxes, findsNWidgets(4), reason: 'ô chọn tất cả + 3 món');
        await t.tap(boxes.at(1));
        await t.pump();
        await t.tap(boxes.at(2));
        await settle(t, 3);
        expect(find.text('Đã chọn 2'), findsOneWidget);
        await t.tap(find.text('Đổi nhóm hàng'));
        await settle(t, 5);
        await shot(t, 'doi-nhom');
        expect(find.text('Đổi nhóm hàng cho 2 hàng'), findsOneWidget);
        await t.tap(find.descendant(of: find.byType(AlertDialog), matching: find.text('Nước ngọt')));
        await settle(t);
        final body = srv.bodies('/bulk-category').single;
        expect((body['productIds'] as List).length, 2);
        expect(body['categoryId'], 'c2');
        expect(find.text('Đã chọn 2'), findsNothing);
      }, size: const Size(1500, 900));
    });

    testWidgets('không có quyền sửa hàng hóa thì không có nút', (t) async {
      await withPosScreen(t, server(false), const PosProductsScreen(), () async {
        await t.tap(find.byType(Checkbox).hitTestable().at(1));
        await settle(t, 3);
        expect(find.text('Đã chọn 1'), findsOneWidget);
        expect(find.text('Đổi nhóm hàng'), findsNothing);
      }, size: const Size(1500, 900), auth: FakeAuth(role: 'Cashier'));
    });
  });

  group('Topping bật / tắt quản lý tồn', () {
    FakePosServer server(Map<String, Object?> item) => FakePosServer({
          '/api/pos/products/p1': (_) => item,
          '/api/pos/catalog/categories': (_) => categories,
          '/api/pos/sell-settings': (_) => {'id': 'ss1', 'sellProfile': 'Restaurant'},
        });

    testWidgets('tắt: ẩn ô tồn kho; lưu gửi đúng công tắc', (t) async {
      final item = product(1, extra: {'productType': 'Topping', 'toppingTrackStock': true});
      final srv = server(item);
      await withPosScreen(
          t, srv, PosProductEditorPage(productType: PosProductType.topping, product: PosProduct.fromJson(item)), () async {
        final sw = find.widgetWithText(SwitchListTile, 'Quản lý tồn kho topping');
        await t.scrollUntilVisible(sw, 200, scrollable: find.byType(Scrollable).first);
        expect(t.widget<SwitchListTile>(sw).value, isTrue);
        await shot(t, 'topping-bat');
        await t.tap(sw);
        await settle(t, 3);
        await shot(t, 'topping-tat');
        expect(find.text('Có khai Định lượng NVL thì khi bán vẫn trừ nguyên vật liệu.'), findsOneWidget);
        await t.tap(find.text('Lưu').hitTestable().last);
        await settle(t);
        final put = srv.requests.where((r) => r.method == 'PUT' && r.url.path.endsWith('/api/pos/products/p1'));
        expect(put, isNotEmpty, reason: '${srv.calls}');
        expect(srv.bodies('/api/pos/products/p1').last['toppingTrackStock'], isFalse);
      });
    });
  });

  group('Thiết lập ngành bán', () {
    FakePosServer server({String profile = 'Restaurant', String? extra, Map<String, Object?> usage = const {}}) => FakePosServer({
          '/api/pos/sell-settings': (_) => {
                'id': 'ss1', 'sellProfile': profile, 'enableResources': profile != 'Retail', 'showFloorPlan': profile != 'Retail',
                'allowProvisionalBill': true, 'enableMultiDeviceDraftLock': true, 'promptGuestCountOnOpen': true,
                if (extra != null) 'extraJson': extra,
              },
          '/feature-usage': (_) => usage,
          '/profile-change-impact': (rq) => rq.url.queryParameters['to'] == 'Gym'
              ? [
                  {'key': 'timed', 'label': 'Tính giờ', 'detail': '3 dịch vụ đang bán', 'kept': true},
                  {'key': 'kitchen', 'label': 'Báo bếp', 'detail': 'đang có 2 máy in bếp', 'kept': false},
                ]
              : const [],
        });
    Finder group(String id) => find.byKey(PageStorageKey<String>('pos_sell_industry_group_$id'));
    Finder top() => find.byType(Scrollable).first;

    testWidgets('công tắc gom thành nhóm thu gọn; bấm mới mở', (t) async {
      await withPosScreen(t, server(), const PosSellIndustrySettingsScreen(), () async {
        for (final id in ['sell', 'kitchen', 'money', 'stock', 'advanced']) {
          await t.scrollUntilVisible(group(id), 200, scrollable: top());
          expect(group(id), findsOneWidget, reason: id);
        }
        expect(find.text('Cho phép bán khi hết hàng / tồn âm'), findsNothing);
        await shot(t, 'nganh-gon');
        await t.tap(find.text('Kho'));
        await settle(t, 5);
        expect(find.text('Cho phép bán khi hết hàng / tồn âm'), findsOneWidget);
        await shot(t, 'nganh-kho');
      }, size: const Size(420, 900));
    });

    testWidgets('đổi ngành: nói rõ phần nào vẫn giữ, phần nào sẽ tắt', (t) async {
      await withPosScreen(t, server(), const PosSellIndustrySettingsScreen(), () async {
        final gym = find.textContaining('Gym').first;
        await t.scrollUntilVisible(gym, 200, scrollable: top());
        await t.tap(gym);
        await settle(t);
        await shot(t, 'nganh-doi');
        final dialog = find.byType(AlertDialog);
        expect(dialog, findsOneWidget);
        String all() => [for (final x in t.widgetList<Text>(find.descendant(of: dialog, matching: find.byType(Text)))) x.data ?? ''].join('\n');
        expect(all(), contains('Vẫn giữ vì đang có dữ liệu:\n• Tính giờ: 3 dịch vụ đang bán'));
        expect(all(), contains('Sẽ tắt:\n• Báo bếp: đang có 2 máy in bếp'));
        expect(all(), contains('được giữ nguyên'));
        await t.tap(find.text('Hủy'));
        await settle(t, 3);
      });
    });

    testWidgets('giờ nhận / trả phòng: hiện cho ngành khác khi còn dịch vụ thuê theo ngày', (t) async {
      for (final (usage, extra, shown) in [
        (const <String, bool>{}, null, false),
        (const <String, bool>{'dayProducts': true}, null, true),
        (const <String, bool>{}, '{"hotel":{"checkInHour":14}}', true),
      ]) {
        PosSellSettingsHelper.lastUsage = usage;
        await withPosScreen(t, server(profile: 'RoomHourly', extra: extra, usage: usage),
            const PosSellIndustrySettingsScreen(section: 'resources'), () async {
          final card = find.textContaining('nhận / trả phòng', skipOffstage: false);
          expect(card.evaluate().isNotEmpty, shown, reason: '$usage $extra');
        }, size: const Size(900, 4000));
      }
    });
  });

  testWidgets('Đổi ngành không làm mất báo cáo của dữ liệu cũ', (t) async {
    Future<Set<String>> names(Map<String, Object?> usage) async {
      PosSellSettingsHelper.lastUsage = null;
      late Set<String> r;
      final srv = FakePosServer({
        '/api/pos/sell-settings': (_) => {'id': 'ss1', 'sellProfile': 'Retail'},
        '/feature-usage': (_) => usage,
      });
      await withPosScreen(t, srv, const PosReportsHubScreen(), () async {
        await shot(t, 'bao-cao-${usage.length}');
        r = {for (final x in t.widgetList<Text>(find.byType(Text, skipOffstage: false))) x.data ?? ''};
      },
          size: const Size(1200, 3000),
          auth: FakeAuth(modules: const ['PosShipping', 'PosBooking', 'PosReportStayGuests', 'PosReportSessionExpiry', 'PosReportRevenue']));
      return r;
    }

    const byData = ['Đặt bàn & cọc', 'Sổ khách lưu trú', 'Thẻ tập sắp hết hạn'];
    final plain = await names(const {});
    expect(plain, contains('Vận chuyển'), reason: 'bán lẻ có giao hàng');
    expect(plain.intersection(byData.toSet()), isEmpty);
    expect(await names(const {'reservations': true, 'stayGuests': true, 'sessionBalances': true}), containsAll(byData));
  });
}
