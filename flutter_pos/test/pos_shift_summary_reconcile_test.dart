import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:sbox_pos/screens/pos/pos_cashier_shift_screen.dart';
import 'package:sbox_pos/screens/pos/pos_payment_gateway_settings_screen.dart';
import 'package:sbox_pos/screens/pos/pos_payment_reconcile_report_screen.dart';
import 'package:sbox_pos/screens/pos/pos_split_report_screens.dart';
import 'package:sbox_pos/utils/pos_thermal_printer_settings.dart';
import 'package:sbox_pos/widgets/notification_overlay.dart';
import 'package:sbox_pos/widgets/pos/pos_shift_summary_sheet.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/pos_screen_harness.dart';

/// Phiếu «Tổng kết ca» (xem + in khi giao ca) và báo cáo «Đối soát tiền về» (Tingee / loa MoMo).
void main() {
  setUpAll(loadPosFonts);
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    NotificationOverlayManager().clear();
  });

  const summary = {
    'shiftId': 'ca1', 'storeName': 'Cà phê Mộc', 'openedBy': 'Thu ngân Lan', 'orderCount': 12, 'revenue': 1500000,
    'openedAt': '2026-12-15T01:00:00Z', 'closedAt': '2026-12-15T09:30:00Z', 'payable': 1530000, 'debtTotal': 230000,
    'payments': [
      {'paymentMethod': 'Tiền mặt', 'total': 800000, 'count': 7},
      {'paymentMethod': 'Chuyển khoản', 'total': 500000, 'count': 4},
    ],
    'depositApplied': 0, 'openingCash': 500000, 'saleCash': 800000, 'refundCash': 50000,
    'expectedCash': 1250000, 'expectedCashNow': 1250000, 'countedCash': 1200000, 'difference': -50000,
    'products': [
      {'productName': 'Cà phê sữa đá', 'qty': 20, 'revenue': 600000},
      {'productName': 'Trà đào cam sả', 'qty': 15.5, 'revenue': 900000},
    ],
  };

  group('Tổng kết ca', () {
    final shift = {
      'id': 'ca1', 'status': 'Open', 'openedByName': 'Thu ngân Lan', 'openingCash': 500000, 'expectedCash': 1250000,
      'openedAt': DateTime.now().toUtc().subtract(const Duration(hours: 8)).toIso8601String(),
    };
    FakePosServer server({Object? answer = summary}) => FakePosServer({
          '/api/pos/cashier-shifts/current': (_) => {'enabled': true, 'open': true, 'shift': shift},
          '/api/pos/cashier-shifts': (_) => {'items': [shift]},
          '/ca1/close': (_) => {'shift': {...shift, 'status': 'Closed', 'countedCash': 1200000, 'difference': -50000}},
          '/ca1/summary': (_) => answer,
        });

    testWidgets('đóng ca xong mở ngay phiếu: tiền két, cách thanh toán, hàng đã bán', (t) async {
      await withPosScreen(t, server(), const PosCashierShiftScreen(), () async {
        await t.ensureVisible(find.text('Đóng ca'));
        await t.tap(find.text('Đóng ca'));
        await settle(t);
        expect(find.byType(BottomSheet), findsOneWidget);
        await shot(t, 'tong-ket-ca');
        for (final text in [
          'Tổng kết ca', 'Thu ngân Lan · 15/12/2026 08:00 → 15/12/2026 16:30', '12', '1.500.000 đ', '1.530.000 đ',
          '  Tiền mặt (7 phiếu)', '  Chuyển khoản (4 phiếu)', '  Ghi nợ', '230.000 đ', '− Hoàn tiền trả hàng',
          '= Tiền két kỳ vọng', 'Đếm thực tế', 'Thiếu', 'Hàng đã bán (2)', 'Cà phê sữa đá × 20', 'Trà đào cam sả × 15,5',
        ]) {
          expect(find.text(text, skipOffstage: false), findsWidgets, reason: text);
        }
        expect(find.text('  Trừ cọc đặt bàn', skipOffstage: false), findsNothing, reason: 'không trừ cọc thì bỏ dòng 0');
        expect(find.text('  Tính lại theo phiếu hiện tại', skipOffstage: false), findsNothing);
      });
    });

    testWidgets('mở lại từ chi tiết ca; chứng từ đổi sau khi đóng thì ghi thêm số tính lại', (t) async {
      final srv = server(answer: {...summary, 'expectedCashNow': 1150000});
      await withPosScreen(t, srv, const PosCashierShiftScreen(), () async {
        await t.ensureVisible(find.text('đầu 500.000').first);
        await t.tap(find.text('đầu 500.000').first);
        await settle(t);
        await t.tap(find.text('Tổng kết ca · in phiếu'));
        await settle(t);
        expect(srv.calls, contains('GET /api/pos/reports/cashier-shifts/ca1/summary'));
        expect(find.text('Chi tiết ca đang mở'), findsNothing);
        expect(find.text('  Tính lại theo phiếu hiện tại', skipOffstage: false), findsOneWidget);
        expect(find.text('1.150.000 đ', skipOffstage: false), findsOneWidget);
      });
    });

    testWidgets('chưa có máy in thì báo; không tải được thì hiện lý do, chưa cho in', (t) async {
      List<String> notes() => [for (final n in NotificationOverlayManager().notifications) n.title];
      Future<void> open(FakePosServer srv, Future<void> Function() body) => withPosScreen(
            t,
            srv,
            Builder(builder: (c) => TextButton(onPressed: () => showPosShiftSummarySheet(c, 'ca1'), child: const Text('mở'))),
            () async {
              await t.tap(find.text('mở'));
              await settle(t);
              await body();
            },
            size: const Size(960, 540),
          );
      await open(server(), () async {
        await t.tap(find.text('In phiếu'));
        await settle(t);
        expect(notes(), ['Chưa in được']);
        expect(find.text('In phiếu'), findsOneWidget, reason: 'bấm lại được');
      });
      await open(server(answer: const FakeError('Không tìm thấy ca')), () async {
        expect(find.text('Không tìm thấy ca'), findsOneWidget);
        expect(t.widget<ButtonStyleButton>(find.ancestor(of: find.text('In phiếu'), matching: find.bySubtype<FilledButton>())).enabled, isFalse);
      });
    });

    test('in ra máy in hóa đơn đang gắn với máy', () async {
      TestWidgetsFlutterBinding.ensureInitialized();
      final printer = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final got = <int>[];
      final open = <Socket>[];
      printer.listen((c) {
        open.add(c);
        c.listen(got.addAll, onError: (_) {});
      });
      addTearDown(() async {
        for (final c in open) {
          c.destroy();
        }
        await printer.close();
      });
      await PosThermalPrinterSettings(
              enabled: true, connectionType: PosThermalConnectionType.lan, lanHost: '127.0.0.1', lanPort: printer.port, paperSize: 'K58')
          .save();
      final ok = await http.runWithClient(() => printPosShiftSummary(summary), () => server().client);
      await Future<void>.delayed(const Duration(milliseconds: 200));
      expect(ok, isTrue);
      expect(got.length, greaterThan(2000), reason: 'phiếu có tiêu đề, tiền két và hàng đã bán');
    });
  });

  group('Đối soát tiền về', () {
    final now = DateTime.now().toUtc();
    Map<String, Object?> row(String id, double amount,
            {String status = 'Confirmed', String? order = 'Completed', String paid = 'Chuyển khoản', String content = '',
            double? got, bool standalone = false, String provider = 'Tingee', int expiresIn = 30}) =>
        {
          'id': id, 'status': status, 'provider': provider, 'amountExpected': amount, 'amountReceived': got,
          'orderNo': order == null ? null : 'HD-$id', 'orderStatus': order, 'orderPaymentMethod': order == null ? null : paid,
          'transferContent': 'SBOX $id $content', 'standalone': standalone, 'providerTransactionCode': 'GD-$id', 'tableName': '',
          'createdAt': now.subtract(const Duration(minutes: 40)).toIso8601String(),
          'confirmedAt': status == 'Waiting' ? null : now.subtract(const Duration(minutes: 39)).toIso8601String(),
          'expiresAt': now.add(Duration(minutes: expiresIn)).toIso8601String(),
        };
    final rows = [
      row('khop', 100000),
      row('mem', 101000, content: '#AUTO_OK'),
      row('la', 102000, order: null, standalone: true),
      row('tienmat', 103000, paid: 'Tiền mặt'),
      row('trung', 104000, content: '#PAY_DUP', provider: 'Momo'),
      row('thieu', 105000, status: 'Underpaid', got: 95000),
      row('cho', 106000, status: 'Waiting', order: null),
      row('het', 107000, status: 'Waiting', order: null, expiresIn: -5),
      row('khac', 108000, status: 'Waiting'),
    ];

    testWidgets('phân loại từng khoản; khoản lệch vào «Cần rà», lệnh bỏ dở không nằm mãi ở «Đang chờ»', (t) async {
      final srv = FakePosServer({'/transfer-intents': (_) => rows});
      await withPosScreen(t, srv, const PosPaymentReconcileReportScreen(), () async {
        await shot(t, 'doi-soat');
        for (final s in [
          'Khớp mềm (theo số tiền)', 'Tiền về · không có đơn', 'Tiền về · đơn ghi tiền mặt', 'Khách chuyển trùng · cần hoàn',
          'Thiếu tiền', 'Đang chờ tiền', 'Hết hạn · chưa nhận', 'Đơn đã thu cách khác',
        ]) {
          expect(find.text(s), findsOneWidget, reason: s);
        }
        expect(find.text('Đã khớp đơn'), findsNWidgets(2), reason: 'ô tổng và một dòng');
        expect(find.text('Tất cả (9)'), findsOneWidget);
        expect(find.text('Đã nhận (6)'), findsOneWidget);
        expect(find.text('Cần rà (5)'), findsOneWidget);
        expect(find.text('Đang chờ (1)'), findsOneWidget);
        expect(find.text('605.000'), findsOneWidget, reason: 'cộng tiền thực nhận, khoản thiếu tính 95.000');
        expect(find.text('cần thu 105.000'), findsOneWidget);
        expect(find.text('Loa MoMo'), findsOneWidget);

        await t.tap(find.text('Cần rà (5)'));
        await settle(t, 3);
        expect(find.text('Đang chờ tiền'), findsNothing);
        expect(find.text('Đánh dấu đã xử lý'), findsNWidgets(5));

        // Khoảng ngày gửi theo giờ quốc tế: «Hôm nay» bắt đầu từ 0 giờ của máy.
        await t.tap(find.text('Hôm nay'));
        await settle(t);
        final q = [for (final r in srv.requests) if (r.url.path.endsWith('/transfer-intents')) r.url.queryParameters];
        expect(q, hasLength(2));
        for (final x in q) {
          expect(x['from'], endsWith('Z'));
          expect(x['to'], endsWith('Z'));
          expect(x['limit'], '2000');
        }
        expect(DateTime.parse(q[0]['to']!).difference(DateTime.parse(q[0]['from']!)).inDays, 30);
        final from = DateTime.parse(q[1]['from']!).toLocal();
        expect((from.hour, from.minute, from.day), (0, 0, DateTime.now().day));
      }, size: const Size(1000, 1900));
    });

    testWidgets('đánh dấu «Đã xử lý» kèm ghi chú, bỏ đánh dấu thì về lại «Cần rà»', (t) async {
      Object? review(http.Request rq) => rq.method == 'DELETE'
          ? {...rows[3], 'reviewedAt': null, 'reviewedBy': null, 'reviewNote': null}
          : {
              ...rows[3], 'reviewedAt': now.toIso8601String(), 'reviewedBy': 'lan@caphemoc.vn', 'reviewNote': 'Đã sửa đơn sang chuyển khoản',
              // Máy chủ trả số tiền gốc ở câu trả lời này: danh sách phải giữ số thực nhận đã tải.
              'amountReceived': 1,
            };
      final srv = FakePosServer({'/transfer-intents': (_) => [rows[0], rows[3]], '/transfer-intents/tienmat/review': review});
      await withPosScreen(t, srv, const PosPaymentReconcileReportScreen(), () async {
        expect(find.text('Cần rà (1)'), findsOneWidget);
        await t.tap(find.text('Đánh dấu đã xử lý'));
        await settle(t);
        expect(find.text('103.000 đ · Tiền về · đơn ghi tiền mặt'), findsOneWidget);
        await t.enterText(find.byType(TextField), 'Đã sửa đơn sang chuyển khoản');
        await t.tap(find.text('Lưu'));
        await settle(t);
        expect(srv.bodies('/tienmat/review'), [{'note': 'Đã sửa đơn sang chuyển khoản'}]);
        expect(find.text('Cần rà (0)'), findsOneWidget);
        expect(find.text('Đã xử lý (1)'), findsOneWidget);
        expect(find.textContaining('lan@caphemoc.vn'), findsOneWidget);
        expect(find.text('Đã sửa đơn sang chuyển khoản'), findsOneWidget);
        expect(find.text('103.000'), findsOneWidget);

        await t.tap(find.byTooltip('Tuỳ chọn'));
        await settle(t);
        await t.tap(find.text('Bỏ đánh dấu (rà lại)'));
        await settle(t);
        expect(srv.calls.last, 'DELETE /api/pos/payment-gateway/transfer-intents/tienmat/review');
        expect(find.text('Cần rà (1)'), findsOneWidget);
      }, size: const Size(960, 900));
    });

    testWidgets('mất mạng: hiện lý do và nút thử lại', (t) async {
      var down = true;
      final srv = FakePosServer({'/transfer-intents': (_) => down ? const FakeError('Máy chủ đang bận', 503) : rows.sublist(0, 1)});
      await withPosScreen(t, srv, const PosPaymentReconcileReportScreen(), () async {
        expect(find.text('Máy chủ đang bận'), findsOneWidget);
        down = false;
        await t.tap(find.text('Thử lại'));
        await settle(t);
        expect(find.text('Tất cả (1)'), findsOneWidget);
      });
    });

    testWidgets('vào được từ trang Báo cáo và từ thiết lập cổng thanh toán', (t) async {
      final srv = FakePosServer({'/transfer-intents': (_) => rows, '/api/pos/sell-settings': (_) => {'id': 'ss1', 'sellProfile': 'Retail'}});
      await withPosScreen(t, srv, const PosReportsHubScreen(), () async {
        await t.tap(find.text('Đối soát tiền về'));
        await settle(t);
        expect(find.byType(PosPaymentReconcileReportScreen), findsOneWidget);
      }, size: const Size(1200, 2000), auth: FakeAuth(modules: const ['PosReportPayment']));
      await withPosScreen(t, srv, const PosPaymentGatewaySettingsScreen(), () async {
        final link = find.text('Xem báo cáo đối soát tiền về (Tingee / loa MoMo)', skipOffstage: false);
        await shot(t, 'cong-thanh-toan');
        await t.ensureVisible(link);
        await settle(t, 3);
        await t.tap(link);
        await settle(t);
        expect(find.byType(PosPaymentReconcileReportScreen), findsOneWidget);
      }, size: const Size(1200, 3600));
    });
  });
}
