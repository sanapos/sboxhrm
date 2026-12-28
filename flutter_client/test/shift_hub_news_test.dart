import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zkteco_flutter_client/providers/theme_provider.dart';
import 'package:zkteco_flutter_client/screens/shift_hub/approval_inbox_view.dart';
import 'package:zkteco_flutter_client/screens/shift_hub/my_schedule_view.dart';
import 'package:zkteco_flutter_client/screens/shift_hub/shift_hub_ui.dart';
import 'package:zkteco_flutter_client/services/signalr_service.dart';

import 'guide_shots/guide_shot_kit.dart' show loadGuideFonts;

/// Đang mở sẵn màn mà đơn được duyệt / có đơn mới: màn tự đổi, không phải thoát ra vào lại.
void main() {
  setUpAll(loadGuideFonts);
  final today = ShiftUi.key(DateTime.now());
  var leave = 'Pending';
  final pending = <Map<String, Object?>>[];
  var calls = 0;

  final client = MockClient((rq) async {
    http.Response json(Object? data) => http.Response(jsonEncode({'isSuccess': true, 'data': data}), 200,
        headers: {'content-type': 'application/json; charset=utf-8'});
    final p = rq.url.path;
    if (p.endsWith('/shift-hub/my')) {
      calls++;
      return json({
        'templates': const [], 'employee': {'id': 'e0'}, 'today': today, 'incomingSwaps': const [],
        'summary': const <String, Object?>{},
        'days': [
          {
            'date': today, 'isToday': true, 'isPast': false, 'registrations': const [], 'swaps': const [],
            'leaves': [
              {'id': 'l1', 'status': leave, 'type': 'PersonalUnpaid'},
            ],
          },
        ],
      });
    }
    if (p.endsWith('/Leaves/pending')) return json({'items': pending, 'totalCount': pending.length});
    return json(const []);
  });

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 8; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await tester.pump(const Duration(milliseconds: 150));
    }
  }

  Future<void> open(WidgetTester tester, Widget screen, Future<void> Function() body) async {
    await tester.binding.setSurfaceSize(const Size(420, 1400));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    SharedPreferences.setMockInitialValues({'access_token': 'x'});
    await http.runWithClient(() async {
      await tester.pumpWidget(MaterialApp(theme: ThemeProvider().lightTheme, home: Scaffold(body: screen)));
      await settle(tester);
      await body();
      await tester.pumpWidget(const SizedBox());
    }, () => client);
  }

  testWidgets('Lịch của tôi: quản lý duyệt đơn nghỉ thì nhãn trên ngày đổi ngay', (tester) async {
    leave = 'Pending';
    await open(tester, const MyScheduleView(), () async {
      expect(find.textContaining('Chờ duyệt'), findsWidgets);
      leave = 'Approved';
      SignalRService().debugReceiveNotification({'id': 'n1', 'relatedEntityType': 'Leave'});
      await settle(tester);
      expect(find.text('Hôm nay bạn nghỉ phép'), findsOneWidget);
      expect(find.textContaining('Chờ duyệt'), findsNothing);
      // Tin không về ca / nghỉ (vd đơn bán hàng) thì không tải lại.
      final n = calls;
      SignalRService().debugReceiveNotification({'id': 'n2', 'relatedEntityType': 'PosSaleOrder'});
      await settle(tester);
      expect(calls, n);
    });
  });

  testWidgets('Cần duyệt: nhân viên vừa gửi đơn thì đơn hiện ngay', (tester) async {
    pending.clear();
    await open(tester, const ApprovalInboxView(), () async {
      expect(find.text('QA nhân viên A'), findsNothing);
      pending.add({'id': 'l9', 'employeeName': 'QA nhân viên A', 'type': 'AnnualLeave', 'status': 'Pending',
        'startDate': '${today}T00:00:00', 'endDate': '${today}T00:00:00'});
      SignalRService().debugReceiveNotification({'id': 'n3', 'relatedEntityType': 'Leave'});
      await settle(tester);
      expect(find.text('QA nhân viên A'), findsOneWidget);
    });
  });
}
