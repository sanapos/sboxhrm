using System.Net;
using System.Net.Sockets;

namespace ZKTecoADMS.Api;

/// <summary>
/// Trang web nào được gọi API từ trình duyệt. Trước đây một chính sách trùng tên ở tầng Infrastructure đè lên danh sách này
/// và cho MỌI trang web gọi kèm đăng nhập. Chỉ ảnh hưởng trình duyệt: app điện thoại, app Windows, máy chấm công, cổng thanh
/// toán gọi thẳng máy chủ (không có Origin) nên không bị chặn; web mở đúng tên miền của API cũng không cần xét.
/// </summary>
public static class CorsOrigins
{
    /// <summary>Tên miền nhà, luôn được phép dù cấu hình máy chủ thiếu.</summary>
    private static readonly string[] HouseHosts =
    [
        "sboxhrm.com", "www.sboxhrm.com",
        "sboxpos.com", "www.sboxpos.com",
        "sbox.sana.vn",
    ];

    /// <param name="origin">Giá trị header Origin.</param>
    /// <param name="configured">Danh sách AllowedOrigins trong cấu hình.</param>
    /// <param name="development">Máy phát triển: cho thêm máy trong mạng nội bộ (web thử chạy cổng bất kỳ).</param>
    public static bool IsAllowed(string? origin, IReadOnlyCollection<string>? configured, bool development)
    {
        if (string.IsNullOrWhiteSpace(origin)) return false;
        var trimmed = origin.Trim().TrimEnd('/');
        if (configured != null && configured.Any(c => !string.IsNullOrWhiteSpace(c)
                && string.Equals(c.Trim().TrimEnd('/'), trimmed, StringComparison.OrdinalIgnoreCase)))
            return true;
        if (!Uri.TryCreate(trimmed, UriKind.Absolute, out var uri) || uri.Scheme is not ("https" or "http")) return false;
        if (uri.IsDefaultPort && HouseHosts.Contains(uri.Host, StringComparer.OrdinalIgnoreCase)) return true;
        return development && IsLocalNetwork(uri);
    }

    private static bool IsLocalNetwork(Uri uri)
    {
        if (uri.IsLoopback) return true;
        if (!IPAddress.TryParse(uri.Host, out var ip) || ip.AddressFamily != AddressFamily.InterNetwork) return false;
        var b = ip.GetAddressBytes();
        return b[0] == 10 || (b[0] == 192 && b[1] == 168) || (b[0] == 172 && b[1] is >= 16 and <= 31);
    }
}
