import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zkteco_flutter_client/models/pos_sale_order.dart';
import 'package:zkteco_flutter_client/utils/pos_cup_label_tracking.dart';
import 'package:zkteco_flutter_client/utils/pos_topping_format.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Hàng chờ tem ly (B8)', () {
    test('đơn mang đi khác (cùng nhãn «Bàn») in tem OK không xóa tem lỗi của đơn này', () {
      expect(cupPendingClearedByPrint(pendingOrderNo: 'HD001', printedOrderNo: 'HD002'), isFalse);
    });

    test('mã đơn rỗng không coi là trùng', () {
      expect(cupPendingClearedByPrint(pendingOrderNo: '', printedOrderNo: ''), isFalse);
      expect(cupPendingClearedByPrint(pendingOrderNo: null, printedOrderNo: ''), isFalse);
      expect(cupPendingClearedByPrint(pendingOrderNo: 'HD001', printedOrderNo: null), isFalse);
    });

    test('cùng mã đơn → coi là đã xử lý', () {
      expect(cupPendingClearedByPrint(pendingOrderNo: ' HD001', printedOrderNo: 'HD001 '), isTrue);
    });
  });

  final tra = cupLineSignature(productId: 'TS', unitLabel: 'Ly');
  final cafe = cupLineSignature(productId: 'CF', unitLabel: 'Ly');

  group('I2 lỗi 7 — giỏ dựng lại trong lúc in tem', () {
    test('dòng mới cùng khóa nhận số tem đã in của dòng cũ → báo thêm 1 ly chỉ in 1 tem', () {
      // Giỏ dựng lại từ máy chủ (dòng mới, chưa biết tem đã in) trong lúc in tem ly thứ nhất.
      final next = carryCupPrinted(
        current: [(sig: tra, content: '', qty: 1, printed: (qty: 0, content: null))],
        printedTotals: {cupPrintedKey(tra, ''): 1},
      );
      expect(next, [(qty: 1.0, content: '')]);
      // Sau đó thêm 1 ly: SL 2, đã in 1 → chỉ 1 tem mới (không «1/2, 2/2»).
      expect(2 - next.first.qty, 1);
    });

    test('không hạ số đã có, không vượt SL dòng, khóa khác không bị ảnh hưởng', () {
      final next = carryCupPrinted(
        current: [
          (sig: tra, content: '', qty: 2, printed: (qty: 2, content: '')),
          (sig: cafe, content: '', qty: 1, printed: (qty: 0, content: null)),
          (sig: tra, content: '', qty: 1, printed: (qty: 0, content: null)),
        ],
        printedTotals: {cupPrintedKey(tra, ''): 2},
      );
      expect(next.map((e) => e.qty), [2, 0, 0]);
      expect(
        carryCupPrinted(
          current: [(sig: tra, content: '', qty: 1, printed: (qty: 0, content: null))],
          printedTotals: {cupPrintedKey(tra, ''): 5},
        ).single.qty,
        1,
      );
    });

    test('ghi chú đổi trong lúc tem đang ra: giỏ mới biết tem vừa in mang ghi chú cũ', () {
      final next = carryCupPrinted(
        current: [(sig: tra, content: '|Ít đá', qty: 1, printed: (qty: 0, content: null))],
        printedTotals: {cupPrintedKey(tra, ''): 1},
      );
      expect(next, [(qty: 1.0, content: '')]);
    });

    test('tem đúng nội dung đã có không bị tem cũ ghi đè', () {
      final next = carryCupPrinted(
        current: [(sig: tra, content: '|Ít đá', qty: 1, printed: (qty: 1, content: '|Ít đá'))],
        printedTotals: {cupPrintedKey(tra, ''): 1},
      );
      expect(next, [(qty: 1.0, content: '|Ít đá')]);
    });
  });

  group('Số tem đã in khi mở lại bàn', () {
    test('lưu theo đơn rồi đọc lại', () async {
      SharedPreferences.setMockInitialValues({});
      final a = cupPrintedKey(tra, '|Ít đá'), b = cupPrintedKey(cafe, '');
      await PosCupLabelPrintedStore.save('ORDER-1', {a: 2, b: 1});
      expect(await PosCupLabelPrintedStore.load('order-1'), {a: 2.0, b: 1.0});
      expect(await PosCupLabelPrintedStore.load('ORDER-2'), isEmpty);
      expect(await PosCupLabelPrintedStore.load(null), isEmpty);
    });

    test('nhiều dòng cùng món: chia lần lượt, không vượt SL dòng', () {
      final totals = aggregateCupPrinted([
        (sig: cupPrintedKey(tra, ''), printed: 2),
        (sig: cupPrintedKey(tra, ''), printed: 1),
        (sig: cupPrintedKey(cafe, ''), printed: 0),
      ]);
      expect(totals, {cupPrintedKey(tra, ''): 3.0});
      final dist = matchCupPrinted(totals, [
        (sig: tra, content: '', qty: 2),
        (sig: cafe, content: '', qty: 1),
        (sig: tra, content: '', qty: 2),
      ]);
      expect(dist.map((e) => e.qty), [2.0, 0.0, 1.0]);
    });

    test('hai ly khác ghi chú: tem về đúng ly, không theo thứ tự dòng', () {
      final dist = matchCupPrinted(
        {cupPrintedKey(tra, '|Không đường'): 1, cupPrintedKey(tra, '|Ít đá'): 1},
        [
          (sig: tra, content: '|Ít đá', qty: 1),
          (sig: tra, content: '', qty: 1),
          (sig: tra, content: '|Không đường', qty: 1),
        ],
      );
      expect(dist[0], (qty: 1.0, content: '|Ít đá'));
      expect(dist[1].qty, 0);
      expect(dist[2], (qty: 1.0, content: '|Không đường'));
    });

    test('đổi ghi chú sau khi in: trả kèm ghi chú cũ để in lại', () {
      final dist = matchCupPrinted(
        {cupPrintedKey(tra, ''): 2},
        [(sig: tra, content: '|Ít đá', qty: 2)],
      );
      expect(dist, [(qty: 2.0, content: '')]);
    });

    test('bản nhớ của app cũ (không ghi nội dung): coi là đã in đúng, cập nhật app không in lại cả đơn', () {
      final dist = matchCupPrinted({tra: 2}, [(sig: tra, content: '|Ít đá', qty: 3)]);
      expect(dist, [(qty: 2.0, content: '|Ít đá')]);
    });

    test('chế độ in tem khi báo bếp: đã báo bếp ⇒ đã in tem (mở bàn trên máy khác)', () {
      expect(
        restoredCupPrinted(qty: 3, content: '', kitchenSentQty: 2, kitchenContent: '', cupPrintedWithKitchen: true),
        (qty: 2.0, content: ''),
      );
      // Chế độ khác: SL báo bếp không nói gì về tem.
      expect(
        restoredCupPrinted(qty: 3, content: '', kitchenSentQty: 2, kitchenContent: '', cupPrintedWithKitchen: false).qty,
        0,
      );
      expect(
        restoredCupPrinted(qty: 1, content: '', saved: (qty: 3, content: ''), cupPrintedWithKitchen: false).qty,
        1,
      );
    });

    test('chế độ in tem khi báo bếp: ghi chú đổi mà chưa báo lại ⇒ tem đang dán đã cũ', () {
      expect(
        restoredCupPrinted(
          qty: 2, content: '|Ít đá', kitchenSentQty: 2, kitchenContent: '', cupPrintedWithKitchen: true),
        (qty: 2.0, content: ''),
      );
      // Đã bấm «Tem» in lại riêng trên máy này rồi thì thôi.
      expect(
        restoredCupPrinted(
          qty: 2, content: '|Ít đá', saved: (qty: 2, content: '|Ít đá'), kitchenSentQty: 2, kitchenContent: '',
          cupPrintedWithKitchen: true),
        (qty: 2.0, content: '|Ít đá'),
      );
      // Báo bếp từ bản cũ không lưu nội dung: coi như chưa đổi.
      expect(
        restoredCupPrinted(qty: 2, content: '|Ít đá', kitchenSentQty: 2, cupPrintedWithKitchen: true),
        (qty: 2.0, content: '|Ít đá'),
      );
    });
  });

  group('Nội dung trên tem', () {
    const tranChau = PosSaleLineTopping(id: 'A', name: 'Trân châu', price: 5000);
    const thach = PosSaleLineTopping(id: 'b', name: 'Thạch', price: 5000, qty: 2);

    test('không phụ thuộc thứ tự chọn, giá và chữ hoa của mã topping', () {
      expect(posLineContentKey(const [], '  '), '');
      expect(posLineContentKey(const [tranChau, thach], 'Ít đá'), posLineContentKey(const [thach, tranChau], ' Ít đá '));
      expect(
        posLineContentKey(const [PosSaleLineTopping(id: 'a', name: 'Trân châu', price: 9000)], null),
        posLineContentKey(const [tranChau], null),
      );
      expect(posLineContentKey(const [tranChau], null), isNot(posLineContentKey(const [thach], null)));
      expect(posLineContentKey(const [], 'Ít đá'), isNot(posLineContentKey(const [], 'Nhiều đá')));
    });

    test('khớp với mốc báo bếp máy chủ lưu', () {
      final sent = posKitchenContentEncode('[{"Id":"A","Name":"Trân châu","Price":5000,"Qty":1}]', 'Ít đá');
      expect(posKitchenContentKey(sent), posLineContentKey(const [tranChau], 'Ít đá'));
      expect(posKitchenContentKey(posKitchenContentEncode(null, null)), '');
      expect(posKitchenContentKey(null), isNull);
      expect(posKitchenContentKey('hỏng'), isNull);
    });
  });

  // Các ca này trùng với PosOrderNoteTextTests phía máy chủ — đổi một bên phải đổi cả hai.
  group('Ghi chú đơn trên tem', () {
    const cases = {
      '': '',
      '  ': '',
      'Ít ngọt cả đơn': 'Ít ngọt cả đơn',
      'Giao tầng 5\n gọi trước': 'Giao tầng 5 gọi trước',
      'QR online — quán gọi lại xác nhận.': '',
      'QR online — quán gọi lại xác nhận. Không hành · GPS 10.77123,106.70123': 'Không hành',
      'QR online — quán gọi lại xác nhận. GPS 10,77123,106,70': '',
      '[ĐẶT NGOÀI GIỜ — xử lý khi mở cửa 07:00] QR online — quán gọi lại xác nhận. Nhiều đá': 'Nhiều đá',
      'Cọc đã thu: 200.000đ': '',
      'Sinh nhật bé An · Cọc đã thu: 200.000đ': 'Sinh nhật bé An',
      'Tách từ HD000123': '',
      'Máy khác gọi thêm lúc mất mạng — tách từ HD000123, chưa thu': '',
      'Ít đá | Bán offline — cần xem lại: giá đổi; hết hàng': 'Ít đá',
      'Bán offline — cần xem lại: giá đổi': '',
    };
    cases.forEach((note, expected) {
      test('«$note» → «$expected»', () => expect(cupOrderNote(note), expected));
    });

    test('ghi chú món đứng trước, gõ trùng thì in một lần', () {
      expect(cupOrderNote(null), '');
      expect(cupLabelNote(lineNote: ' '), isNull);
      expect(cupLabelNote(lineNote: 'Ít đá', orderNote: ''), 'Ít đá');
      expect(cupLabelNote(orderNote: 'Mang đi'), 'Mang đi');
      expect(cupLabelNote(lineNote: 'Ít đá', orderNote: 'Mang đi'), 'Ít đá · Mang đi');
      expect(cupLabelNote(lineNote: 'Ít đá, mang đi', orderNote: 'Mang đi'), 'Ít đá, mang đi');
    });
  });
}
