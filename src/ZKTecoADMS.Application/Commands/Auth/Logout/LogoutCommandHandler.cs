using ZKTecoADMS.Application.CQRS;
using ZKTecoADMS.Application.Interfaces.Auth;
using ZKTecoADMS.Application.Models;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Domain.Repositories;

namespace ZKTecoADMS.Application.Commands.Auth.Logout;

/// <summary>
/// Trước đây tìm claim «Id» (mã truy cập không có) rồi xóa mã làm mới theo Id NGƯỜI DÙNG (khóa chính là Id dòng) →
/// không bao giờ thu hồi gì; app cũng không gọi. Máy POS dùng chung: người trước bấm đăng xuất nhưng mã làm mới vẫn sống
/// 30 ngày trên máy chủ. Nay app gửi mã làm mới của máy → xóa đúng dòng đó. Không đổi SecurityStamp (sẽ đăng xuất mọi máy).
/// Mã làm mới chính là bằng chứng sở hữu phiên nên không cần mã truy cập còn hạn.
/// </summary>
public class LogoutCommandHandler(
    IRepository<UserRefreshToken> refreshTokenRepository,
    IRefreshTokenValidatorService tokenValidator
    ) : ICommandHandler<LogoutCommand, AppResponse<bool>>
{
    public async Task<AppResponse<bool>> Handle(LogoutCommand command, CancellationToken cancellationToken)
    {
        var token = command.RefreshToken?.Trim();
        if (string.IsNullOrEmpty(token) || !tokenValidator.Validate(token))
            return AppResponse<bool>.Success(true);

        var subject = tokenValidator.ReadSubject(token);
        if (subject is Guid userId)
            await refreshTokenRepository.DeleteAsync(
                rt => rt.ApplicationUserId == userId && (rt.RefreshToken == token || rt.PreviousRefreshToken == token),
                cancellationToken);
        else
            await refreshTokenRepository.DeleteAsync(rt => rt.RefreshToken == token, cancellationToken);
        return AppResponse<bool>.Success(true);
    }
}
