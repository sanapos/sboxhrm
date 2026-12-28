using Microsoft.EntityFrameworkCore;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Infrastructure;
using ZKTecoADMS.Infrastructure.Services.Push;

namespace ZKTecoADMS.Api.Services;

/// <summary>Đăng ký token FCM: mỗi token thuộc đúng người đang đăng nhập trên máy đó.</summary>
public static class DeviceTokenRegistry
{
    /// <summary>
    /// Gắn token cho <paramref name="userId"/>. Token đã có (cùng máy, đổi người đăng nhập) thì chuyển chủ và bật lại.
    /// Có mã thiết bị thì xóa token cũ của cùng máy (cùng app khi app gửi <paramref name="app"/>).
    /// Trả về chủ cũ của token (null nếu token mới).
    /// </summary>
    /// <param name="app">pos / kds / boss / staff / hrm — app bản cũ không gửi (null).</param>
    public static async Task<Guid?> RegisterAsync(ZKTecoDbContext db, Guid userId, string token, string platform,
        string? deviceName, string? appVersion, string? deviceKey, string? app = null, CancellationToken ct = default)
    {
        try
        {
            return await RegisterOnceAsync(db, userId, token, platform, deviceName, appVersion, deviceKey, app, ct);
        }
        catch (DbUpdateException ex) when (ex.InnerException is Npgsql.PostgresException { SqlState: "23505" })
        {
            // App gọi đăng ký 2 lần gần như cùng lúc (đăng nhập + mở lại app): cả hai cùng thấy token chưa có
            // rồi cùng INSERT → trùng UX_UserDeviceTokens_Token. Làm lại một lần: lần này token đã có → chuyển chủ.
            db.ChangeTracker.Clear();
            return await RegisterOnceAsync(db, userId, token, platform, deviceName, appVersion, deviceKey, app, ct);
        }
    }

    /// <summary>
    /// Máy này đang đăng nhập tài khoản KHÔNG được nhận thông báo đẩy (gói cửa hàng tắt FCM):
    /// gỡ token máy (và token cũ cùng mã thiết bị) khỏi mọi tài khoản. Không gỡ thì token vẫn thuộc
    /// người đăng nhập trước trên máy → máy nhận thông báo chấm công của cửa hàng người đó.
    /// Trả về số dòng đã gỡ. App mới gửi <paramref name="app"/>: chỉ gỡ token cùng app trên máy — các app SBOX khác
    /// cùng máy (dùng chung khóa máy) có thể đang đăng nhập tài khoản khác, vẫn nhận thông báo của họ.
    /// </summary>
    public static async Task<int> ReleaseAsync(ZKTecoDbContext db, string token, string? deviceKey,
        string? app = null, CancellationToken ct = default)
    {
        var key = string.IsNullOrWhiteSpace(deviceKey) ? null : deviceKey.Trim();
        if (key is { Length: > 80 }) key = key[..80];
        var appKey = PushAppRouting.NormalizeApp(app);
        var rows = await db.UserDeviceTokens.AsTracking()
            .Where(t => t.Token == token
                || (key != null && t.DeviceKey == key && (appKey == null || t.App == appKey)))
            .ToListAsync(ct);
        if (rows.Count == 0) return 0;
        db.UserDeviceTokens.RemoveRange(rows);
        await db.SaveChangesAsync(ct);
        return rows.Count;
    }

    /// <summary>
    /// Ngừng gửi thông báo tới mọi máy của tài khoản — gọi khi khóa tài khoản, đặt lại mật khẩu, đăng xuất mọi thiết bị.
    /// Trước đây phiên đã bị thu hồi mà điện thoại cũ vẫn nhận doanh thu, đơn từ, tin nhắn của cửa hàng. Máy đăng nhập
    /// lại thì app tự đăng ký lại.
    /// </summary>
    public static Task<int> RemoveUserAsync(ZKTecoDbContext db, Guid userId, CancellationToken ct = default) =>
        db.UserDeviceTokens.IgnoreQueryFilters().Where(t => t.UserId == userId).ExecuteDeleteAsync(ct);

    static async Task<Guid?> RegisterOnceAsync(ZKTecoDbContext db, Guid userId, string token, string platform,
        string? deviceName, string? appVersion, string? deviceKey, string? app, CancellationToken ct)
    {
        var key = string.IsNullOrWhiteSpace(deviceKey) ? null : deviceKey.Trim();
        if (key is { Length: > 80 }) key = key[..80];
        var appKey = PushAppRouting.NormalizeApp(app);

        // AsTracking: DbContext mặc định NoTracking — thiếu dòng này thì đổi chủ token không được lưu,
        // token vẫn thuộc người đăng nhập trước và thông báo của họ đổ về máy người sau.
        var existing = await db.UserDeviceTokens.AsTracking().FirstOrDefaultAsync(t => t.Token == token, ct);
        Guid? previousOwner = existing?.UserId;
        if (existing != null)
        {
            existing.UserId = userId;
            existing.Platform = platform;
            existing.DeviceName = deviceName;
            existing.AppVersion = appVersion;
            existing.DeviceKey = key ?? existing.DeviceKey;
            existing.App = appKey ?? existing.App;
            existing.IsDisabled = false;
            existing.LastUsedAt = null;
            existing.UpdatedAt = DateTime.UtcNow;
        }
        else
        {
            db.UserDeviceTokens.Add(new UserDeviceToken
            {
                Id = Guid.NewGuid(),
                UserId = userId,
                Token = token,
                Platform = platform,
                DeviceName = deviceName,
                AppVersion = appVersion,
                DeviceKey = key,
                App = appKey,
                IsDisabled = false,
            });
        }

        // Cùng một máy chỉ giữ token mới nhất — token cũ của máy này (bản cài trước / người trước) bỏ đi.
        // App mới (có App): chỉ bỏ token cũ CÙNG app — nhiều app SBOX trên một máy dùng chung khóa máy, mỗi app một
        // token riêng; bỏ hết như trước thì app này đăng ký là app kia mất thông báo.
        if (key != null)
        {
            var stale = await db.UserDeviceTokens.AsTracking()
                .Where(t => t.DeviceKey == key && t.Token != token && (appKey == null || t.App == appKey))
                .ToListAsync(ct);
            if (stale.Count > 0) db.UserDeviceTokens.RemoveRange(stale);
        }

        await db.SaveChangesAsync(ct);
        return previousOwner;
    }
}
