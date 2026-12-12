using Microsoft.EntityFrameworkCore.Migrations;

#nullable disable

namespace ZKTecoADMS.Infrastructure.Migrations;

/// <summary>
/// Phiếu kiểm kho nhớ các lô mã quét (batchId do máy gửi) đã cộng vào số đếm: máy kiểm kho mất mạng
/// gửi lại cùng lô thì máy chủ bỏ qua, không cộng đôi. Cột text, NULL = chưa quét lô nào.
/// </summary>
public partial class AddStockCountScanBatchIds : Migration
{
    protected override void Up(MigrationBuilder migrationBuilder)
    {
        migrationBuilder.Sql(
            "ALTER TABLE \"PosStockCounts\" ADD COLUMN IF NOT EXISTS \"ScanBatchIds\" text NULL;");
    }

    protected override void Down(MigrationBuilder migrationBuilder)
    {
        migrationBuilder.Sql(
            "ALTER TABLE \"PosStockCounts\" DROP COLUMN IF EXISTS \"ScanBatchIds\";");
    }
}
