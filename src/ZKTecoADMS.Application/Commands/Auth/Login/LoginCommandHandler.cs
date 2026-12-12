using ZKTecoADMS.Application.DTOs.Auth;
using ZKTecoADMS.Application.Helpers;
using ZKTecoADMS.Application.Interfaces;
using ZKTecoADMS.Application.Interfaces.Auth;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Domain.Repositories;
using Microsoft.AspNetCore.Identity;
using Microsoft.EntityFrameworkCore;

namespace ZKTecoADMS.Application.Commands.Auth.Login;

/// <summary>
/// Handles user login without throwing exceptions.
/// Returns appropriate AppResponse with success/error status and messages.
/// Validates store code, email, password, account status, and generates JWT tokens on successful login.
/// </summary>
public class LoginCommandHandler(
    UserManager<ApplicationUser> userManager,
    IAuthenticateService authenticateService,
    IRepository<Store> storeRepository,
    IStoreLicenseLimitService storeLicenseLimitService
    ) : ICommandHandler<LoginCommand, AppResponse<AuthenticateResponse>>
{
    public async Task<AppResponse<AuthenticateResponse>> Handle(LoginCommand request, CancellationToken cancellationToken)
    {
        // Tìm cửa hàng theo mã
        var store = await storeRepository.GetSingleAsync(
            s => s.Code.ToLower() == request.StoreCode.ToLower() && s.IsActive,
            cancellationToken: cancellationToken);

        if (store == null)
        {
            return AppResponse<AuthenticateResponse>.Error("Mã cửa hàng không tồn tại hoặc đã bị vô hiệu hóa.");
        }

        // ===== Kiểm tra hết hạn sử dụng (expiry) =====
        if (StoreLicenseHelper.IsExpired(store))
        {
            return AppResponse<AuthenticateResponse>.Error(StoreLicenseHelper.ExpiredMessage);
        }

        if (store.IsLocked)
        {
            return AppResponse<AuthenticateResponse>.Error(StoreLicenseHelper.LockedMessage(store.LockReason));
        }

        // App Review was given demo@gmail.com for store demopos. That mailbox
        // does not exist; the working cashier is demopos@gmail.com.
        var loginName = request.UserName.Trim();
        if (store.Code.Equals("demopos", StringComparison.OrdinalIgnoreCase)
            && loginName.Equals("demo@gmail.com", StringComparison.OrdinalIgnoreCase))
        {
            loginName = "demopos@gmail.com";
        }

        // First, find the user by username/email AND store (lightweight query for validation)
        // Hỗ trợ đăng nhập bằng cả UserName hoặc Email
        // Trùng giữa tài khoản (tên đăng nhập của người này = SĐT của người kia…): ưu tiên khớp tên đăng nhập, rồi email,
        // rồi SĐT — luôn ra cùng một tài khoản thay vì tùy thứ tự CSDL.
        var user = await userManager.Users
            .Where(e => (e.UserName == loginName || e.Email == loginName || e.PhoneNumber == loginName) && e.StoreId == store.Id)
            .OrderByDescending(e => e.UserName == loginName)
            .ThenByDescending(e => e.Email == loginName)
            .ThenBy(e => e.CreatedAt)
            .Include(e => e.Employee)
            .Include(e => e.Manager)
            .Include(e => e.Store)
            .FirstOrDefaultAsync(cancellationToken);
        
        // Thông báo chung cho «không có tài khoản» và «sai mật khẩu» — không để lộ tài khoản nào tồn tại.
        const string invalidCredentials = "Tên đăng nhập hoặc mật khẩu không đúng.";
        if (user == null)
        {
            return AppResponse<AuthenticateResponse>.Error(invalidCredentials);
        }

        // Tài khoản bị quản lý khóa (IsActive = false, kèm khóa Identity 100 năm): đúng mật khẩu thì báo «đã bị khóa,
        // liên hệ quản lý» — trước đây rơi vào câu khóa do nhập sai, hiện «đăng nhập lại sau ~52 triệu phút».
        // Sai mật khẩu vẫn báo chung để không dò được tình trạng tài khoản.
        if (!user.IsActive)
        {
            return AppResponse<AuthenticateResponse>.Error(
                await userManager.CheckPasswordAsync(user, request.Password)
                    ? LockoutMessageHelper.DisabledMessage
                    : invalidCredentials);
        }

        // Tài khoản đang bị khoá do nhập sai nhiều lần
        if (await userManager.IsLockedOutAsync(user))
        {
            return AppResponse<AuthenticateResponse>.Error(LockoutMessageHelper.GetLockedMessage(user));
        }

        // Kiểm tra mật khẩu TRƯỚC khi báo trạng thái tài khoản (vô hiệu hoá / chưa xác nhận email),
        // để người không biết mật khẩu không dò được tình trạng tài khoản.
        var passwordValid = await userManager.CheckPasswordAsync(user, request.Password);
        if (!passwordValid)
        {
            await userManager.AccessFailedAsync(user);
            var refreshed = await userManager.FindByIdAsync(user.Id.ToString());
            if (refreshed != null && await userManager.IsLockedOutAsync(refreshed))
            {
                return AppResponse<AuthenticateResponse>.Error(
                    LockoutMessageHelper.GetLockedMessage(refreshed));
            }
            if (refreshed is { LockoutEnabled: true })
            {
                var left = Math.Max(0, userManager.Options.Lockout.MaxFailedAccessAttempts - refreshed.AccessFailedCount);
                if (left > 0 && left <= 3)
                    return AppResponse<AuthenticateResponse>.Error(
                        $"{invalidCredentials} Còn {left} lần thử trước khi tài khoản bị tạm khoá.");
            }
            return AppResponse<AuthenticateResponse>.Error(invalidCredentials);
        }

        if (!user.IsActive)
        {
            return AppResponse<AuthenticateResponse>.Error("Tài khoản đã bị vô hiệu hóa. Vui lòng liên hệ quản trị viên.");
        }

        if (!await userManager.IsEmailConfirmedAsync(user))
        {
            return AppResponse<AuthenticateResponse>.Error("Email chưa được xác nhận. Vui lòng kiểm tra email và xác nhận tài khoản.");
        }

        // Reset failed login attempts on successful login
        await userManager.ResetAccessFailedCountAsync(user);

        var access = await storeLicenseLimitService.EnsureAccessAllowedAsync(
            store.Id,
            user.Id,
            request.ClientPlatform,
            request.DeviceKey,
            request.DeviceName,
            cancellationToken);
        if (!access.Ok)
            return AppResponse<AuthenticateResponse>.Error(access.Error ?? "Không được phép đăng nhập từ thiết bị này.");

        // Generate tokens with fully loaded user entity (already loaded with includes above)
        return await authenticateService.Authenticate(user, cancellationToken);
    }
}