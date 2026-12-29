-- Phụ thu / phí dịch vụ theo % của từng đơn (29/12/2026) — chạy lại nhiều lần an toàn.
-- null = chưa ai đặt phí (máy bán tự điền mức của cửa hàng); 0 = số tiền cố định; > 0 = % tiền hàng.
ALTER TABLE "PosSaleOrders" ADD COLUMN IF NOT EXISTS "SurchargePercent" numeric(9,4) NULL;
