using Microsoft.EntityFrameworkCore.Migrations;

#nullable disable

namespace ZKTecoADMS.Infrastructure.Migrations;

/// <summary>
/// Tên đăng nhập duy nhất theo từng cửa hàng — cùng nội dung scripts/fix_aspnetusers_username_per_store.sql.
/// Đăng nhập theo mã cửa hàng + tên nên mỗi cửa hàng đều đặt được «thungan»; chỉ mục UserNameIndex mặc định của
/// Identity (duy nhất toàn hệ thống) chặn việc đó.
/// </summary>
public partial class UserNamePerStore : Migration
{
    /// <summary>ZKTecoDbInitializer cũng chạy lúc khởi động (MigrateAsync có thể bị bỏ qua) — chạy lại nhiều lần an toàn.</summary>
    public const string UpSql = @"
DO $$
BEGIN
    IF to_regclass('""AspNetUsers""') IS NULL THEN
        RETURN;
    END IF;
    CREATE UNIQUE INDEX IF NOT EXISTS ""UX_AspNetUsers_Store_UserName""
        ON ""AspNetUsers"" (""StoreId"", ""NormalizedUserName"") NULLS NOT DISTINCT
        WHERE ""NormalizedUserName"" IS NOT NULL;
    IF EXISTS (SELECT 1 FROM pg_indexes
               WHERE tablename = 'AspNetUsers'
                 AND indexname = 'UserNameIndex'
                 AND indexdef ILIKE 'CREATE UNIQUE%') THEN
        DROP INDEX ""UserNameIndex"";
    END IF;
    CREATE INDEX IF NOT EXISTS ""UserNameIndex"" ON ""AspNetUsers"" (""NormalizedUserName"");
END $$;";

    protected override void Up(MigrationBuilder migrationBuilder) => migrationBuilder.Sql(UpSql);

    protected override void Down(MigrationBuilder migrationBuilder)
    {
    }
}
