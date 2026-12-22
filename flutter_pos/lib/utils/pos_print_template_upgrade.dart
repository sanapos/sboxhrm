import '../models/pos_print_template.dart';
import '../models/pos_print_template_v2.dart';

/// Bổ sung các trường mẫu chuẩn thêm về sau cho mẫu in khối cửa hàng đã lưu từ bản cũ.
///
/// Mẫu in lưu một lần lúc tạo cửa hàng, mẫu chuẩn đổi về sau không tới được cửa hàng cũ: hóa đơn K80/K58 tạo trước
/// 15/12/2026 không in giờ, thu ngân, SĐT, địa chỉ giao, ghi chú. Khi đọc mẫu ([PosPrintTemplateV2.stdRev] thấp hơn
/// [kPosPrintStdRev]) chèn các dòng còn thiếu cạnh dòng tương ứng, cỡ chữ theo dòng bên cạnh — giữ nguyên phần cửa
/// hàng đã chỉnh. Trường mẫu đã có ở đâu đó (khối riêng, cặp trái/phải, chữ «{Gio}») thì không chèn. Dòng trống
/// (đơn không có SĐT, ghi chú…) không in nên không làm dài phiếu.
abstract final class PosPrintTemplateUpgrade {
  static const _invoiceDocs = {
    PosPrintDocumentTypes.saleInvoice,
    PosPrintDocumentTypes.saleOrder,
    PosPrintDocumentTypes.delivery,
    PosPrintDocumentTypes.saleExchange,
    PosPrintDocumentTypes.saleReturn,
  };

  static PosPrintTemplateV2 apply(PosPrintTemplateV2 t) {
    if (t.stdRev >= kPosPrintStdRev) return t;
    final List<PosPrintBlock>? blocks;
    if (_invoiceDocs.contains(t.documentType)) {
      blocks = _invoice(t.blocks, isReturn: t.documentType == PosPrintDocumentTypes.saleReturn);
    } else if (t.documentType == PosPrintDocumentTypes.kitchenSlip ||
        t.documentType == PosPrintDocumentTypes.kitchenVoid) {
      blocks = _kitchen(t.blocks);
    } else {
      return t;
    }
    if (blocks == null) return t;
    return t.copyWith(blocks: blocks, stdRev: kPosPrintStdRev);
  }

  /// Mẫu đã dùng trường [key] ở đâu chưa. Cột của danh sách món (Ghi_Chu dòng món…) không tính.
  static bool uses(List<PosPrintBlock> blocks, String key) {
    for (final b in blocks) {
      if (b.field == key || b.leftField == key || b.rightField == key) return true;
      if ((b.text ?? '').contains('{$key}')) return true;
      if ((b.codeContent ?? '').contains('{$key}')) return true;
      final listBlock = b.type == PosPrintBlockType.lineItems || b.type == PosPrintBlockType.lineItemsKitchen;
      if (!listBlock && (b.fields ?? const []).contains(key)) return true;
    }
    return false;
  }

  static int _lastIndexWhere(List<PosPrintBlock> blocks, bool Function(PosPrintBlock b) test, {int end = -1}) {
    final stop = end < 0 ? blocks.length : end;
    for (var i = stop - 1; i >= 0; i--) {
      if (test(blocks[i])) return i;
    }
    return -1;
  }

  static bool _refs(PosPrintBlock b, String key) =>
      b.field == key || b.leftField == key || b.rightField == key || (b.text ?? '').contains('{$key}');

  static PosPrintBlock _field(String field, String label, PosPrintTextStyle like) => PosPrintBlock(
        type: PosPrintBlockType.field,
        field: field,
        label: label,
        style: like.copyWith(bold: false, align: PosPrintTextAlign.left),
      );

