import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:zkteco_flutter_client/l10n/app_tr.dart';
import 'package:zkteco_flutter_client/models/attendance.dart';
import 'package:zkteco_flutter_client/screens/attendance/payroll_summary_tab.dart';
import 'package:zkteco_flutter_client/widgets/synced_scroll_list_view.dart';

import 'fixtures/payroll_fixture.dart';
import 'guide_shots/guide_shot_kit.dart';

/// Hai tầng tiêu đề của bảng lương máy tính.
void main() {
  Future<void> payroll(WidgetTester t, String name, Size size, Future<void> Function(WidgetTester t) act) async {
    final responses = payrollFixtureResponses();
    final api = MockClient((req) async {
      final p = req.url.path;
      final hit = responses.entries.where((e) => p.endsWith(e.key)).firstOrNull;
      if (p.endsWith('/api/payroll/summary') || (hit != null && hit.value == null)) return http.Response('{}', 404);
      final data = p.endsWith('/api/employees')
          ? {'items': payrollFixtureEmployees, 'totalCount': payrollFixtureEmployees.length}
          : hit?.value ?? const [];
      return http.Response(jsonEncode({'isSuccess': true, 'data': data}), 200,
          headers: {'content-type': 'application/json; charset=utf-8'});
    });
    await guideShot(
      t,
      name: name,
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
      size: size,
      marks: const [],
      act: act,
    );
  }

  const groups = ['NHÂN VIÊN', 'CHẤM CÔNG', 'THU NHẬP', 'KHẤU TRỪ', 'THỰC NHẬN'];
  Rect box(WidgetTester t, String title) => t.getRect(
      find.ancestor(of: find.text(title, skipOffstage: false), matching: find.byType(Container, skipOffstage: false)).first);

  // «Lễ / phép có lương» (paidDaysCredit) thuộc CHẤM CÔNG; trước đây nó rơi vào THU NHẬP nên cắt nhóm chấm công làm hai.
  testWidgets('mỗi nhóm cột chỉ có một khối tiêu đề', (t) async {
    await payroll(t, 'payroll-column-groups', desktopSize, (t) async {
      final titles = [
        for (final e in find.byWidgetPredicate((w) => w is Text && groups.contains(w.data), skipOffstage: false).evaluate())
          (e.widget as Text).data!,
      ];
      expect(titles, containsAll(['CHẤM CÔNG', 'THU NHẬP']));
      expect(titles.toSet().length, titles.length, reason: 'nhóm cột bị cắt đôi: $titles');

      final col = t.getRect(find.text('Lễ / phép có lương', skipOffstage: false));
      expect(col.left, greaterThanOrEqualTo(box(t, 'CHẤM CÔNG').left));
      expect(col.right, lessThanOrEqualTo(box(t, 'CHẤM CÔNG').right));
    });
  });

  // THU NHẬP rộng hơn khung nhìn: căn giữa cả khối là dải màu trống trơn, không biết các cột đang xem thuộc nhóm nào.
  for (final size in const [Size(1280, 800), Size(1100, 700)]) {
    testWidgets('máy ${size.width.toInt()} px: tên nhóm nằm giữa phần đang thấy của khối, cuộn tới đâu cũng đọc được', (t) async {
      await payroll(t, 'payroll-group-titles-${size.width.toInt()}', size, (t) async {
        final view = t.getRect(find.byType(HorizontallySyncedClip).first);
        final scroll = t.widget<HorizontallySyncedClip>(find.byType(HorizontallySyncedClip).first).controller;
        expect(scroll.position.maxScrollExtent, greaterThan(300), reason: 'bảng phải rộng hơn khung thì mới thử được');
        final seen = <String>{};
        for (var offset = 0.0;; offset = math.min(offset + 61, scroll.position.maxScrollExtent)) {
          scroll.jumpTo(offset);
          await t.pump();
          for (final title in ['CHẤM CÔNG', 'THU NHẬP', 'KHẤU TRỪ']) {
            final f = find.text(title, skipOffstage: false);
            if (f.evaluate().isEmpty) continue;
            final block = box(t, title), text = t.getRect(f);
            expect(text.left, greaterThanOrEqualTo(block.left), reason: '$title ở $offset');
            expect(text.right, lessThanOrEqualTo(block.right), reason: '$title ở $offset');
            final shown = block.intersect(view);
            if (shown.width < text.width + 4) continue; // khối chỉ còn lộ một mẩu
            seen.add(title);
            expect(text.center.dx, closeTo(shown.center.dx, 1.5), reason: '$title ở $offset');
          }
          if (offset >= scroll.position.maxScrollExtent) break;
        }
        expect(seen, containsAll(['CHẤM CÔNG', 'THU NHẬP']));
        // Ô nhận chuột đi theo mức cuộn: rê vào tiêu đề cột cuối là trúng đúng tiêu đề đó.
        final last = find.descendant(of: find.byType(HorizontallySyncedClip).first, matching: find.byType(RichText)).last;
        expect(view.contains(t.getCenter(last)), isTrue);
        expect(t.hitTestOnBinding(t.getCenter(last)).path.map((e) => e.target), contains(t.renderObject(last)));
      });
    });
  }

  for (final lang in ['vi', 'en', 'ko', 'ja', 'zh']) {
    testWidgets('nhãn cột hai, ba dòng hiện đủ, không mất chân chữ: $lang', (t) async {
      await payroll(t, 'payroll-header-$lang', desktopSize, (t) async {
        addTearDown(() => trUseLanguage('vi'));
        await t.runAsync(() => trUseLanguage(lang));
        (t.element(find.byType(PayrollSummaryTab)) as StatefulElement).markNeedsBuild();
        await t.pump();

        void check(Finder table) {
          final lines = <int>{};
          for (final e in find.descendant(of: table, matching: find.byType(RichText, skipOffstage: false)).evaluate()) {
            final p = e.renderObject! as RenderParagraph;
            final need = p.getMaxIntrinsicHeight(p.constraints.maxWidth);
            expect(p.size.height, greaterThanOrEqualTo(need - 0.01), reason: '«${p.text.toPlainText()}»');
            lines.add((need / 13).round());
          }
          if (lang == 'vi' || lang == 'en') expect(lines, contains(greaterThan(1)), reason: 'phải có nhãn nhiều dòng thì mới thử được');
        }

        check(find.descendant(of: find.byType(HorizontallySyncedClip).first, matching: find.byType(Table)));
        await t.tap(find.byIcon(Icons.fullscreen_rounded));
        for (var i = 0; i < 6; i++) {
          await t.pump(const Duration(milliseconds: 100));
        }
        final full = find.descendant(of: find.byType(Dialog), matching: find.byType(HorizontallySyncedClip)).first;
        check(find.descendant(of: full, matching: find.byType(Table)));
        await t.tap(find.byIcon(Icons.fullscreen_exit));
        for (var i = 0; i < 6; i++) {
          await t.pump(const Duration(milliseconds: 100));
        }
      });
    });
  }
}
