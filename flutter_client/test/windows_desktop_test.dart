import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zkteco_flutter_client/services/api_service.dart';
import 'package:zkteco_flutter_client/services/customer_display_windows.dart';
import 'package:zkteco_flutter_client/services/windows_update_service.dart';
import 'package:zkteco_flutter_client/utils/local_secret.dart';
import 'package:zkteco_flutter_client/widgets/pos_barcode_scanner.dart';

void main() {
  group('LocalSecret', () {
    test('Mã hóa rồi đọc lại đúng, không còn chữ gốc trong tệp', () {
      final plain = '{"đơn":"OFF-000123"}' * 2000;
      final stored = LocalSecret.wrap(plain);
      expect(stored, startsWith(LocalSecret.prefix));
      expect(stored, isNot(contains('OFF-000123')));
      expect(LocalSecret.unwrap(stored), plain);
    });

    test('Dữ liệu bản cũ chưa mã hóa vẫn đọc được; dữ liệu hỏng trả null', () {
      expect(LocalSecret.unwrap('eyJhbGciOi.cu'), 'eyJhbGciOi.cu');
      expect(LocalSecret.unwrap(null), isNull);
      expect(LocalSecret.unwrap('${LocalSecret.prefix}AAAA'), isNull);
    });

    test('Phiên đăng nhập bản cũ được mã hóa ngay khi mở app', () async {
      SharedPreferences.setMockInitialValues({'access_token': 'eyJ.a', 'refresh_token': 'eyJ.r'});
      expect(await ApiService().getStoredToken(), 'eyJ.a');
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString('access_token'), startsWith(LocalSecret.prefix));
      expect(prefs.getString('refresh_token'), startsWith(LocalSecret.prefix));
      expect((await ApiService().readTokenPair()).refresh, 'eyJ.r');
    });
  }, skip: Platform.isWindows ? false : 'Chỉ chạy trên Windows');

  group('Bản phát hành Windows', () {
    Map<String, dynamic> body(String url, {int code = 15000}) => {
          'isSuccess': true,
          'data': {'versionName': '1.0.800', 'versionCode': code, 'downloadUrl': url},
        };
    test('Chỉ nhận link tải cùng máy chủ', () {
      const base = 'https://sboxpos.com';
      expect(WindowsRelease.parse(body('https://sboxpos.com/api/app/windows-setup?app=pos'), base)?.code, 15000);
      expect(WindowsRelease.parse(body('https://khac.example/x.exe'), base), isNull);
      expect(WindowsRelease.parse(body('https://sboxpos.com/x', code: 0), base), isNull);
      expect(WindowsRelease.parse({'isSuccess': false}, base), isNull);
    });
  });

  test('Màn khách: đọc được danh sách màn hình, mở đúng vị trí màn phụ', () {
    if (Platform.isWindows) expect(CustomerDisplayWindows.monitors().where((m) => m.primary), hasLength(1));
    final args = CustomerDisplayWindows.arguments(
        'https://x/customer-display?v=1', (left: 1920, top: 0, width: 1024, height: 600, primary: false), r'C:\d');
    expect(args, containsAll(['--window-position=1920,0', '--kiosk']));
    expect(args.last, 'https://x/customer-display?v=1');
  });

  testWidgets('Windows: nút quét mở ô nhận mã từ máy quét USB', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    String? got;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(body: PosBarcodeScanIcon(onScanned: (c) => got = c)),
    ));
    await tester.tap(find.byType(IconButton));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const ValueKey('windows_scan_input')), ' 8934563138165 ');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(got, '8934563138165');
    debugDefaultTargetPlatformOverride = null;
  });
}
