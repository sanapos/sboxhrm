import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zkteco_flutter_client/models/pos_label_design.dart';
import 'package:zkteco_flutter_client/models/pos_print_template.dart';
import 'package:zkteco_flutter_client/utils/pos_label_design_painter.dart';

/// Khách báo: tên dài quá khổ tem không xuống dòng mà mất chữ.
void main() {
  const longName = 'Trà sữa trân châu đường đen kem cheese thêm thạch dừa pudding size lớn ít đá';
  const longStore = 'Cửa hàng tạp hóa Hải Sản Thủy Liên Phát chi nhánh Thủ Đức';
  PosLabelElement el(String text, {double y = 2, double h = 5, double w = 44, int lines = 1, double size = 9,
          bool shrink = true, bool grow = true, bool invert = false}) =>
      PosLabelElement(
          id: '$text$y', type: PosLabelElementType.text, x: 3, y: y, w: w, h: h, text: text, fontSize: size,
          maxLines: lines, autoShrink: shrink, growDown: grow, invert: invert, align: PosLabelAlign.center);
  PosLabelDesign d(List<PosLabelElement> e) => PosLabelDesign(
      documentType: PosPrintDocumentTypes.barcodeLabel, widthMm: 50, heightMm: 30, elements: e);
  const data = {'Ten_Hang_Hoa': longName, 'Ten_Cua_Hang': longStore, 'Don_Gia': '45.000', 'Ma_Hang': 'SP0012'};
  final cases = <String, PosLabelDesign>{
    'a_1dong_trong_duoi': d([el('{Ten_Hang_Hoa}'), el('{Don_Gia} đ', y: 23)]),
    'b_1dong_sat_duoi': d([el('{Ten_Hang_Hoa}'), el('{Ma_Hang}', y: 7), el('{Don_Gia} đ', y: 23)]),
    'c_2dong_sat_duoi': d([el('{Ten_Hang_Hoa}', lines: 2, h: 7), el('{Ma_Hang}', y: 9), el('{Don_Gia} đ', y: 23)]),
    'd_2dong_tat_thu_nho': d([el('{Ten_Hang_Hoa}', lines: 2, h: 7, shrink: false), el('{Ma_Hang}', y: 9)]),
    'e_ten_cua_hang': d([el('{Ten_Cua_Hang}', w: 30, lines: 2), el('{Ten_Hang_Hoa}', y: 8, lines: 2, h: 8), el('{Don_Gia} đ', y: 23)]),
    'f_in_hoa': d([el('{Ten_Cua_Hang_In_Hoa}', w: 30, lines: 2), el('{Ten_Hang_Hoa}', y: 8, lines: 2, h: 8), el('{Don_Gia} đ', y: 23)]),
    'g_nen_den': d([el('{Ten_Hang_Hoa}', h: 9, invert: true)]),
  };

  Future<void> fonts() async {
    final fl = FontLoader('BeVietnamPro');
    for (final f in ['Regular', 'Bold']) {
      fl.addFont(Future.value(ByteData.view(File('assets/fonts/BeVietnamPro-$f.ttf').readAsBytesSync().buffer)));
    }
    await fl.load();
  }

  /// Số hàng điểm có mực trong khoảng [from]..[to] mm.
  Future<int> ink(PosLabelDesign des, double from, double to, [Map<String, String> m = data]) async {
    final r = await PosLabelDesignPainter.renderRowRaster(des, [m]);
    final bpr = (r.widthPx + 7) ~/ 8;
    var rows = 0;
    for (var y = (from * 203 / 25.4).round(); y < (to * 203 / 25.4).round() && y < r.heightPx; y++) {
      if (r.raster.sublist(y * bpr, (y + 1) * bpr).any((b) => b != 0)) rows++;
    }
    return rows;
  }

  testWidgets('Ô 1 dòng: tên dài xuống dòng vào chỗ trống; tên ngắn và số tiền giữ một dòng', (tester) async {
    await tester.runAsync(() async {
      await fonts();
      expect(await ink(cases['a_1dong_trong_duoi']!, 7.4, 22), greaterThan(8), reason: 'phải có dòng 2, 3');
      expect(await ink(cases['a_1dong_trong_duoi']!, 7.4, 22, {...data, 'Ten_Hang_Hoa': 'Trà đào'}), 0);
      final price = d([el('{Don_Gia} đ', w: 14, size: 12)]);
      expect(await ink(price, 7.4, 29, {'Don_Gia': '1.250.000'}), 0, reason: 'không xuống dòng giữa số tiền');
    });
  });

  testWidgets('Phần tử ngay dưới không bị chữ dài đè lên', (tester) async {
    await tester.runAsync(() async {
      await fonts();
      for (final k in ['b_1dong_sat_duoi', 'd_2dong_tat_thu_nho']) {
        final only = d([cases[k]!.elements.first, el(' ', y: 9)]);
        final noGrow = only.copyWith(elements: [only.elements.first.copyWith(growDown: false)]);
        final e = only.elements.first;
        expect(await ink(noGrow, e.y + e.h + 0.2, 29), 0, reason: k);
      }
    });
  });

  test('Tên cửa hàng in hoa: dữ liệu để trống / gõ thường vẫn ra tên', () {
    expect(PosLabelDesignPainter.resolve('{Ten_Cua_Hang_In_Hoa}', {'Ten_Cua_Hang': 'Quán Ưu', 'Ten_Cua_Hang_In_Hoa': ''}),
        'QUÁN ƯU');
    expect(PosLabelDesignPainter.resolve('{ten_cua_hang_in_hoa}', {'Ten_Cua_Hang': 'Quán Ưu'}), 'QUÁN ƯU');
    expect(PosLabelDesignPainter.resolve('{ten_cua_hang}', {'Ten_Cua_Hang': 'Quán Ưu'}), 'Quán Ưu');
    expect(PosLabelDesignPainter.resolve('{Khong_Co}', {'Ten_Cua_Hang': 'Quán Ưu'}), '');
  });

  testWidgets('Xuất ảnh tem tên dài (SBOX_LABEL_PNG_DIR)', (tester) async {
    final dir = Platform.environment['SBOX_LABEL_PNG_DIR'];
    if (dir == null || dir.isEmpty) return;
    await tester.runAsync(() async {
      await fonts();
      for (final c in cases.entries) {
        final png = await PosLabelDesignPainter.renderPng(c.value, data, pxPerMm: 8);
        File('$dir/${c.key}.png').writeAsBytesSync(png!);
      }
    });
  });
}
