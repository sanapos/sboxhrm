// Khách báo: tem tên dài mất chữ, mã trường bị cụt trong trình soạn, tên cửa hàng in hoa không ra tem.
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sbox_pos/models/pos_print_template.dart';
import 'package:sbox_pos/models/pos_print_template_v2.dart';
import 'package:sbox_pos/models/pos_product.dart';
import 'package:sbox_pos/utils/pos_barcode_print.dart';
import 'package:sbox_pos/utils/pos_label_renderer.dart';
import 'package:sbox_pos/utils/pos_print_template_compiler.dart';
import 'package:sbox_pos/widgets/pos/pos_print_template_v2_editor.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _longName = 'Trà sữa trân châu đường đen kem cheese thêm thạch dừa pudding size lớn ít đá';

PosPrintTemplateV2 _tpl(List<PosPrintBlock> blocks, {String type = PosPrintDocumentTypes.barcodeLabel}) =>
    PosPrintTemplateV2(
      paperSize: PosPrintPaperSizes.label50x30,
      printerProfile: 'sunmi_k80',
      documentType: type,
      name: 'QA',
      blocks: blocks,
    );

String _texts(PosPrintCompiledOutput o) => o.steps.whereType<PosPrintCompiledLine>().map((l) => l.text).join('\n');

