import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zkteco_flutter_client/services/api_service.dart';
import 'package:zkteco_flutter_client/services/pos_local_agent_bridge.dart';

/// In từ trình duyệt qua trình máy in cùng máy: in xong phải báo lại, không in được phải nhường ngay cho máy chủ.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const printer = '87b6e239-5315-44a9-bd92-94ad4e26c025';
  const job = '11111111-2222-3333-4444-555555555555';
  final bridge = PosLocalAgentBridge.instance;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    PosLocalAgentBridge.debugSupported = true;
    bridge.reset();
  });
  tearDown(() => PosLocalAgentBridge.debugSupported = null);

  http.Response json(Object body) =>
      http.Response.bytes(utf8.encode(jsonEncode(body)), 200, headers: {'content-type': 'application/json'});

  /// Máy chủ + trình máy in giả; trả số lần trình in nhận lệnh in.
  Future<int> withAgent(
    Future<void> Function() body, {
    bool reachable = true,
    List<String> printerIds = const [printer],
    Map<String, dynamic> printed = const {'ok': true, 'printerName': 'Máy quầy'},
  }) async {
    var prints = 0;
    final client = MockClient((q) async {
      if (q.url.host == '127.0.0.1') {
        if (!reachable) throw http.ClientException('ERR_ACCESS_DENIED');
        expect(q.headers['X-Sbox-Key'], 'khoa');
        if (q.url.path == '/v1/status') return json({'ok': true, 'running': true, 'printerIds': printerIds});
        prints++;
        await Future<void>.delayed(const Duration(milliseconds: 20));
        return json(printed);
      }
      if (q.url.path.endsWith('/agents')) {
        return json({
          'isSuccess': true,
          'data': {
            'agents': [
              {'localPort': 17370, 'localKey': 'khoa', 'agentId': job},
            ],
          },
        });
      }
      return json({
        'isSuccess': true,
        'data': {'jobId': job},
      });
    });
    await http.runWithClient(body, () => client);
    return prints;
  }

  Future<Map<String, dynamic>?> printSlip({String payload = 'AAAA'}) => bridge
      .tryPrint(
        api: ApiService(),
        printerId: printer,
        documentType: 'SaleInvoice',
        payloadFormat: 'escpos-base64',
        payload: payload,
        copies: 1,
        clientRequestId: 'r1',
      )
      // Trước đây treo mãi ở đây: hết giờ là hỏng bài.
      .timeout(const Duration(seconds: 5));

  test('in thẳng xong thì trả lệnh đã in', () async {
    final prints = await withAgent(() async {
      final res = await printSlip();
      expect(res?['isSuccess'], isTrue);
      expect((res?['data'] as Map)['status'], 'Completed');
      expect(bridge.isLocalDone(job), isTrue);
    });
    expect(prints, 1);
  });

  test('không tới được trình in, hoặc trình in không giữ máy in này: nhường cho máy chủ ngay', () async {
    await withAgent(() async => expect(await printSlip(), isNull), reachable: false);
    bridge.reset();
    await withAgent(() async => expect(await printSlip(), isNull), printerIds: const []);
  });

  test('trình in báo chưa in được gì: gửi qua máy chủ; có thể đã in: báo lỗi, không gửi lại', () async {
    await withAgent(() async => expect(await printSlip(), isNull), printed: const {'ok': false, 'fallback': true});
    bridge.reset();
    await withAgent(() async {
      final res = await printSlip();
      expect(res?['isSuccess'], isFalse);
      expect(res?['message'], 'Hết giấy');
    }, printed: const {'ok': false, 'error': 'Hết giấy'});
  });

  test('bấm In hai lần liền tay chỉ ra một phiếu; in xong rồi bấm nữa thì in tiếp', () async {
    final prints = await withAgent(() async {
      final both = await Future.wait([printSlip(), printSlip()]);
      expect(both.map((r) => r?['isSuccess']), [true, true]);
      expect((await printSlip())?['isSuccess'], isTrue);
      expect((await printSlip(payload: 'BBBB'))?['isSuccess'], isTrue);
    });
    expect(prints, 3);
  });
}
