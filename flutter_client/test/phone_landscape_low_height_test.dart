import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zkteco_flutter_client/screens/attendance_approval_v2/outside_reason_dialog.dart';
import 'package:zkteco_flutter_client/widgets/hrm_collapsible_overview.dart';
import 'package:zkteco_flutter_client/widgets/sbox/sbox_ui.dart';

/// Điện thoại xoay ngang (cao 360): các khung dùng chung của phần nhân sự không được mất nút, mất ô nhập.
void main() {
  void size(WidgetTester t, double w, double h) {
    t.view.physicalSize = Size(w, h);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
  }

  testWidgets('Chấm công ngoài vị trí: cuộn tới ô lý do, gõ và gửi được', (t) async {
    size(t, 740, 360);
    String? reason;
    await t.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Builder(
          builder: (ctx) => TextButton(onPressed: () async => reason = await showOutsideReasonDialog(ctx), child: const Text('mở')),
        ),
      ),
    ));
    await t.tap(find.text('mở'));
    await t.pumpAndSettle();
    expect(t.takeException(), isNull);
    await t.ensureVisible(find.byType(TextField));
    await t.pumpAndSettle();
    await t.enterText(find.byType(TextField), 'Đi gặp khách');
    await t.tap(find.widgetWithText(FilledButton, 'Chấm công').hitTestable());
    await t.pumpAndSettle();
    expect(reason, 'Đi gặp khách');
  });

  testWidgets('Tổng quan & bộ lọc: danh sách còn chỗ, xoay máy không mất chữ đang gõ', (t) async {
    size(t, 740, 360);
    await t.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Column(children: [
          HrmCollapsibleOverview(
            expanded: true,
            onToggle: () {},
            child: const Column(children: [TextField(), SizedBox(height: 300)]),
          ),
          Expanded(child: ListView(key: const Key('ds'))),
        ]),
      ),
    ));
    expect(t.takeException(), isNull);
    expect(t.getSize(find.byKey(const Key('ds'))).height, greaterThan(150));
    await t.enterText(find.byType(TextField), 'vệ sinh');
    t.view.physicalSize = const Size(360, 740);
    await t.pumpAndSettle();
    expect(find.text('vệ sinh'), findsOneWidget);
    expect(t.getSize(find.byKey(const Key('ds'))).height, greaterThan(300), reason: 'cầm dọc: phần tổng quan hiện trọn như cũ');
  });

  testWidgets('Trạng thái rỗng trong ô thấp: bấm được nút', (t) async {
    size(t, 360, 740);
    var taps = 0;
    await t.pumpWidget(MaterialApp(
      home: Scaffold(
        body: SizedBox(
          height: 130,
          child: SboxEmptyState(
            title: 'Không tải được',
            message: 'Kiểm tra kết nối rồi thử lại.',
            action: FilledButton(onPressed: () => taps++, child: const Text('Thử lại')),
          ),
        ),
      ),
    ));
    expect(t.takeException(), isNull);
    await t.ensureVisible(find.text('Thử lại'));
    await t.pumpAndSettle();
    await t.tap(find.text('Thử lại').hitTestable());
    expect(taps, 1);
  });
}
