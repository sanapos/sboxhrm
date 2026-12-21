-- Đợt «In ấn theo chi nhánh + mã máy in» (21/12/2026) — chạy lại nhiều lần an toàn.
-- 1) Máy in thuộc chi nhánh (NULL = dùng chung mọi chi nhánh); lệnh in ghi chi nhánh để lọc hàng đợi.
-- 2) Mã máy in kiểu KiotViet (KitchenA–D, BartenderA–D, StampA–D) trên máy in + mã đã nhập Excel trên món.
ALTER TABLE "PosStorePrinters" ADD COLUMN IF NOT EXISTS "BranchId" uuid NULL;
ALTER TABLE "PosStorePrinters" ADD COLUMN IF NOT EXISTS "SlotCode" character varying(32) NULL;
ALTER TABLE "PosProducts" ADD COLUMN IF NOT EXISTS "PrinterSlotCodes" character varying(100) NULL;
ALTER TABLE "PosPrintJobs" ADD COLUMN IF NOT EXISTS "BranchId" uuid NULL;
CREATE INDEX IF NOT EXISTS "IX_PosPrintJobs_StoreId_BranchId"
    ON "PosPrintJobs" ("StoreId", "BranchId") WHERE "BranchId" IS NOT NULL;
