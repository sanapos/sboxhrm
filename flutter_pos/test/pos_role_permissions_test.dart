import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:sbox_pos/screens/pos/pos_role_permissions_screen.dart';

/// Trang Phân quyền: máy chủ không gửi quyền con (In tạm tính, Hủy món đã gửi bếp) thì trang từng tự thêm dòng trống, hiện
/// bỏ tick rồi bấm Lưu là thu ngân mất quyền thật.
Map<String, dynamic> _row(String module, {bool view = true, bool edit = false, bool approve = false}) => {
      'module': module, 'canView': view, 'canCreate': false, 'canEdit': edit, 'canDelete': false, 'canExport': false,
      'canApprove': approve,
    };

Future<Map<String, Map>> _saveCashier(WidgetTester t, List<Map<String, dynamic>> rows, [Future<void> Function()? act]) async {
  await t.binding.setSurfaceSize(const Size(1280, 2600));
  addTearDown(() => t.binding.setSurfaceSize(null));
  List<dynamic>? sent;
  Future<void> settle() async {
    for (var i = 0; i < 8; i++) {
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await t.pump(const Duration(milliseconds: 100));
    }
  }

  await http.runWithClient(() async {
    await t.pumpWidget(const MaterialApp(home: Scaffold(body: PosRolePermissionsScreen())));
    await settle();
    await act?.call();
    await t.pump();
    await t.tap(find.text('Lưu'));
    await settle();
    await t.pump(const Duration(seconds: 6)); // thông báo tự ẩn
  }, () => MockClient((r) async {
        Object? data = const [];
        if (r.url.path.endsWith('/all')) data = [{'roleName': 'Cashier', 'roleDisplayName': 'Thu ngân'}];
        if (r.url.path.endsWith('/by-role')) data = {'roleName': 'Cashier', 'permissions': rows};
        if (r.method == 'PUT') {
          sent = jsonDecode(r.body) as List;
          data = true;
        }
        return http.Response(jsonEncode({'isSuccess': true, 'data': data}), 200, headers: {'content-type': 'application/json; charset=utf-8'});
      }));
  expect(t.takeException(), isNull);
  return {for (final p in sent!.cast<Map>()) '${p['module']}': p};
}

void main() {
  testWidgets('Bo tick In tam tinh roi luu: chi quyen do doi', (t) async {
    final sent = await _saveCashier(t, [
      _row('PosSell', edit: true, approve: true), _row('PosSellVoidSent', approve: true), _row('PosSellPrintBill', approve: true),
    ], () async {
      final row = find.ancestor(of: find.text('↳ In tạm tính'), matching: find.byType(Row)).first;
      final box = find.descendant(of: row, matching: find.byType(Checkbox));
      expect(t.widget<Checkbox>(box).value, isTrue);
      await t.tap(box);
    });
    expect(sent['PosSellPrintBill']!['canApprove'], isFalse);
    expect(sent['PosSellVoidSent']!['canApprove'], isTrue);
    expect(sent['PosSell']!['canApprove'], isTrue);
  });

  testWidgets('Dong may chu khong gui ve: khong hien va khong ghi de', (t) async {
    final sent = await _saveCashier(t, [_row('PosSell', edit: true, approve: true)], () async {
      expect(find.text('Bán hàng (màn bán)'), findsOneWidget);
      expect(find.text('↳ In tạm tính'), findsNothing);
      expect(find.text('Kho'), findsNothing); // nhóm không còn dòng nào thì không hiện tiêu đề
    });
    expect(sent.keys, ['PosSell']);
  });
}
