import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zkteco_flutter_client/services/api_service.dart';
import 'package:zkteco_flutter_client/utils/report_screen_helpers.dart';

/// Danh sách nhân viên của báo cáo công: đúng phạm vi quản lý, giữ người nghỉ việc giữa kỳ.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('Người nghỉ việc trong kỳ vẫn nằm trong báo cáo công', () async {
    SharedPreferences.setMockInitialValues({});
    final urls = <Uri>[];
    final client = MockClient((req) async {
      urls.add(req.url);
      return http.Response(
        jsonEncode({
          'isSuccess': true,
          'data': {
            'items': [
              {'employeeCode': 'DANG', 'workStatus': 'Active'},
              {'employeeCode': 'NGHI24', 'workStatus': 'Resigned', 'resignationDate': '2026-12-24T00:00:00'},
              {'employeeCode': 'NGHICU', 'workStatus': 'Resigned', 'resignationDate': '2026-11-30T00:00:00'},
              {'employeeCode': 'THIEUNGAY', 'workStatus': 'Resigned'},
            ],
          },
        }),
        200,
        headers: {'content-type': 'application/json; charset=utf-8'},
      );
    });
    await http.runWithClient(() async {
      final f = ReportBranchFilter();
      List<String> codes() => [for (final e in f.employees) '${e['employeeCode']}'];
      await f.ensureEmployees(ApiService());
      expect(codes(), ['DANG']);
      await f.ensureEmployees(ApiService(), periodFrom: DateTime(2026, 12, 1));
      expect(codes(), ['DANG', 'NGHI24']);
      await f.ensureEmployees(ApiService(), periodFrom: DateTime(2026, 11, 1));
      expect(codes(), ['DANG', 'NGHI24', 'NGHICU']);
      // Đổi kỳ không tải lại; chỉ lấy người mà quản lý được xem công.
      final calls = urls.where((u) => u.path.endsWith('/api/employees')).toList();
      expect(calls.length, 1);
      expect(calls.single.queryParameters['attendanceScope'], 'true');
      expect(calls.single.queryParameters.containsKey('excludeResigned'), isFalse);
    }, () => client);
  });
}
