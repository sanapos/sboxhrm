import 'package:flutter_test/flutter_test.dart';
import 'package:zkteco_flutter_client/models/pos_print_template.dart';
import 'package:zkteco_flutter_client/models/pos_print_template_v2.dart';
import 'package:zkteco_flutter_client/utils/pos_print_template_compiler.dart';
import 'package:zkteco_flutter_client/utils/pos_print_template_runtime.dart';
import 'package:zkteco_flutter_client/utils/pos_print_template_upgrade.dart';
import 'package:zkteco_flutter_client/utils/pos_print_template_v2_codec.dart';
import 'package:zkteco_flutter_client/utils/pos_print_template_v2_presets.dart';

PosPrintBlock _f(String field, {String? label, double size = 24}) => PosPrintBlock(
      type: PosPrintBlockType.field,
      field: field,
      label: label,
      style: PosPrintTextStyle(fontSize: size),
    );

/// Hóa đơn mặc định máy chủ tạo trước 15/12/2026 (15 khối — đúng mẫu demopos đang in).
PosPrintTemplateV2 _oldInvoice({String doc = PosPrintDocumentTypes.saleInvoice}) => PosPrintTemplateV2(
      paperSize: 'K80',
      printerProfile: 'sunmi_k80',
      documentType: doc,
      blocks: [
        _f('Ten_Cua_Hang', size: 40),
        _f('Dia_Chi_Chi_Nhanh'),
        _f('Dien_Thoai_Chi_Nhanh'),
        const PosPrintBlock(type: PosPrintBlockType.divider),
        _f('Tieu_De_In', size: 32),
        _f('Ma_Don_Hang', label: 'Số HĐ', size: 28),
        _f('Ten_Ban'),
        _f('Ngay', label: 'Ngày', size: 22),
        _f('Khach_Hang', label: 'Khách hàng'),
        const PosPrintBlock(type: PosPrintBlockType.divider),
        const PosPrintBlock(type: PosPrintBlockType.lineItems),
        const PosPrintBlock(type: PosPrintBlockType.divider),
        const PosPrintBlock(type: PosPrintBlockType.totals, fields: ['Tong_Cong']),
        _f('Tong_Cong_Bang_Chu'),
        const PosPrintBlock(type: PosPrintBlockType.text, text: 'Cảm ơn quý khách!'),
      ],
    );

PosPrintTemplateV2 _oldKitchen() => PosPrintTemplateV2(
      paperSize: 'K80',
      printerProfile: 'sunmi_k80',
      documentType: PosPrintDocumentTypes.kitchenSlip,
      blocks: [
        _f('Ten_Ban', size: 36),
        const PosPrintBlock(type: PosPrintBlockType.text, text: '*** BÁO CHẾ BIẾN ***'),
        const PosPrintBlock(type: PosPrintBlockType.divider),
        const PosPrintBlock(type: PosPrintBlockType.text, text: 'Mã HĐ: {Ma_Don_Hang}'),
        const PosPrintBlock(type: PosPrintBlockType.text, text: 'NV: {Nguoi_Ban}'),
        const PosPrintBlock(
            type: PosPrintBlockType.text,
            text: 'Gọi lúc: {Ngay} {Gio}',
            style: PosPrintTextStyle(fontSize: 26, bold: true)),
        const PosPrintBlock(type: PosPrintBlockType.divider),
        const PosPrintBlock(type: PosPrintBlockType.lineItemsKitchen),
      ],
    );

/// Đọc lại như mẫu lưu trên máy chủ.
PosPrintTemplateV2 _roundTrip(PosPrintTemplateV2 t) =>
    PosPrintTemplateV2Codec.tryParse(PosPrintTemplateV2Codec.encode(t))!;

List<String> _fields(PosPrintTemplateV2 t) => [
      for (final b in t.blocks)
        if (b.field != null) b.field!,
    ];