void main() {
  final p = PosProduct.fromJson({
    'id': 'p1', 'productCode': 'SP0012', 'name': _longName, 'basePrice': 45000, 'baseUnitName': 'Ly',
  });
  final layout = _tpl(const [
    PosPrintBlock(type: PosPrintBlockType.field, field: 'Ten_Cua_Hang_In_Hoa',
        style: PosPrintTextStyle(fontSize: 22, bold: true, align: PosPrintTextAlign.center)),
    PosPrintBlock(type: PosPrintBlockType.field, field: 'Ten_Hang_Hoa', style: PosPrintTextStyle(fontSize: 28, bold: true)),
    PosPrintBlock(type: PosPrintBlockType.field, field: 'Don_Gia', style: PosPrintTextStyle(fontSize: 24)),
  ]);
  PosBarcodePrintOptions opts(PosBarcodeStoreMode m) => PosBarcodePrintOptions(
      template: defaultBarcodeLabelTemplate, storeMode: m, storeName: 'Quán trà Ưu', layout: layout);

  test('Tên cửa hàng in hoa ra tem hàng hóa; «Không in tên cửa hàng» bỏ cả khối', () {
    expect(posBarcodeLayoutHasStoreName(layout), isTrue);
    expect(posBarcodeLayoutHasStoreName(_tpl(const [PosPrintBlock(type: PosPrintBlockType.text, text: 'A {Ten_Cua_Hang}')])), isTrue);
    expect(posBarcodeLayoutHasStoreName(_tpl(const [PosPrintBlock(type: PosPrintBlockType.field, field: 'Don_Gia')])), isFalse);
    expect(_texts(compilePosBarcodeLayout(p, opts(PosBarcodeStoreMode.withStore))), contains('QUÁN TRÀ ƯU'));
    expect(_texts(compilePosBarcodeLayout(p, opts(PosBarcodeStoreMode.withoutStore))), isNot(contains('QUÁN')));
  });

  test('Khối cặp và dữ liệu để trống: trường in hoa vẫn suy từ tên cửa hàng', () {
    final o = PosPrintTemplateCompiler.compile(
      template: _tpl(const [
        PosPrintBlock(type: PosPrintBlockType.pair, leftField: 'Ten_Cua_Hang_In_Hoa', rightField: 'Gio'),
        PosPrintBlock(type: PosPrintBlockType.field, field: 'Ten_Cua_Hang_In_Hoa'),
      ]),
      data: const {'Ten_Cua_Hang': 'Quán trà Ưu', 'Ten_Cua_Hang_In_Hoa': '', 'Gio': '09:30'},
      lineItems: const [],
    );
    expect(o.steps.whereType<PosPrintCompiledPair>().single.left, contains('QUÁN TRÀ ƯU'));
    expect(_texts(o), contains('QUÁN TRÀ ƯU'));
  });

  testWidgets('Tem mẫu khối: tên dài in đủ chữ (thêm phần đuôi tên thì tem phải khác)', (tester) async {
    await tester.runAsync(() async {
      final fl = FontLoader('BeVietnamPro');
      for (final f in ['Regular', 'Medium', 'Bold']) {
        fl.addFont(Future.value(ByteData.sublistView(File('assets/fonts/BeVietnamPro-$f.ttf').readAsBytesSync())));
      }
      await fl.load();
      Future<({Uint8List raster, int widthPx, int heightPx})> render(String name) => PosLabelRenderer.renderCompiledLabel(
          output: compilePosBarcodeLayout(p.copyWith(name: name), opts(PosBarcodeStoreMode.withStore)),
          widthMm: 50, heightMm: 30);
      final a = await render(_longName);
      // Trước đây phần sau dòng 2 bị cắt «…» nên hai tên này in ra giống hệt nhau.
      final b = await render(_longName.replaceAll('ít đá', 'ấm ấm'));
      expect(a.raster, isNot(equals(b.raster)));
      // Dòng đầu tem là chữ in hoa có dấu: dấu không được bị mép trên cắt mất («QUÁN TRÀ» → «QUAN TRA»).
      Future<int> topInk(String store) async {
        final o = PosBarcodePrintOptions(
            template: defaultBarcodeLabelTemplate, storeMode: PosBarcodeStoreMode.withStore, storeName: store, layout: layout);
        final r = await PosLabelRenderer.renderCompiledLabel(
            output: compilePosBarcodeLayout(p, o), widthMm: 50, heightMm: 30);
        final bpr = (r.widthPx + 7) ~/ 8;
        for (var y = 0; y < r.heightPx; y++) {
          if (r.raster.sublist(y * bpr, (y + 1) * bpr).any((b) => b != 0)) return y;
        }
        return r.heightPx;
      }

      expect(await topInk('Bán trà'), lessThan(await topInk('Ban tra') - 3));
      final dir = Platform.environment['SBOX_LABEL_PNG_DIR'];
      if (dir != null && dir.isNotEmpty) {
        final rgba = Uint8List(a.widthPx * a.heightPx * 4);
        final bpr = (a.widthPx + 7) ~/ 8;
        for (var i = 0; i < a.widthPx * a.heightPx; i++) {
          final x = i % a.widthPx, y = i ~/ a.widthPx;
          final v = (a.raster[y * bpr + (x >> 3)] >> (7 - (x & 7))) & 1 == 1 ? 0 : 255;
          rgba.setAll(i * 4, [v, v, v, 255]);
        }
        final buf = await ui.ImmutableBuffer.fromUint8List(rgba);
        final desc = ui.ImageDescriptor.raw(buf, width: a.widthPx, height: a.heightPx, pixelFormat: ui.PixelFormat.rgba8888);
        final img = (await (await desc.instantiateCodec()).getNextFrame()).image;
        final png = await img.toByteData(format: ui.ImageByteFormat.png);
        File('$dir/a6_khoi.png').writeAsBytesSync(png!.buffer.asUint8List());
      }
    });
  });

  testWidgets('Trình soạn: danh sách khối ghi tên trường, ô chọn hiện đủ mã {Ten_Cua_Hang_In_Hoa}', (tester) async {
    SharedPreferences.setMockInitialValues({});
    tester.view.physicalSize = const Size(1280, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(RepaintBoundary(
      key: const ValueKey('shot'),
      child: MaterialApp(
        theme: ThemeData(fontFamily: 'BeVietnamPro'),
        home: Scaffold(body: PosPrintTemplateV2Editor(template: layout, compact: false, onChanged: (_) {})),
      ),
    ));
    for (var i = 0; i < 5; i++) {
      await tester.pump(const Duration(milliseconds: 200));
    }
    expect(find.text('Tên cửa hàng (CHỮ IN HOA)'), findsWidgets);
    expect(find.text('{Ten_Cua_Hang_In_Hoa}'), findsWidgets);
    Future<void> shot(String name) async {
      final dir = Platform.environment['SBOX_LABEL_PNG_DIR'];
      if (dir == null || dir.isEmpty) return;
      final b = tester.renderObject<RenderRepaintBoundary>(find.byKey(const ValueKey('shot')));
      await tester.runAsync(() async {
        final img = await b.toImage();
        final png = await img.toByteData(format: ui.ImageByteFormat.png);
        File('$dir/$name.png').writeAsBytesSync(png!.buffer.asUint8List());
      });
    }

    await shot('ed_a6');
    await tester.tap(find
        .ancestor(of: find.text('{Ten_Cua_Hang_In_Hoa}'), matching: find.byType(DropdownButtonFormField<String>))
        .first);
    // Bản xem trước có vòng quay chờ nên không pumpAndSettle được.
    for (var i = 0; i < 5; i++) {
      await tester.pump(const Duration(milliseconds: 200));
    }
    expect(find.text('{Thong_So}'), findsWidgets, reason: 'danh sách chọn ghi đủ mã trường');
    await shot('ed_a6_menu');
    expect(tester.takeException(), isNull);
  });
}
