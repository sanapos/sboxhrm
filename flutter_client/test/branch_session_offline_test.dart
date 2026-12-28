import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zkteco_flutter_client/services/api_service.dart';
import 'package:zkteco_flutter_client/services/branch_session.dart';

/// Mở app lúc mất mạng: chi nhánh lấy theo lần trước, tự hỏi lại tới khi được. Trước đây cả phiên không còn nút chọn chi
/// nhánh và việc ghi không kèm chi nhánh nên rơi vào trụ sở.
String _token(String user, String store) {
  String part(Object o) => base64Url.encode(utf8.encode(jsonEncode(o))).replaceAll('=', '');
  return '${part({'alg': 'none'})}.${part({
        'http://schemas.xmlsoap.org/ws/2005/05/identity/claims/nameidentifier': user,
        'storeId': store,
      })}.x';
}

String _context({List<String> ids = const ['hq', 'b2']}) => jsonEncode({
      'isSuccess': true,
      'data': {
        'usesBranches': true,
        'canSeeAllBranches': false,
        'headquarterBranchId': 'hq',
        'currentBranchId': 'b2',
        'branches': [
          for (final id in ids) {'id': id, 'code': id, 'name': 'Chi nhánh $id', 'isHeadquarter': id == 'hq', 'isActive': true},
        ],
      },
    });

void main() {
  final session = BranchSession.instance;
  late int calls;
  late Future<http.Response> Function() answer;

  Future<http.Response> ok([String? body]) async =>
      http.Response.bytes(utf8.encode(body ?? _context()), 200, headers: {'content-type': 'application/json; charset=utf-8'});
  Future<http.Response> down() async => throw http.ClientException('Failed host lookup');

  Future<void> run(Future<void> Function() body) => http.runWithClient(
      body,
      () => MockClient((_) {
            calls++;
            return answer();
          }));

  Future<void> until(bool Function() done) async {
    for (var i = 0; i < 100 && !done(); i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
  }

  /// Tắt app: bộ nhớ mất, dữ liệu lưu trên máy còn.
  Future<void> restart() async {
    final prefs = await SharedPreferences.getInstance();
    final kept = {for (final k in prefs.getKeys()) k: prefs.get(k)!};
    session.clear();
    await Future<void>.delayed(Duration.zero);
    SharedPreferences.setMockInitialValues(kept);
  }

  setUp(() {
    calls = 0;
    BranchSession.retryBase = const Duration(milliseconds: 20);
    SharedPreferences.setMockInitialValues({'access_token': _token('u1', 's1')});
  });
  tearDown(session.clear);

  test('mất mạng lúc mở app: tự hỏi lại, có mạng thì hiện nút chọn chi nhánh', () => run(() async {
        answer = down;
        await session.load();
        expect(session.loaded, isTrue);
        expect(session.offline, isTrue);
        expect(session.showSwitcher, isFalse);

        answer = ok;
        await until(() => session.showSwitcher);
        expect(session.showSwitcher, isTrue);
        expect(session.offline, isFalse);
        expect(ApiService.currentBranchId, 'b2');
        final settled = calls;
        await Future<void>.delayed(const Duration(milliseconds: 120));
        expect(calls, settled, reason: 'đã tải được thì thôi hỏi');
      }));

  test('mở app lúc mất mạng: vẫn ghi vào chi nhánh của lần trước', () => run(() async {
        answer = ok;
        await session.load();
        await session.select('hq');
        await restart();
        expect(ApiService.currentBranchId, isNull);

        answer = down;
        await session.load();
        expect(session.showSwitcher, isTrue);
        expect(ApiService.currentBranchId, 'hq');
        expect(session.offline, isTrue);
      }));

  test('tài khoản khác trên cùng máy không dùng chi nhánh của người trước', () => run(() async {
        answer = ok;
        await session.load();
        await restart();
        await (await SharedPreferences.getInstance()).setString('access_token', _token('u2', 's1'));

        answer = down;
        await session.load();
        expect(session.usesBranches, isFalse);
        expect(ApiService.currentBranchId, isNull);
      }));

  test('đăng xuất: thôi hỏi, trả lời về muộn bị bỏ', () => run(() async {
        answer = down;
        await session.load();
        session.clear();
        final before = calls;
        await Future<void>.delayed(const Duration(milliseconds: 120));
        expect(calls, before);

        answer = () async {
          await Future<void>.delayed(const Duration(milliseconds: 40));
          return ok();
        };
        final late = session.load();
        session.clear();
        await late;
        expect(session.usesBranches, isFalse);
        expect(ApiService.currentBranchId, isNull);
      }));

  test('đang có chi nhánh mà lần tải sau hỏng: giữ nguyên, có mạng lại hỏi ngay', () => run(() async {
        answer = ok;
        await session.load();
        BranchSession.retryBase = const Duration(minutes: 1);
        answer = () async => http.Response('', 503);
        await session.load();
        expect(session.showSwitcher, isTrue);
        expect(session.offline, isTrue);

        answer = () => ok(_context(ids: ['hq', 'b2', 'b3']));
        session.retryNow();
        await until(() => session.branches.length == 3);
        expect(session.branches.length, 3);
        final settled = calls;
        session.retryNow();
        expect(calls, settled, reason: 'đang bình thường thì không hỏi thêm');
      }));

  test('bị từ chối (403) thì không hỏi lại mãi', () => run(() async {
        answer = () async => http.Response('{}', 403);
        await session.load();
        await Future<void>.delayed(const Duration(milliseconds: 120));
        expect(calls, 1);
        expect(session.offline, isFalse);
      }));
}
