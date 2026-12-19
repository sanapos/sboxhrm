-- Topping: công tắc «Quản lý tồn kho» theo từng topping. Tắt = bán không giữ / không trừ tồn chính topping
-- (trân châu, thạch quán nước tự làm); bật = quản lý tồn như phụ kiện bán kèm. Mặc định true để topping
-- đang có giữ nguyên hành vi cũ. Thiếu cột là MỌI truy vấn bảng PosProducts đổ lỗi — BẮT BUỘC chạy trên
-- CSDL sboxpos.com. Chạy lại nhiều lần vẫn đúng.

ALTER TABLE "PosProducts"
    ADD COLUMN IF NOT EXISTS "ToppingTrackStock" boolean NOT NULL DEFAULT true;
