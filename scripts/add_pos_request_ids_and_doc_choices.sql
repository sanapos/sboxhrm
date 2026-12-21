-- Đợt «Sửa nhóm còn lại» (20/12/2026) — chạy lại nhiều lần an toàn.
-- 1) Mã chống trùng do máy bán sinh (trả hàng / thu nợ / trừ buổi): gửi lại sau khi API khởi động lại vẫn không ghi đôi.
-- 2) Lựa chọn thuế của đơn («Không VAT» / thuế suất riêng) để hoàn tất ở nơi khác không cộng thuế cửa hàng.
-- 3) Hình thức trả NCC lưu trên phiếu nhập tạm.
ALTER TABLE "PosSaleReturnLines" ADD COLUMN IF NOT EXISTS "ClientRequestId" character varying(80) NULL;
ALTER TABLE "PosCustomerPayments" ADD COLUMN IF NOT EXISTS "ClientRequestId" character varying(80) NULL;
ALTER TABLE "PosCustomerSessionTransactions" ADD COLUMN IF NOT EXISTS "ClientRequestId" character varying(80) NULL;
CREATE INDEX IF NOT EXISTS "IX_PosSaleReturnLines_SaleOrderId_ClientRequestId"
    ON "PosSaleReturnLines" ("SaleOrderId", "ClientRequestId") WHERE "ClientRequestId" IS NOT NULL;
CREATE UNIQUE INDEX IF NOT EXISTS "IX_PosCustomerPayments_StoreId_ClientRequestId"
    ON "PosCustomerPayments" ("StoreId", "ClientRequestId") WHERE "ClientRequestId" IS NOT NULL;
CREATE UNIQUE INDEX IF NOT EXISTS "IX_PosCustomerSessionTransactions_StoreId_ClientRequestId"
    ON "PosCustomerSessionTransactions" ("StoreId", "ClientRequestId") WHERE "ClientRequestId" IS NOT NULL;
ALTER TABLE "PosSaleOrders" ADD COLUMN IF NOT EXISTS "OrderVatExempt" boolean NOT NULL DEFAULT false;
ALTER TABLE "PosSaleOrders" ADD COLUMN IF NOT EXISTS "OrderVatRate" numeric(5,2) NULL;
ALTER TABLE "PosStockReceipts" ADD COLUMN IF NOT EXISTS "PaymentMethod" character varying(50) NULL;
