import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zkteco_flutter_client/services/pos_print_agent_service.dart';
import 'package:zkteco_flutter_client/services/windows_agent_import.dart';

/// Phần tắt chương trình Agent cũ được thay bằng hàm giả — bài này không đụng tiến trình / registry của máy.
void main() {
  const store = '838c2517-cbc7-405d-883b-00ee5ce93f9d';
  const old = OldPrintAgent(
      folder: 'SboxPrintAgent-POS', deviceId: 'win-cu', printerIds: ['P1', 'p2'], settledJobs: ['j1|k1']);

  setUp(() {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({
      'pos_print_agent_migration': 'reset_v1',
      'pos_print_agent_printer_ids': ['p1', 'p3'],
    });
  });

  Future<bool?> enabled() async => (await SharedPreferences.getInstance()).getBool('pos_print_agent_enabled');

  test('Máy chủ không nhận: không tắt Agent cũ, app chưa nhận lệnh in', () async {
    var closed = false;
    final error = await http.runWithClient(
        () => WindowsAgentImport.run(old, store, close: (_) async => closed = true),
        () => MockClient((_) async => http.Response('{"isSuccess":false,"message":"loi"}', 400)));
    expect(error, isNotNull);
    expect(closed, isFalse);
    expect(await enabled(), isNot(isTrue));
  });

  test('Không tắt được Agent cũ: app chưa nhận lệnh in (tránh hai bên cùng phục vụ)', () async {
    final error = await http.runWithClient(() => WindowsAgentImport.run(old, store, close: (_) async => false),
        () => MockClient((_) async => http.Response('{"isSuccess":true,"data":{}}', 200)));
    expect(error, isNotNull);
    expect(await enabled(), isNot(isTrue));
  });

  test('Gộp xong: giữ máy in của cả hai bên và danh sách lệnh đã in', () async {
    final steps = <String>[];
    final error = await http.runWithClient(
        () => WindowsAgentImport.run(old, store, close: (f) async {
              steps.add('close $f');
              return true;
            }),
        () => MockClient((r) async {
              steps.add('${r.url.path} ${r.body}');
              return http.Response('{"isSuccess":true,"data":{}}', 200);
            }));
    expect(error, isNull);
    expect(steps.first, allOf(contains('agents/offline'), contains('win-cu'), contains('"forceStop":true')));
    expect(steps[1], 'close SboxPrintAgent-POS');
    final prefs = await SharedPreferences.getInstance();
    expect(await enabled(), isTrue);
    expect(prefs.getStringList('pos_print_agent_printer_ids'), ['p1', 'p3', 'p2']);
    expect(prefs.getStringList('pos_print_agent_settled_job_ids'), ['j1|k1']);
    await http.runWithClient(() => PosPrintAgentService.instance.stop(markOffline: false),
        () => MockClient((_) async => http.Response('{}', 200)));
  });
}
