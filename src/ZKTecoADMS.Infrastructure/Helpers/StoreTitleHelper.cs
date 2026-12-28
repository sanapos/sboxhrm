using Microsoft.EntityFrameworkCore;
using ZKTecoADMS.Application.Authorization;
using ZKTecoADMS.Application.Constants;
using ZKTecoADMS.Domain.Enums;

namespace ZKTecoADMS.Infrastructure.Helpers;

/// <summary>
/// Chức danh riêng của cửa hàng («Thủ quỹ», «HR tổng quan»…): một bảng quyền chủ tự đặt, gán cho tài khoản để thay bảng
/// quyền của vai trò. Vai trò hệ thống vẫn giữ (cấp bậc, chính sách đăng nhập, phạm vi dữ liệu).
/// </summary>
public static class StoreTitleHelper
{
    public static bool IsSystemRole(string? name) =>
        Enum.GetNames<Roles>().Contains(name?.Trim() ?? "", StringComparer.OrdinalIgnoreCase);

    /// <summary>Tên bảng quyền áp cho tài khoản: chức danh riêng còn tồn tại, không thì vai trò.</summary>
    public static async Task<string> PermissionRoleAsync(
        ZKTecoDbContext db, Guid? userId, string role, Guid? storeId, CancellationToken ct = default)
    {
        if (userId is not { } uid || uid == Guid.Empty || storeId is not { } sid || ModulePermissionDefaults.IsSuperRole(role))
            return role;
        var title = await db.Users.AsNoTracking()
            .Where(u => u.Id == uid && u.StoreId == sid)
            .Select(u => u.PermissionRole)
            .FirstOrDefaultAsync(ct);
        if (string.IsNullOrWhiteSpace(title)) return role;
        return await db.RolePermissions.AsNoTracking()
            .AnyAsync(p => p.StoreId == sid && p.RoleName == title && p.IsActive, ct) ? title : role;
    }

    /// <summary>Lý do không xóa được chức danh: còn tài khoản đang dùng (xóa là họ mất / đổi quyền ngay). null = xóa được.</summary>
    public static async Task<string?> DenyDeleteAsync(
        ZKTecoDbContext db, Guid storeId, string title, CancellationToken ct = default)
    {
        if (IsSystemRole(title)) return "Không thể xóa chức danh mặc định của hệ thống";
        var users = await db.Users.AsNoTracking()
            .Where(u => u.StoreId == storeId && (u.PermissionRole == title || u.Role == title))
            .OrderBy(u => u.CreatedAt)
            .Select(u => new { u.FirstName, u.LastName, u.UserName })
            .ToListAsync(ct);
        if (users.Count == 0) return null;
        var names = users.Take(3).Select(u =>
        {
            var full = $"{u.LastName} {u.FirstName}".Trim();
            return full.Length > 0 ? full : u.UserName ?? "";
        });
        var more = users.Count > 3 ? $" và {users.Count - 3} người khác" : "";
        return $"Chức danh đang gán cho {users.Count} tài khoản ({string.Join(", ", names)}{more}). "
               + "Đổi chức danh cho các tài khoản đó trước rồi xóa.";
    }

    /// <summary>
    /// Người không phải chủ không sửa chức danh của chính mình hoặc của người ngang / trên cấp (tự nâng quyền, hạ quyền cấp trên).
    /// </summary>
    public static async Task<string?> DenyEditAsync(
        ZKTecoDbContext db, Guid? storeId, Guid actorId, string actorRole, bool actorIsOwner, string title,
        CancellationToken ct = default)
    {
        if (actorIsOwner || storeId == null || ModulePermissionDefaults.IsSuperRole(actorRole) || IsSystemRole(title)) return null;
        var holders = await db.Users.AsNoTracking()
            .Where(u => u.StoreId == storeId && u.PermissionRole == title)
            .Select(u => new { u.Id, u.Role }).ToListAsync(ct);
        if (holders.Any(h => h.Id == actorId)) return "Không thể tự sửa quyền chức danh của chính mình.";
        var rank = AccountRolePolicy.RankOf(actorRole);
        return holders.Any(h => AccountRolePolicy.RankOf(h.Role) >= rank)
            ? "Chức danh này đang gán cho người ngang hoặc trên cấp của bạn — nhờ chủ cửa hàng sửa."
            : null;
    }
}
