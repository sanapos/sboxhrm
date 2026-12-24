import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zkteco_flutter_client/models/customer_display_models.dart';
import 'package:zkteco_flutter_client/services/customer_display_sync.dart';

CustomerDisplayConfig _cfg(bool on, {List<String> images = const [], bool products = true, String logo = ''}) =>
    CustomerDisplayConfig.fromExtraJson(null).copyWith(
      enabled: on,
      target: CustomerDisplayTarget.androidFlutter,
      promoImageUrls: images,
      useProductImages: products,
      logoUrl: logo,
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final calls = <String>[];
  final sync = CustomerDisplaySync.instance;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel('com.sboxhrm/customer_display'), (call) async {
      if (call.method == 'show' || call.method == 'hide') calls.add(call.method);
      return true;
    });
    await sync.setLocalTarget(CustomerDisplayLocalTarget.store);
    sync.applyConfig(_cfg(true));
    await pumpEventQueue();
    calls.clear();
  });

  test('tắt «Màn hình phụ» → đóng màn khách ngay, bật lại → mở lại', () async {
    sync.applyConfig(_cfg(false), openNow: true);
    await pumpEventQueue();
    expect(calls, ['hide']);
    sync.applyConfig(_cfg(true), openNow: true);
    await pumpEventQueue();
    expect(calls, ['hide', 'show']);
  });

  test('đổi thiết lập khác khi đang bật → không đóng mở lại', () async {
    sync.applyConfig(_cfg(true, images: ['a.jpg']), openNow: true);
    await pumpEventQueue();
    expect(calls, isEmpty);
  });

  test('chọn «Không dùng màn khách» trên máy này → đóng; chọn lại → mở', () async {
    await sync.setLocalTarget(CustomerDisplayLocalTarget.off);
    await pumpEventQueue();
    expect(calls, ['hide']);
    await sync.setLocalTarget(CustomerDisplayLocalTarget.store);
    await pumpEventQueue();
    expect(calls, ['hide', 'show']);
  });

  test('tải ảnh / xóa logo lên màn khách ngay, giữ hóa đơn đang hiện', () async {
    const product = CustomerDisplayPromoItem(title: 'Cà phê', imageUrl: 'cf.jpg', price: 20000);
    await sync.publish(CustomerDisplayState(
      mode: CustomerDisplayMode.active,
      phaseRaw: 'order',
      tableLabel: 'Bàn 2',
      total: 50000,
      logoUrl: 'cu.png',
      promoItems: const [product],
    ));
    sync.applyConfig(_cfg(true, images: ['a.jpg']));
    await sync.refreshMedia((u) => 'https://x/$u');
    expect(sync.state.promoItems.map((e) => e.imageUrl), ['https://x/a.jpg', 'cf.jpg']);
    expect(sync.state.total, 50000);
    expect(sync.state.tableLabel, 'Bàn 2');
    expect(sync.state.logoUrl, isEmpty);

    sync.applyConfig(_cfg(true, images: ['a.jpg'], products: false));
    await sync.refreshMedia((u) => 'https://x/$u');
    expect(sync.state.promoItems.map((e) => e.imageUrl), ['https://x/a.jpg']);
  });
}
