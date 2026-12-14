-- Màn bếp (KDS): mốc «bếp làm xong» của từng món để tính thời gian chế biến (lịch sử KDS, «TB hôm nay») và
-- nhận biết quán đang dùng KDS (phiếu bếp in lỗi không kéo món khỏi màn bếp).
-- Thiếu cột là MỌI truy vấn bảng PosSaleOrderLines đổ lỗi (bán hàng, báo bếp, KDS) — BẮT BUỘC chạy trên CSDL
-- sboxpos.com. Chạy lại nhiều lần vẫn đúng.

ALTER TABLE "PosSaleOrderLines"
    ADD COLUMN IF NOT EXISTS "KitchenDoneAt" timestamp without time zone NULL;
