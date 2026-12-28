using System.Collections.Concurrent;
using System.Net;
using System.Net.Sockets;
using System.Security.Cryptography;
using System.Text;
using System.Text.RegularExpressions;
using Microsoft.EntityFrameworkCore;
using Microsoft.Extensions.Caching.Memory;
using ZKTecoADMS.Application.Services;
using ZKTecoADMS.Infrastructure;

namespace ZKTecoADMS.Api.Services;

/// <summary>
/// Tệp cửa hàng tải lên nằm trong wwwroot nên máy chủ tệp tĩnh phát được cho bất kỳ ai có đường dẫn. Mặc định mọi thư mục là
/// riêng tư (ảnh nhân viên, khuôn mặt chấm công, chứng từ, tin nội bộ…); chỉ các thư mục khách phải xem được mới công khai.
/// </summary>
internal static class StoreFilePath
{
    /// <summary>Ảnh hàng hóa, màn hình phụ, thực đơn QR: khách xem không cần đăng nhập.</summary>
    private static readonly HashSet<string> PublicFolders = new(StringComparer.OrdinalIgnoreCase)
    {
        "pos-products", "customer-display", "qr-order",
    };

    /// <summary>Các đoạn của đường dẫn, đã bỏ «//», «.», «..» như hệ tệp.</summary>
    public static List<string> Parts(string? path)
    {
        var parts = new List<string>();
        foreach (var p in (path ?? "").Split(['/', '\\'], StringSplitOptions.RemoveEmptyEntries))
        {
            if (p == ".") continue;
            if (p == "..")
            {
                if (parts.Count > 0) parts.RemoveAt(parts.Count - 1);
                continue;
            }
            parts.Add(p);
        }
        return parts;
    }

    /// <summary>
    /// Đường dẫn trong wwwroot («stores/…», «uploads/…») từ đường dẫn, URL đầy đủ hoặc link /api/upload/…?path=.
    /// null nếu trống hoặc có «..».
    /// </summary>
    public static string? Relative(string? pathOrUrl)
    {
        var s = (pathOrUrl ?? "").Trim().Replace('\\', '/');
        if (s.Length == 0) return null;
        if (s.StartsWith("http://", StringComparison.OrdinalIgnoreCase) || s.StartsWith("https://", StringComparison.OrdinalIgnoreCase))
        {
            if (!Uri.TryCreate(s, UriKind.Absolute, out var uri)) return null;
            s = uri.PathAndQuery;
        }
        var q = s.IndexOf('?');
        var query = q >= 0 ? s[(q + 1)..] : "";
        var path = q >= 0 ? s[..q] : s;
        if (path.Contains("/api/upload/", StringComparison.OrdinalIgnoreCase)
            || path.StartsWith("api/upload/", StringComparison.OrdinalIgnoreCase))
        {
            if (!Microsoft.AspNetCore.WebUtilities.QueryHelpers.ParseQuery(query).TryGetValue("path", out var inner)) return null;
            path = inner.ToString().Replace('\\', '/');
        }
        else if (path.Contains('%')) path = Uri.UnescapeDataString(path);
        path = path.TrimStart('/');
        if (path.StartsWith("wwwroot/", StringComparison.OrdinalIgnoreCase)) path = path["wwwroot/".Length..];
        return path.Length == 0 || path.Contains("..", StringComparison.Ordinal) ? null : path;
    }

    /// <summary>Tệp cửa hàng tải lên mà người ngoài không được xem.</summary>
    public static bool IsPrivate(string? path)
    {
        if (string.IsNullOrEmpty(path) || path.StartsWith("/api/", StringComparison.OrdinalIgnoreCase)) return false;
        var parts = Parts(path);
        // Vị trí thư mục đầu tiên sau phần định danh cửa hàng.
        int at;
        if (parts.Count >= 3 && Is(parts[0], "stores")) at = 2;
        else if (parts.Count >= 2 && Is(parts[0], "uploads")) at = 0;
        else if (parts.Count >= 3 && Is(parts[1], "uploads") && StoreCodeRules.FormatError(parts[0].ToLowerInvariant()) == null) at = 1;
        else return false;
        if (Is(parts[at], "uploads")) at++;
        // Đoạn cuối là tên tệp: phải còn ít nhất một đoạn sau tên thư mục.
        return !(at < parts.Count - 1 && PublicFolders.Contains(parts[at]));
    }

    /// <summary>Ảnh giấy tờ tùy thân (employees/cccd): không bao giờ phát qua đường tĩnh.</summary>
    public static bool IsIdCard(string? path)
    {
        if (string.IsNullOrEmpty(path) || path.IndexOf("cccd", StringComparison.OrdinalIgnoreCase) < 0) return false;
        if (path.StartsWith("/api/", StringComparison.OrdinalIgnoreCase)) return false;
        var parts = Parts(path);
        for (var i = 1; i < parts.Count; i++)
            if (Is(parts[i], "cccd") && Is(parts[i - 1], "employees"))
                return true;
        return false;
    }

