import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zkteco_flutter_client/utils/mobile_attendance_vertical_layout.dart';
import 'package:zkteco_flutter_client/widgets/attendance/attendance_employee_list.dart';
import 'package:zkteco_flutter_client/widgets/hrm_collapsible_overview.dart';
import 'package:zkteco_flutter_client/widgets/page_top_actions.dart';
import 'package:zkteco_flutter_client/widgets/pos/pos_mobile_widgets.dart';
import 'package:zkteco_flutter_client/widgets/sbox/sbox_ui.dart';

/// Phông thử (Ahem) mỗi chữ rộng bằng cỡ chữ, tức rộng gần gấp đôi phông thật: tên thử ngắn đi tương ứng.
const _ten = 'Lê Ng Hoàng Uyên';

Widget _app(Widget child, {double chu = 1, bool cuon = true}) => MaterialApp(
      debugShowCheckedModeBanner: false,
      home: MediaQuery(
        data: MediaQueryData(size: const Size(360, 780), textScaler: TextScaler.linear(chu)),
        child: Scaffold(body: cuon ? SingleChildScrollView(child: child) : child),
      ),
    );

void _dienThoai(WidgetTester t) {
  t.view.physicalSize = const Size(360, 780);
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
}

void _duChu(WidgetTester t, String chu) {
  final p = t.renderObject<RenderParagraph>(find.descendant(of: find.text(chu), matching: find.byType(RichText)).first);
  expect(p.didExceedMaxLines, isFalse, reason: '«$chu» bị cắt');
}

