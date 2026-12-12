import 'package:flutter_test/flutter_test.dart';
import 'package:zkteco_flutter_client/models/pos_sale_order.dart';
import 'package:zkteco_flutter_client/utils/pos_print_role.dart';
import 'package:zkteco_flutter_client/utils/pos_print_template_renderer.dart';

void main() {
  group('C7 — mẫu HTML escape dữ liệu người dùng', () {
    const evil = '<img src=x onerror=alert(1)>';

    String render(String tpl, {Map<String, String> data = const {}, String name = evil, String note = ''}) =>
        renderPosPrintTemplateHtml(
          tpl,
          data: data,
          lineItems: [
            {'Ten_Hang_Hoa': name, 'Ghi_Chu': note, 'So_Luong': '1'},
          ],
          wrapDocument: false,
        );

    test('Tên món chứa thẻ HTML không chèn thẳng', () {
      final html = render('<table><!--BEGIN_ITEMS--><tr><td>{Ten_Hang_Hoa}</td></tr><!--END_ITEMS--></table>');
      expect(html, isNot(contains('<img src=x')));
      expect(html, contains('&lt;img src=x onerror=alert(1)&gt;'));
    });

    test('Tên khách (token ngoài bảng món) cũng escape', () {
      final html = render('<p>{Ten_Khach_Hang}</p>', data: {'Ten_Khach_Hang': 'A & <b>B</b>'});
      expect(html, contains('<p>A &amp; &lt;b&gt;B&lt;/b&gt;</p>'));
    });

    test('Token HTML do app dựng (ghi chú dòng, con dấu) vẫn giữ thẻ', () {
      final html = render(
        '<div>{Con_Dau}</div><table><!--BEGIN_ITEMS--><tr><td>{Ten_Hang_Hoa}</td></tr><!--END_ITEMS--></table>',
        data: {'Con_Dau': '<div style="height:64px"></div>'},
        name: 'Trà sữa',
        note: '<x>',
      );
      expect(html, contains('<div style="height:64px"></div>'));
      expect(html, contains('font-style:italic'));
      expect(html, contains('&lt;x&gt;'));
    });
  });

  test('C4 — giá đã gồm thuế: không cộng VAT vào Khách cần trả', () {
    final order = PosSaleOrder(id: 'o1', orderNo: 'HD1', total: 110000, vatAmount: 10000);
    final incl = buildSaleOrderPrintData(order, vatIncludedInPrice: true);
    final excl = buildSaleOrderPrintData(order, vatIncludedInPrice: false);
    expect(incl['Khach_Can_Tra'], contains('110.000'));
    expect(excl['Khach_Can_Tra'], contains('120.000'));
  });

  test('C5 — in lỗi nhả khóa chống trùng, máy dự phòng không bị coi trùng', () {
    const doc = 'KitchenSlip';
    const ref = 'BAN1|test-c5';
    expect(PosPrintDedup.shouldSkip(documentType: doc, referenceNo: ref), isFalse);
    expect(PosPrintDedup.shouldSkip(documentType: doc, referenceNo: ref), isTrue);
    PosPrintDedup.release(documentType: doc, referenceNo: ref);
    expect(PosPrintDedup.shouldSkip(documentType: doc, referenceNo: ref), isFalse);
  });
}
