import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:sbox_pos/screens/settings_hub_screen.dart';
import 'package:sbox_pos/utils/pos_lite_mode.dart';
import 'package:sbox_pos/utils/settings_hub_catalog.dart';
import 'package:sbox_pos/widgets/settings/settings_page.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/pos_screen_harness.dart';

/// Xoay máy khi đang ở Thiết lập SBOX: menu trái hiện hay ẩn thì trang đang mở vẫn phải còn nguyên phần chưa lưu.
/// Trước đây qua mốc 1.100 điểm ảnh là trang dựng lại từ đầu, chữ đang gõ mất mà không hỏi.

const _ngang = Size(1280, 800), _doc = Size(800, 1280), _dienThoai = Size(390, 844);

FakePosServer _server() => FakePosServer({
      '/api/pos/sell-settings': (_) => {'id': 'ss1', 'sellProfile': 'Restaurant', 'enableResources': true, 'showFloorPlan': true},
      for (final p in ['/hub-health', '/commercial-profile', '/customer-display', '/einvoice/settings', '/loyalty-settings', '/tables'])
        p: (_) => <String, Object?>{},
    });

Future<void> _xoay(WidgetTester t, Size size) async {
  t.view.physicalSize = size;
  await settle(t, 3);
}

/// Các ô nhập được trong trang (không tính ô tìm ở menu trái).
List<EditableText> _oNhap(Finder page) => [
      for (final e in find.descendant(of: page, matching: find.byType(EditableText)).evaluate())
        if (e.widget case final EditableText w when !w.readOnly) w,
    ];

/// Tìm lại ô theo bộ giữ chữ: trang vẽ lại thì widget đã là cái khác.
Finder _cuaO(EditableText o) => find.byWidgetPredicate((w) => w is EditableText && w.controller == o.controller);

void main() {
  setUpAll(() async {
    await initializeDateFormatting('vi_VN');
    await loadPosFonts();
  });
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    PosLiteMode.enabled = false;
    SettingsHubScreen.debugPermittedItems = SettingsHubCatalog.itemsForCurrentApp;
  });
  tearDown(() {
    SettingsHubScreen.debugPermittedItems = null;
    SettingsLeaveGuard.set(null);
  });

  group('Xoay máy, trang đang mở còn nguyên:', () {
    for (final item in SettingsHubCatalog.itemsForCurrentApp) {
      testWidgets(item.label, (t) async {
        await withPosScreen(t, _server(), SettingsHubScreen(initialCode: item.code), () async {
          final page = find.byKey(ValueKey('settings-${item.index}'));
          final luc = t.element(page);
          // Gõ vào từng ô như người dùng (ô tiền tự thêm dấu chấm nên lấy chữ sau khi gõ).
          final da = <String>[];
          for (final (i, o) in _oNhap(page).indexed) {
            await t.showKeyboard(_cuaO(o));
            t.testTextInput.enterText('${71 + i}');
            await t.pump();
            da.add(o.controller.text);
          }
          await settle(t, 2);
          for (final size in [_doc, _ngang, _dienThoai, _ngang]) {
            await _xoay(t, size);
            expect(page, findsOneWidget, reason: 'sang $size thì trang bị đóng');
            expect(identical(t.element(page), luc), isTrue, reason: 'sang $size thì trang bị dựng lại');
          }
          final con = [for (final o in _oNhap(page)) o.controller.text];
          expect([for (final chu in da) if (!con.contains(chu)) chu], isEmpty, reason: 'chữ đã gõ $da, còn $con');
        }, size: _ngang);
      });
    }
  });

  testWidgets('Đang sửa dở, xoay máy rồi bấm quay lại: chữ còn đó và vẫn hỏi trước khi bỏ', (t) async {
    await withPosScreen(t, _server(), const SettingsHubScreen(initialCode: 'store'), () async {
      final page = find.byKey(ValueKey('settings-${SettingsHubCatalog.byCode('store')!.index}'));
      await t.enterText(_cuaO(_oNhap(page).first), 'Quán đang sửa tên');
      await settle(t, 2);
      expect(SettingsLeaveGuard.active, isTrue);
      for (final size in [_doc, _dienThoai, _ngang, _doc]) {
        await _xoay(t, size);
        expect(find.text('Quán đang sửa tên'), findsWidgets, reason: 'sang $size thì mất chữ');
        expect(SettingsLeaveGuard.active, isTrue, reason: 'sang $size thì quên là chưa lưu');
      }
      await t.tap(find.byTooltip('Quay lại').first);
      await settle(t, 3);
      expect(find.text('Bỏ thay đổi chưa lưu?'), findsOneWidget);
      await t.tap(find.text('Ở lại'));
      await settle(t, 3);
      expect(find.text('Quán đang sửa tên'), findsWidgets);
    }, size: _ngang);
  });
}
