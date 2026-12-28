import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:zkteco_flutter_client/screens/advance_requests_screen.dart';
import 'package:zkteco_flutter_client/screens/attendance_approval_v2/aa_hub_screen.dart';
import 'package:zkteco_flutter_client/screens/attendance_corrections_screen.dart';
import 'package:zkteco_flutter_client/screens/overtime_screen.dart';
import 'package:zkteco_flutter_client/screens/payslip_screen.dart';
import 'package:zkteco_flutter_client/screens/penalty_tickets_screen.dart';
import 'package:zkteco_flutter_client/screens/task_management_screen.dart';
import 'package:zkteco_flutter_client/services/signalr_service.dart';
import 'package:zkteco_flutter_client/widgets/sbox/sbox_ui.dart';

import 'guide_shots/guide_shot_kit.dart';
import 'guide_shots/hrm_extras_common.dart' show extrasSettle, withExtrasPackage;

/// Màn đơn từ đang mở sẵn: đơn vừa được duyệt / vừa gửi thì màn tự đổi, và tải ngầm không che màn bằng vòng xoay.
void main() {
  final day = DateTime.now().subtract(const Duration(days: 1)).toIso8601String().substring(0, 10);
  final calls = <String>[];
  Object? Function(String path) reply = (_) => null;

  final api = MockClient((rq) async {
    calls.add(rq.url.path);
    final data = reply(rq.url.path) ?? (rq.url.path.contains('/settings/app/') ? {'value': 'true'} : {'items': [], 'totalCount': 0});
    return http.Response(jsonEncode({'isSuccess': true, 'data': data}), 200, headers: {'content-type': 'application/json; charset=utf-8'});
  });

  Future<void> open(WidgetTester t, Widget screen, Future<void> Function() body, {Size size = mobileSize}) =>
      guideShot(t, name: 'record-news', screen: Material(child: screen), api: api, size: size, plain: true, act: (t) async {
        await extrasSettle(t);
        await body();
      });

  /// Tin tới rồi đợi màn tải ngầm; giữa chừng không được hiện vòng xoay thay danh sách.
  Future<void> news(WidgetTester t, String kind, {bool opensDetail = false}) async {
    SignalRService().debugReceiveNotification({'id': 'n${DateTime.now().microsecondsSinceEpoch}', 'relatedEntityType': kind});
    await t.pump(const Duration(milliseconds: 450));
    if (!opensDetail) {
      expect(find.byType(SboxLoading), findsNothing);
      expect(find.byType(CircularProgressIndicator), findsNothing);
    }
    await extrasSettle(t, 10);
  }

  testWidgets('Sửa chấm công: đơn vừa được duyệt rời «Chờ duyệt»', (t) async {
    var status = 0;
    reply = (p) => p.toLowerCase().contains('/attendancecorrections')
        ? {
            'items': [
              {'id': 'c1', 'action': 0, 'newDate': '${day}T00:00:00', 'newTime': '08:00:00', 'newType': 'CheckIn', 'reason': 'QA quên chấm',
                'status': status, 'employeeName': 'QA', 'createdAt': '${day}T03:00:00'},
            ],
            'totalCount': 1,
          }
        : null;
    await open(t, const AttendanceCorrectionsScreen(), () async {
      expect(find.textContaining('QA quên chấm'), findsOneWidget);
      status = 1;
      await news(t, 'AttendanceCorrection');
      expect(find.textContaining('QA quên chấm'), findsNothing, reason: 'tab «Chờ duyệt» phải trống');
      // Tin không liên quan thì không tải lại.
      final n = calls.length;
      await news(t, 'PosSaleOrder');
      expect(calls.length, n);
    });
  });

  testWidgets('Duyệt chấm công: đơn vừa gửi hiện ngay, loại chấm ghi bằng tiếng Việt', (t) async {
    final items = <Map<String, Object?>>[];
    reply = (p) => p.contains('/inbox')
        ? {'items': items, 'counts': {'all': items.length}, 'stats30': const []}
        : p.contains('/corrections/') || p.contains('/context')
            ? {
                'request': {'id': 'c9', 'action': 0, 'newDate': '${day}T00:00:00', 'newTime': '08:00:00', 'newPunchType': 'CheckIn', 'reason': 'QA'},
                'employee': {'id': 'e1', 'name': 'QA nhân viên A'},
              }
            : null;
    await open(t, const AttendanceApprovalHubScreen(enableMapTiles: false), () async {
      expect(find.text('QA nhân viên A'), findsNothing);
      items.add({'kind': 'correction', 'id': 'c9', 'employeeName': 'QA nhân viên A', 'time': '${day}T08:00:00', 'createdAt': '${day}T03:00:00',
        'title': 'Bổ sung chấm công 08:00', 'subtitle': 'Vào ca', 'reason': 'QA', 'correctionAction': 0});
      // Đơn đầu tiên tự mở ở khung bên phải nên khung đó có vòng xoay riêng.
      await news(t, 'AttendanceCorrection', opensDetail: true);
      expect(find.text('QA nhân viên A'), findsWidgets);
      expect(find.textContaining('CheckIn'), findsNothing);
    }, size: desktopSize);
  });

  testWidgets('Tăng ca và Ứng lương: có tin đúng loại thì tải lại', (t) async {
    reply = (_) => null;
    await open(t, const OvertimeScreen(), () async {
      calls.clear();
      await news(t, 'Overtime');
      expect(calls.where((c) => c.toLowerCase().contains('overtime')), isNotEmpty);
    });
    await open(t, const AdvanceRequestsScreen(), () async {
      calls.clear();
      await news(t, 'AdvanceRequest');
      expect(calls.where((c) => c.toLowerCase().contains('advance')), isNotEmpty);
    });
  });

  testWidgets('Phiếu lương vừa chốt hiện ngay; tải ngầm hỏng thì giữ danh sách đang xem', (t) async {
    final slips = <Map<String, Object?>>[];
    reply = (p) => p.toLowerCase().contains('payslips') ? slips : null;
    await open(t, const PayslipScreen(), () async {
      expect(find.text('Chưa có phiếu lương'), findsOneWidget);
      slips.add({'id': 'p1', 'employeeName': 'QA nhân viên A', 'employeeCode': 'N010', 'year': 2026, 'month': 11, 'periodStart': '2026-11-01T00:00:00',
        'periodEnd': '2026-11-30T23:59:59.000', 'baseSalary': 7800000, 'allowances': 300000, 'grossSalary': 800000, 'netSalary': 800000, 'status': 'Approved', 'employeeFeedback': 'none'});
      await news(t, 'Payslip');
      expect(find.text('Chưa có phiếu lương'), findsNothing);
      expect(find.textContaining('800.000'), findsWidgets);
      // Cuối kỳ là ngày lịch: không được nhảy sang 01/12 khi đổi múi giờ.
      expect(find.textContaining('01/11/2026 — 30/11/2026'), findsOneWidget);
      // Các dòng thu nhập phải cộng ra tổng: tiền công 500.000 + phụ cấp 300.000; mức lương cơ bản chỉ để đối chiếu.
      await t.tap(find.text('QA nhân viên A').last);
      await t.pumpAndSettle();
      expect(find.text('Lương theo công'), findsOneWidget);
      expect(find.text('500.000 đ'), findsOneWidget);
      expect(find.text('Lương cơ bản 7.800.000 đ'), findsOneWidget);
    });
  });

  testWidgets('Phiếu phạt và Công việc: có tin đúng loại thì tải lại', (t) async {
    reply = (_) => null;
    await open(t, const PenaltyTicketsScreen(), () async {
      calls.clear();
      await news(t, 'PenaltyTicket');
      expect(calls.where((c) => c.toLowerCase().contains('penalty')), isNotEmpty);
    });
    await open(t, withExtrasPackage(const TaskManagementScreen()), () async {
      calls.clear();
      await news(t, 'WorkTask');
      expect(calls.where((c) => c.toLowerCase().contains('task')), isNotEmpty);
    });
  });
}
