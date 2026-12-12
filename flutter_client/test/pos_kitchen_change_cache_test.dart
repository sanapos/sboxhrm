import 'package:flutter_test/flutter_test.dart';
import 'package:zkteco_flutter_client/models/pos_sale_order.dart';
import 'package:zkteco_flutter_client/utils/pos_topping_format.dart';

// posKitchenChangeLines nhớ kết quả giải mã mốc «đã báo bếp» theo chuỗi (lưới giỏ gọi mỗi lần vẽ).
// Kiểm bộ nhớ đệm không làm sai kết quả: gọi lặp, cùng mốc nhưng topping hiện tại khác, mốc hỏng.
const _tc = PosSaleLineTopping(id: 'A1', name: 'Trân châu', price: 5000);
const _thach = PosSaleLineTopping(id: 'b2', name: 'Thạch', price: 3000);

String _sent(List<PosSaleLineTopping> toppings, [String? note]) => posKitchenContentEncode(
      toppings.isEmpty
          ? null
          : '[${toppings.map((t) => '{"id":"${t.id}","name":"${t.name}","price":${t.price},"qty":${t.qty}}').join(',')}]',
      note,
    );

void main() {
  test('Gọi lặp cùng mốc: kết quả giữ nguyên', () {
    final sent = _sent([_tc], 'ít đá');
    for (var i = 0; i < 5; i++) {
      expect(
        posKitchenChangeLines(sentContent: sent, toppings: const [_tc, _thach], lineNote: 'ít đá'),
        ['+ Thạch'],
      );
    }
  });

  test('Cùng mốc, topping hiện tại khác nhau: mỗi lần tính theo giỏ đang có', () {
    final sent = _sent([_tc, _thach]);
    expect(posKitchenChangeLines(sentContent: sent, toppings: const [_tc, _thach]), isEmpty);
    expect(posKitchenChangeLines(sentContent: sent, toppings: const [_thach]), ['- Bỏ Trân châu']);
    expect(posKitchenChangeLines(sentContent: sent, toppings: const [_tc, _thach]), isEmpty);
  });

  test('Mốc hỏng gọi lặp vẫn không coi là đổi', () {
    expect(posKitchenChangeLines(sentContent: 'không phải json', toppings: const [_tc]), isEmpty);
    expect(posKitchenChangeLines(sentContent: 'không phải json', toppings: const [_tc]), isEmpty);
  });

  test('Nhiều mốc khác nhau (quá giới hạn bộ nhớ đệm) vẫn đúng', () {
    for (var i = 0; i < 600; i++) {
      final sent = _sent(const [], 'ghi chú $i');
      expect(posKitchenChangeLines(sentContent: sent, toppings: const [], lineNote: 'ghi chú $i'), isEmpty);
    }
    expect(posKitchenChangeLines(sentContent: _sent([_tc]), toppings: const [_tc, _thach]), ['+ Thạch']);
  });
}
