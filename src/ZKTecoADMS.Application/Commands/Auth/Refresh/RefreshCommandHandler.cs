using ZKTecoADMS.Application.Interfaces;
using Microsoft.AspNetCore.Identity;
using Microsoft.EntityFrameworkCore;
using ZKTecoADMS.Application.DTOs.Auth;
using ZKTecoADMS.Application.Helpers;
using ZKTecoADMS.Application.Interfaces.Auth;

namespace ZKTecoADMS.Application.Commands.Auth.Refresh;

public class RefreshCommandHandler(
    IRefreshTokenValidatorService tokenValidatorService,
    IAuthenticateService authenticateService,
    IRepository<UserRefreshToken> refreshTokenRepository,
    UserManager<ApplicationUser> userManager,
    IStoreLicenseLimitService storeLicenseLimitService
    ) : ICommandHandler<RefreshCommand, AppResponse<AuthenticateResponse>>
{
    public async Task<AppResponse<AuthenticateResponse>> Handle(RefreshCommand command, CancellationToken cancellationToken)
    {
        if (!tokenValidatorService.Validate(command.RefreshToken))
        {
            return AppResponse<AuthenticateResponse>.Error("Invalid refresh token.");
        }

        // Mã mới mang sub (người dùng) → chỉ khớp dòng của đúng người đó. Mã kiểu cũ (không sub) có thể TRÙNG giữa các
        // phiên cấp cùng giây → trùng ở >1 dòng thì từ chối (buộc đăng nhập lại) thay vì lấy bừa dòng đầu.
        // Mã liền trước vẫn nhận (mạng rớt nên app chưa kịp nhận mã mới) — AuthenticateService trả lại đúng mã hiện tại.
        var subject = tokenValidatorService.ReadSubject(command.RefreshToken);
        var matches = subject is Guid subjectId
            ? await refreshTokenRepository.GetAllAsync(
                urt => urt.ApplicationUserId == subjectId
                    && (urt.RefreshToken == command.RefreshToken || urt.PreviousRefreshToken == command.RefreshToken),
                cancellationToken: cancellationToken)
            : await refreshTokenRepository.GetAllAsync(
                urt => urt.RefreshToken == command.RefreshToken,
                cancellationToken: cancellationToken);
        if (matches.Count != 1)
        {
            return AppResponse<AuthenticateResponse>.Error("Invalid refresh token.");
        }
        var userRefreshToken = matches[0];

        var user = await userManager.Users
            .Include(u => u.Employee)
            .Include(u => u.Manager)
            .Include(u => u.Store)
            .FirstOrDefaultAsync(u => u.Id == userRefreshToken.ApplicationUserId, cancellationToken); // theo ID: email có thể trùng giữa các cửa hàng

        if (user == null)
        {
            return AppResponse<AuthenticateResponse>.Error("User not found.");
        }

        if (!user.IsActive)
        {
            return AppResponse<AuthenticateResponse>.Error(
                "Tài khoản đã bị vô hiệu hóa. Vui lòng liên hệ quản trị viên.");
        }

        if (user.Store != null &&
            (!user.Store.IsActive || StoreLicenseHelper.IsExpired(user.Store)))
        {
            return AppResponse<AuthenticateResponse>.Error(StoreLicenseHelper.ExpiredMessage);
        }

        if (user.Store is { IsLocked: true })
        {
            return AppResponse<AuthenticateResponse>.Error(StoreLicenseHelper.LockedMessage(user.Store.LockReason));
        }

        // App vừa chuyển sang khóa máy chung (một máy nhiều app SBOX): gộp dòng khóa cũ ngay — TRƯỚC khi kiểm «máy đã
        // bị gỡ» để khóa chung (của app anh em) được ghi nhận cho máy này. Gộp không được (hạn mức / gói) thì không
        // chặn làm mới phiên — dòng khóa cũ vẫn còn hiệu lực như trước. Gộp không bao giờ mở lại dòng đã bị gỡ
        // (StorePackageHelper, mergeOnly) nên bước kiểm bên dưới vẫn chặn máy đã gỡ.
        if (user.StoreId is Guid sid && command.AliasKeys is { Count: > 0 } && !string.IsNullOrWhiteSpace(command.DeviceKey))
        {
            try
            {
                await storeLicenseLimitService.MergeAccessDeviceAliasesAsync(
                    sid, user.Id, command.ClientPlatform, command.DeviceKey, command.DeviceName,
                    command.AliasKeys, cancellationToken);
            }
            catch (Exception)
            {
                // Gộp thiết bị không được làm hỏng làm mới phiên.
            }
        }

        // Thiết bị đã bị gỡ (Thiết lập › Thiết bị truy cập) → buộc đăng nhập lại để kiểm hạn mức gói.
        if (user.StoreId is Guid storeId
            && await storeLicenseLimitService.IsAccessDeviceReleasedAsync(storeId, command.DeviceKey, cancellationToken))
        {
            return AppResponse<AuthenticateResponse>.Error(
                "Thiết bị này đã bị gỡ khỏi cửa hàng. Vui lòng đăng nhập lại.");
        }

        return await authenticateService.Authenticate(user, cancellationToken, command.RefreshToken);
    }
}
