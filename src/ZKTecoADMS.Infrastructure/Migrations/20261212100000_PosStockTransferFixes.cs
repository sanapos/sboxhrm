using Microsoft.EntityFrameworkCore.Migrations;

#nullable disable

namespace ZKTecoADMS.Infrastructure.Migrations;

/// <summary>
/// Chuyển kho / tồn chi nhánh (12/12/2026) — cùng nội dung scripts/fix_pos_branch_stock_transfer.sql:
///  • PosStockTransferLines.WrittenOffQty: phần nhận thiếu ghi hao hụt thay vì trả về kho đi.
///  • Chỉ mục duy nhất cho PosBranchStocks (một dòng / cửa hàng · chi nhánh · hàng · biến thể). Dòng trùng cũ được
///    gộp trước: giữ dòng Id nhỏ nhất, Qty = tổng các dòng trùng (mọi chỗ đọc đều cộng dòng trùng nên số tồn
///    không đổi). Chỉ gộp khi chưa có chỉ mục → chạy lại không đụng dữ liệu.
/// </summary>
public partial class PosStockTransferFixes : Migration
{
    protected override void Up(MigrationBuilder migrationBuilder)
    {
        migrationBuilder.Sql(@"
ALTER TABLE ""PosStockTransferLines"" ADD COLUMN IF NOT EXISTS ""WrittenOffQty"" numeric(18,4) NULL;

DO $$
BEGIN
    IF to_regclass('""PosBranchStocks""') IS NULL THEN
        RETURN;
    END IF;
    IF to_regclass('""UX_PosBranchStocks_Product""') IS NOT NULL
       AND to_regclass('""UX_PosBranchStocks_Variant""') IS NOT NULL THEN
        RETURN;
    END IF;

    LOCK TABLE ""PosBranchStocks"" IN SHARE ROW EXCLUSIVE MODE;

    DROP TABLE IF EXISTS _sbox_branch_stock_dup;
    CREATE TEMP TABLE _sbox_branch_stock_dup ON COMMIT DROP AS
        SELECT ""StoreId"", ""BranchId"", ""ProductId"", ""VariantId"",
               (array_agg(""Id"" ORDER BY ""Id""))[1] AS keep_id,
               SUM(""Qty"") AS total_qty,
               MAX(""UpdatedAt"") AS last_at
        FROM ""PosBranchStocks""
        GROUP BY ""StoreId"", ""BranchId"", ""ProductId"", ""VariantId""
        HAVING COUNT(*) > 1;

    UPDATE ""PosBranchStocks"" s
    SET ""Qty"" = d.total_qty, ""UpdatedAt"" = d.last_at
    FROM _sbox_branch_stock_dup d
    WHERE s.""Id"" = d.keep_id;

    DELETE FROM ""PosBranchStocks"" s
    USING _sbox_branch_stock_dup d
    WHERE s.""StoreId"" = d.""StoreId""
      AND s.""BranchId"" = d.""BranchId""
      AND s.""ProductId"" = d.""ProductId""
      AND s.""VariantId"" IS NOT DISTINCT FROM d.""VariantId""
      AND s.""Id"" <> d.keep_id;

    CREATE UNIQUE INDEX IF NOT EXISTS ""UX_PosBranchStocks_Product""
        ON ""PosBranchStocks"" (""StoreId"", ""BranchId"", ""ProductId"") WHERE ""VariantId"" IS NULL;
    CREATE UNIQUE INDEX IF NOT EXISTS ""UX_PosBranchStocks_Variant""
        ON ""PosBranchStocks"" (""StoreId"", ""BranchId"", ""ProductId"", ""VariantId"") WHERE ""VariantId"" IS NOT NULL;
END $$;
");
    }

    protected override void Down(MigrationBuilder migrationBuilder)
    {
        migrationBuilder.Sql(@"
DROP INDEX IF EXISTS ""UX_PosBranchStocks_Variant"";
DROP INDEX IF EXISTS ""UX_PosBranchStocks_Product"";
ALTER TABLE ""PosStockTransferLines"" DROP COLUMN IF EXISTS ""WrittenOffQty"";
");
    }
}
