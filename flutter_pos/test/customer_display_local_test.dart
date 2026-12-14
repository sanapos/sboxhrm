import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sbox_pos/models/customer_display_models.dart';
import 'package:sbox_pos/services/customer_display_sync.dart';
import 'package:shared_preferences/shared_preferences.dart';

String _extra(Map<String, Object?> cd) {
  final parts = cd.entries.map((e) {
    final v = e.value;
    return '"${e.key}":${v is String ? '"$v"' : v}';
  }).join(',');
  return '{"customerDisplay":{$parts}}';
}

/// Quyết định bật màn khách gắn trên máy (T1 7″) nay nằm ở [CustomerDisplaySync.localDisplayWanted]
/// (theo thiết lập cửa hàng + lựa chọn riêng của máy) — trước đây là CustomerDisplayConfig.localDisplayOn.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final native = <Map<Object?, Object?>>[];
  final sync = CustomerDisplaySync.instance;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    native.clear();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel('com.sboxhrm/customer_display'), (call) async {
      if (call.method == 'setLocal') native.add(call.arguments as Map<Object?, Object?>);
      return null;
    });
    await sync.setLocalTarget(CustomerDisplayLocalTarget.store);
  });

  group('màn khách tại máy (T1 7″)', () {
    test('cửa hàng chưa lưu thiết lập: vẫn hiện như trước', () {
      sync.applyConfig(CustomerDisplayConfig.fromExtraJson(null));
      expect(sync.localDisplayWanted, true);
      sync.applyConfig(CustomerDisplayConfig.fromExtraJson('{"other":1}'));
      expect(sync.localDisplayWanted, true);
    });

    test('đã tắt «Bật màn hình phụ» → không hiện bill, báo native tắt', () {
      final c = CustomerDisplayConfig.fromExtraJson(_extra({'enabled': false, 'target': 't1Native'}));
      expect(c.configured, true);
      sync.applyConfig(c);
      expect(sync.localDisplayWanted, false);
      expect(native.last['on'], false);
    });

    test('chọn Window / trình duyệt → không hiện, kể cả đang bật', () {
      sync.applyConfig(CustomerDisplayConfig.fromExtraJson(_extra({'enabled': true, 'target': 'window'})));
      expect(sync.localDisplayWanted, false);
    });

    test('bật + T1 native → hiện, báo native bật', () {
      sync.applyConfig(CustomerDisplayConfig.fromExtraJson(_extra({'enabled': true, 'target': 't1Native'})));
      expect(sync.localDisplayWanted, true);
      expect(native.last['on'], true);
    });

    test('máy tự tắt màn khách thì không hiện dù cửa hàng bật', () async {
      sync.applyConfig(CustomerDisplayConfig.fromExtraJson(_extra({'enabled': true, 'target': 't1Native'})));
      await sync.setLocalTarget(CustomerDisplayLocalTarget.off);
      expect(sync.localDisplayWanted, false);
    });

    test('lưu rồi đọc lại giữ đúng trạng thái; copyWith không mất cờ đã cấu hình', () {
      final saved = const CustomerDisplayConfig(enabled: false).mergeIntoExtraJson(null);
      final c = CustomerDisplayConfig.fromExtraJson(saved);
      sync.applyConfig(c);
      expect(sync.localDisplayWanted, false);
      sync.applyConfig(c.copyWith(viewerCode: 'ABCDEFGH'));
      expect(sync.localDisplayWanted, false);
      sync.applyConfig(c.copyWith(enabled: true));
      expect(sync.localDisplayWanted, true);
    });
  });
}
