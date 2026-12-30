import 'package:flutter_test/flutter_test.dart';
import 'package:zkteco_flutter_client/models/pos_sale_order.dart';
import 'package:zkteco_flutter_client/utils/pos_commercial_templates.g.dart';
import 'package:zkteco_flutter_client/utils/pos_print_template_renderer.dart';
import 'package:zkteco_flutter_client/utils/pos_sell_store_settings.dart';

/// Hóa đơn khổ A4/A5: dòng phụ thu ghi đúng tên cửa hàng đã đặt («Phí dịch vụ»…). Mẫu ghi sẵn chữ «Phụ thu:», kể cả mẫu cửa
/// hàng đã lưu từ trước, nên tên được thay lúc dựng hóa đơn.
void main() {
  String render(String html, {String? name = 'Phí dịch vụ', String amount = '20.000'}) => renderPosPrintTemplateHtml(
        html,
        data: {'Phu_Thu': amount, 'Tong_Cong': '120.000', if (name != null) 'Ten_Phu_Thu': name},
        lineItems: const [],
        wrapDocument: false,
      );

  final sheets = {
    for (final e in posSheetTemplateHtml.entries)
      if (e.value.contains('{Phu_Thu}')) e.key: e.value,
  };

  test('có mẫu khổ lớn in dòng phụ thu', () => expect(sheets.length, greaterThanOrEqualTo(4)));

  for (final e in sheets.entries) {
    test('mẫu ${e.key}: in tên đã đặt, không còn chữ «Phụ thu»', () {
      expect(e.value, contains('Phụ thu:'));
      final html = render(e.value);
      expect(html, contains('Phí dịch vụ:'));
      expect(html, contains('20.000'));
      expect(html, isNot(contains('Phụ thu')));
      // Không thu thì không có dòng.
      expect(render(e.value, amount: '0'), isNot(contains('Phí dịch vụ')));
    });
  }

  test('đi trọn: tên đặt trong thiết lập → hóa đơn khổ lớn của đơn thật', () {
    addTearDown(() => PosSellStoreSettings.billSurchargeName = 'Phụ thu');
    final order = PosSaleOrder.fromJson({
      'id': 'o', 'orderNo': 'HD1', 'saleDate': '2026-12-29T11:38:00Z', 'total': 100000, 'subTotal': 100000,
      'surchargeAmount': 5000, 'surchargePercent': 5, 'paidAmount': 105000, 'paymentMethod': 'Transfer',
      'lines': [{'productId': 'p1', 'productName': 'Cà phê đen', 'qty': 4, 'unitPrice': 25000, 'lineTotal': 100000}],
    });
    for (final e in sheets.entries) {
      PosSellStoreSettings.billSurchargeName = 'Phụ thu';
      expect(renderSaleOrderTemplate(e.value, order), contains('Phụ thu:'), reason: e.key);
      PosSellStoreSettings.billSurchargeName = 'Phí dịch vụ';
      final html = renderSaleOrderTemplate(e.value, order);
      expect(html, contains('Phí dịch vụ:'), reason: e.key);
      expect(html, contains('5.000'), reason: e.key);
      expect(html, isNot(contains('Phụ thu')), reason: e.key);
    }
  });

  const row = '<tr><td><b>Phụ thu</b> :</td>\n  <td align="right">{Phu_Thu}</td></tr>';

  test('chưa đặt tên thì vẫn «Phụ thu»', () {
    expect(render(row, name: null), contains('<b>Phụ thu</b> :'));
    expect(render(row, name: 'Phụ thu'), contains('<b>Phụ thu</b> :'));
  });

  test('tên có ký tự đặc biệt không phá mẫu', () {
    expect(render(row, name: r'Phí <VIP> $1 & 5%'), contains(r'<b>Phí &lt;VIP&gt; $1 &amp; 5%</b>'));
  });

  test('chữ cửa hàng tự viết thì giữ nguyên', () {
    const html = '<p>Giá chưa gồm Phụ thu ngày lễ.</p><p>Phí phục vụ: {Phu_Thu}</p>';
    expect(render(html), startsWith('<p>Giá chưa gồm Phụ thu ngày lễ.</p><p>Phí phục vụ: 20.000</p>'));
  });
}
