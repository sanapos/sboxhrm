-- Dòng phiếu nhập / phiếu trả NCC: lưu tỷ lệ quy đổi ĐVT (Thùng = 24) và SL theo đơn vị tồn
-- lúc hoàn thành phiếu. Hủy phiếu nhập / trả hàng dùng số đã lưu thay vì tra lại theo TÊN ĐVT
-- (ĐVT bị sửa tỷ lệ / biến thể bị tắt sau khi nhập là trừ sai tồn).
--
-- NULL = phiếu cũ: server tự tra theo tên ĐVT như trước, nên không cần UPDATE dữ liệu cũ.
-- Chạy lại nhiều lần vẫn đúng (IF NOT EXISTS). Thiếu cột là mọi truy vấn dòng phiếu nhập lỗi.

ALTER TABLE "PosStockReceiptLines" ADD COLUMN IF NOT EXISTS "ConversionRate" numeric(18,6) NULL;
ALTER TABLE "PosStockReceiptLines" ADD COLUMN IF NOT EXISTS "BaseQty" numeric(18,4) NULL;
ALTER TABLE "PosPurchaseReturnLines" ADD COLUMN IF NOT EXISTS "ConversionRate" numeric(18,6) NULL;
ALTER TABLE "PosPurchaseReturnLines" ADD COLUMN IF NOT EXISTS "BaseQty" numeric(18,4) NULL;
