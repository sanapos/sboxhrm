import 'package:flutter_test/flutter_test.dart';
import 'package:zkteco_flutter_client/models/pos_print_template.dart';
import 'package:zkteco_flutter_client/models/pos_print_template_v2.dart';
import 'package:zkteco_flutter_client/models/pos_sale_order.dart';
import 'package:zkteco_flutter_client/utils/pos_print_template_compiler.dart';
import 'package:zkteco_flutter_client/utils/pos_print_template_v2_codec.dart';
import 'package:zkteco_flutter_client/utils/pos_print_template_v2_presets.dart';
import 'package:zkteco_flutter_client/utils/pos_sale_order_print.dart';

/// Web, không có máy in nào nhận: hóa đơn in qua hộp in của trình duyệt. Mẫu phiếu cuộn V2 lưu dạng JSON các khối,
/// trước đây đưa thẳng ra giấy nên khách nhận tờ toàn mã.
void main() {
  final order = PosSaleOrder.fromJson({
    'id': 'o', 'orderNo': 'HD291220260001', 'saleDate': '2026-12-29T11:38:00Z',
    'total': 265000, 'paidAmount': 265000, 'subTotal': 265000,
    'lines': [
      {'productId': 'a', 'productName': 'Cà phê sữa đá', 'qty': 2, 'unitPrice': 35000, 'lineTotal': 70000, 'lineNote': 'Ít đường'},
      {'productId': 'b', 'productName': 'Bún bò Huế', 'qty': 3, 'unitPrice': 65000, 'lineTotal': 195000},
    ],
  });

  PosPrintTemplate tpl(String html) =>
      PosPrintTemplate(id: 'x', name: 'x', documentType: PosPrintDocumentTypes.saleInvoice, paperSize: 'K80', htmlContent: html);

  PosPrintTemplateV2 v2(PosPrintItemRule? rule) {
    final t = PosPrintTemplateV2Presets.build(
        documentType: PosPrintDocumentTypes.saleInvoice, paperSize: 'K80', printerProfile: 'generic_k80');
    return t.copyWith(blocks: [
      for (final b in t.blocks) b.type == PosPrintBlockType.lineItems ? b.copyWith(itemRule: rule) : b,
    ]);
  }

  List<List<String>> table(String html) => [
        for (final tr in RegExp(r'<tr.*?</tr>', dotAll: true).allMatches(html))
          [
            for (final td in RegExp(r'<td[^>]*>(.*?)</td>', dotAll: true).allMatches(tr[0]!))
              td[1]!.replaceAll(RegExp(r'<[^>]+>'), ' ').replaceAll(RegExp(r'\s+'), ' ').trim(),
          ],
      ];

  test('Mẫu V2 ra hóa đơn thật: bảng món đủ cột, có số thứ tự và nét kẻ, không lộ mã mẫu', () {
    for (final rule in [null, PosPrintItemRule.grid]) {
      final html = saleOrderBrowserHtml(tpl(PosPrintTemplateV2Codec.encode(v2(rule))), order, storeName: 'Quán Mộc');
      expect(html, isNot(contains('"blocks"')));
      expect(html, isNot(contains('POS_TEMPLATE_V2')));
      expect(html, contains('Quán Mộc'));
      final dot = rule == null ? '.' : '';
      expect(table(html), [
        [rule == null ? '' : '#', 'Tên hàng', 'SL', 'Đ.giá', 'T.T'],
        ['1$dot', 'Cà phê sữa đá Ít đường', '2', '35.000', '70.000'],
        ['2$dot', 'Bún bò Huế', '3', '65.000', '195.000'],
      ]);
      expect(html, contains(rule == null ? 'dashed #000' : 'solid #000'));
      expect(html, contains('265.000'));
    }
  });

  test('Tên món, ghi chú có ký tự đặc biệt vẫn in đủ chữ', () {
    final o = PosSaleOrder.fromJson({
      'id': 'o', 'orderNo': 'HD1', 'saleDate': '2026-12-29T11:38:00Z', 'total': 30000, 'paidAmount': 30000, 'subTotal': 30000,
      'lines': [
        {'productId': 'a', 'productName': 'Trà <L> & đào', 'qty': 1, 'unitPrice': 30000, 'lineTotal': 30000, 'lineNote': 'đường < 50%'},
      ],
    });
    final html = saleOrderBrowserHtml(tpl(PosPrintTemplateV2Codec.encode(v2(null))), o, storeName: 'Mộc <1> & Co');
    expect(html, contains('Trà &lt;L&gt; &amp; đào'));
    expect(html, contains('đường &lt; 50%'));
    expect(html, contains('Mộc &lt;1&gt; &amp; Co'));
  });

  test('Mã VietQR, mã vạch in ra mã thật đúng cỡ, không phải ô giữ chỗ', () {
    final t = v2(null);
    final code = t.copyWith(blocks: [
      ...t.blocks,
      const PosPrintBlock(type: PosPrintBlockType.barcode, field: 'Ma_Don_Hang', barcodeQr: false),
    ]);
    final html = saleOrderBrowserHtml(tpl(PosPrintTemplateV2Codec.encode(code)), order,
        vietQrImageUrl: 'https://img.vietqr.io/image/970436-0123456789-compact2.png?amount=265000&addInfo=HD1');
    expect(html, isNot(contains('[VietQR]')));
    expect(html, isNot(contains('||||')));
    // SVG chỉ có viewBox: phải nằm trong ô có bề rộng, không thì giãn hết khổ giấy.
    final boxes = RegExp(r'<div style="width:([\d.]+)mm;margin:0 auto"><svg').allMatches(html).map((m) => double.parse(m[1]!));
    expect(boxes, hasLength(2));
    expect(boxes.every((w) => w > 25 && w < 65), isTrue, reason: '$boxes');
  });

  test('Đổi điểm in sang mm không đụng vào ảnh base64', () {
    const img = '<img src="data:image/png;base64,AAAA3pxBBBB12px+/" style="width:50%;height:64px">';
    expect(thermalHtmlToMm(img, 'K80'),
        '<img src="data:image/png;base64,AAAA3pxBBBB12px+/" style="width:50%;height:8.89mm">');
  });

  test('Mẫu HTML tự soạn vẫn điền trường như cũ', () {
    final html = saleOrderBrowserHtml(
        tpl('<p>{Ma_Don_Hang}</p><table><tbody><tr><td>{Ten_Hang_Hoa}</td><td>{So_Luong}</td></tr></tbody></table>'), order);
    expect(table(html).map((r) => r.join('|')), ['Cà phê sữa đá Ít đường|2', 'Bún bò Huế|3']);
    expect(html, isNot(contains('{Ma_Don_Hang}')));
  });
}
