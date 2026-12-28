import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zkteco_flutter_client/services/api_service.dart';
import 'package:zkteco_flutter_client/services/pos_offline_service.dart';

/// Đơn bán lúc mất mạng gửi lên khi máy đã sang chi nhánh khác / người khác đăng nhập.
const _a = 'aaaaaaaa-0000-0000-0000-000000000001';
const _b = 'bbbbbbbb-0000-0000-0000-000000000002';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final off = PosOfflineService.instance;
  late Directory dir;
  var shop = 0;

  /// Đơn / phiếu hủy máy chủ nhận được: (đường dẫn, chi nhánh ở header, thân).
  final got = <(String, String?, Map<String, dynamic>)>[];

  /// Chi nhánh tài khoản đang đăng nhập có quyền (null = mọi chi nhánh).
  Set<String>? allowed;
  const why = 'Đơn bán ở chi nhánh A — tài khoản này không có quyền ở đó.';

  Future<T> withServer<T>(Future<T> Function() run) => http.runWithClient(
      run,
      () => MockClient((rq) async {
            http.Response json(int code, Object body) => http.Response(jsonEncode(body), code,
                headers: {'content-type': 'application/json; charset=utf-8'});
            if (!rq.url.path.endsWith('/pos/sales') && !rq.url.path.endsWith('/kitchen-voids')) {
              return json(200, {'isSuccess': true, 'data': {}});
            }
            final body = Map<String, dynamic>.from(jsonDecode(rq.body) as Map);
            final branch = rq.headers['X-Branch-Id'];
            got.add((rq.url.path, branch, body));
            if (allowed != null && !allowed!.contains(branch)) {
              return json(403, {'isSuccess': false, 'errors': [why], 'message': why});
            }
            return json(200, {'isSuccess': true, 'data': {'orderNo': 'HD-${body['offlineNo']}'}});
          }));

  Future<void> sell(int seq, String branch) => off.addSale(OfflineSaleRecord(
        offlineNo: 'OFF-00000$seq',
        seq: seq,
        createdAt: DateTime.now(),
        draftOrderId: null,
        body: {'lines': const [], 'complete': true, 'offlineBranchId': branch},
        total: 100000,
      ));

  /// Gửi hết hàng chờ (lượt chạy nền lúc mở kho có thể đang dở).
  Future<void> sync() => withServer(() async {
        for (var i = 0; i < 3; i++) {
          await off.syncAll();
          await Future<void>.delayed(const Duration(milliseconds: 20));
        }
      });

  OfflineSaleRecord sale(int seq) => off.sales.firstWhere((r) => r.seq == seq);

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('pos_offline_branch');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel('plugins.flutter.io/path_provider'), (_) async => dir.path);
    SharedPreferences.setMockInitialValues({});
    got.clear();
    allowed = null;
    await withServer(() => off.init('0c907904-b73e-4509-b7c8-00000000000${++shop}'));
    await sync();
    got.clear();
  });

  tearDown(() async {
    await off.onLogout();
    ApiService.currentBranchId = null;
    await Future<void>.delayed(const Duration(milliseconds: 50));
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  });

  test('Bán ở A, máy đã sang B rồi mới có mạng → đơn vẫn gửi theo chi nhánh A', () async {
    ApiService.currentBranchId = _b;
    await sell(1, _a);
    await sell(2, _b);
    await sync();
    expect([for (final g in got) (g.$3['offlineNo'], g.$2)], [('OFF-000001', _a), ('OFF-000002', _b)]);
    expect(off.pendingSales.value, 0);
  });

  test('Tài khoản chỉ có quyền ở B: đơn của A giữ lại kèm lý do, đơn của B xếp sau vẫn gửi', () async {
    ApiService.currentBranchId = _b;
    allowed = {_b};
    await sell(1, _a);
    await sell(2, _a);
    await sell(3, _b);
    await withServer(off.syncAll);
    expect([for (final g in got) g.$3['offlineNo']], ['OFF-000001', 'OFF-000003'],
        reason: 'cùng chi nhánh bị từ chối thì không gửi thử từng đơn');
    expect([for (final n in [1, 2, 3]) (sale(n).status, sale(n).error)],
        [('pending', why), ('pending', why), ('synced', null)]);
    expect(off.heldSales.value, 2);
    expect(off.errorSales.value, 0);
    // Tiền của hai đơn đó nằm ở két A: người ở B vẫn đóng ca của mình được, người ở A thì chưa.
    expect(off.pendingSalesForShift, 0);
    ApiService.currentBranchId = _a;
    expect(off.pendingSalesForShift, 2);

    // Chủ đăng nhập → gửi nốt, đúng chi nhánh A, hết báo lý do.
    allowed = null;
    got.clear();
    await sync();
    expect([for (final g in got) (g.$3['offlineNo'], g.$2)], [('OFF-000001', _a), ('OFF-000002', _a)]);
    expect((off.pendingSales.value, off.heldSales.value, sale(1).error), (0, 0, null));
  });

  test('Đơn chưa kịp gửi của chính chi nhánh này vẫn chặn đóng ca', () async {
    ApiService.currentBranchId = _b;
    await sell(1, _b);
    expect(off.pendingSalesForShift, 1);
  });

  test('Hủy món đã báo bếp ở A, máy sang B mới có mạng → phiếu hủy gửi theo chi nhánh A', () async {
    ApiService.currentBranchId = _a;
    await withServer(() => off.queueKitchenVoid({
          'lines': [
            {'productName': 'Phở bò', 'qty': 1}
          ]
        }));
    ApiService.currentBranchId = _b;
    await sync();
    expect([for (final g in got) (g.$1.split('/').last, g.$2)].toSet(), {('kitchen-voids', _a)});
    expect(off.pendingKitchenVoids.value, 0);
  });
}
