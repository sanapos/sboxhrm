-- Chuyển kho / tồn chi nhánh (12/12/2026).
--
-- 1) Cột "WrittenOffQty" của dòng phiếu chuyển kho: phần nhận thiếu được GHI HAO HỤT (mất / hỏng trên đường,
--    trừ tồn cửa hàng) thay vì trả về kho đi. Thiếu cột là mọi màn chuyển kho lỗi → BẮT BUỘC chạy.
--
-- 2) Chỉ mục DUY NHẤT cho "PosBranchStocks": mỗi (cửa hàng, chi nhánh, hàng, biến thể) đúng một dòng.
--    Trước đây không có → hai máy cùng ghi dòng đầu tiên của một hàng ở chi nhánh tạo hai dòng trùng.
--    Muốn tạo chỉ mục phải GỘP dòng trùng trước:
--      • nhóm theo (StoreId, BranchId, ProductId, VariantId) — VariantId NULL tính là bằng nhau;
--      • giữ dòng có Id nhỏ nhất, đặt Qty = TỔNG Qty các dòng trùng, xóa các dòng còn lại.
--    Mọi chỗ đọc tồn chi nhánh đều CỘNG các dòng trùng (BranchStockService.GetBranchQtyAsync, báo cáo, đối soát),
--    nên gộp không đổi bất kỳ số tồn nào đang hiển thị.
--    Phần gộp chỉ chạy khi CHƯA có đủ hai chỉ mục (lần chạy đầu); có rồi thì script không đụng dữ liệu nữa
--    → chạy lại mỗi lần deploy vẫn an toàn. Khóa bảng (chặn ghi, vẫn cho đọc) trong lúc gộp + tạo chỉ mục để
--    không ai chèn dòng trùng mới giữa chừng; bảng nhỏ nên chỉ khóa trong chốc lát.
--    Ứng dụng ghi tồn chi nhánh bằng UPDATE cộng dồn + INSERT … ON CONFLICT DO NOTHING nên chạy đúng cả trước
--    lẫn sau khi có chỉ mục.

ALTER TABLE "PosStockTransferLines" ADD COLUMN IF NOT EXISTS "WrittenOffQty" numeric(18,4) NULL;

DO $$
BEGIN
    IF to_regclass('"PosBranchStocks"') IS NULL THEN
        RETURN;
    END IF;
    IF to_regclass('"UX_PosBranchStocks_Product"') IS NOT NULL
       AND to_regclass('"UX_PosBranchStocks_Variant"') IS NOT NULL THEN
        RETURN;
    END IF;

    LOCK TABLE "PosBranchStocks" IN SHARE ROW EXCLUSIVE MODE;

    DROP TABLE IF EXISTS _sbox_branch_stock_dup;
    CREATE TEMP TABLE _sbox_branch_stock_dup ON COMMIT DROP AS
        SELECT "StoreId", "BranchId", "ProductId", "VariantId",
               (array_agg("Id" ORDER BY "Id"))[1] AS keep_id,
               SUM("Qty") AS total_qty,
               MAX("UpdatedAt") AS last_at
        FROM "PosBranchStocks"
        GROUP BY "StoreId", "BranchId", "ProductId", "VariantId"
        HAVING COUNT(*) > 1;

    UPDATE "PosBranchStocks" s
    SET "Qty" = d.total_qty, "UpdatedAt" = d.last_at
    FROM _sbox_branch_stock_dup d
    WHERE s."Id" = d.keep_id;

    DELETE FROM "PosBranchStocks" s
    USING _sbox_branch_stock_dup d
    WHERE s."StoreId" = d."StoreId"
      AND s."BranchId" = d."BranchId"
      AND s."ProductId" = d."ProductId"
      AND s."VariantId" IS NOT DISTINCT FROM d."VariantId"
      AND s."Id" <> d.keep_id;

    CREATE UNIQUE INDEX IF NOT EXISTS "UX_PosBranchStocks_Product"
        ON "PosBranchStocks" ("StoreId", "BranchId", "ProductId") WHERE "VariantId" IS NULL;
    CREATE UNIQUE INDEX IF NOT EXISTS "UX_PosBranchStocks_Variant"
        ON "PosBranchStocks" ("StoreId", "BranchId", "ProductId", "VariantId") WHERE "VariantId" IS NOT NULL;
END $$;
