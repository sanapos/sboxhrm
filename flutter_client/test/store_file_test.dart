import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zkteco_flutter_client/screens/attendance_approval_v2/aa_common.dart';
import 'package:zkteco_flutter_client/screens/comm/comm_common.dart';
import 'package:zkteco_flutter_client/screens/hr_finance/hr_fin_common.dart';
import 'package:zkteco_flutter_client/services/api_service.dart';
import 'package:zkteco_flutter_client/utils/store_file.dart';

/// Ảnh nội bộ chỉ tải qua API kèm đăng nhập; mã đăng nhập không bao giờ gửi sang trang khác.
void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    await ApiService().saveToken('ma-dang-nhap');
  });

  NetworkImage networkOf(WidgetTester t) {
    var p = t.widget<Image>(find.byType(Image).first).image;
    if (p is ResizeImage) p = p.imageProvider;
    return p as NetworkImage;
  }

  Future<void> pump(WidgetTester t, Widget w) => t.pumpWidget(MaterialApp(home: Scaffold(body: w)));

  final base = ApiService.baseUrl;

  test('mã đăng nhập chỉ gửi cho máy chủ của mình', () {
    final api = ApiService();
    expect(api.imageHeadersFor(api.getFileUrl('/stores/a/employees/photos/1.jpg')), {'Authorization': 'Bearer ma-dang-nhap'});
    expect(api.imageHeadersFor('https://anh-ngoai.example/a.jpg'), isNull);
    expect(api.imageHeadersFor('$base.trang-gia.example/a.jpg'), isNull);
    expect((api.storeImageProvider('https://anh-ngoai.example/a.jpg') as NetworkImage).headers, isNull);
  });

  testWidgets('ảnh nhân viên, chứng từ, tin nội bộ đi qua /api/upload/serve kèm đăng nhập', (t) async {
    final cases = <Widget>[
      const CommAvatar(name: 'Lê An', photo: '/stores/a/employees/photos/1.jpg'),
      const HrFinEvidenceStrip(urls: ['https://sboxhrm.com/stores/a/uploads/hr-finance/1.jpg']),
      storeImage('https://sboxhrm.com/uploads/tasks/0/202611/1.jpg'),
    ];
    for (final w in cases) {
      await pump(t, w);
      final img = networkOf(t);
      expect(img.url, startsWith('$base/api/upload/serve?path='));
      expect(img.headers, {'Authorization': 'Bearer ma-dang-nhap'});
      t.takeException();
    }
  });

  testWidgets('ảnh ở trang ngoài mở thẳng, không kèm đăng nhập', (t) async {
    await pump(t, storeImage('https://anh-ngoai.example/a.jpg'));
    expect(networkOf(t).url, 'https://anh-ngoai.example/a.jpg');
    expect(networkOf(t).headers, isNull);
    t.takeException();
  });

  testWidgets('ảnh trong nội dung bài viết cũng kèm đăng nhập', (t) async {
    await pump(t, const SingleChildScrollView(child: CommHtml(html: '<p>Chào</p><img src="/stores/a/uploads/communications/1.jpg">')));
    await t.pump();
    expect(networkOf(t).url, startsWith('$base/api/upload/serve?path='));
    expect(networkOf(t).headers, isNotNull);
    t.takeException();
  });

  test('mở tệp ngoài app dùng link tạm do máy chủ ký', () async {
    http.Request? sent;
    final client = MockClient((r) async {
      sent = r;
      return http.Response(jsonEncode({'isSuccess': true, 'data': {'url': '/api/upload/signed?path=x&exp=1&sig=2'}}), 200);
    });
    final uri = await storeFileExternalUri('https://sboxhrm.com/stores/a/uploads/hr-finance/h đ.pdf', client: client);
    expect(uri.toString(), '$base/api/upload/signed?path=x&exp=1&sig=2');
    expect(sent!.url.path, endsWith('/api/upload/link'));
    expect(sent!.url.queryParameters['path'], isNotEmpty);
    expect(sent!.headers['Authorization'], 'Bearer ma-dang-nhap');
  });

  test('máy chủ từ chối thì không mở gì; link ngoài và số điện thoại giữ nguyên', () async {
    var calls = 0;
    final client = MockClient((r) async {
      calls++;
      return http.Response(jsonEncode({'isSuccess': false, 'message': 'x'}), 403);
    });
    expect(await storeFileExternalUri('/stores/khac/uploads/hr-finance/1.pdf', client: client), isNull);
    expect(calls, 1);
    expect((await storeFileExternalUri('https://drive.example/f', client: client)).toString(), 'https://drive.example/f');
    expect((await storeFileExternalUri('tel:0900', client: client)).toString(), 'tel:0900');
    expect(calls, 1);
  });

  testWidgets('ảnh đại diện trong duyệt công kèm đăng nhập', (t) async {
    await pump(t, const AaAvatar(name: 'Lê An', photo: '/stores/a/employees/photos/1.jpg'));
    expect(networkOf(t).headers, isNotNull);
    t.takeException();
  });
}
