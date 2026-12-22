import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:zkteco_flutter_client/models/cash_transaction.dart';
import 'package:zkteco_flutter_client/models/pos_print_template.dart';
import 'package:zkteco_flutter_client/models/pos_print_template_v2.dart';
import 'package:zkteco_flutter_client/models/pos_sale_order.dart';
import 'package:zkteco_flutter_client/utils/pos_print_orchestrator.dart';
import 'package:zkteco_flutter_client/utils/pos_print_template_compiler.dart';
import 'package:zkteco_flutter_client/utils/pos_print_template_renderer.dart';
import 'package:zkteco_flutter_client/utils/pos_print_template_runtime.dart';
import 'package:zkteco_flutter_client/utils/pos_print_template_v2_codec.dart';
import 'package:zkteco_flutter_client/utils/pos_print_template_v2_presets.dart';
import 'package:zkteco_flutter_client/utils/pos_receipt_money.dart';
import 'package:zkteco_flutter_client/utils/pos_sale_order_print.dart';
import 'package:zkteco_flutter_client/utils/pos_vietqr_helper.dart';

/// Đơn có đủ các loại giảm: giảm dòng 5.000, chiết khấu đơn 5.000, voucher 3.000, đổi điểm 2.000.
/// SubTotal (máy chủ) = Σ(thành tiền + giảm dòng) = 85.000; Total = 80.000 − 10.000 = 70.000.
PosSaleOrder _mixed({double tendered = 0, double change = 0, String method = 'Tiền mặt'}) => PosSaleOrder(
      id: 'o1',
      orderNo: 'HD15122026-0007',
      status: 'Completed',
      subTotal: 85000,
      discount: 5000,
      voucherDiscount: 3000,
      pointsDiscount: 2000,
      total: 70000,
      paidAmount: 70000,
      paymentMethod: method,
      cashTendered: tendered,
      changeAmount: change,
      lines: [
        PosSaleOrderLine(
            productId: 'A', productName: 'Cà phê', qty: 2, unitPrice: 30000, discountAmount: 5000, lineTotal: 55000),
        PosSaleOrderLine(productId: 'B', productName: 'Bánh', qty: 1, unitPrice: 25000, lineTotal: 25000),
      ],
    );

PosPrintTemplateV2 _invoice(String paper) => PosPrintTemplateV2Presets.build(
      documentType: PosPrintDocumentTypes.saleInvoice,
      paperSize: paper,
      printerProfile: paper == PosPrintPaperSizes.k58 ? 'sunmi_k58' : 'sunmi_k80',
    );

PosPrintCompiledOutput _compile(PosPrintTemplateV2 t, PosSaleOrder o, {String? qr}) =>
    PosPrintTemplateCompiler.compile(
      template: t,
      data: buildSaleOrderPrintData(o, storeName: 'QA', paperSize: t.paperSize),
      lineItems: buildSaleOrderPrintLines(o.lines),
      vietQrImageUrl: qr,
    );

Map<String, String> _pairs(PosPrintCompiledOutput out) => {
      for (final s in out.steps)
        if (s is PosPrintCompiledPair) s.left.trim(): s.right.trim(),
    };

List<String> _texts(PosPrintCompiledOutput out) => [
      for (final s in out.steps)
        if (s is PosPrintCompiledLine) s.text else if (s is PosPrintCompiledPair) '${s.left} ${s.right}',
    ];

double _num(String? v) => double.parse((v ?? '0').replaceAll(RegExp(r'[^0-9]'), ''));

/// Tổng tiền hàng − mọi khoản giảm trừ in ra phải đúng TỔNG CỘNG.
void _expectAddsUp(Map<String, String> p) {
  final goods = _num(p['Tổng tiền hàng']);
  var minus = 0.0;
  for (final k in ['Giảm giá dòng', 'Chiết khấu', 'Voucher', 'Đổi điểm', 'Đã trả hàng']) {
    minus += _num(p[k]);
  }
  final total = _num(p.entries.firstWhere((e) => e.key.toUpperCase() == 'TỔNG CỘNG').value);
  expect(goods - minus, total, reason: p.toString());
}

