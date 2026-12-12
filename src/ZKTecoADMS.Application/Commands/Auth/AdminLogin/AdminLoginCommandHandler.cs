using ZKTecoADMS.Application.DTOs.Auth;
using ZKTecoADMS.Application.Helpers;
using ZKTecoADMS.Application.Interfaces.Auth;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Domain.Enums;
using Microsoft.AspNetCore.Identity;
using Microsoft.EntityFrameworkCore;

namespace ZKTecoADMS.Application.Commands.Auth.AdminLogin;

/// <summary>
/// Handles admin login (SuperAdmin, Agent) without store code requirement.
/// </summary>
public class AdminLoginCommandHandler(
    UserManager<ApplicationUser> userManager,
    RoleManager<IdentityRole<Guid>> roleManager,
    IAuthenticateService authenticateService
    ) : ICommandHandler<AdminLoginCommand, AppResponse<AuthenticateResponse>>
{
    public async Task<AppResponse<AuthenticateResponse>> Handle(AdminLoginCommand request, CancellationToken cancellationToken)
    {
        const string invalidCredentials = "Email hoặc mật khẩu không đúng.";

        // Chỉ xét tài khoản quản trị (SuperAdmin / Agent): tài khoản cửa hàng (thu ngân, quản lý…) trùng email trả câu
        // chung và KHÔNG tăng đếm sai — trước đây ai biết email thu ngân cũng khóa được tài khoản đó 15 phút qua cổng
        // này, và câu «bị khóa» để lộ email có tồn tại.
        var user = await FindAdminPortalUserAsync(request.UserName.Trim(), cancellationToken);
        if (user == null)
        {
            return AppResponse<AuthenticateResponse>.Error(invalidCredentials);
        }

        if (await userManager.IsLockedOutAsync(user))
        {
            return AppResponse<AuthenticateResponse>.Error(
                LockoutMessageHelper.GetLockedMessage(user, adminPortal: true));
        }

        // Kiểm tra mật khẩu trước — không để lộ email / vai trò / trạng thái cho người không biết mật khẩu.
        var passwordValid = await userManager.CheckPasswordAsync(user, request.Password);
        if (!passwordValid)
        {
            await userManager.AccessFailedAsync(user);
            var refreshed = await userManager.FindByIdAsync(user.Id.ToString());
            if (refreshed != null && await userManager.IsLockedOutAsync(refreshed))
            {
                return AppResponse<AuthenticateResponse>.Error(
                    LockoutMessageHelper.GetLockedMessage(refreshed, adminPortal: true));
            }
            return AppResponse<AuthenticateResponse>.Error(invalidCredentials);
        }

        // Self-heal: user.Role = SuperAdmin/Agent nhưng thiếu AspNetUserRoles (tạo tài khoản đại lý lỗi cũ).
        await IdentityRoleSyncHelper.TryHealAdminPortalRoleAsync(userManager, roleManager, user);

        var roles = await userManager.GetRolesAsync(user);
        var isAdmin = roles.Contains(nameof(Roles.SuperAdmin)) || roles.Contains(nameof(Roles.Agent));
        if (!isAdmin)
        {
            return AppResponse<AuthenticateResponse>.Error("Tài khoản không có quyền truy cập Admin Portal.");
        }

        if (!user.IsActive)
        {
            return AppResponse<AuthenticateResponse>.Error("Tài khoản đã bị vô hiệu hóa.");
        }

        if (!await userManager.IsEmailConfirmedAsync(user))
        {
            return AppResponse<AuthenticateResponse>.Error("Email chưa được xác nhận.");
        }

        // Reset failed login attempts on successful login
        await userManager.ResetAccessFailedCountAsync(user);

        // Generate tokens
        return await authenticateService.Authenticate(user, cancellationToken);
    }

    private static bool IsAdminPortalRole(string? role) =>
        role == nameof(Roles.SuperAdmin) || role == nameof(Roles.Agent);

    /// <summary>
    /// Tìm theo tên đăng nhập / email không phân biệt hoa thường — không Include Employee/Store để tránh lỗi schema DB
    /// lệch migration. Vai trò quản trị: cột Role (tài khoản đại lý lỗi cũ thiếu AspNetUserRoles, tự sửa sau khi đúng
    /// mật khẩu) hoặc AspNetUserRoles.
    /// </summary>
    private async Task<ApplicationUser?> FindAdminPortalUserAsync(string loginName, CancellationToken ct)
    {
        if (loginName.Length == 0) return null;
        var normalizedName = userManager.NormalizeName(loginName);
        var normalizedEmail = userManager.NormalizeEmail(loginName);
        var candidates = await userManager.Users
            .Where(e => e.NormalizedUserName == normalizedName || e.UserName == loginName
                        || e.NormalizedEmail == normalizedEmail || e.Email == loginName)
            .OrderByDescending(e => e.NormalizedUserName == normalizedName || e.UserName == loginName)
            .ThenBy(e => e.CreatedAt)
            .Take(20)
            .ToListAsync(ct);

        foreach (var candidate in candidates)
        {
            if (IsAdminPortalRole(candidate.Role)) return candidate;
            var roles = await userManager.GetRolesAsync(candidate);
            if (roles.Any(IsAdminPortalRole)) return candidate;
        }
        return null;
    }
}
