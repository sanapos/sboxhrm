import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zkteco_flutter_client/utils/pos_cup_label_print.dart';

/// Tem ly in nhờ máy tem của thiết bị khác: mỗi ly một lệnh, máy chủ chặn lệnh trùng theo nội dung + mã tham chiếu.
/// Trước đây mọi tem cùng mã là số hóa đơn: tem 1 chưa in xong thì tem 2 bị coi là gửi lặp, quầy thiếu tem.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('3 ly giống hệt nhau qua máy tem dùng chung: đủ 3 lệnh, mỗi lệnh một mã', () async {
    SharedPreferences.setMockInitialValues({});
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(const MethodChannel('plugins.it_nomads.com/flutter_secure_storage'), (_) async => null);
    final sent = <Map<String, dynamic>>[];
    final client = MockClient((req) async {
      final path = req.url.path;
      Object? data;
      if (path.endsWith('/api/pos/printers')) {
        data = [
          {
            'id': 'tem', 'name': 'Máy tem quầy', 'connectionType': 'Lan', 'printerBrand': 'label', 'textMode': 'tspl',
            'paperSize': 'roll_1_50x30', 'isActive': true, 'requiresAgent': true, 'documentTypes': ['KitchenLabel'],
          },
        ];
      } else if (path.endsWith('/api/pos/printers/routes')) {
        data = [
          {'documentType': 'KitchenLabel', 'printerId': 'tem', 'isActive': true},
        ];
      } else if (path.endsWith('/api/pos/print-jobs') && req.method == 'POST') {
        sent.add(jsonDecode(req.body) as Map<String, dynamic>);
        data = {'jobId': 'j${sent.length}', 'printerId': 'tem', 'status': 'Queued', 'agentOnlineForPrinter': 1};
      }
      return http.Response(jsonEncode({'isSuccess': data != null, 'data': data}), 200,
          headers: {'content-type': 'application/json; charset=utf-8'});
    });
    await http.runWithClient(() async {
      final left = await printCupLabelsRemaining(tickets: [
        for (var i = 0; i < 3; i++) const CupLabelTicket(productName: 'Trà đào', orderNo: 'HD0015', unitLabel: 'Ly'),
      ]);
      expect(left, isEmpty);
    }, () => client);
    expect(sent.map((e) => e['payload']).toSet(), hasLength(1), reason: 'ba tem cùng nội dung');
    expect(sent.map((e) => e['referenceNo']), ['HD0015 · 1/3', 'HD0015 · 2/3', 'HD0015 · 3/3']);
  });

  test('mã tham chiếu của tem', () {
    expect(cupLabelReference('HD1', 0, 1), 'HD1');
    expect(cupLabelReference(' ', 0, 1), isNull);
    expect(cupLabelReference(null, 1, 2), '2/2');
    expect(cupLabelReference('HD1', 1, 4), 'HD1 · 2/4');
  });
}