void main() {
  test('hóa đơn mẫu cũ được thêm giờ, thu ngân, SĐT, giao đến, ghi chú đúng chỗ', () {
    final t = _roundTrip(_oldInvoice());
    expect(t.stdRev, kPosPrintStdRev);
    expect(_fields(t), [
      'Ten_Cua_Hang', 'Dia_Chi_Chi_Nhanh', 'Dien_Thoai_Chi_Nhanh', 'Tieu_De_In', 'Ma_Don_Hang', 'Ten_Ban', 'Ngay',
      'Gio', 'Nguoi_Ban', 'Khach_Hang', 'SDT', 'Dia_Chi_Giao', 'Tong_Cong_Bang_Chu', 'Ghi_Chu',
    ]);
    // Cỡ chữ theo dòng Ngày của cửa hàng, không ép cỡ mặc định.
    final gio = t.blocks.firstWhere((b) => b.field == 'Gio');
    expect(gio.style.fontSize, 22);
    expect(gio.label, 'Giờ');
    expect(t.blocks.last.text, 'Cảm ơn quý khách!');
  });

  test('phiếu trả hàng cũ không thêm SĐT / giao đến', () {
    final t = _roundTrip(_oldInvoice(doc: PosPrintDocumentTypes.saleReturn));
    expect(_fields(t), containsAll(['Gio', 'Nguoi_Ban', 'Ghi_Chu']));
    expect(_fields(t), isNot(contains('SDT')));
    expect(_fields(t), isNot(contains('Dia_Chi_Giao')));
  });

  test('trường đã có trong dòng chữ / khối cặp thì không thêm lần nữa', () {
    final old = _oldInvoice();
    final blocks = [...old.blocks];
    blocks[7] = const PosPrintBlock(type: PosPrintBlockType.text, text: 'Ngày: {Ngay} {Gio}');
    blocks.insert(8, const PosPrintBlock(type: PosPrintBlockType.pair, leftField: 'Nguoi_Ban', rightField: 'SDT'));
    final t = _roundTrip(old.copyWith(blocks: blocks));
    expect(_fields(t).where((f) => f == 'Gio'), isEmpty);
    expect(_fields(t).where((f) => f == 'Nguoi_Ban'), isEmpty);
    expect(_fields(t).where((f) => f == 'SDT'), isEmpty);
    expect(_fields(t), containsAll(['Dia_Chi_Giao', 'Ghi_Chu']));
  });

  test('mẫu đã lưu bản chuẩn mới: dòng người dùng tự xóa không bị thêm lại', () {
    final t = _roundTrip(_oldInvoice().copyWith(stdRev: kPosPrintStdRev));
    expect(_fields(t), isNot(contains('Gio')));
    expect(t.blocks.length, 15);
  });

  test('mẫu gốc hiện tại đọc lại không đổi gì', () {
    for (final doc in [
      PosPrintDocumentTypes.saleInvoice,
      PosPrintDocumentTypes.saleReturn,
      PosPrintDocumentTypes.kitchenSlip,
      PosPrintDocumentTypes.kitchenVoid,
    ]) {
      for (final paper in ['K80', 'K58']) {
        final preset = PosPrintTemplateV2Presets.build(
            documentType: doc, paperSize: paper, printerProfile: 'sunmi_k80');
        final back = _roundTrip(preset);
        expect(back.blocks.length, preset.blocks.length, reason: '$doc $paper');
        // Kể cả mẫu gốc lưu thiếu mốc (bản app cũ lưu lại) cũng không bị chèn trùng.
        final noRev = PosPrintTemplateUpgrade.apply(preset.copyWith(stdRev: 0));
        expect(noRev.blocks.length, preset.blocks.length, reason: '$doc $paper (no rev)');
      }
    }
  });

  test('phiếu bếp mẫu cũ thêm lượt gọi / loại đơn / số khách và tổng số món / ghi chú đơn', () {
    final t = _roundTrip(_oldKitchen());
    final types = [for (final b in t.blocks) b.field ?? b.type.name];
    final at = types.indexOf('lineItemsKitchen');
    expect(types.sublist(6, 9), ['Dot_Goi', 'Loai_Don', 'So_Khach']);
    expect(types.sublist(at + 1), ['divider', 'Tong_So_Mon', 'Ghi_Chu_Don']);
    // Chữ đậm, cỡ như dòng «Gọi lúc».
    final dot = t.blocks.firstWhere((b) => b.field == 'Dot_Goi');
    expect(dot.style.fontSize, 26);
    expect(dot.style.bold, isTrue);
  });

  group('phiếu bếp in thông tin cả phiếu', () {
    String text(PosPrintCompiledOutput o) => o.steps.whereType<PosPrintCompiledLine>().map((s) => s.text).join('\n');
    final lines = [
      (name: 'Cuộn California', qty: '2', unit: 'Cái', note: null),
      (name: 'Trà đào', qty: '1,5', unit: null, note: null),
    ];
    final tpl = PosPrintTemplateV2Presets.build(
        documentType: PosPrintDocumentTypes.kitchenSlip, paperSize: 'K80', printerProfile: 'sunmi_k80');

    PosPrintCompiledOutput compile() => PosPrintTemplateRuntime.compileKitchenSlip(
          template: tpl,
          tableName: 'Bàn 2',
          isCancel: false,
          lines: lines,
          senderName: 'Thu ngân',
          orderNo: 'HD0001',
          sentAt: DateTime(2026, 12, 21, 21, 30),
        );

    test('có thông tin lần báo bếp', () async {
      final out = await PosPrintTemplateRuntime.withKitchenSlipInfo(
        const PosKitchenSlipInfo(round: 2, orderNote: 'Ít cay', guests: 4, orderType: 'Mang về'),
        () async => compile(),
      );
      final s = text(out);
      expect(s, contains('Lượt gọi: 2'));
      expect(s, contains('Loại đơn: Mang về'));
      expect(s, contains('Số khách: 4'));
      expect(s, contains('Ghi chú đơn: Ít cay'));
      expect(s, contains('Tổng số món: 3,5'));
      expect(s, contains('21:30'));
    });

    test('không có thông tin (in lại từ hàng chờ) → bỏ dòng trống, vẫn có tổng số món', () {
      final s = text(compile());
      expect(s, isNot(contains('Lượt gọi')));
      expect(s, isNot(contains('Ghi chú đơn')));
      expect(s, contains('Tổng số món: 3,5'));
    });

    test('thông tin đi qua lệnh in cloud (JSON)', () {
      const info = PosKitchenSlipInfo(round: 3, orderNote: 'x', guests: 2, orderType: 'Giao hàng');
      final back = PosKitchenSlipInfo.fromJson(info.toJson())!;
      expect([back.round, back.orderNote, back.guests, back.orderType], [3, 'x', 2, 'Giao hàng']);
      expect(PosKitchenSlipInfo.fromJson(const <String, dynamic>{}), isNull);
    });
  });

  test('tổng số lượng món', () {
    expect(PosPrintTemplateRuntime.kitchenTotalQty(['1', '2']), '3');
    expect(PosPrintTemplateRuntime.kitchenTotalQty(['1', '1,5']), '2,5');
    expect(PosPrintTemplateRuntime.kitchenTotalQty(const []), '');
  });
}