  static List<PosPrintBlock>? _invoice(List<PosPrintBlock> src, {required bool isReturn}) {
    final itemsAt = src.indexWhere((b) => b.type == PosPrintBlockType.lineItems);
    // Không có bảng món (mẫu lạ / tự soạn kiểu khác) → không đoán chỗ chèn.
    if (itemsAt < 0) return null;
    final out = List<PosPrintBlock>.of(src);
    var anchor = _lastIndexWhere(out, (b) => _refs(b, 'Ngay'), end: itemsAt);
    if (anchor < 0) anchor = _lastIndexWhere(out, (b) => _refs(b, 'Ma_Don_Hang'), end: itemsAt);
    if (anchor < 0) return null;
    final like = out[anchor].style;

    final head = <PosPrintBlock>[
      if (!uses(out, 'Gio')) _field('Gio', 'Giờ', like),
      if (!uses(out, 'Nguoi_Ban')) _field('Nguoi_Ban', 'Thu ngân', like),
    ];
    out.insertAll(anchor + 1, head);

    final cust = <PosPrintBlock>[
      if (!isReturn && !uses(out, 'SDT')) _field('SDT', 'SĐT', like),
      if (!isReturn && !uses(out, 'Dia_Chi_Giao')) _field('Dia_Chi_Giao', 'Giao đến', like),
    ];
    if (cust.isNotEmpty) {
      final items = out.indexWhere((b) => b.type == PosPrintBlockType.lineItems);
      var at = _lastIndexWhere(out, (b) => _refs(b, 'Khach_Hang'), end: items);
      if (at < 0) at = anchor + head.length;
      out.insertAll(at + 1, cust);
    }

    if (!uses(out, 'Ghi_Chu')) {
      final items = out.indexWhere((b) => b.type == PosPrintBlockType.lineItems);
      var at = _lastIndexWhere(out, (b) => _refs(b, 'Tong_Cong_Bang_Chu'));
      if (at < items) at = _lastIndexWhere(out, (b) => b.type == PosPrintBlockType.totals);
      if (at < items) at = items;
      out.insert(at + 1, _field('Ghi_Chu', 'Ghi chú', like));
    }
    return out;
  }

  static List<PosPrintBlock>? _kitchen(List<PosPrintBlock> src) {
    final itemsAt = src.indexWhere((b) => b.type == PosPrintBlockType.lineItemsKitchen);
    if (itemsAt < 0) return null;
    final out = List<PosPrintBlock>.of(src);
    // Dòng giờ gọi («Gọi lúc: {Ngay} {Gio}») → chèn ngay dưới; không có thì dưới dòng cuối phần đầu phiếu.
    var anchor = _lastIndexWhere(
        out, (b) => _refs(b, 'Gio') || _refs(b, 'Gio_Goi') || _refs(b, 'Ngay'),
        end: itemsAt);
    if (anchor < 0) {
      anchor = _lastIndexWhere(out, (b) => b.type != PosPrintBlockType.divider, end: itemsAt);
    }
    final like = anchor >= 0 ? out[anchor].style : out[itemsAt].style;
    final head = <PosPrintBlock>[
      if (!uses(out, 'Dot_Goi')) _field('Dot_Goi', 'Lượt gọi', like).copyWith(style: like.copyWith(align: PosPrintTextAlign.left)),
      if (!uses(out, 'Loai_Don')) _field('Loai_Don', 'Loại đơn', like).copyWith(style: like.copyWith(align: PosPrintTextAlign.left)),
      if (!uses(out, 'So_Khach')) _field('So_Khach', 'Số khách', like).copyWith(style: like.copyWith(align: PosPrintTextAlign.left)),
    ];
    out.insertAll(anchor + 1, head);
    final items = out.indexWhere((b) => b.type == PosPrintBlockType.lineItemsKitchen);
    final tail = <PosPrintBlock>[
      if (!uses(out, 'Tong_So_Mon') || !uses(out, 'Ghi_Chu_Don')) const PosPrintBlock(type: PosPrintBlockType.divider),
      if (!uses(out, 'Tong_So_Mon')) _field('Tong_So_Mon', 'Tổng số món', like).copyWith(style: like.copyWith(align: PosPrintTextAlign.left)),
      if (!uses(out, 'Ghi_Chu_Don')) _field('Ghi_Chu_Don', 'Ghi chú đơn', like).copyWith(style: like.copyWith(align: PosPrintTextAlign.left)),
    ];
    out.insertAll(items + 1, tail);
    return out;
  }
}
