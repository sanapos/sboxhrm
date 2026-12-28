using ZKTecoADMS.Domain.Entities;
using Microsoft.AspNetCore.Identity;
using Microsoft.EntityFrameworkCore;
using Microsoft.Extensions.Logging;
using ZKTecoADMS.Application.Helpers;

namespace ZKTecoADMS.Application.Commands.Auth.ResetPassword;

public class ResetPasswordCommandHandler(
    UserManager<ApplicationUser> userManager,
    ILogger<ResetPasswordCommandHandler> logger,
    IRepository<UserRefreshToken> refreshTokenRepository,
    IRepository<UserDeviceToken> deviceTokenRepository
) : ICommandHandler<ResetPasswordCommand, AppResponse<string>>
{
    public async Task<AppResponse<string>> Handle(ResetPasswordCommand request, CancellationToken cancellationToken)
    {
        // Tìm user theo email
        // Email có thể tồn tại ở nhiều cửa hàng: token chỉ hợp lệ với đúng 1 tài khoản → thử lần lượt
        var candidates = await userManager.Users
            .Where(u => u.Email.ToLower() == request.Email.ToLower() || u.UserName.ToLower() == request.Email.ToLower())
            .ToListAsync(cancellationToken);
        var token0 = Uri.UnescapeDataString(request.Token);
        ApplicationUser? user = null;
        foreach (var c in candidates)
        {
            if (await userManager.VerifyUserTokenAsync(c, userManager.Options.Tokens.PasswordResetTokenProvider,
                    UserManager<ApplicationUser>.ResetPasswordTokenPurpose, token0))
            {
                user = c;
                break;
            }
        }
        user ??= candidates.FirstOrDefault();
        
        if (user == null)
        {
            logger.LogWarning("ResetPassword: User not found for email {Email}", request.Email);
            return AppResponse<string>.Error("Token không hợp lệ hoặc đã hết hạn.");
        }

        // Decode token (URL encoded)
        var token = Uri.UnescapeDataString(request.Token);
        
        // Reset password
        var result = await userManager.ResetPasswordAsync(user, token, request.NewPassword);
        
        if (!result.Succeeded)
        {
            var errors = string.Join(", ", result.Errors.Select(e => e.Description));
            logger.LogWarning("ResetPassword: Failed to reset password for {Email}. Errors: {Errors}", request.Email, errors);
            
            // Check specific errors
            if (result.Errors.Any(e => e.Code == "InvalidToken"))
            {
                return AppResponse<string>.Error("Token không hợp lệ hoặc đã hết hạn. Vui lòng yêu cầu đặt lại mật khẩu mới.");
            }
            
            return AppResponse<string>.Error($"Không thể đặt lại mật khẩu: {errors}");
        }

        // Unlock account if locked
        if (await userManager.IsLockedOutAsync(user))
        {
            await userManager.SetLockoutEndDateAsync(user, null);
        }

        // Reset failed access count
        await userManager.ResetAccessFailedCountAsync(user);

        UserPasswordVisibility.ClearRememberedPassword(user);
        await userManager.UpdateAsync(user);
        // Quên mật khẩu = có thể đã lộ phiên: thu hồi mọi mã làm mới (trước đây máy của kẻ giữ phiên tự làm mới tiếp
        // 30 ngày, nhận mã truy cập mang SecurityStamp mới). Đổi mật khẩu / quản lý đặt lại đã làm vậy.
        await refreshTokenRepository.DeleteAsync(rt => rt.ApplicationUserId == user.Id, cancellationToken);
        await deviceTokenRepository.DeleteAsync(t => t.UserId == user.Id, cancellationToken); // máy cũ thôi nhận thông báo đẩy

        logger.LogInformation("ResetPassword: Password reset successfully for {Email}", request.Email);
        return AppResponse<string>.Success("Mật khẩu đã được đặt lại thành công. Vui lòng đăng nhập với mật khẩu mới.");
    }
}
