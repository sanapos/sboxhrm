import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zkteco_flutter_client/models/pos_print_template.dart';
import 'package:zkteco_flutter_client/models/pos_print_template_v2.dart';
import 'package:zkteco_flutter_client/models/pos_sale_order.dart';
import 'package:zkteco_flutter_client/utils/pos_print_template_compiler.dart';
import 'package:zkteco_flutter_client/utils/pos_print_template_runtime.dart';
import 'package:zkteco_flutter_client/utils/pos_print_template_v2_codec.dart';
import 'package:zkteco_flutter_client/utils/pos_print_template_v2_presets.dart';
import 'package:zkteco_flutter_client/utils/pos_receipt_layout.dart';
import 'package:zkteco_flutter_client/utils/pos_sunmi_native_print.dart';
import 'package:zkteco_flutter_client/utils/pos_thermal_bitmap.dart';
import 'package:zkteco_flutter_client/utils/pos_thermal_printer_service.dart';
import 'package:zkteco_flutter_client/utils/pos_thermal_printer_settings.dart';
import 'package:zkteco_flutter_client/widgets/pos/pos_print_template_tools.dart';
import 'package:zkteco_flutter_client/widgets/pos/pos_print_template_v2_editor.dart';

/// Danh sách món trên hóa đơn in. Khách báo các món in sát nhau, tên hai dòng lẫn với món kế, không kẻ, không số thứ tự
/// → mẫu chuẩn đánh số, kẻ mảnh và giãn dòng; cửa hàng chọn được «Kẻ bảng» hoặc tắt trong màn soạn mẫu.
void main() {
  const longName = 'Bún bò Huế đặc biệt giò heo chả cua';

  PosSaleOrder order({int extra = 0, String extraName = 'Món thêm'}) {
    Map<String, dynamic> l(String id, String name, double qty, double price, {String? note, double disc = 0}) => {
          'productId': id, 'productName': name, 'qty': qty, 'unitPrice': price,
          'lineTotal': qty * price - disc, 'discountAmount': disc, 'lineNote': note,
        };
    final lines = [
      l('a', 'Cà phê sữa đá', 2, 35000, note: 'Ít đường'),
      l('b', longName, 3, 65000),
      l('c', 'Khăn lạnh', 4, 3000),
      l('d', 'Bia Tiger lon', 12, 25000, disc: 30000),
      for (var i = 0; i < extra; i++) l('x$i', '$extraName ${i + 1}', 1, 1000),
    ];
    final total = lines.fold<double>(0, (s, x) => s + (x['lineTotal'] as double));
    return PosSaleOrder.fromJson({
      'id': 'o', 'orderNo': 'HD291220260001', 'saleDate': '2026-12-29T11:38:00Z',
      'total': total, 'paidAmount': total, 'subTotal': total, 'lines': lines,
    });
  }

  PosPrintTemplateV2 invoice(String paper, [PosPrintBlock Function(PosPrintBlock b)? change]) {
    final t = PosPrintTemplateV2Presets.build(
        documentType: PosPrintDocumentTypes.saleInvoice, paperSize: paper, printerProfile: 'generic');
    if (change == null) return t;
    return t.copyWith(blocks: [
      for (final b in t.blocks) b.type == PosPrintBlockType.lineItems ? change(b) : b,
    ]);
  }

  PosPrintBlock off(PosPrintBlock b) =>
      b.copyWith(itemNumbers: false, itemRule: PosPrintItemRule.none, itemGap: 0);

  PosPrintCompiledOutput compile(PosPrintTemplateV2 t, {PosSaleOrder? o}) =>
      PosPrintTemplateRuntime.compileSaleOrder(template: t, order: o ?? order(), storeName: 'QA');

  List<PosReceiptImageLine> imageLines(PosPrintCompiledOutput out) =>
      [for (final s in out.steps) compiledStepToImageLine(s)].whereType<PosReceiptImageLine>().toList();

  List<String> numbers(PosPrintCompiledOutput out) => [
        for (final l in imageLines(out))
          if (l.cell?.no != null) l.cell!.no!,
      ];

  Future<void> loadFont() async {
    final fl = FontLoader('BeVietnamPro');
    for (final f in ['Regular', 'Bold']) {
      fl.addFont(Future.value(ByteData.view(File('assets/fonts/BeVietnamPro-$f.ttf').readAsBytesSync().buffer)));
    }
    await fl.load();
  }

  /// Vẽ hóa đơn: lưới điểm mực, vị trí từng dòng, các dòng.
  Future<({List<List<bool>> ink, List<({int line, double top, double height})> rows, List<PosReceiptImageLine> lines})>
      draw(PosPrintTemplateV2 t, {PosSaleOrder? o}) async {
    final dots = PosThermalBitmapEncoder.paperDots(t.paperSize == 'K58' ? 58 : 80);
    final lines = imageLines(compile(t, o: o));
    final p = (await PosThermalBitmapEncoder.receiptPreview(lines, paperDots: dots))!;
    final img = (await (await ui.instantiateImageCodec(p.png)).getNextFrame()).image;
    expect(img.width, dots);
    final px = (await img.toByteData(format: ui.ImageByteFormat.rawRgba))!.buffer.asUint8List();
    final ink = [
      for (var y = 0; y < img.height; y++)
        [
          for (var x = 0; x < dots; x++)
            0.299 * px[(y * dots + x) * 4] + 0.587 * px[(y * dots + x) * 4 + 1] + 0.114 * px[(y * dots + x) * 4 + 2] <
                160,
        ],
    ];
    return (ink: ink, rows: p.rows, lines: lines);
  }

  int blankRows(List<List<bool>> ink, int from, int step) {
    var n = 0;
    for (var y = from + step; y >= 0 && y < ink.length && !ink[y].contains(true); y += step) {
      n++;
    }
    return n;
  }

  test('Hóa đơn chuẩn: món nào cũng có số, tên / SL / tiền giữ nguyên', () {
    for (final paper in ['K80', 'K58']) {
      final out = compile(invoice(paper));
      expect(numbers(out), ['', '1.', '2.', '3.', '4.'], reason: paper);
      final rows = out.steps.whereType<PosPrintCompiledSaleRow>().toList();
      expect(rows.map((r) => r.name).skip(1), ['Cà phê sữa đá', longName, 'Khăn lạnh', 'Bia Tiger lon']);
      expect(rows.map((r) => r.qty).skip(1), ['2', '3', '4', '12']);
      // Ghi chú, giảm giá thuộc món phía trên: không đánh số, không kẻ chen giữa.
      final subs = imageLines(out).where((l) => l.cell?.sub ?? false).toList();
      expect(subs.map((l) => l.text.trim()), ['Ít đường', 'Giảm giá: 30.000']);
      expect(subs.any((l) => l.cell!.top || l.cell!.no != null), isFalse);
    }
  });

  testWidgets('Khoảng trống giữa hai món rộng gấp đôi khoảng trống giữa hai dòng của một tên, có nét kẻ ở giữa',
      (tester) async {
    await tester.runAsync(() async {
      await loadFont();
      for (final paper in ['K80', 'K58']) {
        final d = await draw(invoice(paper));
        final firsts = [
          for (final r in d.rows)
            if (RegExp(r'^\d').hasMatch(d.lines[r.line].cell?.no ?? '')) r,
        ];
        expect(firsts, hasLength(4));
        var minBetween = 1 << 20;
        for (final r in firsts) {
          final y = r.top.round();
          // Nét đứt 4 điểm mực, 4 điểm trống suốt bề ngang.
          final n = d.ink[y].where((v) => v).length;
          expect(n / d.ink[y].length, inInclusiveRange(.4, .6), reason: '$paper: thiếu nét kẻ ở hàng điểm $y');
          expect(d.ink[y + 1], d.ink[y], reason: 'nét kẻ dày 2 điểm cho máy in nhiệt ra rõ');
          expect(d.ink[y + 2].contains(true), isFalse, reason: 'nét kẻ phải mảnh hơn đường kẻ khối (3 điểm)');
          final up = blankRows(d.ink, y, -1);
          final down = blankRows(d.ink, y + 1, 1);
          expect(up, greaterThanOrEqualTo(5), reason: '$paper: chữ món trên dính nét kẻ');
          expect(down, greaterThanOrEqualTo(5), reason: '$paper: chữ món dưới dính nét kẻ');
          if (up + down < minBetween) minBetween = up + down;
        }
        // Khoảng trống lớn nhất bên trong tên hai dòng.
        final long = d.rows.firstWhere((r) => d.lines[r.line].text == longName);
        var inside = 0;
        var run = 0;
        var seen = false;
        for (var y = long.top.round() + 1; y < (long.top + long.height).round(); y++) {
          if (d.ink[y].contains(true)) {
            if (seen && run > inside) inside = run;
            seen = true;
            run = 0;
          } else {
            run++;
          }
        }
        expect(long.height, greaterThan(50 * (paper == 'K58' ? .8 : 1)), reason: 'tên phải xuống hai dòng');
        expect(minBetween, greaterThanOrEqualTo(inside * 2), reason: '$paper: giữa món $minBetween, trong tên $inside');
      }
    });
  });

  testWidgets('Kẻ bảng: nét dọc liền từ trên xuống dưới, chữ không dính nét', (tester) async {
    await tester.runAsync(() async {
      await loadFont();
      for (final paper in ['K80', 'K58']) {
        for (final numbered in [true, false]) {
          final d = await draw(
              invoice(paper, (b) => b.copyWith(itemRule: PosPrintItemRule.grid, itemNumbers: numbered, itemGap: 0)));
          final table = d.rows.where((r) => d.lines[r.line].cell != null).toList();
          final top = table.first.top.round();
          final bottom = (table.last.top + table.last.height).round();
          final bars = [
            for (var x = 0; x < d.ink.first.length; x++)
              if ([for (var y = top; y < bottom; y++) d.ink[y][x]].every((v) => v)) x,
          ];
          // Khung trái, phải + giữa các cột: (số) · tên · SL · đơn giá · thành tiền; mỗi nét dày 2 điểm.
          expect(bars, hasLength((numbered ? 6 : 5) * 2), reason: '$paper đánh số=$numbered: $bars');
          for (var i = 0; i < bars.length; i += 2) {
            expect(bars[i + 1], bars[i] + 1);
            for (final nx in [bars[i] - 1, bars[i] + 2]) {
              if (nx < 0 || nx >= d.ink.first.length) continue;
              final touched = [for (var y = top; y < bottom; y++) d.ink[y][nx]].where((v) => v).length;
              // Chỉ các nét ngang (mỗi món một nét + viền) được chạm nét dọc.
              expect(touched, lessThanOrEqualTo((table.length + 2) * 2), reason: '$paper: chữ dính nét dọc ${bars[i]}');
            }
          }
        }
      }
    });
  });

  testWidgets('Khổ 58 mm, giá chục triệu lẻ: tên món không gãy giữa từ, số lượng và tiền xuống dòng dưới', (tester) async {
    // Không rút gọn thành «k» được nên hai cột tiền chiếm gần hết khổ giấy, cột tên còn chừng 6 chữ: «Lapto / p Dell».
    const laptop = 'Laptop Dell XPS 13 Plus 9320';
    final o = PosSaleOrder.fromJson({
      'id': 'o', 'orderNo': 'HD291220260002', 'saleDate': '2026-12-29T11:38:00Z',
      'total': 91981000, 'paidAmount': 91981000, 'subTotal': 91981000,
      'lines': [
        for (final n in ['Kẹo', laptop])
          {'productId': n, 'productName': n, 'qty': 1, 'unitPrice': 45990500, 'lineTotal': 45990500},
      ],
    });
    await tester.runAsync(() async {
      await loadFont();
      for (final (paper, rule, below) in [
        ('K58', PosPrintItemRule.line, true),
        ('K58', PosPrintItemRule.grid, true),
        ('K80', PosPrintItemRule.line, false),
      ]) {
        final d = await draw(invoice(paper, (b) => b.copyWith(itemRule: rule)), o: o);
        final w = d.ink.first.length;
        ({int line, double top, double height}) row(String name) =>
            d.rows.singleWhere((r) => d.lines[r.line].hasSaleColumns && d.lines[r.line].text == name);
        /// Các dòng chữ có mực trong cột thành tiền (mép phải, chừa viền bảng) của một món.
        List<int> moneyRows(String name) {
          final r = row(name);
          final cell = d.lines[r.line].cell!;
          return [
            for (var y = (r.top + cell.padTop + 3).round(); y < (r.top + r.height - cell.padBottom - 3).round(); y++)
              if (d.ink[y].sublist(w - 70, w - 14).contains(true)) y,
          ];
        }

        final short = row('Kẹo'), long = row(laptop);
        final textLine = d.lines[long.line].fontSize * 1.3;
        final reason = '$paper $rule';
        // Tên vừa cột thì vẫn chung một dòng với tiền.
        expect(moneyRows('Kẹo').first - short.top, lessThan(textLine), reason: reason);
        if (below) {
          expect(long.height - short.height, closeTo(textLine, textLine * 0.35), reason: '$reason: một dòng tên + một dòng số');
          expect(moneyRows(laptop).first - long.top, greaterThan(textLine), reason: '$reason: tiền nằm dòng dưới');
        } else {
          expect(moneyRows(laptop).first - long.top, lessThan(textLine), reason: reason);
        }
        // Kẻ bảng: bỏ nét dọc giữa các cột số (cắt ngang tên), chỉ còn viền và nét sau số thứ tự.
        if (rule == PosPrintItemRule.grid) {
          final from = long.top.round() + 3, to = (long.top + long.height).round() - 3;
          final bars = [
            for (var x = 0; x < w; x++)
              if ([for (var y = from; y < to; y++) d.ink[y][x]].every((v) => v) &&
                  (x == 0 || ![for (var y = from; y < to; y++) d.ink[y][x - 1]].every((v) => v)))
                x,
          ];
          expect(bars, hasLength(3), reason: '$bars');
        }
      }
    });
  });

  test('Chế độ chữ khổ 58 mm, giá chục triệu: tên in trọn bề rộng, số xuống dòng dưới', () {
    final layout = PosReceiptLayout.fromMm(58);
    final rows = layout.saleItemRows(
        name: 'Laptop Dell XPS 13 Plus 9320', qty: '1', price: '45.990.500', total: '45.990.500', lead: '1. ');
    expect(rows, ['1. Laptop Dell XPS 13 Plus 9320', '1 45.990.500 45.990.500'.padLeft(layout.chars)]);
    // Số chạm bề rộng cột vẫn cách nhau.
    expect(layout.saleItemRows(name: 'Panadol', qty: '3', price: '125,5k', total: '376,5k').single, endsWith(' 3 125,5k 376,5k'));
    // Giá thường: tiền vẫn cùng dòng với tên.
    final usual = layout.saleItemRows(name: 'Cà phê sữa đá Sài Gòn', qty: '2', price: '35k', total: '70k', lead: '2. ');
    expect(usual.first, allOf(startsWith('2. Cà phê'), endsWith('70k')));
    expect(usual.skip(1).every((r) => r.startsWith('   ') && !r.contains('70k')), isTrue);
  });

  test('Mẫu cửa hàng lưu từ trước tự có số, kẻ, giãn dòng; đã tắt thì giữ nguyên sau khi lưu', () {
    // Đúng dạng JSON đang nằm trên máy chủ: khối lineItems chưa có ba mục mới.
    const saved = '<!--POS_TEMPLATE_V2-->\n{"version":1,"paperSize":"K80","printerProfile":"sunmi_k80",'
        '"documentType":"SaleInvoice","name":"HĐ K80","stdRev":2,"blocks":[{"type":"divider"},{"type":"lineItems",'
        '"showColumnHeader":true,"style":{"fontSize":24}},{"type":"divider"},{"type":"totals","fields":["Tong_Cong"]}]}';
    final old = PosPrintTemplateV2Codec.tryParse(saved)!;
    expect(numbers(compile(old)), ['', '1.', '2.', '3.', '4.']);
    final first = imageLines(compile(old)).firstWhere((l) => l.cell?.no == '1.').cell!;
    expect((first.top, first.padTop), (true, 6));

    final json = PosPrintTemplateV2Codec.encode(invoice('K80', off));
    final kept = PosPrintTemplateV2Codec.tryParse(json)!;
    final block = kept.blocks.firstWhere((b) => b.type == PosPrintBlockType.lineItems);
    expect((block.itemNumbers, block.itemRule, block.itemGap), (false, PosPrintItemRule.none, 0));
    expect(imageLines(compile(kept)).where((l) => l.cell != null), isEmpty);

    // Chưa chọn gì thì không ghi vào mẫu — đổi mẫu chuẩn sau này cửa hàng vẫn được hưởng.
    expect(PosPrintTemplateV2Codec.encode(invoice('K80')), isNot(contains('itemRule')));
  });

  test('Tem và phiếu bếp không bị đánh số / kẻ thêm', () {
    const block = PosPrintBlock(type: PosPrintBlockType.lineItems, itemNumbers: true, itemRule: PosPrintItemRule.grid);
    for (final doc in [PosPrintDocumentTypes.kitchenLabel, PosPrintDocumentTypes.barcodeLabel]) {
      final t = PosPrintTemplateCompiler.itemTableStyle(block, documentType: doc, paperSize: '50x30');
      expect((t.numbers, t.rule, t.gap), (false, PosPrintItemRule.none, 0));
    }
    const plain = PosPrintBlock(type: PosPrintBlockType.lineItems);
    final kitchen = PosPrintTemplateCompiler.itemTableStyle(plain,
        documentType: PosPrintDocumentTypes.kitchenSlip, paperSize: 'K80');
    expect((kitchen.numbers, kitchen.rule, kitchen.gap), (false, PosPrintItemRule.none, 0));
  });

  testWidgets('Sunmi: hóa đơn rất dài cắt nhiều ảnh, không mất dòng tổng', (tester) async {
    await tester.runAsync(() async {
      await loadFont();
      final out = compile(invoice('K80'), o: order(extra: 200, extraName: longName));
      final lines = imageLines(out);
      final parts = await PosSunmiNativePrint.compiledParts(lines, out, paperMm: 80, dots: 576);
      expect(parts.length, greaterThan(1));
      var sum = 0;
      for (final p in parts) {
        final h = (await (await ui.instantiateImageCodec(p.png)).getNextFrame()).image.height;
        expect(h, lessThan(8000), reason: 'ảnh cao quá giới hạn bị cắt đuôi');
        sum += h;
      }
      // Đủ chiều cao mọi dòng cộng lại (trừ phần trắng cuối phiếu).
      var full = 0.0;
      for (var i = 0; i < lines.length; i += 40) {
        final part = lines.sublist(i, i + 40 < lines.length ? i + 40 : lines.length);
        final p = await PosThermalBitmapEncoder.receiptPreview(part, paperDots: 576);
        full += p!.rows.fold<double>(0, (s, r) => s + r.height);
      }
      expect(full, greaterThan(8000), reason: 'bài thử phải dài hơn một ảnh');
      expect(sum, greaterThan(full - 40));
    });
  });

  /// Đọc lệnh ESC/POS chế độ chữ: chữ từng dòng, «~~~» = nét kẻ mảnh, «===» = đường kẻ đậm.
  List<String> readText(List<int> b) {
    final out = <String>[];
    var cur = <int>[];
    void flush() {
      if (cur.isNotEmpty) out.add(utf8.decode(cur, allowMalformed: true));
      cur = [];
    }

    for (var i = 0; i < b.length; i++) {
      if (b[i] == 0x1D && b[i + 1] == 0x76) {
        flush();
        final h = b[i + 6] + b[i + 7] * 256;
        out.add(h == 2 ? '~~~' : '===');
        i += 7 + (b[i + 4] + b[i + 5] * 256) * h;
      } else if (b[i] == 0x1D && b[i + 1] == 0x57) {
        i += 3;
      } else if (b[i] == 0x1D || b[i] == 0x1B) {
        i += b[i + 1] == 0x40 ? 1 : 2;
      } else if (b[i] == 0x0A) {
        flush();
      } else if (b[i] >= 0x20) {
        cur.add(b[i]);
      }
    }
    flush();
    return out;
  }

  test('Chế độ chữ: có số, nét kẻ giữa các món, tên dài ngắt ở khoảng trắng và thụt thẳng dưới tên', () async {
    for (final (paper, chars) in [('K80', 48), ('K58', 32)]) {
      final s = PosThermalPrinterSettings(enabled: true, textMode: PosThermalTextMode.ascii, paperSize: paper);
      for (final bytes in [
        await PosThermalPrinterService.buildCompiledEscPosBytes(compile(invoice(paper)), settings: s),
        // Hóa đơn in không theo mẫu (đường dự phòng).
        await PosThermalPrinterService.buildSaleOrderEscPosBytes(order(), settings: s, storeName: 'QA'),
      ]) {
        final rows = readText(bytes);
        final at = rows.indexWhere((r) => r.startsWith('1. Ca phe sua da'));
        expect(at, greaterThan(0), reason: '$paper\n${rows.join('\n')}');
        expect(rows[at - 1], '~~~');
        expect(rows[at].length, chars);
        expect(rows[at + 1], '     ${rows[at + 1].contains('*') ? '* ' : ''}It duong');
        expect(rows[at + 2], '~~~');
        expect(rows[at + 3], startsWith('2. Bun bo Hue'));
        final joined = [
          rows[at + 3].substring(3).split('  ').first.trim(),
          for (var i = at + 4; rows[i] != '~~~'; i++) rows[i].trim(),
        ];
        expect(joined.join(' '), startsWith('Bun bo Hue dac biet gio heo cha cua'), reason: 'mất chữ hoặc cắt giữa chữ');
        expect(rows[at + 4], startsWith('   '), reason: 'phần tên xuống dòng phải thụt dưới tên');
        expect(rows.where((r) => RegExp(r'^\d\. ').hasMatch(r)), hasLength(4));
      }
    }
  });

  testWidgets('Màn soạn mẫu: bật / tắt số thứ tự, chọn kiểu kẻ, giãn cách', (tester) async {
    var block = const PosPrintBlock(type: PosPrintBlockType.lineItems);
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: StatefulBuilder(
          builder: (context, set) => SizedBox(
            width: 320,
            child: PosPrintItemTableEditor(
              block: block,
              paperSize: 'K80',
              documentType: PosPrintDocumentTypes.saleInvoice,
              readOnly: false,
              onChanged: (b) => set(() => block = b),
            ),
          ),
        ),
      ),
    ));
    expect(tester.takeException(), isNull);
    expect(tester.widget<Switch>(find.byType(Switch)).value, isTrue, reason: 'hiện đúng mẫu chuẩn đang áp dụng');
    await tester.tap(find.text('Đánh số thứ tự món'));
    await tester.pump();
    await tester.tap(find.text('Kẻ bảng'));
    await tester.pump();
    expect((block.itemNumbers, block.itemRule, block.itemGap), (false, PosPrintItemRule.grid, null));
    await tester.tapAt(tester.getTopRight(find.byType(Slider)) + const Offset(-30, 24));
    await tester.pump();
    expect(block.itemGap, greaterThan(30));
  });

  testWidgets('Màn soạn mẫu: tem không hiện phần kẻ bảng', (tester) async {
    tester.view.physicalSize = const Size(1600, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    for (final (doc, paper, profile, shown) in [
      (PosPrintDocumentTypes.saleInvoice, 'K80', PosPrintPrinterProfiles.sunmiK80, true),
      (PosPrintDocumentTypes.kitchenLabel, PosPrintPaperSizes.label50x30, PosPrintPrinterProfiles.sunmiK80, false),
    ]) {
      await tester.pumpWidget(MaterialApp(
        key: ValueKey(doc),
        home: Scaffold(
          body: PosPrintTemplateV2Editor(
            template: PosPrintTemplateV2(
              paperSize: paper,
              printerProfile: profile,
              documentType: doc,
              blocks: const [PosPrintBlock(type: PosPrintBlockType.lineItems)],
            ),
            compact: false,
            onChanged: (_) {},
          ),
        ),
      ));
      for (var i = 0; i < 5; i++) {
        await tester.pump(const Duration(milliseconds: 200));
      }
      expect(find.byType(PosPrintItemTableEditor), shown ? findsOneWidget : findsNothing, reason: doc);
    }
  });

  testWidgets('Màn soạn mẫu ở cửa sổ thấp: danh sách khối còn chỗ, nút thêm khối cuộn tới được', (tester) async {
    tester.view.physicalSize = const Size(1093, 505); // laptop 1366×768 phóng 125%
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    var tpl = const PosPrintTemplateV2(
      paperSize: 'K80',
      printerProfile: PosPrintPrinterProfiles.sunmiK80,
      documentType: PosPrintDocumentTypes.saleInvoice,
      blocks: [PosPrintBlock(type: PosPrintBlockType.lineItems), PosPrintBlock(type: PosPrintBlockType.totals)],
    );
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: PosPrintTemplateV2Editor(template: tpl, compact: false, onChanged: (v) => tpl = v),
      ),
    ));
    for (var i = 0; i < 5; i++) {
      await tester.pump(const Duration(milliseconds: 200));
    }
    expect(tester.takeException(), isNull);
    expect(tester.getSize(find.byType(ReorderableListView)).height, greaterThan(80));
    final spacer = find.widgetWithText(ActionChip, 'Khoảng trống');
    await tester.ensureVisible(spacer);
    await tester.pump();
    await tester.tap(spacer.hitTestable());
    await tester.pump();
    expect(tpl.blocks.last.type, PosPrintBlockType.spacer);
  });
}
