using System.Net;
using System.Net.Sockets;

namespace ZKTecoADMS.Api.Services;

/// <summary>
/// Địa chỉ API do cửa hàng tự nhập (hóa đơn điện tử, hãng vận chuyển) — máy chủ sẽ gọi tới đó kèm mã bí mật. Chặn
/// địa chỉ nội bộ (localhost, 10.x, 172.16–31.x, 192.168.x, 169.254.x metadata…) để cấu hình cửa hàng không dùng
/// được máy chủ SBOX dò mạng nội bộ (SSRF). Môi trường Development (QA giả lập hãng trên localhost) được phép.
/// </summary>
public static class OutboundUrlGuard
{
    public const string Message =
        "Địa chỉ API không hợp lệ — phải là http(s) tới máy chủ công khai của nhà cung cấp (không dùng địa chỉ nội bộ).";

    static bool AllowPrivate =>
        string.Equals(Environment.GetEnvironmentVariable("ASPNETCORE_ENVIRONMENT"), "Development",
            StringComparison.OrdinalIgnoreCase)
        || Environment.GetEnvironmentVariable("SBOX_ALLOW_PRIVATE_OUTBOUND") == "1";

    /// <summary>Ném InvalidOperationException khi <paramref name="url"/> có giá trị mà không an toàn.</summary>
    public static async Task EnsureAllowedAsync(string? url, CancellationToken ct = default)
    {
        if (string.IsNullOrWhiteSpace(url)) return;
        if (!Uri.TryCreate(url.Trim(), UriKind.Absolute, out var uri)
            || (uri.Scheme != Uri.UriSchemeHttps && uri.Scheme != Uri.UriSchemeHttp)
            || !string.IsNullOrEmpty(uri.UserInfo))
            throw new InvalidOperationException(Message);
        if (AllowPrivate) return;
        var host = uri.IdnHost;
        if (host.Equals("localhost", StringComparison.OrdinalIgnoreCase)
            || host.EndsWith(".localhost", StringComparison.OrdinalIgnoreCase)
            || host.EndsWith(".internal", StringComparison.OrdinalIgnoreCase))
            throw new InvalidOperationException(Message);
        IPAddress[] addrs;
        if (IPAddress.TryParse(host, out var literal)) addrs = [literal];
        else
        {
            try { addrs = await Dns.GetHostAddressesAsync(host, ct); }
            // Không phân giải được lúc lưu (mạng chập chờn) → không chặn; lúc gọi sẽ lỗi như thường.
            catch (SocketException) { return; }
        }
        if (addrs.Any(IsPrivate)) throw new InvalidOperationException(Message);
    }

    public static bool IsPrivate(IPAddress ip)
    {
        if (ip.IsIPv4MappedToIPv6) ip = ip.MapToIPv4();
        if (IPAddress.IsLoopback(ip) || ip.Equals(IPAddress.Any) || ip.Equals(IPAddress.IPv6Any)) return true;
        if (ip.AddressFamily == AddressFamily.InterNetwork)
        {
            var b = ip.GetAddressBytes();
            return b[0] == 10 || b[0] == 127 || b[0] == 0
                || (b[0] == 172 && b[1] >= 16 && b[1] <= 31)
                || (b[0] == 192 && b[1] == 168)
                || (b[0] == 169 && b[1] == 254)
                || (b[0] == 100 && b[1] >= 64 && b[1] <= 127);
        }
        return ip.IsIPv6LinkLocal || ip.IsIPv6SiteLocal || ip.IsIPv6UniqueLocal;
    }
}
