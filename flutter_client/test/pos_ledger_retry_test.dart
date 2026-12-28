import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:zkteco_flutter_client/utils/pos_ledger_retry.dart';

/// Mất mạng lúc chờ trả lời rồi bấm lưu lại: phải gửi đúng mã cũ để máy chủ không ghi phiếu lần hai.
void main() {
  final url = Uri.parse('https://x.test/api/pos/purchase/receipts');
  late List<String?> ids;
  setUp(() {
    ids = [];
    PosLedgerRetry.resetForTest();
  });

  Future<int?> send(FutureOr<http.Response> Function() answer,
      {String body = '{"qty":5}', String? branch, Duration timeout = const Duration(seconds: 5)}) {
    return http.runWithClient(() async {
      try {
        final r = await PosLedgerRetry.send('POST', url,
            headers: {if (branch != null) 'X-Branch-Id': branch}, body: body, timeout: timeout);
        return r.statusCode;
      } catch (_) {
        return null;
      }
    }, () => MockClient((req) async {
      ids.add(req.headers[PosLedgerRetry.header]);
      return await answer();
    }));
  }

  http.Response ok() => http.Response('{"isSuccess":true}', 200);

  test('mất kết nối rồi gửi lại cùng nội dung thì dùng lại mã cũ', () async {
    expect(await send(() => throw http.ClientException('rớt mạng')), isNull);
    expect(await send(ok), 200);
    expect(ids[0], isNotNull);
    expect(ids[1], ids[0]);
    // Đã có câu trả lời: phiếu giống hệt lập tiếp theo là phiếu mới.
    await send(ok);
    expect(ids[2], isNot(ids[0]));
  });

  test('nội dung có giờ bấm: bấm lại vẫn là một thao tác, đổi ngày hoặc đổi tiền là thao tác mới', () async {
    String pay(DateTime at, {int amount = 100000}) => '{"amount":$amount,"paidAt":"${at.toIso8601String()}"}';
    await send(() => throw http.ClientException('rớt mạng'), body: pay(DateTime.now().toUtc()));
    await Future<void>.delayed(const Duration(milliseconds: 1100));
    await send(() => throw http.ClientException('rớt mạng'), body: pay(DateTime.now().toUtc()));
    await Future<void>.delayed(const Duration(milliseconds: 1100));
    await send(ok, body: pay(DateTime.now().toUtc()));
    expect(ids.toSet().length, 1, reason: 'trả nợ NCC lúc rớt mạng rồi bấm lại: chỉ một lần trả');

    await send(() => throw http.ClientException('rớt mạng'), body: pay(DateTime(2026, 12, 20, 9)));
    await send(ok, body: pay(DateTime(2026, 12, 21, 9)));
    expect(ids[4], isNot(ids[3]), reason: 'đổi ngày phiếu là phiếu khác');

    await send(() => throw http.ClientException('rớt mạng'), body: pay(DateTime.now()));
    await send(ok, body: pay(DateTime.now(), amount: 50000));
    expect(ids[6], isNot(ids[5]), reason: 'đổi số tiền là lần trả khác');
  });

  test('quá giờ chờ và lỗi 504 của cổng cũng giữ mã cũ', () async {
    await send(() => Completer<http.Response>().future, timeout: const Duration(milliseconds: 30));
    await send(() => http.Response('<html>504</html>', 504));
    await send(ok);
    expect(ids.toSet().length, 1);
  });

  test('sửa nội dung, đổi chi nhánh hoặc máy chủ đã báo lỗi thì là mã mới', () async {
    await send(() => throw http.ClientException('rớt mạng'), branch: 'A');
    await send(ok, body: '{"qty":6}', branch: 'A');
    await send(ok, branch: 'B');
    expect(ids.toSet().length, 3);
    await send(() => http.Response('{"isSuccess":false}', 400), body: 'z');
    await send(ok, body: 'z');
    expect(ids[4], isNot(ids[3]));
  });

  test('hai lần gửi cùng lúc giống nhau là hai thao tác riêng', () async {
    await Future.wait([send(ok), send(ok)]);
    expect(ids.toSet().length, 2);
  });
}