void main() {
  for (final chu in [1.0, 1.2]) {
    testWidgets('Danh sách chấm công hiện đủ họ tên, cỡ chữ $chu', (t) async {
      _dienThoai(t);
      await t.pumpWidget(_app(
        const AttendanceEmployeeRow(name: _ten, primary: '23/26 công', parts: [AttendanceMetricPart('9 ngày')]),
        chu: chu,
      ));
      _duChu(t, _ten);
    });

    testWidgets('Bảng lương dọc hiện đủ họ tên, không tràn hàng, cỡ chữ $chu', (t) async {
      _dienThoai(t);
      await t.pumpWidget(_app(
        const MobilePayrollVerticalTable(
          headers: ['Công'],
          columnWidths: [80],
          rows: [MobilePayrollVerticalRow(employeeName: 'Lê Hoàng Uyên', employeeSubtitle: 'Kho', cells: ['23'])],
        ),
        chu: chu,
      ));
      expect(t.takeException(), isNull);
      _duChu(t, 'Lê Hoàng Uyên');
    });
  }

  testWidgets('Xếp hạng ở khung hẹp: tên một hàng riêng, chú thích xuống dưới', (t) async {
    _dienThoai(t);
    await t.pumpWidget(_app(const SboxRankList(items: [SboxSlice(_ten, 12000000, caption: '23 công')])));
    _duChu(t, _ten);
    expect(t.getTopLeft(find.text('23 công')).dy, greaterThan(t.getTopLeft(find.text(_ten)).dy));
  });

  testWidgets('Màn bán: chọn món có tên hai dòng không làm hàng cao thêm', (t) async {
    _dienThoai(t);
    Widget dong(bool chon) => _app(PosMobileProductRow(
          name: 'Trà sữa trân châu',
          code: 'SP01',
          priceText: '35.000',
          stockText: 'Tồn 9',
          kiotSellStyle: true,
          isSelected: chon,
          selectedQty: chon ? 1 : 0,
          onIncrement: () {},
          onDecrement: () {},
          onTap: () {},
        ));
    await t.pumpWidget(dong(false));
    final h0 = t.getSize(find.byType(PosMobileProductRow)).height;
    await t.pumpWidget(dong(true));
    expect(t.takeException(), isNull);
    expect(t.getSize(find.byType(PosMobileProductRow)).height, h0);
    expect(find.text('Tồn 9'), findsOneWidget);
  });

  testWidgets('Nút nổi có chữ thu nhỏ khi cuộn xuống, hiện đủ lại khi cuộn lên, lúc nào cũng bấm được', (t) async {
    _dienThoai(t);
    var bam = 0;
    await t.pumpWidget(MaterialApp(
      home: Scaffold(
        floatingActionButton: SboxFabExtended(onPressed: () => bam++, icon: const Icon(Icons.add), label: const Text('Thêm nhân viên')),
        body: ListView.builder(itemCount: 60, itemBuilder: (_, i) => SizedBox(height: 56, child: Text('Dòng $i'))),
      ),
    ));
    expect(find.text('Thêm nhân viên'), findsOneWidget);
    final rong = t.getSize(find.byType(FloatingActionButton)).width;

    await t.drag(find.byType(ListView), const Offset(0, -400));
    await t.pumpAndSettle();
    expect(find.text('Thêm nhân viên'), findsNothing);
    expect(t.getSize(find.byType(FloatingActionButton)).width, lessThan(rong / 2));
    await t.tap(find.byType(FloatingActionButton));
    expect(bam, 1);

    await t.drag(find.byType(ListView), const Offset(0, 120));
    await t.pumpAndSettle();
    expect(find.text('Thêm nhân viên'), findsOneWidget);
    await t.tap(find.byType(FloatingActionButton));
    expect(bam, 2);
  });

  testWidgets('Trang nhân sự vừa mở trên điện thoại: danh sách dài thì cụm nút nổi sát mép phải, không đè tên; danh sách ngắn thì nút đủ chữ', (t) async {
    _dienThoai(t);
    var them = 0;
    PageTopActions.instance.setActions([
      HrmTopBarAction(icon: Icons.person_add, label: 'Thêm nhân viên', primary: true, onPressed: () => them++),
      HrmTopBarAction(icon: Icons.download, label: 'Xuất Excel', onPressed: () {}),
    ]);
    addTearDown(PageTopActions.instance.clear);
    final nut = find.byType(FloatingActionButton);
    Widget trang(int soDong) => MaterialApp(
          home: Scaffold(
            floatingActionButton: const PageTopActionsFab(),
            body: ListView.builder(itemCount: soDong, itemBuilder: (_, i) => SizedBox(height: 90, child: Text('Người $i'))),
          ),
        );

    await t.pumpWidget(trang(3));
    await t.pumpAndSettle();
    expect(find.text('Thêm nhân viên'), findsOneWidget);

    await t.pumpWidget(trang(30));
    await t.pumpAndSettle();
    expect(t.takeException(), isNull);
    expect(find.text('Thêm nhân viên'), findsNothing);
    expect(nut, findsNWidgets(2));
    for (var i = 0; i < 2; i++) {
      expect(t.getTopLeft(nut.at(i)).dx, greaterThan(280));
    }
    expect(PageTopActions.instance.fabStackHeight(), greaterThanOrEqualTo(t.getSize(find.byType(PageTopActionsFab)).height));
    await t.tap(find.byTooltip('Thêm nhân viên'));
    expect(them, 1);
  });

  testWidgets('Trang danh sách nhân sự: điện thoại thu gọn khung bộ lọc nhưng vẫn ghi đang lọc gì, máy tính bảng mở sẵn', (t) async {
    _dienThoai(t);
    expect(hrmOverviewDefaultOpen, isFalse);
    await t.pumpWidget(_app(HrmCollapsibleOverview(
      expanded: hrmOverviewDefaultOpen,
      onToggle: () {},
      subtitle: hrmOverviewSummary([hrmTimePresetLabel('this_month'), null, 'Đang lọc']),
      child: const Text('ô số'),
    )));
    expect(find.text('ô số'), findsNothing);
    expect(find.text('Tháng này · Đang lọc'), findsOneWidget);
    expect(hrmTimePresetLabel('custom', from: DateTime(2026, 12, 3), to: DateTime(2026, 12, 9)), '03/12 – 09/12');

    t.view.physicalSize = const Size(1280, 800);
    expect(hrmOverviewDefaultOpen, isTrue);
  });

  testWidgets('Nút và chữ gợi ý dài thì thu nhỏ cho vừa, không cắt', (t) async {
    _dienThoai(t);
    await t.pumpWidget(_app(const Column(children: [
      SizedBox(width: 200, child: SboxButton(label: 'Chính sách lương tùy chỉnh', size: SboxButtonSize.sm)),
      SizedBox(width: 200, child: TextField(decoration: InputDecoration(hint: SboxFitHint('Tìm theo tên, mã nhân viên')))),
    ])));
    expect(t.takeException(), isNull);
    _duChu(t, 'Chính sách lương tùy chỉnh');
    _duChu(t, 'Tìm theo tên, mã nhân viên');
  });
}
