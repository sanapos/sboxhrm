import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sbox_pos/screens/pos/pos_cashier_shift_screen.dart';
import 'package:sbox_pos/services/api_service.dart';
import 'package:sbox_pos/services/pos_offline_service.dart';
import 'package:sbox_pos/widgets/notification_overlay.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'fixtures/store_disk.dart';
import 'support/pos_screen_harness.dart';

/// Ca thu ngân: chi tiết tiền mặt trong ca, nhắc ca mở nhiều ngày, ca chưa đếm két để trống, còn đơn offline thì chưa đóng ca.
void main() {
  waitForStoreDisk();
  Map<String, Object?> shift({Duration age = const Duration(hours: 2)}) => {
        'id': 'ca1', 'status': 'Open', 'openedByName': 'Thu ngân Lan', 'openingCash': 500000, 'expectedCash': 1250000,
        // Máy chủ vẫn ghi khóa, giá trị null: ca đang mở chưa đếm két.
        'countedCash': null, 'difference': null, 'closedAt': null,
        'openedAt': DateTime.now().toUtc().subtract(age).toIso8601String(),
      };
  const breakdown = {
    'saleCash': 800000, 'debtCash': 50000, 'depositCash': 0, 'otherCashIn': 0,
    'refundCash': 100000, 'depositRefundCash': 0, 'otherCashOut': 0,
  };

  FakePosServer server({Map<String, Object?>? open, Map<String, num>? cash = breakdown}) {
    final s = open ?? shift();
    return FakePosServer({
      '/api/pos/cashier-shifts/current': (_) => {'enabled': true, 'open': true, 'shift': s, 'cashBreakdown': cash},
      '/api/pos/cashier-shifts': (_) => {'items': [s]},
      '/ca1/close': (_) => {'shift': {...s, 'status': 'Closed', 'countedCash': 0, 'difference': -1250000}},
    });
  }

  setUpAll(loadPosFonts);
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    NotificationOverlayManager().clear();
  });

  testWidgets('Hiện từng nguồn tiền mặt cộng ra số kỳ vọng, bỏ dòng bằng 0', (t) async {
    await withPosScreen(t, server(), const PosCashierShiftScreen(), () async {
      expect(find.text('+ Tiền mặt bán hàng'), findsOneWidget);
      expect(find.text('800.000 đ'), findsOneWidget);
      expect(find.text('+ Thu nợ khách'), findsOneWidget);
      expect(find.text('50.000 đ'), findsOneWidget);
      expect(find.text('− Hoàn tiền trả hàng'), findsOneWidget);
      expect(find.text('100.000 đ'), findsOneWidget);
      expect(find.text('1.250.000 đ'), findsOneWidget, reason: '500.000 + 800.000 + 50.000 − 100.000');
      for (final zero in ['+ Thu cọc đặt bàn', '+ Thu khác', '− Hoàn cọc', '− Chi khác']) {
        expect(find.text(zero), findsNothing);
      }
      expect(find.textContaining('nên đóng ca cuối mỗi ngày'), findsNothing, reason: 'ca mới mở 2 giờ');
    });
  });

  testWidgets('Máy chủ bản cũ không gửi chi tiết: vẫn hiện đầu ca và kỳ vọng', (t) async {
    await withPosScreen(t, server(cash: null), const PosCashierShiftScreen(), () async {
      expect(find.text('+ Tiền mặt bán hàng'), findsNothing);
      expect(find.text('500.000 đ'), findsOneWidget);
      expect(find.text('1.250.000 đ'), findsOneWidget);
    });
  });

  for (final (age, text) in [
    (const Duration(days: 2, hours: 3, minutes: 5), 'Ca đã mở 2 ngày 3 giờ — nên đóng ca cuối mỗi ngày để đối chiếu két.'),
    (const Duration(days: 1, minutes: 5), 'Ca đã mở 1 ngày — nên đóng ca cuối mỗi ngày để đối chiếu két.'),
  ]) {
    testWidgets('Quên đóng ca ${age.inHours} giờ: nhắc đóng ca', (t) async {
      await withPosScreen(t, server(open: shift(age: age)), const PosCashierShiftScreen(), () async {
        expect(find.text(text), findsOneWidget);
      });
    });
  }

  testWidgets('Ca đang mở chưa đếm két: để trống, không hiện «đếm 0 · lệch 0»', (t) async {
    await withPosScreen(t, server(), const PosCashierShiftScreen(), () async {
      expect(find.text('đầu 500.000'), findsWidgets);
      expect(find.textContaining('lệch 0'), findsNothing);
      await t.ensureVisible(find.text('đầu 500.000').first);
      await t.tap(find.text('đầu 500.000').first);
      await settle(t);
      expect(find.text('Chi tiết ca đang mở'), findsOneWidget);
      expect(find.text('0 đ'), findsNothing);
      expect(find.text('—'), findsNWidgets(5), reason: 'đóng lúc, tài khoản đóng, đếm két, chênh lệch, ghi chú');
    });
  });

  group('Còn đơn bán lúc mất mạng', () {
    final off = PosOfflineService.instance;
    late Directory dir;

    /// Cho cả đồng hồ thật (đọc ghi tệp) lẫn đồng hồ giả của bài thử chạy tới khi [ok]. Ổ đĩa bận có lúc đứng cả chục giây nên
    /// giới hạn để rộng.
    Future<void> until(WidgetTester t, bool Function() ok) async {
      for (var i = 0; i < 2000 && !ok(); i++) {
        await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
        await t.pump(const Duration(milliseconds: 50));
      }
    }

    Future<void> act(WidgetTester t, Future<void> Function() fn) async {
      var done = false;
      unawaited(fn().whenComplete(() => done = true));
      await until(t, () => done);
      expect(done, isTrue, reason: 'kho offline không trả lời');
    }

    setUp(() async {
      dir = await Directory.systemTemp.createTemp('pos_shift_offline');
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(const MethodChannel('plugins.flutter.io/path_provider'), (_) async => dir.path);
      ApiService.currentBranchId = null;
    });
    tearDown(() async {
      await off.onLogout();
      ApiService.currentBranchId = null;
      try {
        if (dir.existsSync()) dir.deleteSync(recursive: true);
      } on FileSystemException catch (_) {
        // Windows chưa nhả tệp vừa ghi.
      }
    });

    OfflineSaleRecord sale({String? branch, String? error}) => OfflineSaleRecord(
          offlineNo: 'OFF-000001', seq: 1, createdAt: DateTime.now(), draftOrderId: null, total: 90000, error: error,
          body: {'lines': const [], 'complete': true, if (branch != null) 'offlineBranchId': branch},
        );

    testWidgets('chưa gửi xong thì không đóng ca; máy chủ nhận rồi thì đóng được', (t) async {
      final srv = server();
      var refuse = true;
      srv.answers['/api/pos/sales'] = (_) => refuse ? const FakeError('Máy chủ đang lỗi', 503) : {'orderNo': 'HD9'};
      await withPosScreen(t, srv, const PosCashierShiftScreen(), () async {
        // Mở kho theo đồng hồ thật: vòng gửi lại mỗi phút của kho không được nằm trong đồng hồ giả của ca này.
        await t.runAsync(() async {
          await off.init('0c907904-b73e-4509-b7c8-0000000000c1');
          await off.syncAll();
        });
        await act(t, () => off.addSale(sale()));
        expect(off.pendingSalesForShift, 1);
        List<String> notes() => [for (final n in NotificationOverlayManager().notifications) n.title];

        /// Bấm «Đóng ca», chờ tới khi app báo (thông báo tự tắt sau vài giây nên không chờ cố định).
        Future<List<String>> close() async {
          await t.ensureVisible(find.text('Đóng ca'));
          await t.tap(find.text('Đóng ca'));
          await until(t, () => notes().isNotEmpty);
          return notes();
        }

        expect(await close(), ['Còn đơn offline chưa gửi']);
        expect(srv.calls.where((c) => c.endsWith('/close')), isEmpty, reason: 'đóng lúc này thì ca ghi thiếu 90.000');

        refuse = false;
        NotificationOverlayManager().clear();
        expect(await close(), ['Đã đóng ca']);
        expect(srv.calls.where((c) => c.endsWith('/close')), hasLength(1));
        expect(off.pendingSalesForShift, 0);

        // Kho sống qua các ca thử: gửi xong, ghi thêm một lần theo đồng hồ thật, đợi lần ghi đó XONG, kẻo ca sau chờ mãi.
        await act(t, off.syncAll);
        var written = false;
        await t.runAsync(() async {
          unawaited(off.saveCart('-', const {}).whenComplete(() => written = true));
          unawaited(off.onLogout());
        });
        await until(t, () => written);
        expect(written, isTrue, reason: 'lần ghi cuối của kho offline chưa xong');
      });
    });

    test('đơn của chi nhánh khác mà tài khoản này không được gửi thì không giữ ca ở đây', () async {
      await off.init('0c907904-b73e-4509-b7c8-0000000000c2');
      ApiService.currentBranchId = 'cn-b';
      await off.addSale(sale(branch: 'cn-a', error: 'Đơn bán ở chi nhánh A — tài khoản này không có quyền ở đó.'));
      expect(off.pendingSales.value, 1);
      expect(off.pendingSalesForShift, 0);
      ApiService.currentBranchId = 'cn-a';
      expect(off.pendingSalesForShift, 1, reason: 'ở đúng chi nhánh đã bán thì phải gửi xong mới đóng ca');
    });
  });
}
