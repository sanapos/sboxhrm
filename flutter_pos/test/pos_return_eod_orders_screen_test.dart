import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:sbox_pos/models/pos_sell_industry.dart';
import 'package:sbox_pos/screens/pos/pos_end_of_day_screen.dart';
import 'package:sbox_pos/screens/pos_sale_order_list_screen.dart';
import 'package:sbox_pos/screens/pos_sale_return_screen.dart';
import 'package:sbox_pos/utils/pos_sell_settings_helper.dart';
import 'package:sbox_pos/widgets/notification_overlay.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/pos_screen_harness.dart';

/// Trả hàng, tổng kết cuối ngày, danh sách hóa đơn: các sửa của app chính từ 10/12 tới 21/12 đưa sang app Android 6.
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

  group('Trả hàng: hình thức hoàn theo hình thức đã thu', () {
    Map<String, Object?> order(String method) => {
          'id': 'o1', 'orderNo': 'HD0001', 'status': 'Completed', 'subTotal': 50000, 'total': 50000, 'paidAmount': 50000,
          'paymentMethod': method, 'createdAt': '2026-12-20T03:00:00Z', 'saleDate': '2026-12-18T03:00:00Z',
          'lines': [
            {'id': 'l1', 'productId': 'p1', 'productName': 'Cà phê đen', 'productCode': 'CF', 'qty': 2, 'unitPrice': 25000, 'lineTotal': 50000},
          ],
        };
    FakePosServer server(String method) => FakePosServer({
          '/api/pos/sales/o1': (_) => order(method),
          '/api/pos/sell-settings': (_) => {'id': 'ss1', 'sellProfile': 'Retail', 'extraJson': '{"cancelReturnReasons":{"enabled":false}}'},
          '/o1/return': (_) => {'refundTotal': 25000, 'returnNo': 'TH1'},
        });

    for (final (paid, refund) in const [
      ('Tiền mặt', 'Tiền mặt'),
      ('Tiền mặt + Chuyển khoản', 'Tiền mặt'),
      ('BIDV 0123456789', 'Chuyển khoản'),
      ('Tingee', 'Chuyển khoản'),
      ('VietQR', 'VietQR'),
      ('MoMo', 'Ví điện tử'),
      ('Thẻ', 'Thẻ'),
    ]) {
      testWidgets('đơn thu «$paid» → hoàn «$refund», gửi đúng hình thức đang hiện', (t) async {
        final srv = server(paid);
        await withPosScreen(t, srv, const PosSaleReturnScreen(orderId: 'o1'), () async {
          final field = find.byType(DropdownButtonFormField<String>);
          await t.scrollUntilVisible(field, 120, scrollable: find.byType(Scrollable).first);
          expect(find.descendant(of: field, matching: find.text(refund)), findsWidgets);
          expect(find.textContaining('18/12/2026'), findsOneWidget, reason: 'ngày bán, không phải ngày tạo đơn');

          await t.tap(find.byIcon(Icons.add).hitTestable().first);
          await settle(t, 3);
          await t.tap(find.text('TRẢ HÀNG').hitTestable());
          await settle(t);
          if (find.text('Xác nhận trả hàng').evaluate().isNotEmpty) {
            expect(find.textContaining('cho khách qua $refund?'), findsOneWidget);
            await t.tap(find.descendant(of: find.byType(AlertDialog), matching: find.text('Trả hàng')));
          } else {
            await t.tap(find.descendant(of: find.byType(Dialog), matching: find.byType(FilledButton)).last);
          }
          await settle(t);
          expect(srv.bodies('/o1/return').single['refundPaymentMethod'], refund);
        }, size: const Size(400, 900));
      });
    }
  });

  testWidgets('Cuối ngày: thu nợ, hoàn trả và COD hiện trên màn, cộng ra «Tiền mặt thu trong kỳ»', (t) async {
    final srv = FakePosServer({
      '/api/pos/reports/end-of-day': (_) => {
            'from': '2026-12-15T00:00:00', 'to': '2026-12-15T23:59:00', 'generatedAt': '2026-12-15T22:00:00', 'orderCount': 4,
            'totalSales': 211923, 'netSales': 206923, 'refundTotal': 48077, 'cashTotal': 195000, 'actualReceived': 195000,
            'debtCollected': 90000, 'debtCollectedCash': 70000, 'refundPaid': 48077, 'refundPaidCash': 48077,
            'codCollected': 120000, 'drawerCash': 216923, 'fundInToday': 356923,
          },
      '/api/pos/reports/end-of-day/staff': (_) => const [],
      '/api/pos/cashier-shifts': (_) => {'enabled': false, 'items': const []},
      '/api/pos/sell-settings': (_) => {'id': 'ss1', 'sellProfile': 'Retail'},
    });
    await withPosScreen(t, srv, const PosEndOfDayScreen(), () async {
      Finder row(String label) => find.ancestor(of: find.text(label), matching: find.byType(Row)).first;
      void shows(String label, String value) =>
          expect(find.descendant(of: row(label), matching: find.text(value)), findsOneWidget, reason: '$label = $value');
      await t.scrollUntilVisible(find.text('QUỸ VÀO HÔM NAY').first, 200, scrollable: find.byType(Scrollable).first);
      shows('Trả hàng trong ngày', '48.077');
      shows('Khách trả nợ', '90.000');
      shows('· tiền mặt', '70.000');
      shows('Hoàn tiền trả hàng', '-48.077');
      shows('COD hãng vận chuyển trả (vào tài khoản)', '120.000');
      shows('TIỀN MẶT THU TRONG KỲ', '216.923');
      expect(find.text('(chưa gồm tiền đầu ca)'), findsOneWidget);
      expect(find.text('TIỀN MẶT TRONG KÉT'), findsNothing, reason: 'số này chưa gồm tiền đầu ca, gọi là «trong két» thì đếm luôn lệch');
    }, size: const Size(420, 1000));
  });

  group('Danh sách hóa đơn', () {
    Map<String, Object?> order(String id, {String? table, String? customer}) => {
          'id': id, 'orderNo': 'HD$id', 'status': 'Completed', 'subTotal': 50000, 'total': 50000, 'paidAmount': 50000,
          'paymentMethod': 'Tiền mặt', 'createdAt': '2026-12-20T03:00:00Z', 'lines': const [],
          if (table != null) 'serviceResourceName': table, if (customer != null) 'customerName': customer,
        };
    FakePosServer server() => FakePosServer({
          '/api/pos/sales': (_) => {
                'items': [order('1', table: 'Bàn 5', customer: 'Chị Hoa'), order('2', table: 'Bàn 6'), order('3', customer: 'Anh Nam'), order('4')],
                'total': 4, 'totalCount': 4, 'page': 1, 'totalPages': 1,
              },
        });

    for (final (name, size) in [('điện thoại', const Size(390, 900)), ('máy bàn', const Size(1500, 900))]) {
      testWidgets('$name: ghi kèm tên bàn', (t) async {
        await withPosScreen(t, server(), const PosSaleOrderListScreen(), () async {
          expect(find.text('Bàn 5 · Chị Hoa'), findsWidgets);
          expect(find.text('Bàn 6 · Khách lẻ'), findsWidgets);
          expect(find.text('Anh Nam'), findsWidgets);
          expect(find.text('Khách lẻ'), findsWidgets);
        }, size: size);
      });
    }

    testWidgets('Đổi sang ngành không giao hàng mà còn vận đơn: vẫn có nút tem / tra vận đơn', (t) async {
      final counts = <int>[];
      for (final hasShipments in [false, true]) {
        PosSellSettingsHelper.lastProfile = PosSellProfile.salon;
        PosSellSettingsHelper.lastUsage = {'shipments': hasShipments};
        await withPosScreen(t, server(), const PosSaleOrderListScreen(), () async {
          counts.add(find.byIcon(Icons.local_shipping_outlined).evaluate().length);
        }, size: const Size(390, 900));
      }
      expect(counts.first, 0);
      expect(counts.last, greaterThan(0));
    });
  });
}
