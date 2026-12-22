import 'package:flutter_test/flutter_test.dart';
import 'package:zkteco_flutter_client/models/pos_print_template.dart';
import 'package:zkteco_flutter_client/utils/pos_print_template_compiler.dart';
import 'package:zkteco_flutter_client/utils/pos_print_template_v2_presets.dart';

List<String> _lines(Map<String, String> data) {
  final t = PosPrintTemplateV2Presets.build(
    documentType: PosPrintDocumentTypes.kitchenLabel,
    paperSize: 'roll_1_50x30',
    printerProfile: 'generic_k58',
  );
  final o = PosPrintTemplateCompiler.compile(template: t, data: data, lineItems: const []);
  return [
    for (final s in o.steps)
      if (s is PosPrintCompiledLine)
        s.text.trim()
      else if (s is PosPrintCompiledSaleRow)
        // Tên món: cột SL phải trống (size nằm ở dòng dưới).
        [s.name.trim(), if (s.showQty && s.qty.trim().isNotEmpty) '| ${s.qty.trim()}'].join(' '),
  ].where((s) => s.isNotEmpty).toList();
}

void main() {
  const base = {
    'Ten_Cua_Hang': 'Quán trà Ưu',
    'Ma_Don_Hang': 'DH0012',
    'Gio': '09:30',
    'Ten_Hang_Hoa': 'Trà sữa trân châu',
    'Don_Vi_Tinh': 'L',
    'Topping_Ghi_Chu': '+ Trân châu x2 · Ít đá',
    'Ghi_Chu': '+ Trân châu x2\nÍt đá',
    'Ten_Ban': 'Bàn 5',
    'So_Luong': '1/2',
    'Don_Gia': '45.000',
  };

  test('Tem khối mặc định theo bố cục F&B: TÊN QUÁN / mã đơn + giờ / tên món / size + topping + ghi chú / bàn__[ly/tổng]__giá', () {
    final l = _lines(base);
    expect(l.first, 'QUÁN TRÀ ƯU');
    expect(l, contains('DH0012 09:30'));
    expect(l, contains('Trà sữa trân châu'));
    expect(l, contains('L + Trân châu x2 · Ít đá'));
    expect(l.last, 'Bàn 5__[1/2]__45.000₫');
    // Ghi chú không bọc ngoặc, tên món không kèm size bên phải.
    expect(l.any((s) => s.startsWith('(')), isFalse);
    expect(l.indexOf('Trà sữa trân châu'), lessThan(l.indexOf('L + Trân châu x2 · Ít đá')));
  });

  test('Món 0 đồng: dòng cuối không còn «__₫»', () {
    final l = _lines({...base, 'Don_Gia': ''});
    expect(l.last, 'Bàn 5__[1/2]');
  });
}
