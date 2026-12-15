import 'package:flutter_test/flutter_test.dart';
import 'package:zkteco_flutter_client/models/pos_print_template.dart';
import 'package:zkteco_flutter_client/models/pos_print_template_v2.dart';
import 'package:zkteco_flutter_client/models/pos_sale_order.dart';
import 'package:zkteco_flutter_client/utils/pos_print_template_compiler.dart';
import 'package:zkteco_flutter_client/utils/pos_print_template_renderer.dart';
import 'package:zkteco_flutter_client/utils/pos_print_template_v2_presets.dart';

PosSaleOrder _slip({String? returnNo}) => PosSaleOrder(
      id: '',
      orderNo: 'HD15122026-0001',
      status: 'Return',
      subTotal: 48077,
      total: 48077,
      paidAmount: 48077,
      paymentMethod: 'Tiền mặt',
      customerName: 'Khách QA Aha B',
      returnSlipNo: returnNo,
      lines: [
        PosSaleOrderLine(productId: 'A', productName: 'Hàng QA A', qty: 1, unitPrice: 48077, lineTotal: 48077),
      ],
    );

List<String> _texts(PosPrintTemplateV2 t, PosSaleOrder o) {
  final out = PosPrintTemplateCompiler.compile(
    template: t,
    data: buildSaleOrderPrintData(o, storeName: 'QA Retail', paperSize: t.paperSize, titleOverride: 'PHIẾU TRẢ HÀNG'),
    lineItems: buildSaleOrderPrintLines(o.lines),
  );
  return [
    for (final s in out.steps)
      if (s is PosPrintCompiledLine) s.text else if (s is PosPrintCompiledPair) '${s.left} ${s.right}',
  ];
}

PosPrintTemplateV2 _returnPreset(String paper) => PosPrintTemplateV2Presets.build(
      documentType: PosPrintDocumentTypes.saleReturn,
      paperSize: paper,
      printerProfile: paper == PosPrintPaperSizes.k58 ? 'sunmi_k58' : 'sunmi_k80',
    );

void main() {
  for (final paper in [PosPrintPaperSizes.k80, PosPrintPaperSizes.k58]) {
    test('Phiếu trả hàng mặc định ($paper) in số phiếu trả TH… và số HĐ gốc', () {
      final texts = _texts(_returnPreset(paper), _slip(returnNo: 'TH151226-0003'));
      final iTh = texts.indexWhere((t) => t.contains('TH151226-0003'));
      final iHd = texts.indexWhere((t) => t.contains('HD15122026'));
      expect(iTh, greaterThanOrEqualTo(0), reason: texts.join('\n'));
      expect(texts.where((t) => t.contains('TH151226-0003')), hasLength(1));
      expect(texts[iTh], contains('Số phiếu trả'));
      expect(iHd, greaterThan(iTh));
    });
  }

  test('Mẫu trả hàng đã lưu kiểu cũ (không có {Ma_Phieu_Tra}) vẫn in số phiếu trả, một lần', () {
    final preset = _returnPreset(PosPrintPaperSizes.k80);
    final old = preset.copyWith(blocks: preset.blocks.where((b) => b.field != 'Ma_Phieu_Tra').toList());
    final texts = _texts(old, _slip(returnNo: 'TH151226-0003'));
    final hits = texts.where((t) => t.contains('TH151226-0003')).toList();
    expect(hits, hasLength(1), reason: texts.join('\n'));
    expect(hits.single, startsWith('Số phiếu trả'));
    expect(texts.indexOf(hits.single), lessThan(texts.indexWhere((t) => t.contains('HD15122026'))));
  });

  test('Hóa đơn bán (không phiếu trả) không có dòng số phiếu trả', () {
    final texts = _texts(_returnPreset(PosPrintPaperSizes.k80), _slip());
    expect(texts.where((t) => t.contains('phiếu trả')), isEmpty);
  });
}
