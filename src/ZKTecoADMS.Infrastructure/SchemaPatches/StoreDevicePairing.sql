-- Một máy cài nhiều app SBOX = một suất «thiết bị truy cập» (khóa máy chung + gộp khóa cũ)
-- và ghép máy bếp (KDS) bằng mã / QR. Chạy lại nhiều lần vẫn đúng; không ghi dữ liệu nghiệp vụ.
ALTER TABLE "StoreAccessDevices" ADD COLUMN IF NOT EXISTS "Apps" character varying(400) NULL;
ALTER TABLE "StoreAccessDevices" ADD COLUMN IF NOT EXISTS "MergedIntoKey" character varying(80) NULL;

CREATE TABLE IF NOT EXISTS "PosDevicePairings" (
    "Id" uuid NOT NULL,
    "StoreId" uuid NOT NULL,
    "BranchId" uuid NULL,
    "Code" character varying(8) NOT NULL,
    "TokenHash" character varying(64) NOT NULL,
    "Role" character varying(20) NOT NULL DEFAULT 'kitchen',
    "StationPrinterId" uuid NULL,
    "KitchenUserId" uuid NOT NULL,
    "ExpiresAt" timestamp without time zone NOT NULL,
    "UsedAt" timestamp without time zone NULL,
    "UsedDeviceKey" character varying(80) NULL,
    "UsedDeviceName" character varying(200) NULL,
    "CreatedByUserId" uuid NOT NULL,
    "CreatedAt" timestamp without time zone NOT NULL DEFAULT NOW(),
    "UpdatedAt" timestamp without time zone NULL,
    "UpdatedBy" text NULL,
    "CreatedBy" text NULL,
    CONSTRAINT "PK_PosDevicePairings" PRIMARY KEY ("Id")
);
CREATE INDEX IF NOT EXISTS "IX_PosDevicePairings_Code" ON "PosDevicePairings" ("Code");
CREATE INDEX IF NOT EXISTS "IX_PosDevicePairings_TokenHash" ON "PosDevicePairings" ("TokenHash");
CREATE INDEX IF NOT EXISTS "IX_PosDevicePairings_StoreId_CreatedAt" ON "PosDevicePairings" ("StoreId", "CreatedAt");
