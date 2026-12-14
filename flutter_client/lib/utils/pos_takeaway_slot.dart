/// Chọn ô hóa đơn (HĐ) cho nút «Mang về» trên điện thoại khi sơ đồ bàn là màn chính.
///
/// Ô HĐ (TMP01, TMP02…) dùng chung cả cửa hàng; vòng đồng bộ tự nạp đơn nháp của ô vào tab. Chế độ này ẩn thanh HĐ,
/// nên «Mang về» không được đưa thu ngân vào một ô đang giữ đơn nháp cũ (của máy khác / bỏ dở nhiều tuần trước) —
/// thanh toán sẽ hoàn tất chính đơn cũ đó. Chỉ giữ ô hiện tại khi ô trống hoặc là đơn mang về máy này đang bán dở.
library;

/// Trạng thái một ô HĐ (tab không gắn bàn) đủ để chọn.
class PosTakeawaySlotState {
  const PosTakeawaySlotState({
    this.tableBound = false,
    this.localDirty = false,
    this.readOnly = false,
    this.cartLines = 0,
    this.serverLineCount = 0,
    this.draftOrderId,
  });

  final bool tableBound;
  final bool localDirty;
  final bool readOnly;
  final int cartLines;
  final int serverLineCount;
  final String? draftOrderId;

  bool get hasDraftId => (draftOrderId ?? '').isNotEmpty;

  /// Ô trống đã biết đơn trên máy chủ (0 món, không ai giữ).
  bool get isFree =>
      !tableBound && !localDirty && !readOnly && cartLines == 0 && serverLineCount == 0 && hasDraftId;

  /// Chưa biết ô đang có đơn gì trên máy chủ (vừa bỏ bàn — tab đã reset).
  bool get isUnknown => !tableBound && !hasDraftId && cartLines == 0 && !localDirty;
}

enum PosTakeawaySlotAction {
  /// Ở lại ô hiện tại.
  keep,

  /// Hỏi lại danh sách ô trên máy chủ rồi chọn lại.
  refresh,

  /// Chuyển sang ô [PosTakeawaySlotPick.index].
  select,

  /// Không còn ô trống — tạo HĐ mới.
  create,
}

class PosTakeawaySlotPick {
  const PosTakeawaySlotPick(this.action, [this.index = -1]);
  final PosTakeawaySlotAction action;
  final int index;

  @override
  String toString() => 'PosTakeawaySlotPick($action, $index)';
}

/// [ownDraftIds]: đơn không gắn bàn máy này đã lưu lên máy chủ trong phiên này (được mở lại).
/// [refreshed]: đã hỏi lại danh sách ô — không trả [PosTakeawaySlotAction.refresh] nữa.
PosTakeawaySlotPick pickPosTakeawaySlot({
  required List<PosTakeawaySlotState> slots,
  required int active,
  Set<String> ownDraftIds = const {},
  bool refreshed = false,
}) {
  if (active < 0 || active >= slots.length) return const PosTakeawaySlotPick(PosTakeawaySlotAction.keep);
  final cur = slots[active];
  if (cur.tableBound) return const PosTakeawaySlotPick(PosTakeawaySlotAction.keep);
  final own = cur.localDirty || (cur.hasDraftId && ownDraftIds.contains(cur.draftOrderId));
  if (own) return const PosTakeawaySlotPick(PosTakeawaySlotAction.keep);
  if (cur.isUnknown) {
    return refreshed
        // Hỏi lại vẫn không biết (máy chủ không trả ô này) — giữ giỏ trống đang hiện.
        ? const PosTakeawaySlotPick(PosTakeawaySlotAction.keep)
        : const PosTakeawaySlotPick(PosTakeawaySlotAction.refresh);
  }
  // Đơn mang về máy này đang bán dở nằm ở ô khác (rời màn bán qua Menu rồi quay lại: tab đang chọn đổi sang ô
  // khác) → mở lại đơn đó thay vì giỏ trống (trước đây đơn thành nháp ẩn, giữ tồn kho, thu ngân không thấy).
  final mine = slots.indexWhere((s) =>
      !s.tableBound &&
      s.hasDraftId &&
      ownDraftIds.contains(s.draftOrderId) &&
      (s.cartLines > 0 || s.serverLineCount > 0));
  if (mine >= 0) return PosTakeawaySlotPick(PosTakeawaySlotAction.select, mine);
  if (cur.isFree) return const PosTakeawaySlotPick(PosTakeawaySlotAction.keep);
  final free = slots.indexWhere((s) => s.isFree);
  if (free >= 0) return PosTakeawaySlotPick(PosTakeawaySlotAction.select, free);
  return const PosTakeawaySlotPick(PosTakeawaySlotAction.create);
}
