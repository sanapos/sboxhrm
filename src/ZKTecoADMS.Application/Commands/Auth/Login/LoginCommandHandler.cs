using ZKTecoADMS.Application.DTOs.Auth;
using ZKTecoADMS.Application.Helpers;
using ZKTecoADMS.Application.Interfaces;
using ZKTecoADMS.Application.Interfaces.Auth;
using ZKTecoADMS.Application.Services;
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
        // Tìm cửa hàng theo mã (bỏ khoảng trắng thừa — bàn phím điện thoại hay tự thêm dấu cách cuối).
        // Mã cũ (Super Admin đã đổi mã) vẫn đăng nhập được: máy đang lưu mã cũ không bị khoá ngoài.
        var storeCode = request.StoreCode.Trim().ToLower();
        var store = await storeRepository.GetSingleAsync(
            StoreCodeRules.UsesCode(storeCode, activeOnly: true),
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

        var user = await FindStoreUserAsync(store.Id, loginName, cancellationToken);

        // Thông báo chung cho «không có tài khoản» và «sai mật khẩu» — không để lộ tài khoản nào tồn tại.
        const string invalidCredentials = "Tên đăng nhập hoặc mật khẩu không đúng.";
        if (user == null)
        {
            return AppResponse<AuthenticateResponse>.Error(invalidCredentials);
        }

        // Tài khoản bị quản lý khóa (IsActive = false, kèm khóa Identity 100 năm): đúng mật khẩu thì báo «đã bị khóa,
        // liên hệ quản lý» — trước đây rơi vào câu khóa do nhập sai, hiện «đăng nhập lại sau ~52 triệu phút».
        // Sai mật khẩu vẫn báo chung để không dò được tình trạng tài khoản.
        // Không gọi AccessFailedAsync ở đây: đủ số lần sai nó đặt khóa 15 phút, ĐÈ lên khóa 100 năm của tài khoản bị
        // vô hiệu hóa. Thay vào đó tự tăng bộ đếm sai; đủ ngưỡng thì không kiểm mật khẩu nữa (chặn dò mật khẩu không
        // giới hạn) và luôn trả câu chung. Mở lại tài khoản (AccountsController) đã xóa bộ đếm.
        if (!user.IsActive)
        {
            if (user.AccessFailedCount >= userManager.Options.Lockout.MaxFailedAccessAttempts)
            {
                return AppResponse<AuthenticateResponse>.Error(invalidCredentials);
            }

            if (await userManager.CheckPasswordAsync(user, request.Password))
            {
                return AppResponse<AuthenticateResponse>.Error(LockoutMessageHelper.DisabledMessage);
            }

            user.AccessFailedCount += 1;
            await userManager.UpdateAsync(user);
            return AppResponse<AuthenticateResponse>.Error(invalidCredentials);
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
            request.AliasKeys,
            cancellationToken);
        if (!access.Ok)
            return AppResponse<AuthenticateResponse>.Error(access.Error ?? "Không được phép đăng nhập từ thiết bị này.");

        // Generate tokens with fully loaded user entity (already loaded with includes above)
        return await authenticateService.Authenticate(user, cancellationToken);
    }

    /// <summary>
    /// Tìm tài khoản trong cửa hàng theo tên đăng nhập / email (không phân biệt hoa thường) hoặc SĐT (mọi dạng
    /// 0xxx / +84xxx / 84xxx, có hay không dấu cách / chấm / gạch).
    /// Trùng giữa tài khoản (tên đăng nhập của người này = SĐT của người kia…): ưu tiên khớp tên đăng nhập, rồi email,
    /// rồi SĐT — luôn ra cùng một tài khoản thay vì tùy thứ tự CSDL.
    /// </summary>
    private async Task<ApplicationUser?> FindStoreUserAsync(Guid storeId, string loginName, CancellationToken ct)
    {
        var normalizedName = userManager.NormalizeName(loginName);
        var normalizedEmail = userManager.NormalizeEmail(loginName);
        var phoneLike = PhoneNumberRules.LooksLikePhone(loginName);
        var phones = phoneLike ? PhoneNumberRules.StoredVariants(loginName) : [loginName];

        var storeUsers = userManager.Users.Where(e => e.StoreId == storeId);

        // So cả cột gốc lẫn cột chuẩn hóa: tài khoản cũ tạo ngoài UserManager có thể thiếu Normalized*.
        Guid? userId = await storeUsers
            .Where(e => e.NormalizedUserName == normalizedName || e.UserName == loginName
                        || e.NormalizedEmail == normalizedEmail || e.Email == loginName
                        || phones.Contains(e.PhoneNumber!) || phones.Contains(e.UserName!))
            .OrderByDescending(e => e.NormalizedUserName == normalizedName || e.UserName == loginName)
            .ThenByDescending(e => e.NormalizedEmail == normalizedEmail || e.Email == loginName)
            .ThenByDescending(e => phones.Contains(e.UserName!))
            .ThenBy(e => e.CreatedAt)
            .Select(e => (Guid?)e.Id)
            .FirstOrDefaultAsync(ct);

        // SĐT lưu kèm dấu cách / chấm / gạch («0973 024 042»): lọc thô theo 2 số cuối trong CSDL (chỉ trong cửa hàng),
        // rồi so phần số quốc gia trong bộ nhớ.
        if (userId == null && phoneLike)
        {
            var digits = PhoneNumberRules.Normalize(loginName);
            var tail = digits[^2..];
            var candidates = await storeUsers
                .Where(e => e.PhoneNumber != null && e.PhoneNumber.Trim().EndsWith(tail))
                .OrderBy(e => e.CreatedAt)
                .Select(e => new { e.Id, e.PhoneNumber })
                .ToListAsync(ct);
            userId = candidates.FirstOrDefault(c => PhoneNumberRules.SameNumber(c.PhoneNumber, loginName))?.Id;
        }

        if (userId == null) return null;

        return await userManager.Users
            .Where(e => e.Id == userId.Value)
            .Include(e => e.Employee)
            .Include(e => e.Manager)
            .Include(e => e.Store)
            .FirstOrDefaultAsync(ct);
    }
}