void main() {
  group('Lỗi 4 + B6 — dòng tổng khớp, khách đưa / tiền thừa', () {
    for (final paper in [PosPrintPaperSizes.k80, PosPrintPaperSizes.k58]) {
      test('Mẫu mặc định $paper: đủ khoản giảm, cộng trừ ra Tổng cộng; tiền mặt có khách đưa + tiền thừa', () {
        final p = _pairs(_compile(_invoice(paper), _mixed(tendered: 100000, change: 30000)));
        expect(p['Tổng tiền hàng'], '85.000');
        expect(p['Giảm giá dòng'], '5.000');
        expect(p['Chiết khấu'], '5.000');
        expect(p['Voucher'], '3.000');
        expect(p['Đổi điểm'], '2.000');
        _expectAddsUp(p);
        expect(p['Thanh toán'], 'Tiền mặt');
        expect(p['Khách đưa'], '100.000');
        expect(p['Tiền thừa'], '30.000');
      });
    }

    test('Không thối tiền → không in Tiền thừa; chuyển khoản → không in Khách đưa', () {
      final exact = _pairs(_compile(_invoice(PosPrintPaperSizes.k80), _mixed(tendered: 70000)));
      expect(exact['Khách đưa'], '70.000');
      expect(exact.containsKey('Tiền thừa'), isFalse);
      final bank = _pairs(_compile(_invoice(PosPrintPaperSizes.k80), _mixed(method: 'Chuyển khoản')));
      expect(bank['Thanh toán'], 'Chuyển khoản');
      expect(bank.containsKey('Khách đưa'), isFalse);
      expect(bank.containsKey('Tiền thừa'), isFalse);
    });

    test('Mẫu đã lưu kiểu cũ (chỉ Tổng tiền hàng / Chiết khấu / Tổng cộng) tự in thêm khoản giảm còn thiếu', () {
      final preset = _invoice(PosPrintPaperSizes.k80);
      final old = preset.copyWith(blocks: [
        for (final b in preset.blocks)
          if (b.type == PosPrintBlockType.totals)
            b.copyWith(fields: const ['Tong_Tien_Hang', 'Chiet_Khau_Hoa_Don', 'Tong_Cong'])
          else
            b,
      ]);
      final out = _compile(old, _mixed());
      final p = _pairs(out);
      _expectAddsUp(p);
      final keys = p.keys.toList();
      expect(keys.indexOf('Voucher'), lessThan(keys.indexWhere((k) => k.toUpperCase() == 'TỔNG CỘNG')));
      // Mẫu cũ không có khối thanh toán → không tự thêm khách đưa.
      expect(p.containsKey('Khách đưa'), isFalse);
    });

    test('PosReceiptMoney.net = order.total', () {
      expect(PosReceiptMoney.of(_mixed()).net, 70000);
    });

    test('I2 lỗi 4: mẫu đã lưu có «Tiền thừa» mà thiếu «Khách đưa» → in kèm Khách đưa ngay trước', () {
      final preset = _invoice(PosPrintPaperSizes.k80);
      final saved = preset.copyWith(blocks: [
        for (final b in preset.blocks)
          if (b.type == PosPrintBlockType.totals)
            b.copyWith(fields: const ['Tong_Tien_Hang', 'Tong_Cong', 'Khach_Thanh_Toan', 'Tien_Thua'])
          else
            b,
      ]);
      final p = _pairs(_compile(saved, _mixed(tendered: 100000, change: 30000)));
      expect(p['Khách đưa'], '100.000');
      expect(p['Tiền thừa'], '30.000');
      final keys = p.keys.toList();
      expect(keys.indexOf('Khách đưa'), keys.indexOf('Tiền thừa') - 1);
      // Chuyển khoản: không có số khách đưa → không chèn dòng trống.
      final bank = _pairs(_compile(saved, _mixed(method: 'Chuyển khoản')));
      expect(bank.containsKey('Khách đưa'), isFalse);
    });

    test('I2 lỗi 4: đơn đọc lại từ máy chủ lúc in giữ khách đưa / tiền thừa; lệnh cho Agent có 2 số này', () {
      final paid = _mixed(tendered: 100000, change: 30000);
      // record-print trả cả đơn từ máy chủ — không có tiền khách đưa.
      final kept = keepPayPrintContext(paid, _mixed());
      expect(kept.cashTendered, 100000);
      expect(kept.changeAmount, 30000);
      expect(keepPayPrintContext(_mixed(), _mixed()).cashTendered, 0);
      final json = paid.toPrintAgentJson();
      expect(json['cashTendered'], 100000);
      expect(json['changeAmount'], 30000);
      expect(_mixed().toPrintAgentJson().containsKey('cashTendered'), isFalse);
    });

    test('B22a: mẫu K80 mặc định có giờ, thu ngân, SĐT, địa chỉ giao, ghi chú khi đơn có dữ liệu', () {
      final order = PosSaleOrder.fromJson({
        ...{'id': 'o2', 'orderNo': 'HD1', 'status': 'Completed', 'total': 10000, 'subTotal': 10000},
        'paidAmount': 10000,
        'createdByName': 'Thu ngân Lan',
        'customerPhone': '0909000111',
        'deliveryAddress': '12 Nguyễn Huệ',
        'note': 'Ít đá',
        'lines': [
          {'productId': 'A', 'productName': 'Trà', 'qty': 1, 'unitPrice': 10000, 'lineTotal': 10000},
        ],
      });
      final texts = _texts(_compile(_invoice(PosPrintPaperSizes.k80), order)).join('\n');
      expect(texts, contains('Giờ'));
      expect(texts, contains('Thu ngân Lan'));
      expect(texts, contains('0909000111'));
      expect(texts, contains('12 Nguyễn Huệ'));
      expect(texts, contains('Ít đá'));
    });
  });

  group('I2 lỗi 5 — «Còn nợ» chỉ trên đơn đã chốt', () {
    PosSaleOrder owed(String status) => PosSaleOrder(
          id: 'o5',
          orderNo: 'HD-5',
          status: status,
          subTotal: 145000,
          total: 145000,
          paidAmount: status == 'Completed' ? 45000 : 0,
          balanceDue: status == 'Completed' ? 100000 : 145000,
          customerName: 'Chị Lan',
          lines: [
            PosSaleOrderLine(productId: 'A', productName: 'Lẩu', qty: 1, unitPrice: 145000, lineTotal: 145000),
          ],
        );

    test('Tạm tính (đơn nháp) đã chọn khách: không in «Còn nợ (ghi công nợ)» / «Đã thanh toán» tự chèn', () {
      final o = owed('Draft');
      expect(o.hasRecordedDebt, isFalse);
      final t = _texts(_compile(_invoice(PosPrintPaperSizes.k80), o));
      expect(t.any((x) => x.contains('Còn nợ')), isFalse, reason: t.join('\n'));
      expect(t.any((x) => x.contains('Đã thanh toán')), isFalse);
    });

    test('Đơn đã chốt có ghi nợ: vẫn in Đã thanh toán + Còn nợ', () {
      final o = owed('Completed');
      expect(o.hasRecordedDebt, isTrue);
      final p = _pairs(_compile(_invoice(PosPrintPaperSizes.k80), o));
      expect(p['Còn nợ (ghi công nợ)'], '100.000');
    });
  });

  group('B5 — VietQR trên hóa đơn', () {
    final bank = BankAccount(
        id: 'b1', accountName: 'QA', accountNumber: '0123456789', bankCode: '970436', bankName: 'VCB');

    test('Đơn đã trả đủ: không dựng URL QR', () {
      final o = _mixed();
      expect(PosVietQrHelper.isFullyPaid(o), isTrue);
      expect(PosVietQrHelper.qrImageUrlForOrder(o, accounts: [bank]), isNull);
    });

    test('Chốt «Chuyển khoản» mà tiền chưa báo về: hóa đơn vừa in có mã đúng số chuyển khoản, qua ghi lần in + hàng chờ', () {
      const url = 'https://img.vietqr.io/image/970436-0123456789-compact2.png?amount=30000&addInfo=POS%20HD2';
      final paid = _mixed().copyWithPrintContext(transferQrUrl: url, transferQrAmount: 30000);
      expect(PosVietQrHelper.isFullyPaid(paid), isTrue);
      // Đơn đọc lại từ máy chủ khi ghi lần in không có mã → phải mang theo.
      final kept = keepPayPrintContext(paid, _mixed());
      expect(PosVietQrHelper.qrImageUrlForOrder(kept, accounts: [bank]), url);
      expect(PosVietQrHelper.qrAmountForOrder(kept), 30000);
      final qr = _compile(_invoice(PosPrintPaperSizes.k80), kept, qr: url).steps.whereType<PosPrintCompiledQr>().single;
      expect(qr.amountText, '30.000');
      // Đơn gửi sang máy in khác (Agent) vẫn còn mã.
      final back = PosSaleOrder.fromJson(Map<String, dynamic>.from(jsonDecode(jsonEncode(kept.toPrintAgentJson())) as Map));
      expect(back.transferQrUrl, url);
      expect(back.transferQrAmount, 30000);
      // In lại từ danh sách đơn (không có ngữ cảnh thu tiền): không đòi tiền lần hai.
      expect(PosVietQrHelper.qrImageUrlForOrder(_mixed(), accounts: [bank]), isNull);
    });

    test('In qua trạm in Sunmi: lệnh in mang mã QR của tạm tính và hóa đơn chuyển khoản; tiền mặt thì không', () {
      Map<String, dynamic> job(PosSaleOrder o, String? qr) => Map<String, dynamic>.from(
          jsonDecode(jsonEncode(posSaleOrderJobPayload(order: o, documentTitle: 'T', vietQrImageUrl: qr))) as Map);
      List<PosPrintCompiledQr> printed(Map<String, dynamic> m) => _compile(_invoice(PosPrintPaperSizes.k80),
              PosSaleOrder.fromJson(Map<String, dynamic>.from(m['order'] as Map)),
              qr: m['vietQrImageUrl']?.toString())
          .steps
          .whereType<PosPrintCompiledQr>()
          .toList();

      final draft = PosSaleOrder(id: 'd', orderNo: 'HD5', status: 'Draft', subTotal: 50000, total: 50000, lines: [
        PosSaleOrderLine(productId: 'A', productName: 'X', qty: 1, unitPrice: 50000, lineTotal: 50000),
      ]);
      final draftUrl = PosVietQrHelper.qrImageUrlForOrder(draft, accounts: [bank]);
      expect(draftUrl, contains('amount=50000'));
      final d = printed(job(draft, draftUrl)).single;
      expect(d.imageUrl, draftUrl);
      expect(d.amountText, '50.000');

      const url = 'https://img.vietqr.io/image/970436-0123456789-compact2.png?amount=30000&addInfo=POS%20HD2';
      final paid = _mixed().copyWithPrintContext(transferQrUrl: url, transferQrAmount: 30000);
      final p = printed(job(paid, PosVietQrHelper.qrImageUrlForOrder(paid, accounts: [bank]))).single;
      expect(p.imageUrl, url);
      expect(p.amountText, '30.000');

      final cash = job(_mixed(), PosVietQrHelper.qrImageUrlForOrder(_mixed(), accounts: [bank]));
      expect(cash.containsKey('vietQrImageUrl'), isFalse);
      expect(printed(cash), isEmpty);
    });

    test('Đơn còn nợ: QR đòi phần còn nợ và chữ dưới mã đúng số đó (không phải Tổng cộng)', () {
      final o = PosSaleOrder(
        id: 'o3',
        orderNo: 'HD3',
        status: 'Completed',
        subTotal: 100000,
        total: 100000,
        paidAmount: 40000,
        balanceDue: 60000,
        lines: [PosSaleOrderLine(productId: 'A', productName: 'X', qty: 1, unitPrice: 100000, lineTotal: 100000)],
      );
      expect(PosVietQrHelper.isFullyPaid(o), isFalse);
      final url = PosVietQrHelper.qrImageUrlForOrder(o, accounts: [bank]);
      expect(url, contains('amount=60000'));
      final out = _compile(_invoice(PosPrintPaperSizes.k80), o, qr: url);
      final qr = out.steps.whereType<PosPrintCompiledQr>().single;
      expect(qr.amountText, '60.000');
    });

    test('Bill tạm tính (Draft) vẫn có QR', () {
      final o = PosSaleOrder(id: 'd', orderNo: '', status: 'Draft', subTotal: 50000, total: 50000, lines: const []);
      expect(PosVietQrHelper.isFullyPaid(o), isFalse);
    });
  });

  group('B7 — in lại hóa đơn đã trả hàng một phần', () {
    test('Dòng hàng ghi số đã trả; Tổng tiền hàng − Đã trả hàng = Tổng cộng', () {
      // Bán A×2 (40.000) + B×1 (10.000), trả 1 A (hoàn 20.000): máy chủ trừ 20.000 vào SubTotal / Total.
      final o = PosSaleOrder(
        id: 'o4',
        orderNo: 'HD4',
        status: 'Completed',
        subTotal: 30000,
        total: 30000,
        paidAmount: 30000,
        returnedAmount: 20000,
        lines: [
          PosSaleOrderLine(
              productId: 'A', productName: 'Áo', qty: 2, unitPrice: 20000, lineTotal: 40000, returnedQty: 1),
          PosSaleOrderLine(productId: 'B', productName: 'Tất', qty: 1, unitPrice: 10000, lineTotal: 10000),
        ],
      );
      final out = _compile(_invoice(PosPrintPaperSizes.k80), o);
      final p = _pairs(out);
      expect(p['Tổng tiền hàng'], '50.000');
      expect(p['Đã trả hàng'], '20.000');
      _expectAddsUp(p);
      expect(_texts(out).join('\n'), contains('Đã trả 1'));
    });

    test('Gộp món (mergeSameItems) giữ số đã trả của từng dòng', () {
      final rows = buildSaleOrderPrintLines([
        PosSaleOrderLine(productId: 'A', productName: 'Áo', qty: 1, unitPrice: 20000, lineTotal: 20000, returnedQty: 1),
        PosSaleOrderLine(productId: 'A', productName: 'Áo', qty: 2, unitPrice: 20000, lineTotal: 40000, returnedQty: 1),
      ], mergeSameItems: true);
      expect(rows, hasLength(1));
      expect(rows.single['So_Luong'], '3');
      expect(rows.single['Ghi_Chu'], contains('Đã trả 2'));
      final s = buildSaleOrderPrintLines([
        PosSaleOrderLine(productId: 'M', productName: 'Máy', qty: 1, unitPrice: 1, lineTotal: 1, serialNumbers: const ['SN1']),
        PosSaleOrderLine(productId: 'M', productName: 'Máy', qty: 1, unitPrice: 1, lineTotal: 1, serialNumbers: const ['SN2']),
      ], mergeSameItems: true);
      // Trước đây gộp món làm mất seri (phiếu bảo hành thiếu máy).
      expect(s.single['Seri'], 'SN1, SN2');
    });
  });

  group('I2 lỗi 6 — mẫu K58 chọn tay in trên máy 80 mm', () {
    test('giữ bề rộng 58 mm, căn giữa giấy 80 mm; mẫu đúng khổ không đổi lề', () {
      final k58 = _compile(_invoice(PosPrintPaperSizes.k58), _mixed());
      expect(k58.paperSize, PosPrintPaperSizes.k58);
      // (80 − 58) / 2 = 11 mm mỗi bên + lề mặc định của mẫu.
      expect(k58.sidePaddingOn(80)!, greaterThanOrEqualTo(11));
      expect(k58.sidePaddingOn(58), k58.sidePaddingMm);
      expect(k58.frameMarginOn(80), closeTo(k58.frameMarginMm + 11, 0.001));
      final k80 = _compile(_invoice(PosPrintPaperSizes.k80), _mixed());
      expect(k80.sidePaddingOn(80), k80.sidePaddingMm);
      expect(k80.frameMarginOn(80), k80.frameMarginMm);
    });
  });

  group('B22c — mẫu khác khổ', () {
    PosPrintTemplate saved(String paper) => PosPrintTemplate(
          id: 't-$paper',
          name: 'Mẫu riêng $paper',
          documentType: PosPrintDocumentTypes.saleInvoice,
          paperSize: paper,
          htmlContent: PosPrintTemplateV2Codec.encode(
              _invoice(paper).copyWith(blocks: [..._invoice(paper).blocks.take(2)])),
        );

    test('Mẫu K58 đã chọn in trên máy 80 mm: giữ mẫu (không thay âm thầm bằng mặc định)', () {
      final v2 = PosPrintTemplateRuntime.resolveOrPreset(
        template: saved(PosPrintPaperSizes.k58),
        documentType: PosPrintDocumentTypes.saleInvoice,
        paperSize: PosPrintPaperSizes.k80,
        printerProfile: 'sunmi_k80',
      );
      expect(v2.paperSize, PosPrintPaperSizes.k58);
      expect(v2.blocks, hasLength(2));
    });

    test('Mẫu K80 trên máy 58 mm (không vừa giấy) → mẫu mặc định K58', () {
      final v2 = PosPrintTemplateRuntime.resolveOrPreset(
        template: saved(PosPrintPaperSizes.k80),
        documentType: PosPrintDocumentTypes.saleInvoice,
        paperSize: PosPrintPaperSizes.k58,
        printerProfile: 'sunmi_k58',
      );
      expect(v2.paperSize, PosPrintPaperSizes.k58);
      expect(v2.blocks.length, greaterThan(2));
    });
  });
}
