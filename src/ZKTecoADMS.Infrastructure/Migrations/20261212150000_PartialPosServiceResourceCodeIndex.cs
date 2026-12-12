using Microsoft.EntityFrameworkCore.Migrations;

#nullable disable

namespace ZKTecoADMS.Infrastructure.Migrations;

/// <summary>
/// Mã bàn / phòng chỉ cần không trùng giữa các bàn chưa xóa — cùng nội dung
/// scripts/fix_pos_service_resource_code_index.sql. Xóa bàn là xóa mềm; chỉ mục cũ tính cả bàn đã xóa nên tạo lại
/// cùng mã (hoặc «Tạo nhanh» sinh lại mã cũ) bị lỗi trùng khóa.
/// </summary>
public partial class PartialPosServiceResourceCodeIndex : Migration
{
    protected override void Up(MigrationBuilder migrationBuilder)
    {
        migrationBuilder.Sql(@"
DO $$
BEGIN
    IF to_regclass('""PosServiceResources""') IS NULL THEN
        RETURN;
    END IF;
    IF EXISTS (SELECT 1 FROM pg_indexes
               WHERE tablename = 'PosServiceResources'
                 AND indexname = 'IX_PosServiceResources_StoreId_Code'
                 AND indexdef NOT ILIKE '%WHERE%') THEN
        DROP INDEX ""IX_PosServiceResources_StoreId_Code"";
    END IF;
    CREATE UNIQUE INDEX IF NOT EXISTS ""IX_PosServiceResources_StoreId_Code""
        ON ""PosServiceResources"" (""StoreId"", ""Code"") WHERE ""Deleted"" IS NULL;
END $$;");
    }

    protected override void Down(MigrationBuilder migrationBuilder)
    {
    }
}
