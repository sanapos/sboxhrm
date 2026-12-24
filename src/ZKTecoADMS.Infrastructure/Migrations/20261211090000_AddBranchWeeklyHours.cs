using Microsoft.EntityFrameworkCore.Migrations;

#nullable disable

namespace ZKTecoADMS.Infrastructure.Migrations;

/// <summary>
/// Giờ mở cửa theo thứ của chi nhánh (JSON, xem BranchWeeklyHours). NULL = mọi ngày theo OpenTime / CloseTime.
/// Trợ lý AI chia ca theo giờ hoạt động dùng cột này. Server thật thêm cột ở ZKTecoDbInitializer
/// (ALTER TABLE … IF NOT EXISTS) và scripts/add_branch_weekly_hours.sql cho sboxpos.com.
/// </summary>
public partial class AddBranchWeeklyHours : Migration
{
    protected override void Up(MigrationBuilder migrationBuilder)
    {
        migrationBuilder.AddColumn<string>(
            name: "WeeklyHoursJson",
            table: "Branches",
            type: "character varying(1000)",
            maxLength: 1000,
            nullable: true);
    }

    protected override void Down(MigrationBuilder migrationBuilder)
    {
        migrationBuilder.DropColumn(
            name: "WeeklyHoursJson",
            table: "Branches");
    }
}
