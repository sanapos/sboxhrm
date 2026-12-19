import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:zkteco_flutter_client/models/pos_print_template.dart';
import 'package:zkteco_flutter_client/models/pos_print_template_v2.dart';
import 'package:zkteco_flutter_client/models/pos_sale_order.dart';
import 'package:zkteco_flutter_client/utils/pos_print_template_compiler.dart';
import 'package:zkteco_flutter_client/utils/pos_print_template_renderer.dart';
import 'package:zkteco_flutter_client/utils/pos_print_template_v2_presets.dart';
import 'package:zkteco_flutter_client/utils/pos_qr_image_decode.dart';
import 'package:zkteco_flutter_client/utils/pos_store_logo.dart';
import 'package:zkteco_flutter_client/utils/pos_thermal_printer_service.dart';
import 'package:zkteco_flutter_client/utils/pos_thermal_printer_settings.dart';
import 'package:zkteco_flutter_client/utils/pos_vietqr_helper.dart';

/// Ghép các ảnh GS v 0 trong dữ liệu ESC/POS thành lưới điểm (true = có mực).
List<List<bool>> _rasterRows(List<int> bytes) {
  final rows = <List<bool>>[];
  for (var i = 0; i + 7 < bytes.length; i++) {
    if (bytes[i] != 0x1D || bytes[i + 1] != 0x76 || bytes[i + 2] != 0x30) continue;
    final wb = bytes[i + 4] + bytes[i + 5] * 256;
    final h = bytes[i + 6] + bytes[i + 7] * 256;
    final body = bytes.sublist(i + 8, i + 8 + wb * h);
    for (var y = 0; y < h; y++) {
      rows.add([
        for (var x = 0; x < wb * 8; x++) (body[y * wb + (x >> 3)] & (0x80 >> (x & 7))) != 0,
      ]);
    }
    i += 7 + wb * h;
  }
  return rows;
}

Uint8List _rowsToPng(List<List<bool>> rows) {
  final im = img.Image(width: rows.first.length, height: rows.length, numChannels: 3);
  for (var y = 0; y < rows.length; y++) {
    for (var x = 0; x < rows[y].length; x++) {
      final v = rows[y][x] ? 0 : 255;
      im.setPixelRgb(x, y, v, v, v);
    }
  }
  return Uint8List.fromList(img.encodePng(im));
}

/// Logo thử: khung đen đặc 200×80 trên nền trong suốt.
String _logoBase64() {
  final im = img.Image(width: 300, height: 120, numChannels: 4);
  img.fillRect(im, x1: 50, y1: 20, x2: 249, y2: 99, color: img.ColorRgba8(10, 40, 160, 255));
  return base64Encode(img.encodePng(im));
}

PosPrintTemplateV2 _tpl(List<PosPrintBlock> blocks) => PosPrintTemplateV2(
      paperSize: PosPrintPaperSizes.k80,
      printerProfile: 'generic',
      documentType: PosPrintDocumentTypes.saleInvoice,
      blocks: blocks,
    );

const _logoBlock = PosPrintBlock(
  type: PosPrintBlockType.image,
  storeLogo: true,
  imageWidthPct: 50,
  style: PosPrintTextStyle(align: PosPrintTextAlign.center),
);

