import 'package:flutter_test/flutter_test.dart';
import 'package:zkteco_flutter_client/utils/pos_vietnamese_money_words.dart';

void main() {
  test('Số tiền bằng chữ: không mở đầu bằng «Lẻ», giữ «không trăm lẻ» ở giữa', () {
    const want = {
      0: 'Không đồng',
      5: 'Năm đồng chẵn',
      500: 'Năm trăm đồng chẵn',
      5000: 'Năm nghìn đồng chẵn',
      10000: 'Mười nghìn đồng chẵn',
      15000: 'Mười lăm nghìn đồng chẵn',
      21000: 'Hai mươi mốt nghìn đồng chẵn',
      25000: 'Hai mươi lăm nghìn đồng chẵn',
      105000: 'Một trăm lẻ năm nghìn đồng chẵn',
      1915000: 'Một triệu chín trăm mười lăm nghìn đồng chẵn',
      9000000: 'Chín triệu đồng chẵn',
      1005000: 'Một triệu không trăm lẻ năm nghìn đồng chẵn',
      1015000: 'Một triệu không trăm mười lăm nghìn đồng chẵn',
      1000005: 'Một triệu không trăm lẻ năm đồng chẵn',
      1000500: 'Một triệu năm trăm đồng chẵn',
      2050000: 'Hai triệu không trăm năm mươi nghìn đồng chẵn',
      1000000000: 'Một tỷ đồng chẵn',
      1002003004: 'Một tỷ không trăm lẻ hai triệu không trăm lẻ ba nghìn không trăm lẻ bốn đồng chẵn',
      1500000000000: 'Một nghìn năm trăm tỷ đồng chẵn',
    };
    want.forEach((k, v) => expect(vietnameseMoneyInWords(k), v, reason: '$k'));
    for (var n = 1; n < 10000000; n += 999) {
      final s = vietnameseMoneyInWords(n).toLowerCase();
      expect(s.startsWith('lẻ') || s.startsWith('không trăm'), isFalse, reason: '$n → $s');
    }
  });
}
