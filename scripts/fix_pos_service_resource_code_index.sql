-- Mã bàn / phòng chỉ cần không trùng giữa các bàn CHƯA XÓA (12/12/2026).
--
-- Xóa bàn là xóa mềm (cột "Deleted"), nhưng chỉ mục duy nhất (StoreId, Code) cũ tính cả bàn đã xóa:
-- xóa bàn KA01 rồi tạo lại / «Tạo nhanh» sinh lại mã KA01 → lỗi trùng khóa 23505, máy chủ báo lỗi 500.
-- Đổi thành chỉ mục duy nhất có điều kiện WHERE "Deleted" IS NULL. Không sửa dữ liệu nào; chạy lại nhiều lần an toàn.

DO $$
BEGIN
    IF to_regclass('"PosServiceResources"') IS NULL THEN
        RETURN;
    END IF;
    IF EXISTS (SELECT 1 FROM pg_indexes
               WHERE tablename = 'PosServiceResources'
                 AND indexname = 'IX_PosServiceResources_StoreId_Code'
                 AND indexdef NOT ILIKE '%WHERE%') THEN
        DROP INDEX "IX_PosServiceResources_StoreId_Code";
    END IF;
    CREATE UNIQUE INDEX IF NOT EXISTS "IX_PosServiceResources_StoreId_Code"
        ON "PosServiceResources" ("StoreId", "Code") WHERE "Deleted" IS NULL;
END $$;
