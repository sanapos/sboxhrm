import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:sbox_pos/models/customer_display_models.dart';
import 'package:sbox_pos/screens/pos/pos_customer_display_screen.dart';
import 'package:sbox_pos/screens/pos/pos_kds_screen.dart';
import 'package:sbox_pos/screens/pos_notifications_screen.dart';
import 'package:sbox_pos/services/api_service.dart';
import 'package:sbox_pos/services/customer_display_sync.dart';
import 'package:sbox_pos/services/signalr_service.dart';
import 'package:sbox_pos/utils/navigation_notifier.dart';
import 'package:sbox_pos/utils/pos_owner_password_gate.dart';
import 'package:sbox_pos/widgets/notification_overlay.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/pos_screen_harness.dart';

/// Vai Bếp / Bar trên app SBOX POS, bấm thông báo mở bàn, duyệt từ xa nhận kết quả ngay, màn khách lúc thu tiền xong.
void main() {
  setUpAll(() async {
    await initializeDateFormatting('vi_VN');
    await loadPosFonts();
  });
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    NotificationOverlayManager().clear();
  });

  for (final (role, logout) in [('Kitchen', true), ('Admin', false)]) {
    testWidgets('Màn bếp, vai $role: ${logout ? 'có' : 'không có'} mục «Đăng xuất»', (t) async {
      final srv = FakePosServer({
        '/api/pos/kds/tickets': (_) => const {'tickets': []},
        '/api/pos/kds': (_) => const {'tickets': []},
      });
      await withPosScreen(t, srv, const PosKdsScreen(), () async {
        await t.tap(find.byTooltip('Thêm').hitTestable().first);
        await settle(t, 5);
        await shot(t, 'bep-$role');
        expect(find.text('Phím tắt / bump bar'), findsOneWidget, reason: 'menu phải mở');
        expect(find.text('Đăng xuất').evaluate().isNotEmpty, logout);
      }, auth: FakeAuth(role: role));
    });
  }

  testWidgets('Danh sách thông báo: bấm «món đã xong» về màn bán, mở bàn; thông báo khác ở lại', (t) async {
    NavigationNotifier.pendingOpenTableOrderId.value = null;
    NavigationNotifier.posHubTab.value = 0;
    Map<String, Object?> note(String id, String title, String type, String ref) => {
          'id': id, 'title': title, 'message': title, 'type': 'Info', 'isRead': true, 'createdAt': '2026-12-20T03:00:00Z',
          'relatedEntityType': type, 'relatedEntityId': ref,
        };
    final rows = [
      note('n1', 'Phiếu nhập mới', 'PosPurchaseReceipt', 'r1'),
      note('n2', 'Bàn 5: món đã xong', 'PosKitchenReady', 'ot1'),
    ];
    final srv = FakePosServer({
      '/api/notifications': (rq) => {'items': rq.url.queryParameters['page'] == '2' ? const [] : rows, 'totalCount': 2, 'page': 1, 'totalPages': 1},
      '/summary': (_) => {'unreadCount': 0, 'totalCount': 2},
    });
    await withPosScreen(
        t,
        srv,
        Scaffold(
          body: Builder(
            builder: (c) => TextButton(
              onPressed: () => Navigator.of(c).push(MaterialPageRoute<void>(builder: (_) => const PosNotificationsScreen())),
              child: const Text('chuông'),
            ),
          ),
        ), () async {
      await t.tap(find.text('chuông'));
      await settle(t);
      await shot(t, 'thong-bao');
      await t.tap(find.textContaining('Phiếu nhập mới').first);
      await settle(t);
      expect(NavigationNotifier.pendingOpenTableOrderId.value, isNull);
      expect(find.byType(PosNotificationsScreen), findsOneWidget);
      await t.tap(find.textContaining('món đã xong').first);
      await settle(t);
      expect(find.byType(PosNotificationsScreen), findsNothing);
      expect((NavigationNotifier.pendingOpenTableOrderId.value, NavigationNotifier.posHubTab.value), ('ot1', 2));
      await SignalRService().disconnect();
      await t.pump(const Duration(minutes: 2));
    });
  });

  testWidgets('Duyệt từ xa: chủ bấm là máy bán biết ngay, không chờ lượt hỏi định kỳ', (t) async {
    var status = 'pending';
    final srv = FakePosServer({
      '/api/pos/remote-approvals': (_) => {'id': 'yc1', 'expiresInSeconds': 180},
      '/remote-approvals/yc1': (_) => {
            'id': 'yc1', 'status': status, 'decidedBy': 'Chị Chủ',
            if (status == 'approved') ...{'approvalToken': 'ma-duyet', 'tokenExpiresInSeconds': 300},
          },
    });
    bool? result;
    await withPosScreen(
        t,
        srv,
        Scaffold(
          body: Builder(
            builder: (c) => TextButton(
              onPressed: () async => result = await waitPosRemoteApproval(c, 'Cần quản lý duyệt: hủy món'),
              child: const Text('gửi'),
            ),
          ),
        ), () async {
      await t.tap(find.text('gửi'));
      await t.pump();
      await t.pump(const Duration(milliseconds: 100));
      status = 'approved';
      SignalRService().debugPosRemoteApprovalChanged('khac');
      await t.pump(const Duration(milliseconds: 100));
      expect(result, isNull, reason: 'yêu cầu của máy khác');
      SignalRService().debugPosRemoteApprovalChanged('YC1');
      await t.pump(const Duration(milliseconds: 100));
      await t.pump(const Duration(milliseconds: 300));
      expect(result, isTrue, reason: 'chưa tới 2 giây');
    });
    ApiService.setPosApprovalToken(null);
  });

  testWidgets('Màn khách mở lúc vừa thu tiền xong: hiện «Thanh toán thành công» rồi «Cảm ơn quý khách»', (t) async {
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel('com.sboxhrm/customer_display'), (_) async => null);
    t.binding.defaultBinaryMessenger.setMockStreamHandler(
        const EventChannel('com.sboxhrm/customer_display_events'), MockStreamHandler.inline(onListen: (_, __) {}));
    final sync = CustomerDisplaySync.instance;
    sync.applyConfig(CustomerDisplayConfig.fromExtraJson(jsonEncode({
      'customerDisplay': {'enabled': true, 'target': 'window'},
    })));
    await withPosScreen(t, FakePosServer({}), const Scaffold(), () async {
      await sync.publish(const CustomerDisplayState(
          phaseRaw: 'paid', orderNo: 'HD1', total: 50000, receivedAmount: 50000, holdSeconds: 10));
    });
    expect(sync.state.phase, CustomerDisplayPhase.paid);
    await withPosScreen(t, FakePosServer({}), const PosCustomerDisplayScreen(), () async {
      expect(find.text('Thanh toán thành công'), findsOneWidget);
      await t.pump(const Duration(seconds: 6));
      await settle(t, 5);
      await shot(t, 'man-khach');
      expect(find.text('Cảm ơn quý khách!'), findsOneWidget);
    });
    // Dịch vụ dùng chung: dừng đồng hồ hỏi định kỳ + nhịp giữ link (đã dispose nên để cuối tệp).
    sync.dispose();
  });
}
