using Microsoft.Extensions.Caching.Memory;

namespace ZKTecoADMS.Infrastructure.Services.Auth;

/// <summary>
/// Kết quả kiểm tra phiên (tài khoản còn hoạt động, mốc thu hồi phiên của cửa hàng, SecurityStamp) giữ 20 giây theo
/// tài khoản — xem OnTokenValidated trong DependencyInjectionExtensions. Đổi vai trò / đặt lại mật khẩu / khóa tài
/// khoản phải xóa mục này để mã truy cập cũ bị từ chối ngay, không chờ hết 20 giây.
/// </summary>
public static class AuthSessionCache
{
    /// <summary>Claim chứa SecurityStamp lúc cấp mã truy cập. Mã cấp trước bản này không có claim → vẫn nhận.</summary>
    public const string SecurityStampClaim = "sstamp";

    public static string Key(Guid userId) => "auth-check:" + userId;

    public static void Evict(IMemoryCache? cache, Guid userId) => cache?.Remove(Key(userId));

    /// <summary>
    /// Mã truy cập còn dùng được theo SecurityStamp: mã không có claim (cấp trước bản này) hoặc tài khoản chưa có
    /// stamp → nhận; ngược lại phải khớp stamp hiện tại.
    /// </summary>
    public static bool StampMatches(string? tokenStamp, string? currentStamp) =>
        string.IsNullOrEmpty(tokenStamp)
        || string.IsNullOrEmpty(currentStamp)
        || string.Equals(tokenStamp, currentStamp, StringComparison.Ordinal);
}
