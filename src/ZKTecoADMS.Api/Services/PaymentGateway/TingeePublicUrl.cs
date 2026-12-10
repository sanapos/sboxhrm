using System.Net;
using Microsoft.AspNetCore.Http;
using Microsoft.Extensions.Configuration;

namespace ZKTecoADMS.Api.Services.PaymentGateway;

/// <summary>
/// Địa chỉ công khai của MÁY CHỦ NÀY để Tingee gọi webhook / quay về sau khi liên kết ngân hàng.
/// sboxhrm.com và sboxpos.com là hai máy chủ, hai cơ sở dữ liệu riêng. Trước đây viết cứng sboxhrm.com: cửa hàng
/// cấp Tingee trên sboxpos.com đăng ký webhook về sboxhrm.com → máy đó không có cửa hàng này → trả «09 Store not
/// configured», tiền về không bao giờ chốt đơn trên sboxpos.
/// Thứ tự: cấu hình Tingee:PublicBaseUrl → tên miền của request (nginx chuyển nguyên Host) → PublicWebBaseUrl → sboxhrm.com.
/// </summary>
public static class TingeePublicUrl
{
    public const string WebhookPath = "/api/webhooks/payment/tingee";
    const string Fallback = "https://sboxhrm.com";

    public static string BaseUrl(IConfiguration? cfg, HttpContext? http)
    {
        var configured = (cfg?["Tingee:PublicBaseUrl"] ?? "").Trim().TrimEnd('/');
        if (IsPublicHttpUrl(configured)) return configured;

        var host = http?.Request.Host.Host?.Trim().ToLowerInvariant() ?? "";
        if (IsPublicHost(host)) return $"https://{host}";

        var web = (cfg?["PublicWebBaseUrl"] ?? "").Trim().TrimEnd('/');
        if (IsPublicHttpUrl(web)) return web;
        return Fallback;
    }

    public static string WebhookUrl(IConfiguration? cfg, HttpContext? http) => BaseUrl(cfg, http) + WebhookPath;

    /// <summary>Tên miền thật (có dấu chấm), không phải localhost / IP / tên nội bộ docker.</summary>
    internal static bool IsPublicHost(string host)
    {
        if (string.IsNullOrWhiteSpace(host) || !host.Contains('.')) return false;
        if (host is "localhost" || host.EndsWith(".localhost") || host.EndsWith(".local")
            || host.EndsWith(".internal")) return false;
        return !IPAddress.TryParse(host, out _);
    }

    static bool IsPublicHttpUrl(string url) =>
        Uri.TryCreate(url, UriKind.Absolute, out var u)
        && (u.Scheme == Uri.UriSchemeHttps || u.Scheme == Uri.UriSchemeHttp)
        && IsPublicHost(u.Host.ToLowerInvariant());
}
