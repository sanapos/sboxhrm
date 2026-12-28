using System.Security.Claims;
using Microsoft.AspNetCore.Mvc;
using Microsoft.AspNetCore.Mvc.Filters;
using ZKTecoADMS.Application.Constants;
using ZKTecoADMS.Application.Interfaces;
using ZKTecoADMS.Application.Models;

namespace ZKTecoADMS.Api.Authorization;

public sealed class RequireAnyModulePermissionFilter(
    string[] modules,
    ModulePermissionAction action,
    IModulePermissionService permissionService) : IAsyncAuthorizationFilter
{
    public async Task OnAuthorizationAsync(AuthorizationFilterContext context)
    {
        var user = context.HttpContext.User;
        if (user.Identity?.IsAuthenticated != true)
            return;
        context.HttpContext.RequestServices.GetService<ZKTecoADMS.Infrastructure.Services.RequestModuleScope>()?.Add(modules);

        if (!TryGetUserContext(user, out var userId, out var role, out var storeId))
        {
            context.Result = new ObjectResult(AppResponse<object>.Fail("Không xác định được người dùng."))
            {
                StatusCode = StatusCodes.Status401Unauthorized
            };
            return;
        }

        foreach (var module in modules)
        {
            if (await permissionService.HasPermissionAsync(
                    userId, role, storeId, module, action, context.HttpContext.RequestAborted))
                return;
        }

        var moduleList = string.Join(" hoặc ", modules.Select(m => $"«{ModuleDisplayName.Of(m)}»"));
        var actionLabel = action switch
        {
            ModulePermissionAction.View => "xem",
            ModulePermissionAction.Create => "tạo mới",
            ModulePermissionAction.Edit => "chỉnh sửa",
            ModulePermissionAction.Delete => "xóa",
            ModulePermissionAction.Export => "xuất dữ liệu",
            ModulePermissionAction.Approve => "duyệt",
            _ => action.ToString().ToLowerInvariant()
        };

        context.Result = new ObjectResult(
            AppResponse<object>.Fail($"Tài khoản không có quyền {actionLabel} {moduleList}."))
        {
            StatusCode = StatusCodes.Status403Forbidden
        };
    }

    private static bool TryGetUserContext(
        ClaimsPrincipal user,
        out Guid userId,
        out string role,
        out Guid? storeId)
    {
        userId = Guid.Empty;
        role = user.FindFirst(ClaimTypes.Role)?.Value ?? "";
        storeId = null;

        var userIdClaim = user.FindFirst("id")?.Value
                          ?? user.FindFirst(ClaimTypes.NameIdentifier)?.Value;
        if (string.IsNullOrEmpty(userIdClaim) || !Guid.TryParse(userIdClaim, out userId))
            return false;

        var storeClaim = user.FindFirst("storeId")?.Value;
        if (!string.IsNullOrEmpty(storeClaim) && Guid.TryParse(storeClaim, out var sid))
            storeId = sid;

        return !string.IsNullOrEmpty(role);
    }
}
