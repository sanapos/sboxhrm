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
            !string.IsNullOrWhiteSpace(r.Module) ? r.Module! : moduleById.GetValueOrDefault(r.PermissionId, ""),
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
            mine.TryGetValue(g.Module, out var have);
            bool Bad(bool want, bool? before, bool? mineFlag) => want && before != true && mineFlag != true;
            if (Bad(g.V, had?.CanView, have?.CanView) || Bad(g.C, had?.CanCreate, have?.CanCreate)
                || Bad(g.E, had?.CanEdit, have?.CanEdit) || Bad(g.D, had?.CanDelete, have?.CanDelete)
                || Bad(g.X, had?.CanExport, have?.CanExport) || Bad(g.A, had?.CanApprove, have?.CanApprove))
                return $"Không thể bật quyền «{g.Module}» cho vai trò {roleName} vượt quá quyền của chính bạn.";
        }
        return null;
    }
}
