using Microsoft.EntityFrameworkCore.Migrations;

#nullable disable

namespace ZKTecoADMS.Infrastructure.Migrations;

/// <summary>
/// Múi giờ riêng cho từng máy chấm công (phút lệch so với UTC). NULL = mặc định Việt Nam
/// (UTC+07:00), đúng cho gần như toàn bộ máy đang chạy; máy đặt ở nước ngoài đặt riêng.
/// Server dùng giá trị này khi trả giờ cho máy lúc bắt tay (SyncTime=1 / ?type=time).
/// </summary>
public partial class AddDeviceTimeZone : Migration
{
    protected override void Up(MigrationBuilder migrationBuilder)
    {
        migrationBuilder.AddColumn<int>(
            name: "TimeZoneMinutes",
            table: "Devices",
            type: "integer",
            nullable: true);
    }

    protected override void Down(MigrationBuilder migrationBuilder)
    {
        migrationBuilder.DropColumn(
            name: "TimeZoneMinutes",
            table: "Devices");
    }
}
