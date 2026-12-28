using Microsoft.EntityFrameworkCore.Migrations;

#nullable disable

namespace ZKTecoADMS.Infrastructure.Migrations;

/// <summary>
/// Ai khóa / ngừng cửa hàng — đại lý không mở lại được cửa hàng do Super Admin khóa; chức danh riêng gán cho tài khoản.
/// Cùng nội dung ở ZKTecoDbInitializer (MigrateAsync có thể bị bỏ qua) và scripts/add_store_lock_owner.sql.
/// </summary>
public partial class StoreLockOwner : Migration
{
    protected override void Up(MigrationBuilder migrationBuilder)
    {
        migrationBuilder.Sql(@"ALTER TABLE ""Stores"" ADD COLUMN IF NOT EXISTS ""LockedByRole"" text NULL;
ALTER TABLE ""Stores"" ADD COLUMN IF NOT EXISTS ""DeactivatedByRole"" text NULL;
ALTER TABLE ""AspNetUsers"" ADD COLUMN IF NOT EXISTS ""PermissionRole"" text NULL;");
    }

    protected override void Down(MigrationBuilder migrationBuilder)
    {
        migrationBuilder.Sql(@"ALTER TABLE ""Stores"" DROP COLUMN IF EXISTS ""LockedByRole"";
ALTER TABLE ""Stores"" DROP COLUMN IF EXISTS ""DeactivatedByRole"";
ALTER TABLE ""AspNetUsers"" DROP COLUMN IF EXISTS ""PermissionRole"";");
    }
}
