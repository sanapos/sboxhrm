using Microsoft.EntityFrameworkCore;
using ZKTecoADMS.Application.Authorization;
using ZKTecoADMS.Application.DTOs.Permissions;
using ZKTecoADMS.Application.Interfaces;
using ZKTecoADMS.Infrastructure;

namespace ZKTecoADMS.Api.Controllers;

/// <summary>
/// Sửa quyền của một vai trò: người không phải chủ chỉ được BẬT THÊM những quyền chính mình đang có (như cấp quyền
/// phòng ban). Trước đây chỉ kiểm hạng vai trò → Giám đốc có quyền «Vai trò · Sửa» bật cho vai trò Quản lý những quyền
/// mình không có (Cửa hàng, Thiết lập, Tài khoản…) rồi tạo tài khoản Quản lý để dùng. Quyền vai trò ĐANG có (chủ đã bật)
/// giữ nguyên được — lưu lại không bị chặn.
/// </summary>
public static class RoleGrantGuard
{
    public record Grant(string Module, bool V, bool C, bool E, bool D, bool X, bool A);

    public static IEnumerable<Grant> FromRequests(IEnumerable<ModulePermissionRequest> reqs,
        IReadOnlyDictionary<Guid, string> moduleById) =>
        reqs.Select(r => new Grant(
            // Lưu theo mã quyền → kiểm cũng phải theo mã quyền. Trước đây kiểm theo tên máy gửi: gửi mã «Bảng lương»
            // kèm tên «Home» là bật được quyền chính mình không có.
            moduleById.GetValueOrDefault(r.PermissionId) ?? r.Module?.Trim() ?? "",
            r.CanView, r.CanCreate, r.CanEdit, r.CanDelete, r.CanExport, r.CanApprove));

    public static async Task<string?> DenyAsync(
        ZKTecoDbContext db, IServiceProvider services, Guid actorId, string actorRole, bool actorIsOwner,
        Guid storeId, string roleName, IEnumerable<Grant> grants)
    {
        if (actorIsOwner || ModulePermissionDefaults.IsSuperRole(actorRole)) return null;
        var existing = (await db.RolePermissions.AsNoTracking()
                .Where(p => p.StoreId == storeId && p.RoleName == roleName && p.IsActive && p.Permission != null)
                .Select(p => new { p.Permission!.Module, p.CanView, p.CanCreate, p.CanEdit, p.CanDelete, p.CanExport, p.CanApprove })
                .ToListAsync())
            .GroupBy(p => p.Module, StringComparer.OrdinalIgnoreCase)
            .ToDictionary(g => g.Key, g => g.First(), StringComparer.OrdinalIgnoreCase);
        var mine = await services.GetRequiredService<IModulePermissionService>()
            .GetEffectivePermissionsAsync(actorId, actorRole, storeId);
        foreach (var g in grants)
        {
            if (string.IsNullOrWhiteSpace(g.Module)) continue;
            existing.TryGetValue(g.Module, out var had);
            var before = had == null ? null
                : new Grant(g.Module, had.CanView, had.CanCreate, had.CanEdit, had.CanDelete, had.CanExport, had.CanApprove);
            if (Exceeds(g, before, mine.GetValueOrDefault(g.Module)))
                return $"Không thể bật quyền «{FeatureModuleCatalog.DisplayNameOf(g.Module)}» cho vai trò {roleName} vượt quá quyền của chính bạn.";
        }
        return null;
    }

    static bool Exceeds(Grant want, Grant? before, ModulePermissionDto? mine)
    {
        static bool Bad(bool want, bool? before, bool? mineFlag) => want && before != true && mineFlag != true;
        return Bad(want.V, before?.V, mine?.CanView) || Bad(want.C, before?.C, mine?.CanCreate)
               || Bad(want.E, before?.E, mine?.CanEdit) || Bad(want.D, before?.D, mine?.CanDelete)
               || Bad(want.X, before?.X, mine?.CanExport) || Bad(want.A, before?.A, mine?.CanApprove);
    }

    /// <summary>
    /// Các chức danh riêng của cửa hàng mà người này được gán cho tài khoản khác: chủ — mọi chức danh; người khác — chỉ
    /// chức danh có quyền không vượt quyền của chính mình (chức danh không có cấp bậc nên phải so từng quyền).
    /// </summary>
    public static async Task<List<(string Code, string Name)>> AssignableTitlesAsync(
        ZKTecoDbContext db, IServiceProvider services, Guid actorId, string actorRole, bool actorIsOwner, Guid storeId)
    {
        var system = Enum.GetNames<ZKTecoADMS.Domain.Enums.Roles>();
        var rows = await db.RolePermissions.AsNoTracking()
            .Where(p => p.StoreId == storeId && p.IsActive && p.Permission != null && !system.Contains(p.RoleName))
            .Select(p => new
            {
                p.RoleName, p.RoleDisplayName, p.Permission!.Module,
                p.CanView, p.CanCreate, p.CanEdit, p.CanDelete, p.CanExport, p.CanApprove
            })
            .ToListAsync();
        var full = actorIsOwner || ModulePermissionDefaults.IsSuperRole(actorRole);
        var mine = full || rows.Count == 0 ? null : await services.GetRequiredService<IModulePermissionService>()
            .GetEffectivePermissionsAsync(actorId, actorRole, storeId);
        return rows
            .Where(r => !system.Contains(r.RoleName, StringComparer.OrdinalIgnoreCase))
            .GroupBy(r => r.RoleName)
            .Where(g => full || !g.Any(r => Exceeds(
                new Grant(r.Module, r.CanView, r.CanCreate, r.CanEdit, r.CanDelete, r.CanExport, r.CanApprove),
                null, mine!.GetValueOrDefault(r.Module))))
            .Select(g => (g.Key, g.Select(r => r.RoleDisplayName).FirstOrDefault(n => !string.IsNullOrWhiteSpace(n)) ?? g.Key))
            .OrderBy(t => t.Item2)
            .ToList();
    }
}
