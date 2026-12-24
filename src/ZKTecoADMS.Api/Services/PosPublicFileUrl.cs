using Microsoft.Extensions.Configuration;
using Microsoft.Extensions.DependencyInjection;

namespace ZKTecoADMS.Api.Services;

/// <summary>Link công khai xem file upload (ảnh hàng hóa / catalog mẫu).</summary>
internal static class PosPublicFileUrl
{
    /// <summary>
    /// Tệp ảnh hàng hóa stores/{mã}/uploads/pos-products/{tệp ảnh} — đã xem được không cần đăng nhập (màn phụ, menu QR).
    /// Hàng nhập từ Excel của cửa hàng khác hoặc cửa hàng đổi mã vẫn trỏ ảnh ở thư mục mã cũ, nên đường có đăng nhập
    /// cũng phải đọc được. Khớp chặt từng đoạn: hồ sơ nhân viên / CCCD trong stores/{mã}/ không lọt vào đây.
    /// </summary>
    public static bool IsProductImagePath(string? path)
    {
        var parts = (path ?? "").Trim().Replace('\\', '/').TrimStart('/').Split('/');
        return parts.Length == 5
            && parts[0].Equals("stores", StringComparison.OrdinalIgnoreCase)
            && parts[1].Length > 0 && !parts[1].Contains("..", StringComparison.Ordinal)
            && parts[2].Equals("uploads", StringComparison.OrdinalIgnoreCase)
            && parts[3].Equals("pos-products", StringComparison.OrdinalIgnoreCase)
            && !parts[4].Contains("..", StringComparison.Ordinal)
            && Path.GetExtension(parts[4]).ToLowerInvariant() is ".jpg" or ".jpeg" or ".jfif" or ".png" or ".webp" or ".gif";
    }

    public static string ForPath(HttpRequest request, string? path)
    {
        var p = (path ?? "").Trim();
        if (p.Length == 0) return "";
        if (p.StartsWith("http://", StringComparison.OrdinalIgnoreCase)
            || p.StartsWith("https://", StringComparison.OrdinalIgnoreCase))
            return p;

        p = p.TrimStart('/');
        var cfg = request.HttpContext.RequestServices.GetService<IConfiguration>();
        var configured = (cfg?["PublicWebBaseUrl"] ?? "").Trim().TrimEnd('/');
        string root;
        if (!string.IsNullOrWhiteSpace(configured))
        {
            root = configured;
        }
        else
        {
            var proto = request.Headers["X-Forwarded-Proto"].FirstOrDefault() ?? request.Scheme;
            var host = request.Headers["X-Forwarded-Host"].FirstOrDefault() ?? request.Host.Value;
            root = $"{proto}://{host}".TrimEnd('/');
        }

        return $"{root}/api/upload/public-serve?path={Uri.EscapeDataString(p)}";
    }
}
