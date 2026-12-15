import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sbox_pos/l10n/app_locale.dart';
import 'package:sbox_pos/l10n/app_tr.dart';
import 'package:sbox_pos/models/pos_print_template.dart';
import 'package:sbox_pos/models/pos_print_template_v2.dart';
import 'package:sbox_pos/widgets/pos/pos_print_template_v2_editor.dart';

/// B22b: giao diện tiếng Anh, sửa chữ khối văn bản — mẫu phải lưu đúng chữ người dùng thấy / gõ, không dịch.
void main() {
  void useLang(String code) {
    AppLocale.setLanguageCode(code);
    trResetCache();
  }

  tearDown(() => useLang('vi'));

  testWidgets('Giao diện tiếng Anh: ô sửa hiện chữ đã lưu, lưu đúng chữ gõ (không thành «Thank you!»)', (tester) async {
    useLang('en');
    expect(tr('Cảm ơn quý khách!'), isNot('Cảm ơn quý khách!'), reason: 'gói tiếng Anh phải dịch câu này');
    tester.view.physicalSize = const Size(1600, 1200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    PosPrintTemplateV2? saved;
    const tpl = PosPrintTemplateV2(
      paperSize: PosPrintPaperSizes.k80,
      printerProfile: 'sunmi_k80',
      documentType: PosPrintDocumentTypes.saleInvoice,
      name: 'QA',
      blocks: [PosPrintBlock(type: PosPrintBlockType.text, text: 'Cảm ơn quý khách!')],
    );
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: PosPrintTemplateV2Editor(template: tpl, compact: false, onChanged: (t) => saved = t),
      ),
    ));
    for (var i = 0; i < 5; i++) {
      await tester.pump(const Duration(milliseconds: 200));
    }

    final field = find.byWidgetPredicate(
        (w) => w is TextField && w.controller?.text == 'Cảm ơn quý khách!' && w.maxLines == 3);
    expect(field, findsOneWidget);
    await tester.enterText(field, 'Cảm ơn quý khách!!');
    await tester.pump();
    expect(saved?.blocks.single.text, 'Cảm ơn quý khách!!');
  });

  testWidgets('Giao diện tiếng Anh: đọc mẫu từ JSON / đổi cỡ chữ không dịch chữ khối (lưu lại vẫn tiếng Việt)',
      (tester) async {
    useLang('en');
    final b = PosPrintBlock.fromJson(const {'type': 'text', 'text': 'Cảm ơn quý khách!'});
    expect(b.text, 'Cảm ơn quý khách!');
    final bigger = b.copyWith(style: b.style.copyWith(fontSize: 30));
    expect(bigger.text, 'Cảm ơn quý khách!');
    expect(bigger.toJson()['text'], 'Cảm ơn quý khách!');
  });
}
