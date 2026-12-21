using ZKTecoADMS.Application.Interfaces;
using ZKTecoADMS.Application.Services;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Domain.Repositories;
using Microsoft.AspNetCore.Identity;
using Microsoft.EntityFrameworkCore;
using Microsoft.Extensions.Logging;

namespace ZKTecoADMS.Application.Commands.Auth.ForgotPassword;

public class ForgotPasswordCommandHandler(
    UserManager<ApplicationUser> userManager,
    IRepository<Store> storeRepository,
    IEmailService emailService,
    IPasswordOtpStore otpStore,
    ILogger<ForgotPasswordCommandHandler> logger
) : ICommandHandler<ForgotPasswordCommand, AppResponse<string>>
{
    private static readonly TimeSpan OtpTtl = TimeSpan.FromMinutes(5);
    private static readonly TimeSpan SendCooldown = TimeSpan.FromSeconds(60);

    public const int MaxDailyOtpFailures = 20;

    /// <summary>Một câu cho mọi trường hợp (có / không có tài khoản) — tránh dò tài khoản.</summary>
    private const string SentMessage =
        "Nếu tài khoản tồn tại và có email, mã OTP đã được gửi. Vui lòng kiểm tra hộp thư (và mục Spam).";

    public async Task<AppResponse<string>> Handle(ForgotPasswordCommand request, CancellationToken cancellationToken)
    {
        // Tìm cửa hàng theo mã (cả mã cũ sau khi Super Admin đổi mã)
        // Cùng một phản hồi dù tài khoản có hay không: trước đây chỉ tài khoản CÓ THẬT (có email) mới nhận lỗi «đợi 60
        // giây» khi gửi lại → dò được tên đăng nhập / email nào tồn tại. Nay chờ 60 giây áp cho mọi yêu cầu.
        if (await otpStore.IsSendCooldownActiveAsync(request.StoreCode ?? "", request.Email ?? "", cancellationToken))
        {
            return AppResponse<string>.Error(
                "Vui lòng đợi khoảng 60 giây trước khi gửi lại mã OTP.");
        }
        await otpStore.MarkSendCooldownAsync(request.StoreCode ?? "", request.Email ?? "", SendCooldown, cancellationToken);

        var store = await storeRepository.GetSingleAsync(
            StoreCodeRules.UsesCode((request.StoreCode ?? "").Trim().ToLower(), activeOnly: true),
            cancellationToken: cancellationToken);

        if (store == null)
        {
            logger.LogWarning("ForgotPassword: Store not found for code {StoreCode}", request.StoreCode);
            return AppResponse<string>.Success(SentMessage);
        }

        // Tìm user theo email trong store
        var user = await userManager.Users
            .Where(u => (u.Email!.ToLower() == request.Email.ToLower() || u.UserName!.ToLower() == request.Email.ToLower())
                        && u.StoreId == store.Id)
            .FirstOrDefaultAsync(cancellationToken);

        if (user == null)
        {
            logger.LogWarning("ForgotPassword: User not found for email {Email} in store {StoreCode}", request.Email, request.StoreCode);
            return AppResponse<string>.Success(SentMessage);
        }

        if (string.IsNullOrWhiteSpace(user.Email))
        {
            logger.LogWarning("ForgotPassword: User {UserId} has no email", user.Id);
            // Không báo riêng «tài khoản chưa có email» — tránh lộ tài khoản tồn tại
            return AppResponse<string>.Success(SentMessage);
        }

        // Đoán OTP: mỗi mã mới lại có 5 lần thử, cộng nhiều khóa (mã cửa hàng cũ/mới, email/tên) → hàng nghìn lần/ngày.
        // Sai quá 20 lần trong 24 giờ thì ngừng gửi mã cho tài khoản này (phản hồi vẫn như thường).
        if (await otpStore.GetUserFailuresAsync(user.Id.ToString(), cancellationToken) >= MaxDailyOtpFailures)
        {
            logger.LogWarning("ForgotPassword: daily OTP failure cap reached for user {UserId}", user.Id);
            return AppResponse<string>.Success(SentMessage);
        }

        // Tạo OTP 6 chữ số
        // Sinh OTP bằng bộ sinh số ngẫu nhiên mật mã (Random.Shared đoán được)
        var otp = System.Security.Cryptography.RandomNumberGenerator.GetInt32(100000, 1000000).ToString();

        // Tạo reset token và lưu cùng OTP (5 phút) — distributed cache
        var resetToken = await userManager.GeneratePasswordResetTokenAsync(user);
        await otpStore.SetAsync(
            request.StoreCode,
            request.Email,
            new PasswordOtpEntry
            {
                Otp = otp,
                ResetToken = resetToken,
                UserId = user.Id.ToString(),
                FailedAttempts = 0
            },
            OtpTtl,
            cancellationToken);

        var displayName = user.FullName ?? user.UserName ?? "User";
        var emailSent = await emailService.SendOtpEmailAsync(user.Email!, otp, displayName);

        if (!emailSent)
        {
            await otpStore.RemoveAsync(request.StoreCode, request.Email, cancellationToken);
            logger.LogError("ForgotPassword: Failed to send OTP email to {Email}", user.Email);
            return AppResponse<string>.Error("Không thể gửi email. Vui lòng thử lại sau hoặc liên hệ quản trị viên.");
        }

        logger.LogInformation("ForgotPassword: OTP sent to {Email} for store {StoreCode}", user.Email, request.StoreCode);
        return AppResponse<string>.Success(SentMessage);
    }
}
