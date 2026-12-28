using Microsoft.AspNetCore.Authorization;
using Microsoft.AspNetCore.Mvc;
using Microsoft.EntityFrameworkCore;
using ZKTecoADMS.Api.Controllers.Base;
using ZKTecoADMS.Application.Authorization;
using ZKTecoADMS.Application.DTOs.Permissions;
using ZKTecoADMS.Application.Models;
using ZKTecoADMS.Infrastructure;
using ZKTecoADMS.Infrastructure.Helpers;

namespace ZKTecoADMS.Api.Controllers;

/// <summary>
/// Controller cho user lấy quyền hiệu lực của chính mình.
/// Tách riêng khỏi PermissionManagementController (AtLeastAdmin) để Employee/Manager truy cập được.
/// </summary>
[ApiController]
[Route("api/permission-management")]
[Authorize]
public class MyPermissionsController(ZKTecoDbContext context, ILogger<MyPermissionsController> logger) : AuthenticatedControllerBase
{
    /// <summary>
    /// Lấy quyền hiệu lực của user hiện tại (role + department permissions)
    /// </summary>
    [HttpGet("my-permissions")]
    public async Task<ActionResult<AppResponse<List<ModulePermissionDto>>>> GetMyEffectivePermissions()
    {
        var roleClaim = User.FindFirst(System.Security.Claims.ClaimTypes.Role)?.Value ?? "";
        var storeId = CurrentStoreId;

        // Gói vừa được thêm chức năng → cấp quyền vai trò theo mẫu (chạy khi có thay đổi).
        if (storeId.HasValue)
        {
            try
            {
                await StorePermissionSyncHelper.SyncAsync(context, storeId.Value, HttpContext.RequestAborted);
            }
            catch (DbUpdateException ex)
            {
                // Hai yêu cầu đồng bộ cùng lúc — lần sau sẽ đồng bộ lại.
                logger.LogWarning(ex, "Permission package sync failed for store {StoreId}", storeId);
                context.ChangeTracker.Clear();
            }
        }

        // SuperAdmin/Agent/Admin có toàn quyền
        if (ModulePermissionDefaults.IsSuperRole(roleClaim))
        {
            var allModules = await context.Permissions
                .OrderBy(p => p.DisplayOrder)
                .Select(p => new ModulePermissionDto
                {
                    PermissionId = p.Id,
                    Module = p.Module,
                    ModuleDisplayName = p.ModuleDisplayName,
                    DisplayOrder = p.DisplayOrder,
                    CanView = true, CanCreate = true, CanEdit = true,
                    CanDelete = true, CanExport = true, CanApprove = true
                })
                .ToListAsync();
            return Ok(AppResponse<List<ModulePermissionDto>>.Success(allModules));
        }

        // 1. Đồng bộ role permissions: tự thêm module mới còn thiếu cho role hiện tại
        var allPermissionModules = await context.Permissions
            .OrderBy(p => p.DisplayOrder)
            .ToListAsync();

        var permRole = await StoreTitleHelper.PermissionRoleAsync(context, CurrentUserId, roleClaim, storeId);
        await EnsureRolePermissionsCompleteAsync(permRole, storeId, allPermissionModules);

        // 2. Lấy quyền theo Role
        var rolePermissions = await context.RolePermissions
            .Include(rp => rp.Permission)
            .Where(rp => rp.RoleName == permRole &&
                         (rp.StoreId == storeId || rp.StoreId == null) &&
                         rp.IsActive)
            .ToListAsync();

        // 3. Lấy quyền theo Department (override)
        var userId = CurrentUserId;
        var deptPermissions = await context.DepartmentPermissions
            .Include(dp => dp.Permission)
            .Where(dp => dp.UserId == userId &&
                         (dp.StoreId == storeId || dp.StoreId == null) &&
                         dp.IsActive)
            .ToListAsync();

        // 4. Merge: role permissions + department permissions (OR logic)

        var result = allPermissionModules.Select(module =>
        {
            var rolePerm = rolePermissions.Where(rp => rp.PermissionId == module.Id)
                .OrderBy(rp => rp.StoreId == null ? 1 : 0).FirstOrDefault(); // dòng riêng cửa hàng thắng dòng dùng chung
            // Một người có thể được cấp quyền ở nhiều phòng ban: gộp mọi dòng (trước đây lấy một dòng bất kỳ → lúc có lúc mất).
            var dept = deptPermissions.Where(dp => dp.PermissionId == module.Id).ToList();

            var canView = (rolePerm?.CanView ?? false) || dept.Any(d => d.CanView);
            var canDelete = (rolePerm?.CanDelete ?? false) || dept.Any(d => d.CanDelete);
            // Thông báo cá nhân: xem được thì được xóa thông báo của chính mình.
            if (module.Module == "Notification" && canView)
                canDelete = true;

            return new ModulePermissionDto
            {
                PermissionId = module.Id,
                Module = module.Module,
                ModuleDisplayName = module.ModuleDisplayName,
                DisplayOrder = module.DisplayOrder,
                CanView = canView,
                CanCreate = (rolePerm?.CanCreate ?? false) || dept.Any(d => d.CanCreate),
                CanEdit = (rolePerm?.CanEdit ?? false) || dept.Any(d => d.CanEdit),
                CanDelete = canDelete,
                CanExport = (rolePerm?.CanExport ?? false) || dept.Any(d => d.CanExport),
                CanApprove = (rolePerm?.CanApprove ?? false) || dept.Any(d => d.CanApprove),
            };
        }).ToList();

        return Ok(AppResponse<List<ModulePermissionDto>>.Success(result));
    }

