import 'package:flutter_test/flutter_test.dart';
import 'package:zkteco_flutter_client/utils/pos_gateway_auto_checkout.dart';

void main() {
  GatewayPaymentEvent ev(Map<String, dynamic> m) => GatewayPaymentEvent.fromMap(m);

  group('shouldAutoCheckoutOnGatewayEvent', () {
    test('máy chủ cũ (thiếu needsCashier/source) → giữ hành vi cũ', () {
      final e = ev({'externalOrderId': 'TMP01', 'amount': 45000});
      expect(shouldAutoCheckoutOnGatewayEvent(eligible: true, event: e, createdIntentHere: false), isTrue);
      expect(shouldAutoCheckoutOnGatewayEvent(eligible: false, event: e, createdIntentHere: true), isFalse);
    });

    test('needsCashier = true → không tự chốt, kể cả máy tạo lệnh', () {
      final e = ev({'externalOrderId': 'TMP01', 'needsCashier': true, 'source': 'a@b.vn'});
      expect(shouldAutoCheckoutOnGatewayEvent(eligible: true, event: e, createdIntentHere: true), isFalse);
      final guest = ev({'externalOrderId': 'X', 'needsCashier': true, 'source': 'qr-guest'});
      expect(shouldAutoCheckoutOnGatewayEvent(eligible: true, event: guest, createdIntentHere: false), isFalse);
    });

    test('lệnh của máy khác → máy đang mở cùng đơn không tự chốt', () {
      final e = ev({'externalOrderId': 'TMP01', 'needsCashier': false, 'source': 'thu.ngan@x.vn'});
      expect(shouldAutoCheckoutOnGatewayEvent(eligible: true, event: e, createdIntentHere: false), isFalse);
      expect(shouldAutoCheckoutOnGatewayEvent(eligible: true, event: e, createdIntentHere: true), isTrue);
    });

    test('khách tự trả QR tại bàn → máy đang mở đơn tự chốt để có bill', () {
      final e = ev({'externalOrderId': 'HD01', 'needsCashier': false, 'source': 'QR-Guest'});
      expect(shouldAutoCheckoutOnGatewayEvent(eligible: true, event: e, createdIntentHere: false), isTrue);
    });

    test('lệnh mồ côi do webhook tạo → không tự chốt', () {
      final e = ev({'externalOrderId': 'MOMO-1', 'needsCashier': false, 'source': 'webhook'});
      expect(shouldAutoCheckoutOnGatewayEvent(eligible: true, event: e, createdIntentHere: false), isFalse);
    });

    test('needsCashier dạng chuỗi / PascalCase', () {
      expect(ev({'NeedsCashier': 'true'}).needsCashier, isTrue);
      expect(ev({'needsCashier': 'false'}).needsCashier, isFalse);
      expect(ev({}).needsCashier, isNull);
      expect(ev({}).source, isNull);
    });
  });

  group('gatewayEventUnderpaid', () {
    test('dùng receivedAmount (cộng dồn) thay cho amount', () {
      // Lần bù 40.000 cho đơn 100.000: amount = 40.000 nhưng tổng đã nhận đủ.
      final e = ev({'amount': 40000, 'receivedAmount': 100000});
      expect(gatewayEventUnderpaid(e, 100000), isFalse);
      final short = ev({'amount': 60000, 'receivedAmount': 60000});
      expect(gatewayEventUnderpaid(short, 100000), isTrue);
    });

    test('máy chủ cũ chỉ có amount', () {
      expect(gatewayEventUnderpaid(ev({'amount': 40000}), 100000), isTrue);
      expect(gatewayEventUnderpaid(ev({'amount': '100000'}), 100000), isFalse);
    });

    test('câu «Chuyển khoản thiếu» luôn là thiếu', () {
      expect(gatewayEventUnderpaid(ev({'message': 'Chuyển khoản thiếu. Nhận 1 đồng'}), 0), isTrue);
    });
  });

  group('gatewayIntentNeedsCashier', () {
    test('ưu tiên trường needsCashier của DTO', () {
      expect(gatewayIntentNeedsCashier({'needsCashier': true}), isTrue);
      expect(gatewayIntentNeedsCashier({'needsCashier': false, 'transferContent': 'X #PAY_DUP'}), isFalse);
    });

    test('máy chủ chưa có trường → xét cờ trong nội dung', () {
      expect(gatewayIntentNeedsCashier({'transferContent': 'TMP01 #PAY_DUP'}), isTrue);
      expect(gatewayIntentNeedsCashier({'transferContent': 'TMP01 #PAY_NOCREDIT'}), isTrue);
      expect(gatewayIntentNeedsCashier({'transferContent': 'TMP01 #PAY_UNVERIFIED'}), isTrue);
      expect(gatewayIntentNeedsCashier({'transferContent': 'TMP01 #PAY_TOPUP'}), isFalse);
      expect(gatewayIntentNeedsCashier({'transferContent': 'TMP01 #AUTO_OK'}), isFalse);
    });
  });

  test('stripGatewayContentFlags bỏ mọi cờ máy chủ', () {
    expect(stripGatewayContentFlags('TMP01 #AUTO_OK #PAY_DUP'), 'TMP01');
    expect(stripGatewayContentFlags('#PAY_TOPUP HD05 chuyen tien #PAY_NOCREDIT'), 'HD05 chuyen tien');
    expect(stripGatewayContentFlags('POS1 #pay_unverified'), 'POS1');
  });
}
