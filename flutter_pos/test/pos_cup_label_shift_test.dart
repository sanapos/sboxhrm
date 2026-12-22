// Máy tem đặt cuộn tem lệch so với điểm đầu đầu in (tem lệch trái 3–4 mm): tăng «Trái» ở máy tem phải dời được
// cả tem ly mẫu khối đủ xa để chữ canh trái (tên món) không rơi ra ngoài mép tem.
import 'dart:async';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sbox_pos/models/pos_label_design.dart';
import 'package:sbox_pos/models/pos_print_template.dart';
import 'package:sbox_pos/models/pos_print_template_v2.dart';
import 'package:sbox_pos/utils/pos_cup_label_print.dart';
import 'package:sbox_pos/utils/pos_label_design_store.dart';
import 'package:sbox_pos/utils/pos_label_printer_settings.dart';
import 'package:sbox_pos/utils/pos_print_template_renderer.dart';
import 'package:sbox_pos/utils/pos_print_template_v2_codec.dart';
import 'package:sbox_pos/utils/pos_print_template_v2_presets.dart';

Future<void> _loadFonts() async {
  final loader = FontLoader('BeVietnamPro');
  for (final f in ['Regular', 'Medium', 'Bold']) {
    loader.addFont(Future.value(ByteData.sublistView(File('assets/fonts/BeVietnamPro-$f.ttf').readAsBytesSync())));
  }
  await loader.load();
}

/// Cột trái nhất có mực (raster 1 bit, bit 1 = đen, MSB trước).
/// Hàng dưới cùng có mực.
int _lastInkRow(({Uint8List raster, int widthPx, int heightPx}) r) {
  final bpr = (r.widthPx + 7) ~/ 8;
  for (var y = r.heightPx - 1; y >= 0; y--) {
    for (var b = 0; b < bpr; b++) {
      if (r.raster[y * bpr + b] != 0) return y;
    }
  }
  return -1;
}

int _firstInkCol(({Uint8List raster, int widthPx, int heightPx}) r) {
  final bpr = (r.widthPx + 7) ~/ 8;
  var best = r.widthPx;
  for (var y = 0; y < r.heightPx; y++) {
    for (var x = 0; x < best; x++) {
      if (r.raster[y * bpr + (x >> 3)] & (0x80 >> (x & 7)) != 0) {
        best = x;
        break;
      }
    }
  }
  return best;
}

/// Ảnh như tem thật: máy in lệch [offsetDots] sang trái, vẽ khung tem để thấy phần mất.
Future<Uint8List?> _png(({Uint8List raster, int widthPx, int heightPx}) r, int offsetDots) async {
  final w = r.widthPx, h = r.heightPx, bpr = (w + 7) ~/ 8;
  final rgba = Uint8List(w * h * 4);
  for (var y = 0; y < h; y++) {
    for (var x = 0; x < w; x++) {
      final sx = x + offsetDots;
      final ink = sx >= 0 && sx < w && r.raster[y * bpr + (sx >> 3)] & (0x80 >> (sx & 7)) != 0;
      final i = (y * w + x) * 4;
      final v = ink ? 0 : 255;
      rgba[i] = v;
      rgba[i + 1] = v;
      rgba[i + 2] = v;
      rgba[i + 3] = 255;
    }
  }
  final c = Completer<ui.Image>();
  ui.decodeImageFromPixels(rgba, w, h, ui.PixelFormat.rgba8888, c.complete);
  final img = await c.future;
  final bd = await img.toByteData(format: ui.ImageByteFormat.png);
  return bd?.buffer.asUint8List();
}

