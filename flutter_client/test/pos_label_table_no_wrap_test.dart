import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zkteco_flutter_client/models/pos_label_design.dart';
import 'package:zkteco_flutter_client/utils/pos_label_design_painter.dart';

/// Tem ly: số bàn không được tách khỏi chữ «Bàn» khi dòng cuối phải xuống hàng.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    // Font thật của app — font mặc định của test vẽ ô vuông, chữ rộng gần gấp đôi.
    final fl = FontLoader('BeVietnamPro');
    for (final f in ['Regular', 'Bold']) {
      fl.addFont(Future.value(ByteData.view(File('assets/fonts/BeVietnamPro-$f.ttf').readAsBytesSync().buffer)));
    }
    await fl.load();
  });
  test('số bàn dính với chữ đứng trước, phần còn lại của dòng giữ nguyên', () {
    String line(String table) => PosLabelDesignPainter.glueTableNo(
        PosLabelDesignPainter.resolve('{Ten_Ban}__[{So_Luong}]__{Don_Gia}₫',
            {'Ten_Ban': table, 'So_Luong': '1/2', 'Don_Gia': '69.000'}),
        {'Ten_Ban': table});
    expect(line('Trong nhà · Bàn 4'), 'Trong nhà · Bàn\u00A04__[1/2]__69.000₫');
    expect(line('Sân 12A'), 'Sân\u00A012A__[1/2]__69.000₫');
    expect(line('Mang đi'), 'Mang đi__[1/2]__69.000₫');
    expect(PosLabelDesignPainter.glueTableNo('Trà đào 500ml', const {}), 'Trà đào 500ml');
  });

  test('mọi cỡ chữ của mẫu tem: dòng xuống hàng không kết thúc bằng chữ «Bàn»', () {
    const data = {'Ten_Ban': 'Trong nhà · Bàn 4', 'So_Luong': '1/2', 'Don_Gia': '69.000'};
    var wrapped = 0;
    for (final size in [5.0, 6.3, 7.0, 8.0, 9.0, 10.5, 12.0]) {
      for (final maxLines in [1, 2, 3]) {
        for (final h in [4.0, 6.0, 8.0]) {
          final e = PosLabelElement(
              id: 't', type: PosLabelElementType.text, x: 2, y: 20, w: 46, h: h, fontSize: size, bold: true,
              maxLines: maxLines, text: '{Ten_Ban}__[{So_Luong}]__{Don_Gia}₫');
          final lines = PosLabelDesignPainter.textLines(e, data);
          expect(lines.join(' ').replaceAll('\u00A0', ' '), 'Trong nhà · Bàn 4__[1/2]__69.000₫',
              reason: 'cỡ $size, $maxLines dòng, cao $h: $lines');
          if (lines.length < 2) continue;
          wrapped++;
          expect(lines.where((l) => l.endsWith('Bàn')), isEmpty, reason: 'cỡ $size, $maxLines dòng, cao $h: $lines');
        }
      }
    }
    expect(wrapped, greaterThan(0));
  });
}