    /// <summary>
    /// Đoạn định danh cửa hàng: mã (stores/{mã}/…, {mã}/uploads/…) hoặc Id (stores/{id}/print-templates, uploads/tasks/{id}).
    /// null nếu đường dẫn không cho biết của cửa hàng nào (tệp cũ uploads/{thư mục}/…).
    /// </summary>
    public static string? StoreSegment(string? path)
    {
        var parts = Parts(path);
        if (parts.Count >= 3 && Is(parts[0], "stores")) return parts[1];
        if (parts.Count >= 4 && Is(parts[0], "uploads") && Is(parts[1], "tasks") && Guid.TryParse(parts[2], out _)) return parts[2];
        if (parts.Count >= 3 && !Is(parts[0], "uploads") && Is(parts[1], "uploads")) return parts[0];
        return null;
    }

    private static bool Is(string a, string b) => a.Equals(b, StringComparison.OrdinalIgnoreCase);
}

/// <summary>Đoạn định danh nào trong đường dẫn tệp là của một cửa hàng.</summary>
internal static class StoreFileOwner
{
    /// <summary>Mã hiện tại, các mã cũ (tệp tải lên trước khi đổi mã nằm ở thư mục mã cũ) và Id.</summary>
    public static HashSet<string> Segments(Guid storeId, string? code, string? previousCodes)
    {
        var set = new HashSet<string>(StoreCodeRules.ParsePrevious(previousCodes), StringComparer.OrdinalIgnoreCase)
        {
            storeId.ToString("N"), storeId.ToString("D"),
        };
        if (!string.IsNullOrWhiteSpace(code)) set.Add(code.Trim());
        return set;
    }

    public static async Task<HashSet<string>> SegmentsAsync(ZKTecoDbContext db, Guid storeId, CancellationToken ct = default)
    {
        var s = await db.Stores.AsNoTracking().IgnoreQueryFilters().Where(x => x.Id == storeId)
            .Select(x => new { x.Code, x.PreviousCodes }).FirstOrDefaultAsync(ct);
        return Segments(storeId, s?.Code, s?.PreviousCodes);
    }
}

/// <summary>
/// Link tạm có chữ ký để mở tệp riêng tư ở nơi không gửi kèm đăng nhập được: trình duyệt / phần mềm PDF ngoài app,
/// trang tin nội bộ được chia sẻ công khai.
/// </summary>
public sealed class StoreFileSigner(IConfiguration config)
{
    /// <summary>Mở tệp ngoài app.</summary>
    public static readonly TimeSpan OpenLife = TimeSpan.FromHours(1);

    /// <summary>Ảnh trong bài chia sẻ công khai (trang lấy link mới mỗi lần mở).</summary>
    public static readonly TimeSpan ShareLife = TimeSpan.FromDays(1);

    private readonly byte[] _key = SHA256.HashData(Encoding.UTF8.GetBytes(
        (config["JwtSettings:AccessTokenSecret"] is { Length: > 0 } secret
            ? secret
            : throw new InvalidOperationException("Thiếu JwtSettings:AccessTokenSecret")) + "|store-file|sig"));

    private string Sign(string path, long exp) =>
        Convert.ToHexString(HMACSHA256.HashData(_key, Encoding.UTF8.GetBytes($"{exp}|{path}"))).ToLowerInvariant();

    public string Url(string relativePath, TimeSpan life)
    {
        var exp = DateTimeOffset.UtcNow.Add(life).ToUnixTimeSeconds();
        return $"/api/upload/signed?path={Uri.EscapeDataString(relativePath)}&exp={exp}&sig={Sign(relativePath, exp)}";
    }

    public bool Verify(string? path, long exp, string? sig) =>
        !string.IsNullOrEmpty(path) && !string.IsNullOrEmpty(sig)
        && exp > DateTimeOffset.UtcNow.ToUnixTimeSeconds()
        && CryptographicOperations.FixedTimeEquals(Encoding.UTF8.GetBytes(sig), Encoding.UTF8.GetBytes(Sign(path, exp)));

    /// <summary>
    /// Link xem công khai cho một ảnh của bài chia sẻ. Chỉ ký tệp của chính cửa hàng đăng bài: bài viết là nội dung người
    /// dùng gõ, không được mượn để mở tệp của cửa hàng khác hay ảnh giấy tờ.
    /// </summary>
    internal string ShareUrl(string url, IReadOnlySet<string> ownSegments)
    {
        var rel = StoreFilePath.Relative(url);
        if (rel == null || !StoreFilePath.IsPrivate(rel) || StoreFilePath.IsIdCard(rel)) return url;
        var segment = StoreFilePath.StoreSegment(rel);
        var own = segment != null
            ? ownSegments.Contains(segment)
            : rel.StartsWith("uploads/communications/", StringComparison.OrdinalIgnoreCase);
        return own ? Url(rel, ShareLife) : url;
    }