    private async Task EnsureRolePermissionsCompleteAsync(string roleName, Guid? storeId, List<ZKTecoADMS.Domain.Entities.Permission> allModules)
    {
        if (string.IsNullOrWhiteSpace(roleName) || allModules.Count == 0)
            return;

        var existingPermissionIds = await context.RolePermissions
            .Where(rp => rp.RoleName == roleName && (rp.StoreId == storeId || rp.StoreId == null) && rp.IsActive)
            .Select(rp => rp.PermissionId)
            .ToListAsync();

        var existingSet = existingPermissionIds.ToHashSet();
        var missingModules = allModules.Where(m => !existingSet.Contains(m.Id)).ToList();
        var changed = false;
        var titleName = missingModules.Count == 0 || StoreTitleHelper.IsSystemRole(roleName)
            ? null
            : await context.RolePermissions.Where(rp => rp.StoreId == storeId && rp.RoleName == roleName)
                .Select(rp => rp.RoleDisplayName).FirstOrDefaultAsync();
        // Theo mẫu phân quyền của gói cửa hàng (như lúc tạo cửa hàng) — bảng mặc định cũ cấp rộng hơn nhiều.
        var allowed = missingModules.Count > 0 && storeId.HasValue
            ? (await StorePackageHelper.ResolveAllowedModulesAsync(context, storeId.Value))
                .ToHashSet(StringComparer.OrdinalIgnoreCase)
            : null;

        foreach (var module in missingModules)
        {
            var f = PermissionPresetCatalog.DefaultFlags(roleName, module.Module, allowed);
            var (canView, canCreate, canEdit, canDelete, canExport, canApprove) = (f.V, f.C, f.E, f.D, f.X, f.A);
            context.RolePermissions.Add(new ZKTecoADMS.Domain.Entities.RolePermission
            {
                Id = Guid.NewGuid(),
                StoreId = storeId,
                RoleName = roleName,
                RoleDisplayName = titleName ?? GetRoleDisplayName(roleName),
                PermissionId = module.Id,
                CanView = canView,
                CanCreate = canCreate,
                CanEdit = canEdit,
                CanDelete = canDelete,
                CanExport = canExport,
                CanApprove = canApprove,
                IsActive = true
            });
            changed = true;
        }

        // (Đã bỏ) Trước đây mỗi lần tải quyền đều bật lại «Bán hàng · Duyệt» (thanh toán) cho Thu ngân có «Thêm» mà
        // chưa «Duyệt» — chủ cửa hàng bỏ tick thanh toán của thu ngân thì lần tải sau quyền tự quay lại.

        if (changed)
            await context.SaveChangesAsync();
    }

    private static string GetRoleDisplayName(string roleName) => roleName.ToLower() switch
    {
        "admin" => "Quản trị viên",
        "director" => "Giám đốc",
        "accountant" => "Kế toán",
        "departmenthead" => "Trưởng phòng",
        "manager" => "Quản lý",
        "employee" => "Nhân viên",
        "cashier" => "Thu ngân",
        "waiter" => "Order",
        "kitchen" => "Bếp / Bar",
        "user" => "Người dùng",
        _ => roleName
    };
}
