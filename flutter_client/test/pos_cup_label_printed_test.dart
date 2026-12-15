import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zkteco_flutter_client/utils/pos_cup_label_tracking.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Số tem ly đã in qua lần mở lại bàn (B9)', () {
    final tra = cupLineSignature(productId: 'P1', unitLabel: 'Ly');
    final cafe = cupLineSignature(productId: 'P2', unitLabel: 'Ly');

    test('lưu theo đơn rồi đọc lại', () async {
      SharedPreferences.setMockInitialValues({});
      await PosCupLabelPrintedStore.save('ORDER-1', {tra: 2, cafe: 1});
      expect(await PosCupLabelPrintedStore.load('order-1'), {tra: 2.0, cafe: 1.0});
      expect(await PosCupLabelPrintedStore.load('ORDER-2'), isEmpty);
      expect(await PosCupLabelPrintedStore.load(null), isEmpty);
    });

    test('nhiều dòng cùng món: chia lần lượt, không vượt SL dòng', () {
      final totals = aggregateCupPrinted([
        (sig: tra, printed: 2),
        (sig: tra, printed: 1),
        (sig: cafe, printed: 0),
      ]);
      expect(totals, {tra: 3.0});
      final dist = distributeCupPrinted(totals, [
        (sig: tra, qty: 2),
        (sig: cafe, qty: 1),
        (sig: tra, qty: 2),
      ]);
      expect(dist, [2.0, 0.0, 1.0]);
    });

    test('chế độ in tem khi báo bếp: đã báo bếp ⇒ đã in tem (mở bàn trên máy khác)', () {
      expect(
        restoredCupPrintedQty(qty: 3, kitchenSentQty: 2, cupPrintedWithKitchen: true),
        2,
      );
      // Chế độ khác: SL báo bếp không nói gì về tem.
      expect(
        restoredCupPrintedQty(qty: 3, kitchenSentQty: 2, cupPrintedWithKitchen: false),
        0,
      );
      expect(
        restoredCupPrintedQty(qty: 1, saved: 3, cupPrintedWithKitchen: false),
        1,
      );
    });
  });
}
