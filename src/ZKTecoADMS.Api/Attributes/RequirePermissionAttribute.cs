using Microsoft.AspNetCore.Mvc;
using Microsoft.AspNetCore.Mvc.Filters;
using Microsoft.EntityFrameworkCore;
using System.Security.Claims;
using ZKTecoADMS.Application.Authorization;
using ZKTecoADMS.Application.Models;
using ZKTecoADMS.Infrastructure;
using ZKTecoADMS.Infrastructure.Helpers;

namespace ZKTecoADMS.Api.Attributes;

/// <summary>
/// Attribute để kiểm tra quyền truy cập module
/// </summary>
[AttributeUsage(AttributeTargets.Method | AttributeTargets.Class, AllowMultiple = true)]
public class RequirePermissionAttribute : Attribute, IAsyncAuthorizationFilter
{
    public string Module { get; }
    public PermissionAction Action { get; }

    public RequirePermissionAttribute(string module, PermissionAction action)
    {
        Module = module;
        Action = action;
    }

    public async Task OnAuthorizationAsync(AuthorizationFilterContext context)
    {
        var user = context.HttpContext.User;
        
        if (!user.Identity?.IsAuthenticated ?? true)
        {
            context.Result = new UnauthorizedObjectResult(
                AppResponse<object>.Error("Unauthorized"));
            return;
        }

        context.HttpContext.RequestServices.GetService<ZKTecoADMS.Infrastructure.Services.RequestModuleScope>()?.Add(Module);

        // Lấy role từ claims
        var roleClaim = user.FindFirst(ClaimTypes.Role)?.Value;
        
        if (string.IsNullOrEmpty(roleClaim))
        {
            context.Result = new ForbidResult();
            return;
        }

        // SuperAdmin/Agent: toàn quyền (không thuộc cửa hàng)
        if (roleClaim is "SuperAdmin" or "Agent")
        {
            return;
        }

        var storeIdClaim = user.FindFirst("storeId")?.Value;
        var dbContext = context.HttpContext.RequestServices.GetRequiredService<ZKTecoDbContext>();

        if (!string.IsNullOrEmpty(storeIdClaim) && Guid.TryParse(storeIdClaim, out var packageStoreId))
        {
            if (!FeatureModuleCatalog.IsSelfService(Module))
            {
                var allowed = await StorePackageHelper.ResolveAllowedModulesAsync(
                    dbContext, packageStoreId, context.HttpContext.RequestAborted);
                if (!StorePackageHelper.PackageIncludes(allowed, Module))
                {
                    context.Result = new ObjectResult(
                        AppResponse<object>.Error(
                            $"Gói dịch vụ không bao gồm chức năng \"{FeatureModuleCatalog.DisplayNameOf(Module)}\". Vui lòng nâng cấp gói."))
                    {
                        StatusCode = StatusCodes.Status403Forbidden
                    };
                    return;
                }
            }
        }

        // Admin (chủ cửa hàng) toàn quyền role trong cửa hàng (đã qua kiểm tra gói ở trên) —
        // khớp my-permissions, ModulePermissionService và app (StoreRoleHelper.isFullAccess).
        if (ModulePermissionDefaults.IsSuperRole(roleClaim))
        {
            return;
        }

        if (string.IsNullOrEmpty(storeIdClaim))
        {
            context.Result = new ForbidResult();
            return;
        }

        var storeId = Guid.Parse(storeIdClaim);
        var userIdClaim = user.FindFirst(ClaimTypes.NameIdentifier)?.Value;
        Guid? userId = !string.IsNullOrEmpty(userIdClaim) ? Guid.Parse(userIdClaim) : null;

        // 1. Kiểm tra quyền theo Role (RolePermission) — tài khoản có chức danh riêng thì theo bảng quyền của chức danh
        roleClaim = await StoreTitleHelper.PermissionRoleAsync(
            dbContext, userId, roleClaim, storeId, context.HttpContext.RequestAborted);
        var rolePermission = await dbContext.RolePermissions
            .Include(rp => rp.Permission)
            .Where(rp =>
                rp.RoleName == roleClaim &&
                rp.Permission.Module == Module &&
                (rp.StoreId == storeId || rp.StoreId == null) &&
                rp.IsActive)
            .OrderBy(rp => rp.StoreId == null ? 1 : 0) // dòng riêng cửa hàng thắng dòng dùng chung
            .FirstOrDefaultAsync();

        bool hasRolePermission = rolePermission != null && CheckAction(rolePermission.CanView, rolePermission.CanCreate, rolePermission.CanEdit, rolePermission.CanDelete, rolePermission.CanExport, rolePermission.CanApprove);

        // 2. Kiểm tra quyền theo Phòng ban (DepartmentPermission) - OR với RolePermission.
        // Phải dùng biểu thức EF-translatable (không gọi CheckAction trong LINQ).
        bool hasDeptPermission = false;
        if (userId.HasValue)
        {
            var deptBase = dbContext.DepartmentPermissions
                .Where(dp =>
                    dp.UserId == userId.Value &&
                    dp.Permission!.Module == Module &&
                    (dp.StoreId == storeId || dp.StoreId == null) &&
                    dp.IsActive);

            hasDeptPermission = Action switch
            {
                PermissionAction.View => await deptBase.AnyAsync(dp => dp.CanView),
                PermissionAction.Create => await deptBase.AnyAsync(dp => dp.CanCreate),
                PermissionAction.Edit => await deptBase.AnyAsync(dp => dp.CanEdit),
                PermissionAction.Delete => await deptBase.AnyAsync(dp => dp.CanDelete),
                PermissionAction.Export => await deptBase.AnyAsync(dp => dp.CanExport),
                PermissionAction.Approve => await deptBase.AnyAsync(dp => dp.CanApprove),
                _ => false
            };
        }

        if (!hasRolePermission && !hasDeptPermission)
        {
            context.Result = new ObjectResult(
                AppResponse<object>.Error($"Bạn không có quyền {GetActionDisplayName(Action)} «{ZKTecoADMS.Api.Authorization.ModuleDisplayName.Of(Module)}»"))
            {
                StatusCode = StatusCodes.Status403Forbidden
            };
        }
    }

    private static string GetActionDisplayName(PermissionAction action) => action switch
    {
        PermissionAction.View => "xem",
        PermissionAction.Create => "tạo mới",
        PermissionAction.Edit => "chỉnh sửa",
        PermissionAction.Delete => "xóa",
        PermissionAction.Export => "xuất báo cáo",
        PermissionAction.Approve => "duyệt",
        _ => "truy cập"
    };

    private bool CheckAction(bool canView, bool canCreate, bool canEdit, bool canDelete, bool canExport, bool canApprove) => Action switch
    {
        PermissionAction.View => canView,
        PermissionAction.Create => canCreate,
        PermissionAction.Edit => canEdit,
        PermissionAction.Delete => canDelete,
        PermissionAction.Export => canExport,
        PermissionAction.Approve => canApprove,
        _ => false
    };
}

/// <summary>
/// Loại hành động trong permission
/// </summary>
public enum PermissionAction
{
    View,
    Create,
    Edit,
    Delete,
    Export,
    Approve
}
