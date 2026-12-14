import 'package:flutter_test/flutter_test.dart';
import 'package:zkteco_flutter_client/utils/pos_takeaway_slot.dart';

void main() {
  const free = PosTakeawaySlotState(draftOrderId: 'empty-1');
  // Đơn nháp cũ của ô HĐ (vd đơn giao Ahamove bỏ dở từ 03/11) mà vòng đồng bộ đã nạp vào tab.
  const staleDraft = PosTakeawaySlotState(
    draftOrderId: 'old-aha',
    cartLines: 1,
    serverLineCount: 1,
  );

  test('ô hiện tại giữ đơn nháp cũ → chuyển sang ô trống', () {
    final pick = pickPosTakeawaySlot(slots: const [staleDraft, free], active: 0);
    expect(pick.action, PosTakeawaySlotAction.select);
    expect(pick.index, 1);
  });

  test('không còn ô trống (mở app, máy chủ dọn ô trống thừa) → tạo HĐ mới', () {
    final pick = pickPosTakeawaySlot(
      slots: const [
        staleDraft,
        PosTakeawaySlotState(draftOrderId: 'old-2', serverLineCount: 2),
      ],
      active: 0,
    );
    expect(pick.action, PosTakeawaySlotAction.create);
  });

  test('ô hiện tại trống → ở lại', () {
    final pick = pickPosTakeawaySlot(slots: const [free, staleDraft], active: 0);
    expect(pick.action, PosTakeawaySlotAction.keep);
  });

  test('đơn mang về máy này đang bán dở (đã lưu trong phiên / chưa lưu) → mở lại', () {
    expect(
      pickPosTakeawaySlot(slots: const [staleDraft, free], active: 0, ownDraftIds: {'old-aha'}).action,
      PosTakeawaySlotAction.keep,
    );
    expect(
      pickPosTakeawaySlot(
        slots: const [PosTakeawaySlotState(cartLines: 1, localDirty: true), free],
        active: 0,
      ).action,
      PosTakeawaySlotAction.keep,
    );
  });

  test('vừa bỏ bàn (tab reset, chưa biết đơn của ô) → hỏi lại máy chủ trước', () {
    const reset = PosTakeawaySlotState();
    expect(
      pickPosTakeawaySlot(slots: const [reset, free], active: 0).action,
      PosTakeawaySlotAction.refresh,
    );
    // Hỏi rồi vẫn không biết → giữ giỏ trống, không lặp.
    expect(
      pickPosTakeawaySlot(slots: const [reset, free], active: 0, refreshed: true).action,
      PosTakeawaySlotAction.keep,
    );
  });

  test('sau khi hỏi lại: ô của tab có đơn cũ → chuyển; trống → ở lại', () {
    expect(
      pickPosTakeawaySlot(slots: const [staleDraft, free], active: 0, refreshed: true).index,
      1,
    );
    expect(
      pickPosTakeawaySlot(slots: const [free], active: 0, refreshed: true).action,
      PosTakeawaySlotAction.keep,
    );
  });

  test('ô trống đang bị máy khác giữ / đang sửa không tính là trống', () {
    final pick = pickPosTakeawaySlot(
      slots: const [
        staleDraft,
        PosTakeawaySlotState(draftOrderId: 'x', readOnly: true),
        PosTakeawaySlotState(draftOrderId: 'y', localDirty: true),
        PosTakeawaySlotState(draftOrderId: 'z', tableBound: true),
      ],
      active: 0,
    );
    expect(pick.action, PosTakeawaySlotAction.create);
  });
  test('rời màn bán rồi quay lại: đơn mang về máy này đang dở ở ô khác → mở lại đơn đó, không mở giỏ trống', () {
    const mine = PosTakeawaySlotState(draftOrderId: 'mine-1', serverLineCount: 1);
    final pick = pickPosTakeawaySlot(slots: const [staleDraft, free, mine], active: 0, ownDraftIds: {'mine-1'});
    // Ô đang chọn trống cũng vậy — không bỏ quên đơn đang dở.
    final fromFree = pickPosTakeawaySlot(slots: const [free, mine], active: 0, ownDraftIds: {'mine-1'});
    expect(fromFree.action, PosTakeawaySlotAction.select);
    expect(fromFree.index, 1);
    expect(pick.action, PosTakeawaySlotAction.select);
    expect(pick.index, 2);
  });
}
