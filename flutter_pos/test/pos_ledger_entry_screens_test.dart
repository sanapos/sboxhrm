import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:intl/date_symbol_data_local.dart';
import 'package:intl/intl.dart';
import 'package:sbox_pos/models/pos_customer.dart';
import 'package:sbox_pos/models/pos_product.dart';
import 'package:sbox_pos/models/pos_sale_order.dart';
import 'package:sbox_pos/models/pos_sell_industry.dart';
import 'package:sbox_pos/models/pos_store_printer.dart';
import 'package:sbox_pos/screens/pos/pos_appointment_day_screen.dart';
import 'package:sbox_pos/services/api_service.dart';
import 'package:sbox_pos/services/branch_session.dart';
import 'package:sbox_pos/utils/pos_sale_order_print.dart';
import 'package:sbox_pos/utils/pos_sell_unit_views.dart';
import 'package:sbox_pos/widgets/notification_overlay.dart';
import 'package:sbox_pos/widgets/pos/pos_combo_component_picker.dart';
import 'package:sbox_pos/widgets/pos/pos_customer_debt_collect_dialog.dart';
import 'package:sbox_pos/widgets/pos/pos_purchase_entry_tools.dart';
import 'package:sbox_pos/widgets/pos/pos_sale_order_receipt_view.dart';
import 'package:sbox_pos/widgets/pos/pos_sell_cart_chrome.dart';
import 'package:sbox_pos/widgets/pos/pos_stock_card_table.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/pos_screen_harness.dart';