void main() {
  testWidgets('Tem ly mẫu khối: «Trái» 7–10 mm dời tem 4–7 mm (máy tem lệch trái)', (tester) async {
    await tester.runAsync(() async {
      await _loadFonts();
      final v2 = PosPrintTemplateV2Presets.build(
        documentType: PosPrintDocumentTypes.kitchenLabel,
        paperSize: PosPrintPaperSizes.label50x30,
        printerProfile: PosPrintPrinterProfiles.genericK58,
        name: 'Mẫu in mới',
      );
      final mem = posLabelConvertInMemory(PosPrintTemplate(
        id: 't',
        name: 'Mẫu in mới',
        documentType: PosPrintDocumentTypes.kitchenLabel,
        paperSize: PosPrintPaperSizes.label50x30,
        htmlContent: PosPrintTemplateV2Codec.encode(v2),
        isDefault: true,
      ));
      final loaded = PosLabelDesignForPrint(PosLabelDesign.tryParse(mem.htmlContent)!, blocks: posLabelBlocksOf(mem));
      final data = {
        ...posPrintSampleData(documentType: PosPrintDocumentTypes.kitchenLabel),
        'Ten_Cua_Hang': 'Demo POS',
        'Ma_Don_Hang': 'HD22122026-0004',
        'Gio': '14:02',
        'Ten_Hang_Hoa': 'Cuộn bụng cá hồi bơ',
        'So_Luong': '1',
        'Don_Vi_Tinh': 'Cái',
        'Ghi_Chu': '',
        'Topping': '',
        'Ghi_Chu_Mon': '',
        'Topping_Ghi_Chu': '',
        'Ten_Ban': 'Trong nhà · Bàn 3',
        'Don_Gia': '89.000',
      };
      final dpm = 203 / 25.4;
      Future<({Uint8List raster, int widthPx, int heightPx})> at(double left) => renderCupLabelForPrint(
          loaded, data, shiftRightMm: PosLabelPrinterSettings(marginLeftMm: left).designShiftRightMm);
      final def = await at(3);
      final seven = await at(7);
      final ten = await at(10);
      // Mặc định: lề mẫu 2 mm (giống ảnh xem trước).
      expect(_firstInkCol(def), inInclusiveRange((1.8 * dpm).floor(), (2.6 * dpm).ceil()));
      // «Trái» 7 mm → dời 4 mm; 10 mm → dời 7 mm (trước đây tối đa 3 mm).
      expect(_firstInkCol(seven) - _firstInkCol(def), inInclusiveRange((3.8 * dpm).floor(), (4.2 * dpm).ceil()));
      expect(_firstInkCol(ten) - _firstInkCol(def), inInclusiveRange((6.8 * dpm).floor(), (7.2 * dpm).ceil()));

      // Dòng cuối (bàn__[ly]__giá) sát đáy tem: cách đáy không quá 3 mm (trước đây ở giữa tem, nửa dưới trắng).
      expect(_lastInkRow(def), greaterThan(def.heightPx - (3 * dpm).round()));
      // Món tên dài + topping + ghi chú: vẫn vừa tem, dòng cuối vẫn ở đáy.
      final long = await renderCupLabelForPrint(loaded, {
        ...data,
        'Ten_Hang_Hoa': 'Trà sữa trân châu đường đen kem cheese',
        'Don_Vi_Tinh': 'Size L',
        'Topping_Ghi_Chu': '+ Trân châu x2, Thạch · Ít đá, ít ngọt',
        'So_Luong': '2/5',
        'Ten_Ban': 'P.VIP 2 - Bàn 5',
        'Don_Gia': '45.000',
      });
      expect(_lastInkRow(long), greaterThan(long.heightPx - (3 * dpm).round()));

      final dir = Platform.environment['SBOX_LABEL_PNG_DIR'];
      if (dir != null && dir.isNotEmpty) {
        final off = (3.3 * dpm).round(); // độ lệch đo trên ảnh tem thật (≈3,3 mm)
        for (final (n, r, o) in [('may_tem_mac_dinh', def, off), ('may_tem_trai_7mm', seven, off), ('dung_ra', def, 0), ('ten_dai', long, 0)]) {
          final png = await _png(r, o);
          if (png != null) File('$dir/cup_$n.png').writeAsBytesSync(png);
        }
      }
    });
  });
}
