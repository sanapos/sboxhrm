-- Giảm giá theo % của từng đơn và từng dòng món (29/12/2026) — chạy lại nhiều lần an toàn.
-- null = giảm số tiền cố định hoặc không giảm; > 0 = % (gọi thêm món, tăng số lượng thì tính lại tiền giảm).
ALTER TABLE "PosSaleOrders" ADD COLUMN IF NOT EXISTS "DiscountPercent" numeric(9,4) NULL;
ALTER TABLE "PosSaleOrderLines" ADD COLUMN IF NOT EXISTS "DiscountPercent" numeric(9,4) NULL;
