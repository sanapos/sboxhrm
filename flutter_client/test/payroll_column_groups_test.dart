import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:zkteco_flutter_client/models/attendance.dart';
import 'package:zkteco_flutter_client/screens/attendance/payroll_summary_tab.dart';

import 'fixtures/payroll_fixture.dart';
import 'guide_shots/guide_shot_kit.dart';

/// Tiêu đề tầng trên của bảng lương máy tính: mỗi nhóm cột là một khối liền. «Lễ / phép có lương» (paidDaysCredit) thuộc
/// CHẤM CÔNG; trước đây nó rơi vào THU NHẬP nên cắt nhóm chấm công làm hai.
void main() {
  testWidgets('Bảng lương máy tính: mỗi nhóm cột chỉ có một khối tiêu đề', (t) async {
    final responses = payrollFixtureResponses();
    final api = MockClient((req) async {
      final hit = responses.entries.where((e) => req.url.path.endsWith(e.key)).firstOrNull;
      if (req.url.path.endsWith('/api/payroll/summary') || (hit != null && hit.value == null)) return http.Response('{}', 404);
      return http.Response(jsonEncode({'isSuccess': true, 'data': hit?.value ?? const []}), 200,
          headers: {'content-type': 'application/json; charset=utf-8'});
    });
    await guideShot(
      t,
      name: 'payroll-column-groups',
      screen: Scaffold(
        body: PayrollSummaryTab(
          attendances: [for (final a in payrollFixtureAttendanceJson()) Attendance.fromJson(a)],
          devices: const [],
          fromDate: DateTime(2026, 8, 1),
          toDate: DateTime(2026, 8, 31),
        ),
      ),
      api: api,
      crumbs: const ['Báo cáo nhân sự', 'Tổng hợp lương'],
      size: desktopSize,
      marks: const [],
      act: (t) async {
        const groups = ['NHÂN VIÊN', 'CHẤM CÔNG', 'THU NHẬP', 'KHẤU TRỪ', 'THỰC NHẬN'];
        final titles = [
          for (final e in find.byWidgetPredicate((w) => w is Text && groups.contains(w.data), skipOffstage: false).evaluate())
            (e.widget as Text).data!,
        ];
        expect(titles, containsAll(['CHẤM CÔNG', 'THU NHẬP']));
        expect(titles.toSet().length, titles.length, reason: 'nhóm cột bị cắt đôi: $titles');

        Rect box(String title) => t.getRect(
            find.ancestor(of: find.text(title, skipOffstage: false), matching: find.byType(Container, skipOffstage: false)).first);
        final col = t.getRect(find.text('Lễ / phép có lương', skipOffstage: false));
        expect(col.left, greaterThanOrEqualTo(box('CHẤM CÔNG').left));
        expect(col.right, lessThanOrEqualTo(box('CHẤM CÔNG').right));
      },
    );
  });
}
