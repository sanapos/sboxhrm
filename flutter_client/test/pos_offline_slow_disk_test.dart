// Ổ đĩa kẹt hoặc hỏng một lượt ghi lúc đang lưu đơn thu khi mất mạng: đơn đã thu không mất, đơn chưa thu không sót lại, số hóa đơn không nhảy cóc.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zkteco_flutter_client/services/pos_network_monitor.dart';
import 'package:zkteco_flutter_client/services/pos_offline_service.dart';

/// Đang giữ lượt ghi kho lại (null: đĩa chạy bình thường).
Completer<void>? _held;

/// Số lượt ghi kho sắp tới sẽ hỏng.
var _failures = 0;

final class _Disk extends IOOverrides {
  @override
  File createFile(String path) =>
      path.contains('sbox_offline') ? _StoreFile(super.createFile(path)) : super.createFile(path);
}

class _StoreFile implements File {
  _StoreFile(this._f);
  final File _f;

  @override
  String get path => _f.path;

  @override
  Future<bool> exists() => _f.exists();

  @override
  Future<String> readAsString({Encoding encoding = utf8}) => _f.readAsString(encoding: encoding);

  @override
  Future<File> writeAsString(String contents,
      {FileMode mode = FileMode.write, Encoding encoding = utf8, bool flush = false}) async {
    final gate = _held;
    if (gate != null) await gate.future;
    if (_failures > 0) {
      _failures--;
      throw const FileSystemException('Hết chỗ trống');
    }
    return _f.writeAsString(contents, mode: mode, encoding: encoding, flush: flush);
  }

  @override
  Future<File> rename(String newPath) => _f.rename(newPath);

  @override
  Future<File> copy(String newPath) => _f.copy(newPath);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final off = PosOfflineService.instance;
  const store = '92f7849a-b73e-4509-b7c8-000000000733';
  late Directory dir;

  OfflineSaleRecord sale(int seq) => OfflineSaleRecord(
        offlineNo: PosOfflineService.format(seq),
        seq: seq,
        createdAt: DateTime(2026, 12, 30, 9),
        draftOrderId: null,
        body: {'lines': const []},
        total: 50000,
      );
  List<int> seqs() => off.sales.map((s) => s.seq).toList();

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('sbox_slow_disk');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel('plugins.flutter.io/path_provider'), (_) async => dir.path);
    SharedPreferences.setMockInitialValues({});
    // Kho đã được máy chủ cấp dải số 1–100.
    final d = await Directory('${dir.path}/sbox_offline').create();
    await File('${d.path}/sbox-offline-${store.replaceAll('-', '').substring(0, 12)}.json').writeAsString(jsonEncode({
      'settings': {'enabled': true, 'maxHours': 8},
      'blocks': [
        {'from': 1, 'to': 100},
      ],
    }));
    IOOverrides.global = _Disk();
    PosNetworkMonitor.instance.debugMarkFail(force: true); // mất mạng: đơn nằm ở máy
    await off.init(store);
    PosNetworkMonitor.instance.debugMarkFail(force: true);
  });

  tearDown(() async {
    if (!(_held?.isCompleted ?? true)) _held!.complete();
    _held = null;
    _failures = 0;
    await off.onLogout();
    IOOverrides.global = null;
    try {
      await dir.delete(recursive: true);
    } catch (_) {}
  });

  Future<void> loginAgain() async {
    await off.onLogout();
    await off.init(store);
    PosNetworkMonitor.instance.debugMarkFail(force: true);
  }

  test('Ổ đĩa kẹt lúc lưu đơn, đăng xuất rồi vào lại ngay: đơn vừa thu còn nguyên', () async {
    expect(await off.addSale(sale(1)), isTrue);
    _held = Completer<void>();
    final paid = off.addSale(sale(2));
    await Future<void>.delayed(const Duration(milliseconds: 50)); // lượt ghi đang kẹt
    await loginAgain();
    expect(seqs(), [1, 2]);

    _held!.complete();
    _held = null;
    expect(await paid, isTrue);
    expect(await off.addSale(sale(3)), isTrue);
    await loginAgain();
    expect(seqs(), [1, 2, 3]);
  });

  test('Đã vào lại rồi lượt ghi kẹt mới hỏng: chỉ bỏ đơn chưa thu, các đơn cũ còn nguyên', () async {
    expect(await off.addSale(sale(1)), isTrue);
    _held = Completer<void>();
    final paid = off.addSale(sale(2));
    await Future<void>.delayed(const Duration(milliseconds: 50));
    await loginAgain();
    expect(seqs(), [1, 2]);

    _failures = 1;
    _held!.complete();
    _held = null;
    expect(await paid, isFalse);
    expect(seqs(), [1]);
    await loginAgain();
    expect(seqs(), [1]);
  });

  test('Lượt ghi hỏng đúng lúc đang vào lại: các đơn cũ còn nguyên', () async {
    expect(await off.addSale(sale(1)), isTrue);
    _held = Completer<void>();
    final paid = off.addSale(sale(2));
    await Future<void>.delayed(const Duration(milliseconds: 50));
    await off.onLogout();
    final login = off.init(store);
    await Future<void>.delayed(const Duration(milliseconds: 300)); // đang chờ lượt ghi cũ
    _failures = 1;
    _held!.complete();
    _held = null;
    expect(await paid, isFalse);
    await login;
    expect(seqs(), [1]);
    await loginAgain();
    expect(seqs(), [1]);
  });

  test('Kho chưa nạp xong: chưa nhận đơn, không ghi đè lên các đơn cũ', () async {
    expect(await off.addSale(sale(1)), isTrue);
    await off.onLogout();
    final login = off.init(store);
    expect(await off.takeOfflineNo(), isNull);
    expect(await off.addSale(sale(2)), isFalse);
    await login;
    expect(seqs(), [1]);
  });

  test('Không lưu được đơn: báo hỏng, đơn không nằm lại trong máy, số hóa đơn được trả', () async {
    final no = (await off.takeOfflineNo())!;
    _failures = 1;
    expect(await off.addSale(sale(no.seq)), isFalse);
    await off.releaseOfflineNo(no.seq);
    expect(seqs(), isEmpty);
    expect(off.pendingSales.value, 0);

    // Thử lại: dùng đúng số cũ, máy chỉ có một đơn.
    final again = (await off.takeOfflineNo())!;
    expect(again.seq, no.seq);
    expect(await off.addSale(sale(again.seq)), isTrue);
    await loginAgain();
    expect(seqs(), [no.seq]);
  });

  test('Đơn lưu hỏng mà lượt lưu giỏ ngay sau lại được: đơn đó không theo vào kho', () async {
    _failures = 1;
    final paid = off.addSale(sale(1));
    final cart = off.saveCart('k', {
      'body': {'lines': const []},
    });
    expect(await paid, isFalse);
    await cart;
    await loginAgain();
    expect(seqs(), isEmpty);
    expect(off.hasCart('k'), isTrue);
  });

  test('Không ghi được lúc lấy số: lần sau vẫn dùng đúng số đó', () async {
    final first = (await off.takeOfflineNo())!.seq;
    _failures = 2;
    expect(await off.takeOfflineNo(), isNull);
    expect(await off.takeOfflineNo(), isNull);
    expect((await off.takeOfflineNo())!.seq, first + 1);
  });
}