void main() {
  setUp(PosStoreLogo.resetForTest);

  test('khối «Logo cửa hàng» lưu / đọc JSON, không nhúng ảnh vào mẫu', () {
    final json = _logoBlock.copyWith(imageData: 'abc').toJson();
    expect(json['storeLogo'], true);
    expect(json.containsKey('imageData'), isFalse);
    final back = PosPrintBlock.fromJson(Map<String, dynamic>.from(jsonDecode(jsonEncode(json)) as Map));
    expect(back.type, PosPrintBlockType.image);
    expect(back.storeLogo, isTrue);
    expect(back.imageWidthPct, 50);
  });

  test('mẫu hóa đơn mặc định có khối logo ở đầu', () {
    for (final paper in [PosPrintPaperSizes.k80, PosPrintPaperSizes.k58]) {
      final t = PosPrintTemplateV2Presets.build(
        documentType: PosPrintDocumentTypes.saleInvoice,
        paperSize: paper,
        printerProfile: 'generic',
      );
      expect(t.blocks.first.storeLogo, isTrue, reason: paper);
    }
  });

  test('chưa có logo: bill thật không in gì, bản xem trước hiện ô LOGO', () {
    final tpl = _tpl(const [_logoBlock, PosPrintBlock(type: PosPrintBlockType.text, text: 'Xin chào')]);
    final real = PosPrintTemplateCompiler.compile(template: tpl, data: const {}, lineItems: const []);
    expect(real.steps.whereType<PosPrintCompiledImage>(), isEmpty);
    final preview = PosPrintTemplateCompiler.compile(
        template: tpl, data: const {}, lineItems: const [], vietQrImageUrl: 'sample');
    expect(preview.steps.whereType<PosPrintCompiledImage>().single.bytes, PosStoreLogo.placeholderBytes);
  });

  test('có logo: in ra máy in nhiệt (raster) ở đầu bill, giữa khổ, đúng độ rộng', () async {
    PosStoreLogo.setFromBase64(_logoBase64());
    expect(PosStoreLogo.printBytes, isNotNull);
    final out = PosPrintTemplateCompiler.compile(
      template: _tpl(const [_logoBlock]),
      data: const {},
      lineItems: const [],
    );
    final step = out.steps.whereType<PosPrintCompiledImage>().single;
    expect(step.widthFrac, 0.5);
    expect(out.html, contains('data:image/png;base64,'));

    final bytes = await PosThermalPrinterService.buildCompiledEscPosBytes(
      out,
      settings: PosThermalPrinterSettings(enabled: true, textMode: PosThermalTextMode.image, paperSize: '80'),
    );
    final rows = _rasterRows(bytes);
    expect(rows, isNotEmpty);
    final inkCols = <int>[];
    for (final r in rows) {
      for (var x = 0; x < r.length; x++) {
        if (r[x]) inkCols.add(x);
      }
    }
    expect(inkCols, isNotEmpty, reason: 'logo phải có mực trên giấy');
    final minX = inkCols.reduce((a, b) => a < b ? a : b);
    final maxX = inkCols.reduce((a, b) => a > b ? a : b);
    final width = rows.first.length;
    // Logo đặc 2/3 bề ngang ảnh, ảnh rộng 50% khổ → vệt mực ~33% khổ, nằm giữa.
    expect((maxX - minX) / width, inInclusiveRange(0.25, 0.42));
    expect(((minX + maxX) / 2 - width / 2).abs(), lessThan(width * 0.06));
  });

  test('QR tĩnh: bill in ra quét lại đúng mã kèm số tiền', () async {
    final staticQr = PosVietQrHelper.emvPayload(bankBin: '970407', accountNumber: 'AB12CD3400000567')!;
    final order = PosSaleOrder(id: '9a8b7c6d-0000', orderNo: 'HD7', subTotal: 45000, total: 45000, balanceDue: 45000);
    final url = PosVietQrHelper.qrImageUrlForOrder(order, accounts: const [], staticQrPayload: staticQr)!;
    final tpl = PosPrintTemplateV2Presets.build(
      documentType: PosPrintDocumentTypes.saleInvoice,
      paperSize: PosPrintPaperSizes.k80,
      printerProfile: 'generic',
    );
    final out = PosPrintTemplateCompiler.compile(
      template: tpl,
      data: posPrintSampleData(documentType: tpl.documentType),
      lineItems: posPrintSampleLines(),
      vietQrImageUrl: url,
    );
    expect(out.steps.whereType<PosPrintCompiledQr>(), isNotEmpty);
    final bytes = await PosThermalPrinterService.buildCompiledEscPosBytes(
      out,
      settings: PosThermalPrinterSettings(enabled: true, textMode: PosThermalTextMode.image, paperSize: '80'),
    );
    final scanned = posDecodeQrFromImageBytes(_rowsToPng(_rasterRows(bytes)));
    expect(scanned, isNotNull);
    final t = PosVietQrHelper.parseVietQrTransfer(scanned!)!;
    expect(t.account, 'AB12CD3400000567');
    expect(scanned, contains('540545000'));
  });
}
