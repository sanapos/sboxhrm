using Microsoft.EntityFrameworkCore.Migrations;

#nullable disable

namespace ZKTecoADMS.Infrastructure.Migrations;

/// <summary>
/// Phiếu kiểm kho «kiểm mù»: người đếm (nhân viên) không thấy tồn sổ / chênh lệch / giá trị lệch, chỉ nhập số đếm.
/// Cột boolean NOT NULL DEFAULT false — phiếu cũ là phiếu thường.
/// </summary>
public partial class AddStockCountIsBlind : Migration
{
    protected override void Up(MigrationBuilder migrationBuilder)
    {
        migrationBuilder.Sql(
            "ALTER TABLE \"PosStockCounts\" ADD COLUMN IF NOT EXISTS \"IsBlind\" boolean NOT NULL DEFAULT false;");
    }

    protected override void Down(MigrationBuilder migrationBuilder)
    {
        migrationBuilder.Sql(
            "ALTER TABLE \"PosStockCounts\" DROP COLUMN IF EXISTS \"IsBlind\";");
    }
}