    private static readonly Regex ImgSrc = new("(<img\\b[^>]*?\\bsrc\\s*=\\s*)([\"'])(.*?)\\2",
        RegexOptions.IgnoreCase | RegexOptions.Singleline | RegexOptions.Compiled, TimeSpan.FromSeconds(2));

    /// <summary>Đổi src của ảnh trong nội dung bài sang link có chữ ký.</summary>
    internal string ShareHtml(string? html, IReadOnlySet<string> ownSegments)
    {
        if (string.IsNullOrEmpty(html) || html.IndexOf("<img", StringComparison.OrdinalIgnoreCase) < 0) return html ?? "";
        return ImgSrc.Replace(html, m =>
        {
            var src = WebUtility.HtmlDecode(m.Groups[3].Value);
            var signed = ShareUrl(src, ownSegments);
            return ReferenceEquals(signed, src) ? m.Value : $"{m.Groups[1].Value}{m.Groups[2].Value}{WebUtility.HtmlEncode(signed)}{m.Groups[2].Value}";
        });
    }
}

/// <summary>
/// Địa chỉ mạng vừa dùng phần mềm khi đã đăng nhập, theo cửa hàng. CHỈ để các bản app cũ đang cài trên máy khách (mở ảnh bằng
/// đường tĩnh, không gửi kèm đăng nhập) không mất ảnh trong lúc chờ cập nhật. Tắt bằng cấu hình PrivateFiles:AllowOldApps=false
/// khi máy khách đã lên bản mới.
/// </summary>
public sealed class RecentStoreIps(TimeProvider? time = null)
{
    public static readonly TimeSpan Window = TimeSpan.FromHours(2);
    private const int MaxAddresses = 100_000;

    private readonly TimeProvider _time = time ?? TimeProvider.System;
    private readonly ConcurrentDictionary<string, ConcurrentDictionary<Guid, long>> _seen = new();
    private long _nextPrune;

    /// <summary>IPv6: máy tự đổi phần đuôi địa chỉ nên lấy phần mạng /64.</summary>
    internal static string? Key(IPAddress? ip)
    {
        if (ip == null) return null;
        if (ip.IsIPv4MappedToIPv6) ip = ip.MapToIPv4();
        if (IsInternal(ip)) return null;
        if (ip.AddressFamily != AddressFamily.InterNetworkV6) return ip.ToString();
        var b = ip.GetAddressBytes();
        Array.Clear(b, 8, 8);
        return new IPAddress(b) + "/64";
    }

    /// <summary>
    /// Địa chỉ mạng nội bộ = địa chỉ của proxy, chung cho MỌI khách (khi một lớp proxy quên chuyển địa chỉ thật) — nếu tính thì
    /// một người đăng nhập là mở ảnh cửa hàng đó cho tất cả.
    /// </summary>
    private static bool IsInternal(IPAddress ip)
    {
        if (IPAddress.IsLoopback(ip) || ip.IsIPv6LinkLocal || ip.IsIPv6UniqueLocal) return true;
        if (ip.AddressFamily != AddressFamily.InterNetwork) return false;
        var b = ip.GetAddressBytes();
        return b[0] == 10 || (b[0] == 172 && b[1] is >= 16 and <= 31) || (b[0] == 192 && b[1] == 168);
    }

    public void Touch(IPAddress? ip, Guid storeId)
    {
        if (Key(ip) is not { } key) return;
        var now = _time.GetUtcNow().UtcTicks;
        Prune(now);
        if (!_seen.TryGetValue(key, out var stores))
        {
            if (_seen.Count >= MaxAddresses) return;
            stores = _seen.GetOrAdd(key, _ => new ConcurrentDictionary<Guid, long>());
        }
        // Mỗi phút ghi lại một lần là đủ, đỡ tranh chấp khi nhiều yêu cầu cùng lúc.
        if (stores.TryGetValue(storeId, out var last) && now - last < TimeSpan.TicksPerMinute) return;
        stores[storeId] = now;
    }

    public IReadOnlyList<Guid> StoresOf(IPAddress? ip)
    {
        if (Key(ip) is not { } key || !_seen.TryGetValue(key, out var stores)) return [];
        var from = _time.GetUtcNow().UtcTicks - Window.Ticks;
        return stores.Where(s => s.Value >= from).Select(s => s.Key).ToList();
    }

    private void Prune(long now)
    {
        var due = Interlocked.Read(ref _nextPrune);
        if (now < due || Interlocked.CompareExchange(ref _nextPrune, now + 10 * TimeSpan.TicksPerMinute, due) != due) return;
        var from = now - Window.Ticks;
        foreach (var (ip, stores) in _seen)
        {
            foreach (var (store, at) in stores)
                if (at < from) stores.TryRemove(store, out _);
            if (stores.IsEmpty) _seen.TryRemove(ip, out _);
        }
    }
}
