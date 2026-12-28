import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zkteco_flutter_client/utils/pos_print_code_lines.dart';
import 'package:zkteco_flutter_client/utils/pos_print_template_runtime.dart';
import 'package:zkteco_flutter_client/utils/pos_print_template_v2_presets.dart';
import 'package:zkteco_flutter_client/utils/pos_thermal_bitmap.dart';
import 'package:zkteco_flutter_client/models/pos_sale_order.dart';

/// Phiếu cuộn không được mất chữ: tên hàng dài đủ đuôi «size XXL», ô ngày / số tiền chật thu nhỏ chứ không rơi ký tự cuối.
void main() {
  Future<int> height(String name, String paper, {bool invoice = false}) async {
    final dots = PosThermalBitmapEncoder.paperDots(paper == 'K58' ? 58 : 80);
    final order = PosSaleOrder.fromJson({
      'id': 'o', 'orderNo': 'HD261220260001', 'saleDate': '2026-12-26T11:38:00Z', 'total': 289000, 'paidAmount': 289000,
      'lines': [{'productId': 'p', 'productName': name, 'unitName': 'Cái', 'qty': 2, 'unitPrice': 289000, 'lineTotal': 578000}],
    });
    final t = PosPrintTemplateV2Presets.build(documentType: invoice ? 'SaleInvoice' : 'StockIssue', paperSize: paper, printerProfile: 'generic');
    final out = invoice
        ? PosPrintTemplateRuntime.compileSaleOrder(template: t, order: order, storeName: 'QA')
        : PosPrintTemplateRuntime.compileStockIssue(template: t, order: order, lines: order.lines, storeName: 'QA');
    final p = await PosThermalBitmapEncoder.receiptPreview(await posPrintOutputImageLines(out, paperDots: dots), paperDots: dots, monochrome: true);
    final img = (await (await ui.instantiateImageCodec(p!.png)).getNextFrame()).image;
    return (img.height * dots / img.width).round();
  }

  testWidgets('Tên hàng dài in đủ chữ trên hóa đơn và phiếu xuất kho', (tester) async {
    await tester.runAsync(() async {
      final fl = FontLoader('BeVietnamPro');
      for (final f in ['Regular', 'Bold']) {
        fl.addFont(Future.value(ByteData.view(File('assets/fonts/BeVietnamPro-$f.ttf').readAsBytesSync().buffer)));
      }
      await fl.load();
      const base = 'Áo thun nam cổ tròn cotton 4 chiều co giãn phom rộng tay lỡ màu xanh navy đậm';
      for (final paper in ['K58', 'K80']) {
        for (final invoice in [false, true]) {
          final a = await height(base, paper, invoice: invoice);
          final b = await height('$base size XXL hàng nhập khẩu chính hãng bảo hành 12 tháng', paper, invoice: invoice);
          expect(b, greaterThan(a), reason: '$paper hóa đơn=$invoice: phần đuôi tên phải thêm dòng');
        }
      }
    });
  });

  testWidgets('Phiếu xuất kho: số phiếu, ngày, giờ mỗi thứ một dòng đủ chữ', (tester) async {
    final order = PosSaleOrder.fromJson({'id': 'o', 'orderNo': 'HD261220260001', 'saleDate': '2026-12-26T11:38:00Z', 'lines': []});
    for (final paper in ['K58', 'K80']) {
      final t = PosPrintTemplateV2Presets.build(documentType: 'StockIssue', paperSize: paper, printerProfile: 'generic');
      final lines = await posPrintOutputImageLines(
          PosPrintTemplateRuntime.compileStockIssue(template: t, order: order, lines: const [], storeName: 'QA'), paperDots: 384);
      final text = [for (final l in lines) '${l.text}|${l.rightText ?? ''}'].join('\n');
      expect(text, contains('Số phiếu: HD26122026 - 0001|'));
      expect(text, contains('26/12/2026'));
    }
  });
}
