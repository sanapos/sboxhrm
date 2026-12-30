import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zkteco_flutter_client/models/cash_transaction.dart';
import 'package:zkteco_flutter_client/widgets/pos/pos_bank_account_form_dialog.dart';

/// Form tài khoản nhận tiền: tài khoản cũ lưu mã ngân hàng («VCB») thay vì BIN vẫn mở được; cửa sổ thấp vẫn tới được ô cuối.
void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  final api = MockClient((req) async => http.Response.bytes(
        utf8.encode(jsonEncode({
          'isSuccess': true,
          'data': [
            {'id': 1, 'code': 'VCB', 'bin': '970436', 'name': 'Ngân hàng Ngoại thương', 'shortName': 'Vietcombank'},
            {'id': 2, 'code': 'TCB', 'bin': '970407', 'name': 'Ngân hàng Kỹ thương', 'shortName': 'Techcombank'},
          ],
        })),
        200,
        headers: {'content-type': 'application/json; charset=utf-8'},
      ));

  for (final (code, shown) in [('VCB', 'Vietcombank'), ('970407', 'Techcombank'), ('KHONG-CO', null)]) {
    testWidgets('Sửa tài khoản có mã ngân hàng «$code» ở cửa sổ 1093×505', (t) async {
      t.view.physicalSize = const Size(1093, 505);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      await http.runWithClient(() async {
        await t.pumpWidget(MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (ctx) => TextButton(
                onPressed: () => showPosBankAccountFormDialog(
                  ctx,
                  account: BankAccount.fromJson({
                    'id': 'b1', 'accountName': 'NGUYEN VAN AN', 'accountNumber': '0071001234567', 'bankCode': code,
                    'bankName': 'Ngân hàng', 'isDefault': false, 'isActive': true,
                  }),
                ),
                child: const Text('mở'),
              ),
            ),
          ),
        ));
        await t.tap(find.text('mở'));
        for (var i = 0; i < 8; i++) {
          await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
          await t.pump(const Duration(milliseconds: 100));
        }
      }, () => api);
      expect(t.takeException(), isNull);
      expect(find.text('Sửa tài khoản NH'), findsOneWidget);
      if (shown != null) expect(find.text(shown).hitTestable(), findsOneWidget);
      final toggle = find.widgetWithText(SwitchListTile, 'Tài khoản mặc định VietQR');
      await t.ensureVisible(toggle);
      await t.pump();
      await t.tap(toggle.hitTestable());
      await t.pump();
      expect(t.widget<SwitchListTile>(toggle).value, isTrue);
      expect(find.widgetWithText(FilledButton, 'Lưu').hitTestable(), findsOneWidget);
    });
  }
}
