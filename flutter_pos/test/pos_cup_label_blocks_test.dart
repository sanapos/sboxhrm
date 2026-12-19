// Tem ly bản Android 6: mẫu khối (soạn ở «Mẫu in → Tem báo bếp») in ra GIỐNG HỆT ảnh xem trước của màn thiết lập.
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sbox_pos/models/pos_label_design.dart';
import 'package:sbox_pos/models/pos_print_template.dart';
import 'package:sbox_pos/models/pos_print_template_v2.dart';
import 'package:sbox_pos/utils/pos_cup_label_print.dart';
import 'package:sbox_pos/utils/pos_label_design_presets.dart';
import 'package:sbox_pos/utils/pos_label_design_store.dart';
import 'package:sbox_pos/utils/pos_label_printer_settings.dart';
import 'package:sbox_pos/utils/pos_label_renderer.dart';
import 'package:sbox_pos/utils/pos_print_template_compiler.dart';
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

/// Dữ liệu một tem ly lúc bán (các trường giống _cupDataList).
Map<String, String> _cupData() => {
      ...posPrintSampleData(documentType: PosPrintDocumentTypes.kitchenLabel),
      'Ten_Hang_Hoa': 'Trà sữa trân châu đường đen',
      'So_Luong': '2/3',
      'Don_Vi_Tinh': 'Size L',
      'Ghi_Chu': '+ Trân châu x2\n+ Thạch\nÍt đá',
      'Topping': '+ Trân châu x2, Thạch',
      'Ghi_Chu_Mon': 'Ít đá',
      'Ten_Ban': 'Bàn 7',
      'Ma_Don_Hang': 'HD181220260009',
    };

void main() {
  for (final paper in [PosPrintPaperSizes.label50x30, PosPrintPaperSizes.label40x30]) {
    testWidgets('Mẫu khối $paper: tem in = ảnh xem trước màn thiết lập', (tester) async {
      await tester.runAsync(() async {
        await _loadFonts();
        final v2 = PosPrintTemplateV2Presets.build(
          documentType: PosPrintDocumentTypes.kitchenLabel,
          paperSize: paper,
          printerProfile: PosPrintPrinterProfiles.sunmiK80,
          name: 'Tem ly',
        );
        final tpl = PosPrintTemplate(
          id: 't1',
          name: 'Tem ly',
          documentType: PosPrintDocumentTypes.kitchenLabel,
          paperSize: paper,
          htmlContent: PosPrintTemplateV2Codec.encode(v2),
          isDefault: true,
        );
        // Bộ đọc mẫu chuyển trong bộ nhớ nhưng vẫn giữ mẫu khối gốc để in.
        final mem = posLabelConvertInMemory(tpl);
        expect(PosLabelDesign.isDesign(mem.htmlContent), isTrue);
        final blocks = posLabelBlocksOf(mem);
        expect(blocks, isNotNull);

        final data = _cupData();
        // Màn «Mẫu in → Tem báo bếp» (PosPrintExactPreview): bộ vẽ khối, lề / cỡ chữ mặc định.
        final preview = await PosLabelRenderer.renderCompiledLabel(
          output: PosPrintTemplateCompiler.compile(
            template: v2,
            data: data,
            lineItems: [
              {
                for (final k in const ['Ten_Hang_Hoa', 'So_Luong', 'Don_Vi_Tinh', 'Ghi_Chu', 'Don_Gia', 'Ma_Hang', 'Ma_Vach'])
                  k: data[k] ?? '',
              },
            ],
          ),
          widthMm: PosPrintPaperSizes.widthMm(v2.paperSize),
          heightMm: PosPrintPaperSizes.heightMm(v2.paperSize),
        );
        final printed = await renderCupLabelForPrint(
          PosLabelDesignForPrint(PosLabelDesign.tryParse(mem.htmlContent)!, blocks: blocks),
          data,
          // Lề trái máy tem mặc định (3 mm) không được dời / thu nhỏ mẫu khối.
          shiftRightMm: const PosLabelPrinterSettings().designShiftRightMm,
        );
        expect(printed.widthPx, preview.widthPx);
        expect(printed.heightPx, preview.heightPx);
        expect(printed.raster, preview.raster, reason: 'tem in phải trùng từng điểm với ảnh xem trước');
        // Máy tem chỉnh «Lề trái» 5 mm (bù máy lệch trái) → dời 2 mm, khác ảnh xem trước.
        final calibrated = await renderCupLabelForPrint(
          PosLabelDesignForPrint(PosLabelDesign.tryParse(mem.htmlContent)!, blocks: blocks),
          data,
          shiftRightMm: const PosLabelPrinterSettings(marginLeftMm: 5).designShiftRightMm,
        );
        expect(calibrated.raster, isNot(equals(preview.raster)));
        // Trước đây đi qua bộ chuyển xấp xỉ → khác mẫu.
        final viaConverter = await renderCupLabelForPrint(
            PosLabelDesignForPrint(PosLabelDesign.tryParse(mem.htmlContent)!), data);
        expect(viaConverter.raster, isNot(equals(preview.raster)));
      });
    });
  }

  testWidgets('Mẫu soạn bằng trình soạn tem: vẫn vẽ bằng bộ vẽ trình soạn', (tester) async {
    await tester.runAsync(() async {
      await _loadFonts();
      final d = PosLabelDesignPresets.forType(PosPrintDocumentTypes.kitchenLabel).first.build(50, 30);
      final tpl = PosPrintTemplate(
        id: 't2',
        name: d.name ?? 'Tem',
        documentType: PosPrintDocumentTypes.kitchenLabel,
        paperSize: PosPrintPaperSizes.label50x30,
        htmlContent: d.encode(),
      );
      expect(posLabelBlocksOf(tpl), isNull);
      final data = _cupData();
      final printed = await renderCupLabelForPrint(PosLabelDesignForPrint(d), data);
      expect(printed.widthPx, (50 * 203 / 25.4).round());
      expect(PosLabelRenderer.hasEnoughInk(printed.raster), isTrue);
    });
  });
}
