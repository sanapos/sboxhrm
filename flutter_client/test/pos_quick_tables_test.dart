import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zkteco_flutter_client/models/pos_sell_industry.dart';
import 'package:zkteco_flutter_client/screens/pos/pos_resource_floor_screen.dart';
import 'package:zkteco_flutter_client/screens/pos/setup_wizard/pos_setup_quick_tables.dart';

import 'support/pos_screen_harness.dart';

/// «Tạo nhanh» bàn / phòng theo tên quán tự đặt. Trước đây tên luôn là Bàn / Phòng / Ghế / Ô + số.
void main() {
  setUpAll(loadPosFonts);
  setUp(() => SharedPreferences.setMockInitialValues({}));

  group('Kế hoạch tên và mã', () {
    List<String> names(String naming, {int count = 3, int start = 1, Set<String> used = const {}}) => [
          for (final e in PosSetupQuickTables.plan(
              areaName: 'Tầng 1', count: count, kind: PosResourceKind.table, usedCodes: const {}, usedNames: used,
              naming: naming, startNo: start))
            e.name,
        ];

    test('để trống: như cũ, theo loại', () {
      expect(names(''), ['Bàn 1', 'Bàn 2', 'Bàn 3']);
      expect(names('  ', start: 5), ['Bàn 5', 'Bàn 6', 'Bàn 7']);
    });

    test('tên quán đặt + số; chữ cái lẻ và dấu viết liền số', () {
      expect(names('VIP'), ['VIP 1', 'VIP 2', 'VIP 3']);
      expect(names('  Chòi   lá '), ['Chòi lá 1', 'Chòi lá 2', 'Chòi lá 3']);
      expect(names('Võng', start: 5), ['Võng 5', 'Võng 6', 'Võng 7']);
      expect(names('A'), ['A1', 'A2', 'A3']);
      expect(names('Đ'), ['Đ1', 'Đ2', 'Đ3']);
      expect(names('Bàn A'), ['Bàn A1', 'Bàn A2', 'Bàn A3']);
      expect(names('B-'), ['B-1', 'B-2', 'B-3']);
    });

    test('gõ sẵn số: đếm tiếp từ số đó, giữ số 0 đứng trước; «Số bắt đầu» sửa khác 1 thì theo ô đó', () {
      expect(names('VIP 1'), ['VIP 1', 'VIP 2', 'VIP 3']);
      expect(names('Phòng 101'), ['Phòng 101', 'Phòng 102', 'Phòng 103']);
      expect(names('201'), ['201', '202', '203']);
      expect(names('VIP 09'), ['VIP 09', 'VIP 10', 'VIP 11']);
      expect(names('T2'), ['T2', 'T3', 'T4']);
      expect(names('VIP 1', start: 7), ['VIP 7', 'VIP 8', 'VIP 9']);
    });

    test('tạo thêm trong cùng khu: đếm tiếp, không trùng tên đang có', () {
      expect(names('VIP', used: {'VIP 1', 'vip 2'}), ['VIP 3', 'VIP 4', 'VIP 5']);
      expect(names('', used: {'Bàn 2'}), ['Bàn 1', 'Bàn 3', 'Bàn 4']);
    });

    test('khu đã có T101…T108: tên riêng vẫn đếm từ 1, mã không trùng', () {
      final plan = PosSetupQuickTables.plan(
          areaName: 'Tầng 1', count: 3, kind: PosResourceKind.table, naming: 'VIP',
          usedCodes: {for (var i = 1; i <= 8; i++) 'T10$i', 'tv102'});
      expect(plan.map((e) => e.name), ['VIP 1', 'VIP 2', 'VIP 3']);
      expect(plan.map((e) => e.code), ['TV101', 'TV103', 'TV104']);
      expect(
        PosSetupQuickTables.plan(
            areaName: 'Tầng 1', count: 2, kind: PosResourceKind.table,
            usedCodes: {for (var i = 1; i <= 8; i++) 'T10$i'}).map((e) => '${e.code} ${e.name}'),
        ['T109 Bàn 9', 'T110 Bàn 10'],
      );
    });
  });

  /// Sơ đồ quán ăn đã có «Tầng 1» với Bàn 1, Bàn 2.
  FakePosServer floor({Set<String> taken = const {}}) => FakePosServer({
        '/sell-settings': (_) => {'id': 'ss1', 'sellProfile': 'restaurant', 'enableResources': true, 'showFloorPlan': true},
        '/service-areas': (rq) => rq.method == 'POST'
            ? {'id': 'a2', 'name': 'Sân vườn', 'sortOrder': 2, 'isActive': true}
            : [
                {'id': 'a1', 'name': 'Tầng 1', 'code': 'T1', 'sortOrder': 1, 'isActive': true},
              ],
        '/service-resources': (rq) {
          if (rq.method != 'POST') {
            return [
              for (final n in [1, 2])
                {
                  'id': 't$n', 'name': 'Bàn $n', 'code': 'T10$n', 'areaId': 'a1', 'areaName': 'Tầng 1', 'sortOrder': n,
                  'capacity': 4, 'isActive': true, 'resourceKind': 'Table', 'occupancyStatus': 'Free',
                },
            ];
          }
          return taken.any((c) => rq.body.contains('"code":"$c"'))
              ? const FakeError('Mã bàn/phòng đã tồn tại')
              : {'id': 'moi'};
        },
      });

  Future<void> quickDialog(WidgetTester t) async {
    await settle(t);
    await t.tap(find.byTooltip('Quản lý nhóm').hitTestable().first);
    await settle(t);
    await shot(t, 'nhom-${t.view.physicalSize.width.toInt()}');
    await t.tap(find.textContaining('Tạo nhanh').hitTestable().first);
    await settle(t);
  }

  List<String> sent(FakePosServer sv) =>
      [for (final b in sv.bodies('/service-resources')) '${b['code']} ${b['name']}'];

  for (final size in const [Size(1280, 800), Size(960, 540), Size(360, 740)]) {
    testWidgets('hộp «Tạo nhanh»: gõ VIP → xem trước rồi tạo VIP 1…4 (${size.width.toInt()}×${size.height.toInt()})',
        (t) async {
      final sv = floor(taken: {'TV102'});
      await withPosScreen(t, sv, const PosResourceFloorScreen(sellProfile: PosSellProfile.restaurant), () async {
        await quickDialog(t);
        await t.enterText(find.widgetWithText(TextField, 'Tên nhóm'), 'Tầng 1');
        await settle(t, 3);
        expect(find.textContaining('Bàn 3  (T103)'), findsOneWidget, reason: 'để trống: đếm tiếp như cũ');
        final group = find.widgetWithText(TextField, 'Tên nhóm');
        expect(t.getRect(find.descendant(of: group, matching: find.text('Tên nhóm'))).top,
            greaterThanOrEqualTo(t.getRect(find.ancestor(of: group, matching: find.byType(SingleChildScrollView)).first).top),
            reason: 'nhãn nổi của ô đầu bị khung cuộn cắt');
        await t.enterText(find.widgetWithText(TextField, 'Tên bàn'), 'VIP');
        // Gõ xong thì đóng bàn phím rồi mới bấm: ô đang gõ tự cuộn lại, cú bấm lúc còn cuộn bị bỏ qua.
        FocusManager.instance.primaryFocus?.unfocus();
        await settle(t);
        await t.ensureVisible(find.widgetWithText(ChoiceChip, '4'));
        await settle(t);
        await t.tap(find.widgetWithText(ChoiceChip, '4'));
        await settle(t);
        expect(find.text('Sẽ tạo 4 bàn'), findsOneWidget);
        expect(find.textContaining('VIP 1  (TV101)\nVIP 2  (TV102)\nVIP 3  (TV103)\nVIP 4  (TV104)'), findsOneWidget);
        await shot(t, 'tao-nhanh-${size.width.toInt()}');
        expect(t.takeException(), isNull);
        await t.tap(find.text('Tạo').hitTestable().last);
        await settle(t, 30);
        // TV102 đã có trên máy chủ (bàn ở khu tài khoản này không xem được): giữ tên VIP 2, đổi sang mã trống.
        expect(sent(sv), ['TV101 VIP 1', 'TV102 VIP 2', 'TV105 VIP 2', 'TV103 VIP 3', 'TV104 VIP 4']);
      }, size: size);
    });
  }

  testWidgets('hộp «Tạo nhanh»: để trống tên, khu mới → Bàn 1…8 như trước', (t) async {
    final sv = floor(taken: {'SV03'});
    await withPosScreen(t, sv, const PosResourceFloorScreen(sellProfile: PosSellProfile.restaurant), () async {
      await quickDialog(t);
      await t.enterText(find.widgetWithText(TextField, 'Tên nhóm'), 'Sân vườn');
      await settle(t);
      await t.tap(find.text('Tạo').hitTestable().last);
      await settle(t, 40);
      expect(sent(sv), [
        'SV01 Bàn 1', 'SV02 Bàn 2', 'SV03 Bàn 3', 'SV09 Bàn 9', 'SV04 Bàn 4', 'SV05 Bàn 5', 'SV06 Bàn 6', 'SV07 Bàn 7',
        'SV08 Bàn 8',
      ]);
    });
  });
}
