import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zkteco_flutter_client/screens/system_admin/store_data_reset_dialog.dart';
import 'package:zkteco_flutter_client/services/api_service.dart';

/// API giả: xem trước chạy nền 1 lượt hỏi lại; xóa thật trả xong ngay. Ghi lại tham số gửi đi.
class _Api implements ApiService {
  final calls = <Map<String, dynamic>>[];
  int polls = 0;

  static const _result = {
    'dryRun': true,
    'keepSettings': true,
    'totalDeleted': 1234,
    'keptAccounts': 1,
    'tables': [
      {'table': 'PosSaleOrders', 'deleted': 1000, 'detached': 0},
      {'table': 'PosProducts', 'deleted': 200, 'detached': 0},
      {'table': 'SomethingRare', 'deleted': 34, 'detached': 0},
    ],
    'keptTables': ['Branches'],
  };

  @override
  Future<Map<String, dynamic>> startStoreDataReset(String id,
      {required bool keepSettings, bool preview = true, String? confirmStoreCode}) async {
    calls.add({'id': id, 'keep': keepSettings, 'preview': preview, 'code': confirmStoreCode});
    if (preview) {
      return {
        'isSuccess': true,
        'data': {'id': 'job1', 'status': 'running'}
      };
    }
    return {
      'isSuccess': true,
      'data': {'id': 'job2', 'status': 'done', 'result': _result}
    };
  }

  @override
  Future<Map<String, dynamic>> getStoreDataResetJob(String id, String jobId) async {
    polls++;
    return {
      'isSuccess': true,
      'data': {'id': jobId, 'status': 'done', 'result': _result}
    };
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  Future<_Api> open(WidgetTester tester, List<bool?> results) async {
    final api = _Api();
    tester.view.physicalSize = const Size(1200, 1800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(
      home: Builder(
        builder: (context) => TextButton(
          onPressed: () async => results.add(await showStoreDataResetDialog(
              context, api, {'id': 's1', 'name': 'Quán Thử', 'code': 'quanthu'})),
          child: const Text('open'),
        ),
      ),
    ));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    return api;
  }

  FilledButton btn(WidgetTester tester, String label) => tester.widget<FilledButton>(
      find.ancestor(of: find.text(label), matching: find.byWidgetPredicate((w) => w is FilledButton)));

  testWidgets('phải xem trước rồi gõ đúng mã mới xóa được', (tester) async {
    final results = <bool?>[];
    final api = await open(tester, results);

    expect(find.text('Xóa sạch dữ liệu'), findsNothing);
    await tester.tap(find.text('Xem trước số dòng'));
    await tester.pump();
    expect(find.textContaining('Đang chạy trên máy chủ'), findsOneWidget);
    await tester.pump(const Duration(seconds: 3));
    await tester.pumpAndSettle();

    expect(api.polls, 1);
    expect(api.calls.single, {'id': 's1', 'keep': true, 'preview': true, 'code': null});
    expect(find.textContaining('Tổng: 1.234 dòng trong 3 bảng'), findsOneWidget);
    expect(find.text('Đơn bán'), findsOneWidget);
    expect(find.text('Hàng hóa'), findsOneWidget);
    expect(find.textContaining('+ 1 bảng khác: 34 dòng'), findsOneWidget);

    // Sai mã → nút xóa vẫn tắt.
    expect(btn(tester, 'Xóa sạch dữ liệu').onPressed, isNull);
    await tester.enterText(find.byType(TextField), 'quan');
    await tester.pump();
    expect(btn(tester, 'Xóa sạch dữ liệu').onPressed, isNull);

    // Đúng mã (không phân biệt hoa thường) → bật.
    await tester.enterText(find.byType(TextField), ' QuanThu ');
    await tester.pump();
    expect(btn(tester, 'Xóa sạch dữ liệu').onPressed, isNotNull);

    await tester.tap(find.text('Xóa sạch dữ liệu'));
    await tester.pumpAndSettle();
    expect(api.calls.last, {'id': 's1', 'keep': true, 'preview': false, 'code': 'QuanThu'});
    expect(find.textContaining('Đã xóa xong dữ liệu của "Quán Thử"'), findsOneWidget);

    await tester.tap(find.text('Đóng'));
    await tester.pumpAndSettle();
    expect(results, [true]);
  });

  testWidgets('đổi «Giữ thiết lập» sau khi xem trước thì phải xem trước lại', (tester) async {
    final results = <bool?>[];
    final api = await open(tester, results);
    await tester.tap(find.text('Xem trước số dòng'));
    await tester.pump(const Duration(seconds: 3));
    await tester.pumpAndSettle();
    expect(find.byType(TextField), findsOneWidget);

    await tester.tap(find.byType(Switch));
    await tester.pumpAndSettle();
    expect(find.byType(TextField), findsNothing);
    expect(find.text('Xem trước số dòng'), findsOneWidget);
    expect(find.textContaining('dựng lại mẫu như lúc mới đăng ký'), findsOneWidget);

    await tester.tap(find.text('Xem trước số dòng'));
    await tester.pump(const Duration(seconds: 3));
    await tester.pumpAndSettle();
    expect(api.calls.last['keep'], false);

    await tester.tap(find.text('Hủy'));
    await tester.pumpAndSettle();
    expect(results, [false]);
  });
}
