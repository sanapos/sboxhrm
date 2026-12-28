using Microsoft.EntityFrameworkCore;
using ZKTecoADMS.Application.DTOs.Auth;
using ZKTecoADMS.Application.Interfaces;
using ZKTecoADMS.Application.Interfaces.Auth;
using ZKTecoADMS.Application.Models;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Domain.Exceptions;
using ZKTecoADMS.Domain.Repositories;

namespace ZKTecoADMS.Infrastructure.Services.Auth;

public class AuthenticateService(
    IAccessTokenService accessTokenService,
    IRefreshTokenService refreshTokenService,
    ZKTecoDbContext db) : IAuthenticateService
{
    /// <summary>Số phiên (máy) tối đa giữ cho một tài khoản — phiên cũ nhất bị bỏ khi vượt.</summary>
    internal const int MaxSessionsPerUser = 10;

    public async Task<AppResponse<AuthenticateResponse>> Authenticate(ApplicationUser user, CancellationToken cancellationToken,
        string? replacingRefreshToken = null)
    {
        var accessToken = await accessTokenService.GetTokenAsync(user);
        var refreshToken = await refreshTokenService.GetTokenAsync(user);
        var isNewSession = string.IsNullOrEmpty(replacingRefreshToken);

        // Mỗi máy một refresh token. Trước đây mỗi tài khoản chỉ có 1 dòng: máy A đăng nhập / làm mới token
        // là token của máy B mất hiệu lực → máy B bị đăng xuất khi access token hết hạn (≈1 giờ).
        if (isNewSession)
        {
            db.UserRefreshTokens.Add(new UserRefreshToken
            {
                Id = Guid.NewGuid(),
                ApplicationUserId = user.Id,
                RefreshToken = refreshToken,
                UpdatedAt = DateTime.UtcNow,
            });
            await db.SaveChangesAsync(cancellationToken);
        }
        else
        {
            var current = await RotateAsync(user.Id, replacingRefreshToken!, refreshToken, cancellationToken);
            // Phiên vừa bị thu hồi (đổi mật khẩu / gỡ thiết bị) đúng lúc làm mới → không tạo lại.
            if (current == null)
                return AppResponse<AuthenticateResponse>.Error("Invalid refresh token.");
            refreshToken = current;
        }

        // Cột này chưa từng được ghi: mọi tài khoản đều hiện «Chưa đăng nhập» và bộ lọc «lâu chưa đăng nhập»
        // của thông báo chọn nhầm. Tính cả lần làm mới phiên vì app giữ đăng nhập nhiều tuần liền.
        try
        {
            var now = DateTime.UtcNow;
            await db.Users.IgnoreQueryFilters().Where(u => u.Id == user.Id)
                .ExecuteUpdateAsync(s => s.SetProperty(u => u.LastLoginAt, now), cancellationToken);
        }
        catch (InvalidOperationException)
        {
            // Nhà cung cấp InMemory (test) không hỗ trợ ExecuteUpdate. Không làm hỏng đăng nhập.
        }

        var stale =await db.UserRefreshTokens.AsNoTracking()
            .Where(t => t.ApplicationUserId == user.Id)
            .OrderByDescending(t => t.UpdatedAt ?? t.CreatedAt)
            .Skip(MaxSessionsPerUser)
            .Select(t => t.Id)
            .ToListAsync(cancellationToken);
        if (stale.Count > 0)
            await db.UserRefreshTokens.Where(t => stale.Contains(t.Id)).ExecuteDeleteAsync(cancellationToken);

        return AppResponse<AuthenticateResponse>.Success(new AuthenticateResponse(accessToken, refreshToken));
    }

    /// <summary>
    /// Đổi mã làm mới của một phiên, trả mã app phải dùng tiếp (null = phiên không còn).
    /// <para>App gửi mã hiện tại → đổi sang mã mới, giữ mã cũ làm «mã liền trước».</para>
    /// <para>App gửi mã liền trước (lần trước mạng rớt nên không nhận được mã mới, hoặc hai tab làm mới cùng lúc) → trả
    /// lại đúng mã hiện tại, KHÔNG đổi thêm. Trước đây mã cũ mất hiệu lực ngay khi máy chủ đổi: rớt mạng đúng lúc đó là
    /// máy bị văng ra màn đăng nhập giữa ca bán.</para>
    /// </summary>
    private async Task<string?> RotateAsync(Guid userId, string sent, string fresh, CancellationToken ct)
    {
        var now = DateTime.UtcNow;
        if (db.Database.IsRelational())
        {
            // Một lệnh có điều kiện: hai yêu cầu cùng gửi mã hiện tại thì chỉ một bên đổi, bên kia rơi xuống nhánh dưới.
            var rotated = await db.UserRefreshTokens
                .Where(t => t.ApplicationUserId == userId && t.RefreshToken == sent)
                .ExecuteUpdateAsync(s => s
                    .SetProperty(t => t.PreviousRefreshToken, sent)
                    .SetProperty(t => t.RefreshToken, fresh)
                    .SetProperty(t => t.UpdatedAt, now), ct);
            if (rotated > 0) return fresh;
        }
        else
        {
            var row = await db.UserRefreshTokens.AsTracking()
                .FirstOrDefaultAsync(t => t.ApplicationUserId == userId && t.RefreshToken == sent, ct);
            if (row != null)
            {
                row.PreviousRefreshToken = sent;
                row.RefreshToken = fresh;
                row.UpdatedAt = now;
                await db.SaveChangesAsync(ct);
                return fresh;
            }
        }
        return await db.UserRefreshTokens.AsNoTracking()
            .Where(t => t.ApplicationUserId == userId && t.PreviousRefreshToken == sent)
            .Select(t => t.RefreshToken)
            .FirstOrDefaultAsync(ct);
    }
}
