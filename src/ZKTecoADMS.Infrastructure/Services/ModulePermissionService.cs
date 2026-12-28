using Microsoft.Extensions.Caching.Memory;
using Microsoft.EntityFrameworkCore;
using ZKTecoADMS.Application.Authorization;
using ZKTecoADMS.Application.Constants;
using ZKTecoADMS.Application.DTOs.Permissions;
using ZKTecoADMS.Application.Interfaces;
using ZKTecoADMS.Infrastructure;

namespace ZKTecoADMS.Infrastructure.Services;

public class ModulePermissionService(ZKTecoDbContext db, Microsoft.Extensions.Caching.Memory.IMemoryCache cache) : IModulePermissionService
{
    private IReadOnlyDictionary<string, ModulePermissionDto>? _requestCache;
    private (Guid UserId, string Role, Guid? StoreId) _cacheKey;

    public async Task<IReadOnlyDictionary<string, ModulePermissionDto>> GetEffectivePermissionsAsync(
        Guid userId,
        string role,
        Guid? storeId,
        CancellationToken cancellationToken = default)
    {
        if (_requestCache != null && _cacheKey == (userId, role, storeId))
            return _requestCache;

        // Cache ngắn giữa các request (đổi quyền có hiệu lực sau tối đa 20 giây).
        var map = await cache.GetOrCreateAsync($"modperm:{userId}:{role}:{storeId}", async e =>
        {
            e.AbsoluteExpirationRelativeToNow = TimeSpan.FromSeconds(20);
            e.Size = 1; // MemoryCache của API có SizeLimit — thiếu Size là lỗi 500 mọi request
            return await LoadMapAsync(userId, role, storeId, CancellationToken.None);
        }) ?? await LoadMapAsync(userId, role, storeId, cancellationToken);
        _cacheKey = (userId, role, storeId);
        _requestCache = map;
        return map;
    }

    public async Task<bool> HasPermissionAsync(
        Guid userId,
        string role,
        Guid? storeId,
        string module,
        ModulePermissionAction action,
        CancellationToken cancellationToken = default)
    {
        if (string.IsNullOrWhiteSpace(module))
            return true;

        if (ModulePermissionDefaults.IsSuperRole(role))
            return true;

        var map = await GetEffectivePermissionsAsync(userId, role, storeId, cancellationToken);
        if (map.TryGetValue(module, out var perm))
        {
            var granted = action switch
            {
                ModulePermissionAction.View => perm.CanView,
                ModulePermissionAction.Create => perm.CanCreate,
                ModulePermissionAction.Edit => perm.CanEdit,
                ModulePermissionAction.Delete => perm.CanDelete,
                ModulePermissionAction.Export => perm.CanExport,
                ModulePermissionAction.Approve => perm.CanApprove,
                _ => false
            };
            if (granted)
                return true;
        }

        return ModulePermissionImplicitGrants.TryGrant(module, action, map);
    }

    private async Task<IReadOnlyDictionary<string, ModulePermissionDto>> LoadMapAsync(
        Guid userId,
        string role,
        Guid? storeId,
        CancellationToken cancellationToken)
    {
        if (ModulePermissionDefaults.IsSuperRole(role))
        {
            var all = await db.Permissions
                .AsNoTracking()
                .OrderBy(p => p.DisplayOrder)
                .Select(p => new ModulePermissionDto
                {
                    PermissionId = p.Id,
                    Module = p.Module,
                    ModuleDisplayName = p.ModuleDisplayName,
                    DisplayOrder = p.DisplayOrder,
                    CanView = true,
                    CanCreate = true,
                    CanEdit = true,
                    CanDelete = true,
                    CanExport = true,
                    CanApprove = true
                })
                .ToListAsync(cancellationToken);
            return all.ToDictionary(p => p.Module, StringComparer.Ordinal);
        }

        var allModules = await db.Permissions.AsNoTracking().OrderBy(p => p.DisplayOrder).ToListAsync(cancellationToken);

        var permRole = await ZKTecoADMS.Infrastructure.Helpers.StoreTitleHelper.PermissionRoleAsync(db, userId, role, storeId, cancellationToken);
        var rolePermissions = await db.RolePermissions
            .AsNoTracking()
            .Where(rp => rp.RoleName == permRole &&
                         (rp.StoreId == storeId || rp.StoreId == null) &&
                         rp.IsActive)
            .ToListAsync(cancellationToken);

        var deptPermissions = await db.DepartmentPermissions
            .AsNoTracking()
            .Where(dp => dp.UserId == userId &&
                         (dp.StoreId == storeId || dp.StoreId == null) &&
                         dp.IsActive)
            .ToListAsync(cancellationToken);

        var result = allModules.Select(module =>
        {
            var rolePerm = rolePermissions.Where(rp => rp.PermissionId == module.Id)
                .OrderBy(rp => rp.StoreId == null ? 1 : 0).FirstOrDefault(); // dòng riêng cửa hàng thắng dòng dùng chung
            // Một người có thể được cấp quyền ở nhiều phòng ban: gộp mọi dòng (trước đây lấy một dòng bất kỳ → lúc có lúc mất).
            var dept = deptPermissions.Where(dp => dp.PermissionId == module.Id).ToList();
            return new ModulePermissionDto
            {
                PermissionId = module.Id,
                Module = module.Module,
                ModuleDisplayName = module.ModuleDisplayName,
                DisplayOrder = module.DisplayOrder,
                CanView = (rolePerm?.CanView ?? false) || dept.Any(d => d.CanView),
                CanCreate = (rolePerm?.CanCreate ?? false) || dept.Any(d => d.CanCreate),
                CanEdit = (rolePerm?.CanEdit ?? false) || dept.Any(d => d.CanEdit),
                CanDelete = (rolePerm?.CanDelete ?? false) || dept.Any(d => d.CanDelete),
                CanExport = (rolePerm?.CanExport ?? false) || dept.Any(d => d.CanExport),
                CanApprove = (rolePerm?.CanApprove ?? false) || dept.Any(d => d.CanApprove),
            };
        }).ToList();

        return result.ToDictionary(p => p.Module, StringComparer.Ordinal);
    }
}
