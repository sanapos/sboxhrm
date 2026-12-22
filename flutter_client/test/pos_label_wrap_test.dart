import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/services.dart';

import 'package:flutter_test/flutter_test.dart';
import 'package:zkteco_flutter_client/models/pos_label_design.dart';
import 'package:zkteco_flutter_client/models/pos_print_template.dart';
import 'package:zkteco_flutter_client/screens/pos/pos_label_designer_screen.dart';
import 'package:zkteco_flutter_client/utils/pos_cup_label_print.dart';
import 'package:zkteco_flutter_client/utils/pos_label_design_painter.dart';
import 'package:zkteco_flutter_client/utils/pos_label_design_presets.dart';
import 'package:zkteco_flutter_client/utils/pos_label_design_store.dart';

/// Tem báo bếp: tên món dài xuống dòng vào chỗ trống phía dưới thay vì bóp chữ nhỏ.
void main() {
  const longName = 'Trà sữa trân châu đường đen kem cheese thêm thạch dừa pudding size lớn ít đá ít ngọt';
  PosLabelDesign cupStd() =>
      PosLabelDesignPresets.forType(PosPrintDocumentTypes.kitchenLabel).first.build(50, 30);
  PosLabelElement nameOf(PosLabelDesign d) => d.elements.firstWhere((e) => e.text == '{Ten_Hang_Hoa}');
  Map<String, String> data({String note = ''}) => {
        'Ten_Ban': 'Bàn 5',
        'So_Luong': '1/2',
        'Ten_Hang_Hoa': longName,
        'Ghi_Chu': note,
        'Ghi_Chu_Mon': note,
        'Topping_Ghi_Chu': note,
        'Ma_Don_Hang': 'DH0012',
        'Gio': '09:30',
        'Ngay': '11/12/2026',
      };

  test('Ghi chú trống → ô tên món được dùng chỗ trống tới dòng mã đơn', () {
    final d = cupStd();
    final name = nameOf(d);
    final room = PosLabelDesignPainter.roomBelowMm(d, name, data());
    expect(room, greaterThan(name.h + 5));
    // Không lấn vào dòng mã đơn / giờ ở đáy tem.
    expect(name.y + room, lessThanOrEqualTo(30 * 0.86));
  });

  test('Có ghi chú → chỉ lấn tới sát ô ghi chú; tắt «Xuống dòng khi dài» / ô 1 dòng → giữ nguyên ô', () {
    final d = cupStd();
    final name = nameOf(d);
    // Ô size + topping + ghi chú ngay dưới tên món (bố cục tem F&B: tên quán / mã đơn + giờ / tên / ghi chú / bàn).
    final noteBox = d.elements.firstWhere((e) => e.text.contains('{Topping_Ghi_Chu}'));
    final withNote = PosLabelDesignPainter.roomBelowMm(d, name, data(note: 'Ít đá'));
    expect(name.y + withNote, lessThanOrEqualTo(noteBox.y));
    // Có size / topping ngay dưới tên → giữ nguyên ô.
    expect(PosLabelDesignPainter.roomBelowMm(d, name, {...data(), 'Topping_Ghi_Chu': '+ Thạch'}), closeTo(name.h, 0.5));
    expect(PosLabelDesignPainter.roomBelowMm(d, name.copyWith(growDown: false), data()), name.h);
    expect(PosLabelDesignPainter.roomBelowMm(d, name.copyWith(maxLines: 1), data()), name.h);
    expect(PosLabelDesignPainter.roomBelowMm(d, name.copyWith(invert: true), data()), name.h);
  });

  test('Khung bao quanh chữ chặn phần lấn', () {
    final name = PosLabelElement(
        id: 'n', type: PosLabelElementType.text, x: 2, y: 2, w: 40, h: 6, text: '{Ten_Hang_Hoa}', maxLines: 2);
    const frame = PosLabelElement(id: 'f', type: PosLabelElementType.box, x: 1, y: 1, w: 44, h: 15, strokeMm: 0.3);
    final d = PosLabelDesign(
        documentType: PosPrintDocumentTypes.kitchenLabel, widthMm: 50, heightMm: 30, elements: [frame, name]);
    final room = PosLabelDesignPainter.roomBelowMm(d, name, data());
    expect(name.y + room, lessThanOrEqualTo(16));
    expect(room, greaterThan(name.h));
  });

  test('Lưu / đọc mẫu: «Xuống dòng khi dài» mặc định bật, mẫu cũ không có khoá cũng bật', () {
    final e = nameOf(cupStd());
    expect(e.growDown, isTrue);
    expect(e.toJson().containsKey('growDown'), isFalse);
    expect(PosLabelElement.fromJson(e.copyWith(growDown: false).toJson()).growDown, isFalse);
    final legacy = Map<String, dynamic>.from(e.toJson())..remove('growDown');
    expect(PosLabelElement.fromJson(legacy).growDown, isTrue);
  });

  test('Trường «Giá bán» có trong tem báo bếp và tem sản phẩm', () {
    for (final t in [PosPrintDocumentTypes.kitchenLabel, PosPrintDocumentTypes.barcodeLabel]) {
      expect(posLabelDesignFields(t), contains(('Don_Gia', 'Giá bán')), reason: t);
    }
  });

  test('Tem báo bếp: 4 mẫu thoáng cho tem 50×30 / 40×30, đủ trường quán cần', () {
    final presets = PosLabelDesignPresets.forType(PosPrintDocumentTypes.kitchenLabel);
    expect(presets.map((p) => p.key), ['k_std', 'k_brand', 'k_size_price', 'k_barcode']);
    final union = StringBuffer();
    for (final p in presets) {
      for (final (w, h) in [(50.0, 30.0), (40.0, 30.0)]) {
        final d = p.build(w, h);
        // Không nhồi: tối đa 7 ô, chữ nhỏ nhất 6 pt ở tem cao 30 mm.
        expect(d.elements.length, lessThanOrEqualTo(7), reason: '${p.key} quá nhiều ô');
        for (final e in d.elements.where((e) => e.type == PosLabelElementType.text)) {
          expect(e.fontSize, greaterThanOrEqualTo(6), reason: '${p.key} ${e.text} chữ quá nhỏ');
        }
      }
      final all = p.build(50, 30).elements.map((e) => e.text).join(' ');
      union.write(all);
      for (final f in ['Ten_Hang_Hoa', 'Don_Gia', 'Ten_Ban', 'So_Luong', 'Don_Vi_Tinh']) {
        expect(all, contains('{$f}'), reason: '${p.key} thiếu $f');
      }
      expect(all.contains('{Topping}') || all.contains('{Topping_Ghi_Chu}'), isTrue, reason: '${p.key} thiếu topping');
    }
    for (final f in ['Ten_Cua_Hang', 'Gio', 'Ngay', 'Ma_Don_Hang', 'Ma_Vach']) {
      expect(union.toString(), contains('{$f}'), reason: 'không mẫu nào có $f');
    }
    expect(posLabelDefaultDesign(PosPrintDocumentTypes.kitchenLabel).name, 'Tem ly chuẩn');
  });

  test('Đổi khổ trong trình soạn: cỡ chữ theo chiều cao, tem hẹp lại thì ô chữ tự thu nhỏ', () {
    final std = PosLabelDesignPresets.forType(PosPrintDocumentTypes.kitchenLabel).first;
    String nameOf(PosLabelDesign d) => d.elements.firstWhere((e) => e.text == '{Ten_Hang_Hoa}').fontSize.toString();
    final d50 = std.build(50, 30).copyWith(elements: [
      for (final e in std.build(50, 30).elements) e.copyWith(autoShrink: false),
    ]);
    final d40 = d50.resizedTo(40, 30);
    expect(nameOf(d40), nameOf(std.build(40, 30)), reason: '50×30 → 40×30 phải giữ cỡ chữ như mẫu dựng sẵn 40×30');
    expect(d40.widthMm, 40);
    expect(d40.elements.where((e) => e.type == PosLabelElementType.text).every((e) => e.autoShrink), isTrue);
    // Tem rộng ra: giữ lựa chọn «Tự thu nhỏ» của người dùng.
    expect(d50.resizedTo(60, 30).elements.any((e) => e.autoShrink), isFalse);
    // Tem thấp đi: chữ nhỏ theo.
    final low = std.build(50, 30).resizedTo(50, 25);
    expect(low.elements.first.fontSize, closeTo(std.build(50, 30).elements.first.fontSize * 25 / 30, 0.06));
    // Bám lưới như trình soạn.
    final snapped = std.build(50, 30).resizedTo(40, 30, snap: (v) => (v / 0.5).roundToDouble() * 0.5);
    expect(snapped.elements.every((e) => (e.x * 2) == (e.x * 2).roundToDouble()), isTrue);
  });

  test('Tem trà sữa 50×30 / 40×30: mã vạch đủ rộng để quét (≥ 2 điểm in mỗi vạch EAN-13)', () {
    for (final p in PosLabelDesignPresets.forType(PosPrintDocumentTypes.kitchenLabel)) {
      for (final (w, h) in [(50.0, 30.0), (40.0, 30.0)]) {
        for (final e in p.build(w, h).elements.where((e) => e.type == PosLabelElementType.barcode)) {
          // EAN-13 + lề trắng ≈ 115 module × 2 điểm ÷ 8 điểm/mm ≈ 29 mm; mã đơn (CODE128 ngắn) cần ít hơn.
          final need = e.text.contains('Ma_Don_Hang') ? 24.0 : 29.0;
          expect(e.w, greaterThanOrEqualTo(need), reason: '${p.key} $w×$h mã vạch ${e.w.toStringAsFixed(1)} mm');
        }
      }
    }
  });

  test('Trường tem báo bếp có đủ tên quán dùng', () {
    final keys = posLabelDesignFields(PosPrintDocumentTypes.kitchenLabel).map((f) => f.$1).toSet();
    expect(keys, containsAll(['Ten_Cua_Hang', 'Ten_Hang_Hoa', 'So_Luong', 'Don_Gia', 'Ngay_Gio_In', 'Ten_Ban',
        'Don_Vi_Tinh', 'Topping', 'Ghi_Chu_Mon', 'Topping_Ghi_Chu', 'Ma_Vach']));
    expect(cupToppingInline('+ Trân châu x2\n+ Thạch\n'), '+ Trân châu x2, Thạch');
    expect(cupToppingInline(''), '');
  });

  test('Lệnh in từ máy chủ: topping / ghi chú tách riêng; máy chủ cũ chỉ có ghi chú gộp', () {
    final split = CupLabelTicket.fromJson({
      'productName': 'Trà sữa',
      'note': '+ Trân châu\nÍt đá',
      'toppings': '+ Trân châu',
      'lineNote': 'Ít đá',
      'barcode': '893',
      'productCode': 'TS01',
    });
    expect(split.toppings, '+ Trân châu');
    expect(split.note, 'Ít đá');
    expect(split.barcode, '893');
    expect(split.productCode, 'TS01');
    final old = CupLabelTicket.fromJson({'productName': 'Trà sữa', 'note': '+ Trân châu\nÍt đá'});
    expect(old.toppings, isNull);
    expect(old.note, '+ Trân châu\nÍt đá');
    // Phiếu chờ in lưu / đọc lại giữ đủ trường.
    final back = CupLabelTicket.fromJson(split.toJson());
    expect(back.toJson(), split.toJson());
    expect(split.withQty('2/3').barcode, '893');
  });

  int inkRows(({dynamic raster, int widthPx, int heightPx}) r, double fromMm, double toMm) {
    final bpr = (r.widthPx + 7) ~/ 8;
    final px = 203 / 25.4;
    var rows = 0;
    for (var y = (fromMm * px).round(); y < (toMm * px).round() && y < r.heightPx; y++) {
      var any = false;
      for (var b = 0; b < bpr && !any; b++) {
        any = (r.raster[y * bpr + b] as int) != 0;
      }
      if (any) rows++;
    }
    return rows;
  }

  testWidgets('In thật: tên dài in xuống phần dưới khi ghi chú trống; tắt tuỳ chọn thì không', (tester) async {
    final d = cupStd();
    final name = nameOf(d);
    final below = name.y + name.h + 0.4;
    final r = await tester.runAsync(() => PosLabelDesignPainter.renderRowRaster(d, [data()]));
    expect(inkRows(r!, below, 30 * 0.84), greaterThan(4), reason: 'tên món phải xuống dòng vào chỗ trống');

    final off = d.copyWith(elements: [
      for (final e in d.elements) identical(e, name) ? e.copyWith(growDown: false) : e,
    ]);
    final r2 = await tester.runAsync(() => PosLabelDesignPainter.renderRowRaster(off, [data()]));
    expect(inkRows(r2!, below, 30 * 0.84), 0, reason: 'tắt thì giữ trong ô như trước');

    // Có ghi chú: tên không lấn đè lên ghi chú (ghi chú vẫn in ở chỗ của nó).
    final r3 = await tester.runAsync(() => PosLabelDesignPainter.renderRowRaster(d, [data(note: '+ Trân châu x2')]));
    expect(inkRows(r3!, below, 30 * 0.84), greaterThan(0));

    // Xuất ảnh để xem bằng mắt (đặt SBOX_LABEL_PNG_DIR).
    final dir = Platform.environment['SBOX_LABEL_PNG_DIR'];
    if (dir != null && dir.isNotEmpty) {
      await tester.runAsync(() async {
        // Font thật để ảnh xem được chữ (test mặc định vẽ ô vuông).
        final fl = FontLoader('BeVietnamPro');
        for (final f in ['Regular', 'Bold']) {
          fl.addFont(Future.value(ByteData.view(File('assets/fonts/BeVietnamPro-$f.ttf').readAsBytesSync().buffer)));
        }
        await fl.load();
        Future<void> save(String n, PosLabelDesign des, Map<String, String> m) async {
          final png = await PosLabelDesignPainter.renderPng(des, m, pxPerMm: 12);
          if (png != null) File('$dir/$n.png').writeAsBytesSync(png);
        }

        await save('1_cu_tat_xuong_dong', off, data());
        await save('2_moi_xuong_dong', d, data());
        await save('3_moi_co_ghi_chu', d, data(note: '+ Trân châu x2, ít ngọt'));
        for (final type in [PosPrintDocumentTypes.kitchenLabel, PosPrintDocumentTypes.barcodeLabel]) {
          for (final p in PosLabelDesignPresets.forType(type)) {
            final m = {
              ...data(note: type == PosPrintDocumentTypes.kitchenLabel ? '+ Trân châu x2\nÍt đá' : ''),
              'Ten_Hang_Hoa': 'Trà sữa trân châu đường đen',
              'Ten_Ban': 'P.VIP 2 - Bàn 5',
              'Ten_Cua_Hang': 'TRÀ SỮA MẪU',
              'Topping': '+ Trân châu x2\n+ Thạch',
              'Ghi_Chu_Mon': 'Ít đá, ít ngọt',
              'Ngay_Gio_In': '09:30 11/12/2026',
              'Don_Gia': '45.000',
              'Don_Vi_Tinh': 'L',
              'Ma_Hang': 'SP0012',
              'Ma_Vach': '8934567890123',
            };
            await save('p_${p.key}_50x30', p.build(50, 30), m);
            await save('p_${p.key}_40x30', p.build(40, 30), m);
            await save('p_${p.key}_40x25', p.build(40, 25), m);
          }
        }
      });
    }
  });

  test('Tem ly chuẩn theo bố cục F&B: TÊN QUÁN / mã đơn + giờ / tên món / ghi chú / bàn__[ly/tổng]__giá', () {
    final d = cupStd();
    final texts = [for (final e in d.elements.where((e) => e.type == PosLabelElementType.text)) e.text];
    expect(texts, [
      '{Ten_Cua_Hang_In_Hoa}',
      '{Ma_Don_Hang} {Gio}',
      '{Ten_Hang_Hoa}',
      '{Don_Vi_Tinh} {Topping_Ghi_Chu}',
      '{Ten_Ban}__[{So_Luong}]__{Don_Gia}₫',
    ]);
    expect(d.elements.where((e) => e.type == PosLabelElementType.line).length, 2);
    // Tên quán in hoa suy từ tên cửa hàng — không cần nạp sẵn trường riêng.
    expect(PosLabelDesignPainter.resolve('{Ten_Cua_Hang_In_Hoa}', {'Ten_Cua_Hang': 'Quán trà Ưu'}), 'QUÁN TRÀ ƯU');
    expect(PosLabelDesignPainter.resolve('{Ten_Cua_Hang_In_Hoa}', {'Ten_Cua_Hang_In_Hoa': 'X'}), 'X');
    expect(
        PosLabelDesignPainter.resolve('{Ten_Ban}__[{So_Luong}]__{Don_Gia}₫',
            {'Ten_Ban': 'Bàn 5', 'So_Luong': '1/2', 'Don_Gia': '49.000'}),
        'Bàn 5__[1/2]__49.000₫');
    // Món 0 đồng: không in «__₫» thừa.
    expect(PosLabelDesignPainter.resolve('{Ten_Ban}__[{So_Luong}]__{Don_Gia}₫', {'Ten_Ban': 'Bàn 5', 'So_Luong': '1/2'}),
        'Bàn 5__[1/2]');
    expect(PosLabelDesignPainter.resolve('{Don_Gia}đ/{Don_Vi_Tinh}', {'Don_Gia': '10.000', 'Don_Vi_Tinh': 'kg'}),
        '10.000đ/kg');
    // Chữ đứng sau trường không bị cắt nhầm.
    expect(PosLabelDesignPainter.resolve('{Ten_Ban} đồng', {}), ' đồng');
    expect(PosLabelDesignPainter.hasContent('{Ten_Cua_Hang_In_Hoa}', {'Ten_Cua_Hang': 'a'}), isTrue);
  });
}
