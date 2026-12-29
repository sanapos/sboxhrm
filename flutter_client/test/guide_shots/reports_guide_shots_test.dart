import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:zkteco_flutter_client/screens/leave_report_screen.dart';
import 'package:zkteco_flutter_client/widgets/page_top_actions.dart';

import '../fixtures/hr_reports_fixture.dart';
import 'guide_shot_kit.dart';
import 'hrm_extras_common.dart';

/// Ảnh cho bước hướng dẫn «Cách xem báo cáo HRM» (id: reports) — dùng báo cáo
/// nghỉ phép làm ví dụ, dữ liệu từ test/fixtures/hr_reports_fixture.dart.

MockClient _api() => MockClient((req) async {
      final body = hrReportsResponse(req.method, req.url.path, req.url.queryParameters) ?? {'isSuccess': true, 'data': []};
      final json = jsonEncode(body);
      return http.Response(req.url.path.toLowerCase() == '/api/leaves' ? _recent(json) : json, 200,
          headers: {'content-type': 'application/json; charset=utf-8'});
    });

/// Đơn nghỉ mẫu nằm quanh 09/10/2026: dời đi trọn tuần (giữ nguyên thứ) tới sát hôm nay, để báo cáo mở sẵn
/// kỳ «Tháng này» có số liệu thay vì biểu đồ trống.
String _recent(String json) {
  final days = DateTime.now().difference(DateTime(2026, 10, 9)).inDays ~/ 7 * 7;
  return json.replaceAllMapped(RegExp(r'"(\d{4})-(\d{2})-(\d{2})(?=T)'), (m) {
    final d = DateTime(int.parse(m[1]!), int.parse(m[2]!), int.parse(m[3]!) + days);
    return '"${isoDay(d)}';
  });
}

const _crumbs = ['Báo cáo nhân sự', 'Báo cáo nghỉ phép'];

void _dump(String tag) {
  if (Platform.environment['GUIDE_DUMP'] != '1') return;
  // ignore: avoid_print
  print('DUMP $tag ${find.byType(Text).evaluate().map((e) => (e.widget as Text).data).whereType<String>().take(120).toList()}');
}

void main() {
  for (final (suffix, size) in [('', desktopSize), ('-mobile', mobileSize)]) {
    testWidgets('reports-1$suffix: chọn kỳ, lọc', (t) async {
      await guideShot(
        t,
        name: 'reports-1$suffix',
        screen: const LeaveReportScreen(),
        api: _api(),
        crumbs: _crumbs,
        size: size,
        act: (t) async {
          await openReportFilter(t);
          _dump('report');
        },
        marks: [
          GuideMark(1, [reportFilterBar], pad: 2),
          GuideMark(2, [GuideMark.button(find.text('Hôm nay')), GuideMark.button(find.text(size.width < 600 ? 'Tuần trước' : 'Tùy chọn khác'))]),
          GuideMark(3, [GuideMark.within(find.text('Mọi trạng thái').first, 'DropdownButton<int?>'), find.text('Tìm nhân viên...')], pad: 8),
          GuideMark(4, [GuideMark.button(find.text('Áp dụng'))]),
        ],
      );
    });

    testWidgets('reports-2$suffix: xem chi tiết, xuất Excel', (t) async {
      final mobile = size.width < 600;
      await guideShot(
        t,
        name: 'reports-2$suffix',
        screen: const LeaveReportScreen(),
        api: _api(),
        crumbs: _crumbs,
        size: size,
        act: (t) async => guideScrollTo(t, find.text('Chi tiết'), alignment: mobile ? 0.15 : 0.35),
        marks: [
          // Máy tính: nút Excel trên thanh đầu trang; điện thoại: gom trong nút thao tác góc dưới.
          GuideMark(1, [if (mobile) find.byType(PageTopActionsFab) else GuideMark.button(find.text('Excel'))]),
          GuideMark(2, [GuideMark.button(find.text('Chi tiết')), GuideMark.button(find.text('Theo NV'))]),
          GuideMark(3, [find.text('Nguyễn Văn An').last, find.text('Phép năm · Về quê'), find.text('4 ngày').last], pad: 10),
        ],
      );
    });
  }
}
