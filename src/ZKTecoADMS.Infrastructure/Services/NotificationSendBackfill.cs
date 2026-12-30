using Microsoft.EntityFrameworkCore;
using Microsoft.Extensions.Logging;
using ZKTecoADMS.Application.Authorization;

namespace ZKTecoADMS.Infrastructure.Services;

/// <summary>
/// Một lần: Quản lý và Giám đốc của cửa hàng đang dùng có sẵn quyền gửi thông báo cho nhân viên, như cửa hàng tạo sau này
/// (<see cref="PermissionPresetCatalog"/>). Trước đây bảng Phân quyền không có ô «Gửi thông báo» nên dòng đang tắt là do mẫu
/// cũ, không phải ý chủ cửa hàng. Giữ nguyên bảng đã bỏ cả «Xem» và chức danh cửa hàng tự đặt.
/// Chỉ chạy đúng một lần: từ đó chủ bỏ đánh dấu thì máy chủ khởi động lại không bật lên nữa.
/// </summary>
public static class NotificationSendBackfill
{
    public const string MigrationId = "perm-notification-send-v1";

    /// <returns>Số bảng quyền được bật thêm (0 = đã chạy từ trước, hoặc không còn bảng nào thiếu).</returns>
    public static async Task<int> RunAsync(ZKTecoDbContext db, ILogger logger, CancellationToken ct = default)
    {
        await db.Database.ExecuteSqlRawAsync(
            @"CREATE TABLE IF NOT EXISTS ""SboxDataMigrations"" (""Id"" character varying(100) NOT NULL PRIMARY KEY, ""AppliedAt"" timestamp with time zone NOT NULL DEFAULT now());", ct);
        // Đánh dấu đã chạy và bật quyền trong cùng một câu lệnh: hoặc cả hai, hoặc không gì cả; hai máy chủ khởi động cùng
        // lúc thì chỉ một máy làm.
        var granted = await db.Database.ExecuteSqlRawAsync(
            @"WITH first_run AS (
  INSERT INTO ""SboxDataMigrations"" (""Id"") VALUES ({0}) ON CONFLICT DO NOTHING RETURNING ""Id"")
UPDATE ""RolePermissions"" rp SET ""CanCreate"" = true, ""UpdatedAt"" = now(), ""UpdatedBy"" = {0}
  FROM ""Permissions"" p
  WHERE EXISTS (SELECT 1 FROM first_run)
    AND p.""Id"" = rp.""PermissionId"" AND p.""Module"" = 'Notification'
    AND rp.""RoleName"" IN ('Manager', 'Director') AND rp.""CanView"" AND NOT rp.""CanCreate""", [MigrationId], ct);
        if (granted > 0)
            logger.LogInformation("Notification send backfill: bật «Gửi thông báo» cho {Count} bảng quyền Quản lý / Giám đốc", granted);
        return granted;
    }
}
