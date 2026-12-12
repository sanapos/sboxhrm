using Microsoft.EntityFrameworkCore.Migrations;

#nullable disable

namespace ZKTecoADMS.Infrastructure.Migrations;

/// <summary>
/// Lưu tỷ lệ quy đổi ĐVT + SL theo đơn vị tồn trên dòng phiếu nhập / phiếu trả NCC lúc hoàn thành,
/// để hủy phiếu / trả hàng trừ đúng số đã cộng kho dù ĐVT bị sửa sau đó. NULL = phiếu cũ (tra theo tên ĐVT).
/// Cùng nội dung với scripts/add_pos_purchase_line_conversion.sql (chạy trên sboxpos.com).
/// </summary>
public partial class AddPurchaseLineConversion : Migration
{
    protected override void Up(MigrationBuilder migrationBuilder)
    {
        migrationBuilder.Sql(@"
ALTER TABLE ""PosStockReceiptLines"" ADD COLUMN IF NOT EXISTS ""ConversionRate"" numeric(18,6) NULL;
ALTER TABLE ""PosStockReceiptLines"" ADD COLUMN IF NOT EXISTS ""BaseQty"" numeric(18,4) NULL;
ALTER TABLE ""PosPurchaseReturnLines"" ADD COLUMN IF NOT EXISTS ""ConversionRate"" numeric(18,6) NULL;
ALTER TABLE ""PosPurchaseReturnLines"" ADD COLUMN IF NOT EXISTS ""BaseQty"" numeric(18,4) NULL;
");
    }

    protected override void Down(MigrationBuilder migrationBuilder)
    {
        migrationBuilder.Sql(@"
ALTER TABLE ""PosStockReceiptLines"" DROP COLUMN IF EXISTS ""ConversionRate"";
ALTER TABLE ""PosStockReceiptLines"" DROP COLUMN IF EXISTS ""BaseQty"";
ALTER TABLE ""PosPurchaseReturnLines"" DROP COLUMN IF EXISTS ""ConversionRate"";
ALTER TABLE ""PosPurchaseReturnLines"" DROP COLUMN IF EXISTS ""BaseQty"";
");
    }
}
