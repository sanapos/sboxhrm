// Tem ly app chính: mẫu soạn sẵn (trình soạn tem) in ra đúng vị trí như mẫu, không bị «Lề trái» mặc định
// 3 mm của máy tem đẩy sang phải (cột số ly bên phải sát mép).
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zkteco_flutter_client/models/pos_print_template.dart';
import 'package:zkteco_flutter_client/utils/pos_label_design_painter.dart';
import 'package:zkteco_flutter_client/utils/pos_label_design_presets.dart';
import 'package:zkteco_flutter_client/utils/pos_label_printer_settings.dart';
import 'package:zkteco_flutter_client/utils/pos_print_template_renderer.dart';

Future<void> _loadFonts() async {
  final loader = FontLoader('BeVietnamPro');
  for (final f in ['Regular', 'Medium', 'Bold']) {
    loader.addFont(Future.value(ByteData.sublistView(File('assets/fonts/BeVietnamPro-$f.ttf').readAsBytesSync())));
  }
  await loader.load();
}

void main() {
  test('Dời tem ly chỉ theo phần «Lề trái» vượt mặc định 3 mm', () {
    expect(const PosLabelPrinterSettings().designShiftRightMm, 0);
    expect(const PosLabelPrinterSettings(marginLeftMm: 0).designShiftRightMm, 0);
    expect(const PosLabelPrinterSettings(marginLeftMm: 2).designShiftRightMm, 0);
    expect(const PosLabelPrinterSettings(marginLeftMm: 4).designShiftRightMm, 1);
    expect(const PosLabelPrinterSettings(marginLeftMm: 5).designShiftRightMm, 2);
  });

  testWidgets('Máy tem mặc định: tem ly in đúng như mẫu soạn (không dời 3 mm)', (tester) async {
    await tester.runAsync(() async {
      await _loadFonts();
      final d = PosLabelDesignPresets.forType(PosPrintDocumentTypes.kitchenLabel).first.build(50, 30);
      final data = {
        ...posPrintSampleData(documentType: PosPrintDocumentTypes.kitchenLabel),
        'Ten_Hang_Hoa': 'Trà sữa trân châu đường đen',
        'So_Luong': '2/3',
        'Don_Vi_Tinh': 'Size L',
        'Ten_Ban': 'Bàn 7',
      };
      final asDesigned = await PosLabelDesignPainter.renderRowRaster(d, [data]);
      final printed = await PosLabelDesignPainter.renderRowRaster(d, [data],
          shiftRightMm: const PosLabelPrinterSettings().designShiftRightMm);
      expect(printed.raster, asDesigned.raster, reason: 'tem in phải trùng từng điểm với mẫu soạn');
      // Cách cũ: dời đủ «Lề trái» 3 mm → lệch khỏi mẫu.
      final legacy = await PosLabelDesignPainter.renderRowRaster(d, [data],
          shiftRightMm: const PosLabelPrinterSettings().shiftRightMm);
      expect(legacy.raster, isNot(equals(asDesigned.raster)));
    });
  });
}
