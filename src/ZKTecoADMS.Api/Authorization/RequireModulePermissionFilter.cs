using System.Security.Claims;
using Microsoft.AspNetCore.Mvc;
using Microsoft.AspNetCore.Mvc.Filters;
using ZKTecoADMS.Application.Constants;
using ZKTecoADMS.Application.Interfaces;
using ZKTecoADMS.Application.Models;

namespace ZKTecoADMS.Api.Authorization;

public sealed class RequireModulePermissionFilter(
    string module,
    ModulePermissionAction action,
    IModulePermissionService permissionService) : IAsyncAuthorizationFilter
{
    public async Task OnAuthorizationAsync(AuthorizationFilterContext context)
    {
        var user = context.HttpContext.User;
        if (user.Identity?.IsAuthenticated != true)
            return;
        context.HttpContext.RequestServices.GetService<ZKTecoADMS.Infrastructure.Services.RequestModuleScope>()?.Add(module);

        if (!TryGetUserContext(user, out var userId, out var role, out var storeId))
        {
            context.Result = new ObjectResult(AppResponse<object>.Fail("Không xác định được người dùng."))
            {
                StatusCode = StatusCodes.Status401Unauthorized
            };
            return;
        }

        // Endpoint báo cáo dùng chung cho xem và tải tệp (?format=excel): tải tệp cần quyền «Xuất» — trước đây chỉ cần
        // «Xem» nên vai trò bị bỏ quyền xuất vẫn tải được cả bảng ra Excel.
        var required = action;
        if (required == ModulePermissionAction.View
            && context.HttpContext.Request.Query.TryGetValue("format", out var fmt)
            && (string.Equals(fmt.ToString(), "excel", StringComparison.OrdinalIgnoreCase)
                || string.Equals(fmt.ToString(), "xlsx", StringComparison.OrdinalIgnoreCase)
                || string.Equals(fmt.ToString(), "csv", StringComparison.OrdinalIgnoreCase)))
            required = ModulePermissionAction.Export;

        var allowed = await permissionService.HasPermissionAsync(
            userId,
            role,
            storeId,
            module,
            required,
            context.HttpContext.RequestAborted);

        if (allowed)
            return;

        var actionLabel = required switch
        {
            ModulePermissionAction.View => "xem",
            ModulePermissionAction.Create => "tạo mới",
            ModulePermissionAction.Edit => "chỉnh sửa",
            ModulePermissionAction.Delete => "xóa",
            ModulePermissionAction.Export => "xuất dữ liệu",
            ModulePermissionAction.Approve => "duyệt",
            _ => required.ToString().ToLowerInvariant()
        };

        context.Result = new ObjectResult(
            AppResponse<object>.Fail($"Tài khoản không có quyền {actionLabel} «{ModuleDisplayName.Of(module)}»."))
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