/// Ghi sổ một lần dù bấm lại, thẻ kho theo chi nhánh, định lượng chỉ nhận nguyên liệu / hàng hóa, chi tiết hóa đơn.
void main() {
  setUpAll(() async {
    await initializeDateFormatting('vi_VN');
    await loadPosFonts();
  });
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    NotificationOverlayManager().clear();
    BranchSession.instance.clear();
    ApiService.currentBranchId = null;
  });
  tearDown(() {
    BranchSession.instance.clear();
    ApiService.currentBranchId = null;
  });

  Widget opener(void Function(BuildContext) open) => Scaffold(
        body: Builder(builder: (c) => Center(child: TextButton(onPressed: () => open(c), child: const Text('mở')))),
      );

  testWidgets('Thu nợ: bấm lại sau khi lỗi gửi cùng mã, mở hộp khác thì mã mới', (t) async {
    var fail = true;
    final srv = FakePosServer({
      '/payments': (_) => fail ? const FakeError('Máy chủ đang bận') : {'id': 'pt1'},
    });
    final customer = PosCustomer.fromJson(const {'id': 'k1', 'code': 'KH1', 'name': 'Chị Hoa', 'currentDebt': 150000});
    await withPosScreen(
        t, srv, opener((c) => showPosCustomerDebtCollectDialog(c, customer: customer)), () async {
      Future<void> press() async {
        await t.tap(find.descendant(of: find.byType(Dialog), matching: find.byType(FilledButton)));
        await settle(t);
      }

      await t.tap(find.text('mở'));
      await settle(t, 4);
      await press();
      expect(find.byType(Dialog), findsOneWidget, reason: 'lỗi thì hộp còn đó để bấm lại');
      fail = false;
      await press();
      expect(find.byType(Dialog), findsNothing);
      await t.tap(find.text('mở'));
      await settle(t, 4);
      await press();
      final ids = [for (final b in srv.bodies('/payments')) b['clientRequestId'] as String?];
      expect(ids.first, isNotEmpty);
      expect(ids.toSet().length, 2, reason: '$ids');
      expect(ids.last, isNot(ids.first));
      expect(ids.sublist(0, ids.length - 1).toSet(), {ids.first});
    });
  });

  group('Thẻ kho', () {
    FakePosServer server() => FakePosServer({
          '/api/pos/stock': (rq) => {
                'usesBranches': true,
                'qtyAfterScope': rq.url.queryParameters['branchId'] == 'all' ? 'store' : 'branch',
                'items': [
                  {'id': 's1', 'productId': 'p1', 'type': 'Sale', 'qtyChange': -2, 'qtyAfter': 6, 'createdAt': '2026-12-20T03:00:00Z', 'partnerName': 'Khách lẻ'},
                ],
              },
        });
    Widget card() => Scaffold(
        body: PosStockCardView(productId: 'p1', moneyFmt: NumberFormat('#,##0', 'vi_VN'), dateFmt: DateFormat('dd/MM/yyyy HH:mm')));

    testWidgets('cửa hàng có chi nhánh: theo chi nhánh đang xem, đổi được sang tất cả', (t) async {
      BranchSession.instance
        ..usesBranches = true
        ..headquarterId = 'a'
        ..branches = const [
          BranchOption(id: 'a', code: 'HQ', name: 'Trụ sở', isHeadquarter: true, isActive: true),
          BranchOption(id: 'b', code: 'B', name: 'Chi nhánh Bình Thạnh', isHeadquarter: false, isActive: true),
        ]
        ..currentId = 'b';
      final srv = server();
      List<String?> asked() => [
            for (final r in srv.requests)
              if (r.url.path.endsWith('/api/pos/stock')) r.url.queryParameters['branchId'],
          ];
      await withPosScreen(t, srv, card(), () async {
        expect(asked(), ['b']);
        expect(find.text('Tồn chi nhánh'), findsOneWidget);
        await t.tap(find.text('Chi nhánh Bình Thạnh'));
        await settle(t, 4);
        await shot(t, 'the-kho');
        await t.tap(find.text('Tất cả chi nhánh').last);
        await settle(t);
        expect(asked(), ['b', 'all']);
        expect(find.text('Tồn toàn CH'), findsOneWidget);
      });
    });

    testWidgets('cửa hàng một điểm bán: không có ô chọn chi nhánh', (t) async {
      final srv = server();
      await withPosScreen(t, srv, card(), () async {
        expect(find.byType(PopupMenuButton<String>), findsNothing);
        expect(srv.requests.where((r) => r.url.path.endsWith('/api/pos/stock')).single.url.queryParameters.containsKey('branchId'), isFalse);
      });
    });
  });

  testWidgets('Chọn định lượng: chỉ nguyên liệu và hàng hóa; combo nhận dịch vụ nhưng không lồng combo', (t) async {
    final srv = FakePosServer({
      '/api/pos/products': (rq) {
        final items = [
          for (final (id, type) in const [
            ('Đường', 'Material'), ('Lon bia', 'Goods'), ('Cắt tóc', 'Service'), ('Trân châu', 'Topping'), ('Combo nhậu', 'Combo'),
          ])
            {'id': id, 'productCode': id, 'name': id, 'productType': type, 'basePrice': 1000, 'isActive': true},
        ];
        return {'items': rq.url.queryParameters['page'] == '1' ? items : const [], 'total': 5, 'totalCount': 5};
      },
    });
    for (final (materials, seen, hidden) in [
      (true, ['Đường', 'Lon bia'], ['Cắt tóc', 'Trân châu', 'Combo nhậu']),
      (false, ['Đường', 'Lon bia', 'Cắt tóc', 'Trân châu'], ['Combo nhậu']),
    ]) {
      await withPosScreen(
          t, srv, opener((c) => PosComboComponentPicker.show(c, api: ApiService(), materialsPreferred: materials)), () async {
        await t.tap(find.text('mở'));
        await settle(t);
        for (final x in seen) {
          expect(find.text(x), findsWidgets, reason: 'định lượng: $materials');
        }
        for (final x in hidden) {
          expect(find.text(x), findsNothing, reason: 'định lượng: $materials');
        }
      });
    }
  });

  test('Hoàn thành phiếu nhập đang tạm: gửi hình thức trả tiền đang chọn; danh sách không gửi thì giữ theo phiếu', () async {
    final srv = FakePosServer({'/r1/complete': (_) => {'id': 'r1', 'status': 'Completed'}});
    await http.runWithClient(() async {
      await ApiService().completePosPurchaseReceipt('r1', paymentMethod: 'Chuyển khoản');
      await ApiService().completePosPurchaseReceipt('r1');
    }, () => srv.client);
    expect(srv.bodies('/r1/complete'), [{'paymentMethod': 'Chuyển khoản'}, const <String, dynamic>{}]);
  });

  test('Tải ảnh hàng hóa lên: gắn chi nhánh đang thao tác', () async {
    final srv = FakePosServer({});
    ApiService.currentBranchId = 'b';
    await http.runWithClient(
        () => ApiService().uploadPosProductImage('p1', List.filled(8, 1), 'anh.png'), () => srv.client);
    expect(srv.requests.single.headers['X-Branch-Id'], 'b');
  });

  testWidgets('Thu thêm cọc: gửi số cọc đang thấy để hai máy không thu chồng', (t) async {
    final at = DateTime.now().toUtc().add(const Duration(hours: 1)).toIso8601String();
    final srv = FakePosServer({
      '/api/pos/service-resources': (_) => [
            {'id': 'g1', 'name': 'Ghế 1', 'code': 'G1', 'areaId': 'a1', 'areaName': 'Tầng 1', 'isActive': true, 'resourceKind': 'Chair', 'occupancyStatus': 'Free'},
          ],
      '/api/pos/service-areas': (_) => [{'id': 'a1', 'name': 'Tầng 1', 'code': 'T1', 'isActive': true}],
      '/api/pos/resource-reservations': (_) => [
            {
              'id': 'd1', 'resourceId': 'g1', 'resourceCode': 'G1', 'resourceName': 'Ghế 1', 'customerName': 'Chị Hoa', 'guestCount': 1,
              'reservedAt': at, 'durationMinutes': 60, 'status': 'Booked', 'depositAmount': 200000, 'depositPaid': 50000,
            },
          ],
      '/d1/deposit': (_) => {'id': 'd1'},
    });
    await withPosScreen(t, srv, const PosAppointmentDayScreen(sellProfile: PosSellProfile.salon), () async {
      await shot(t, 'lich-hen');
      await t.tap(find.textContaining('Chị Hoa').hitTestable().first);
      await settle(t, 5);
      await shot(t, 'lich-hen-mo');
      await t.tap(find.text('Thu cọc').hitTestable().first);
      await settle(t, 5);
      await t.enterText(find.descendant(of: find.byType(AlertDialog), matching: find.byType(TextField)).first, '30000');
      await t.tap(find.descendant(of: find.byType(AlertDialog), matching: find.widgetWithText(FilledButton, 'Thu cọc')));
      final body = srv.bodies('/d1/deposit').single;
      expect((body['amount'], body['expectedPaid']), (30000, 50000));
    });
  });

  testWidgets('Chi tiết hóa đơn: ghi tên bàn, không lặp size ở cột ĐVT', (t) async {
    final order = PosSaleOrder.fromJson(const {
      'id': 'o1', 'orderNo': 'HD0001', 'status': 'Completed', 'subTotal': 38000, 'total': 38000, 'paidAmount': 38000,
      'paymentMethod': 'Tiền mặt', 'createdAt': '2026-12-14T08:00:00Z', 'serviceResourceName': 'Bàn 5', 'serviceAreaName': 'Tầng 2',
      'lines': [
        {'id': 'l1', 'productId': 'p1', 'productName': 'Trà sữa — Size L', 'unitName': 'Size L', 'qty': 1, 'unitPrice': 38000, 'lineTotal': 38000},
        {'id': 'l2', 'productId': 'p2', 'productName': 'Nước suối', 'unitName': 'Chai', 'qty': 1, 'unitPrice': 0, 'lineTotal': 0},
      ],
    });
    await withPosScreen(
        t, FakePosServer({}), Scaffold(body: SingleChildScrollView(child: PosSaleOrderReceiptView(order: order))), () async {
      await shot(t, 'hoa-don');
      expect(find.textContaining('Tầng 2 · Bàn 5', findRichText: true), findsWidgets);
      expect(find.text('Size L'), findsNothing);
      expect(find.text('Chai'), findsOneWidget);
    }, size: const Size(900, 1200));
  });

  testWidgets('In lại đơn đã cộng VAT khi cửa hàng nay để «giá đã gồm thuế»: in đúng như lúc bán', (t) async {
    final srv = FakePosServer({
      '/api/pos/print-jobs': (_) => {'jobId': 'j1', 'printerId': 'm1', 'status': 'Completed', 'agentOnlineForPrinter': 1},
      '/print-jobs/j1': (_) => {'id': 'j1', 'status': 'Completed'},
    });
    PosSaleOrder order(int vat) => PosSaleOrder.fromJson({
          'id': 'o$vat', 'orderNo': 'HD$vat', 'status': 'Completed', 'subTotal': 100000, 'total': 100000, 'vatAmount': vat,
          'paidAmount': 100000 + vat, 'paymentMethod': 'Tiền mặt', 'createdAt': '2026-12-14T08:00:00Z',
          'lines': [
            {'id': 'l1', 'productId': 'p1', 'productName': 'Cà phê', 'qty': 1, 'unitPrice': 100000, 'lineTotal': 100000},
          ],
        });
    var done = 0;
    await withPosScreen(
        t,
        srv,
        opener((c) async {
          for (final vat in [8000, 0]) {
            await printPosSaleOrder(
                context: c, order: order(vat), overridePrinter: const PosStorePrinter(id: 'm1', name: 'Máy quầy', connectionType: 'Sunmi'),
                preferDevicePrintOnly: true, showFeedback: false);
            done++;
          }
        }), () async {
      await t.tap(find.text('mở'));
      for (var i = 0; i < 20 && done < 2; i++) {
        await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 25)));
        await settle(t);
      }
      final jobs = [for (final b in srv.bodies('/api/pos/print-jobs')) jsonDecode(b['payload'] as String) as Map];
      expect([for (final j in jobs) j['vatIncludedInPrice']], [false, true], reason: '${srv.calls}');
      await t.pump(const Duration(minutes: 3)); // đồng hồ chờ lệnh in (2 phút)
    });
  });

  testWidgets('Dán hàng loạt vào phiếu nhập: đối chiếu theo chi nhánh đang thao tác', (t) async {
    ApiService.currentBranchId = 'b';
    final srv = FakePosServer({'/doc-lines/resolve': (_) => const {'lines': []}});
    await withPosScreen(
        t, srv, opener((c) => posPickPurchaseDocLines(c, isReturn: false, supplierId: 's1')), () async {
      await t.tap(find.text('mở'));
      await settle(t, 5);
      await t.enterText(find.byType(TextField).hitTestable().first, 'ST\t10\t12000');
      await t.tap(find.byType(FilledButton).hitTestable().first);
      await settle(t);
      final body = srv.bodies('/doc-lines/resolve').single;
      expect((body['branchId'], body['supplierId']), ('b', 's1'));
    });
  });

  testWidgets('Dưới giỏ hàng: ghi «Đơn … · tự lưu khi sửa hàng», chưa có đơn thì không hiện gì', (t) async {
    for (final (no, text) in [('TMP01', 'Đơn TMP01 · tự lưu khi sửa hàng'), (null, '')]) {
      await t.pumpWidget(MaterialApp(home: Scaffold(body: PosSellDraftSyncBar(draftOrderNo: no))));
      final shown = [for (final e in find.byType(Text).evaluate()) (e.widget as Text).data];
      expect(shown, [if (text.isNotEmpty) text]);
    }
  });

  test('Món định lượng / combo: nguyên liệu đổi tồn thì bỏ bản đơn vị tính đã nhớ', () {
    PosProduct p(double? sellable) => PosProduct.fromJson({
          'id': 'p1', 'productCode': 'P1', 'name': 'Combo', 'basePrice': 10000, 'updatedAt': '2026-12-14T08:00:00Z', 'sellableQty': sellable,
        });
    expect(posSellViewsStamp(p(3)), posSellViewsStamp(p(3)));
    expect(posSellViewsStamp(p(3)), isNot(posSellViewsStamp(p(2))));
  });
}
