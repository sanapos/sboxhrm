using System.Text.Json;
using Microsoft.AspNetCore.Authorization;
using Microsoft.AspNetCore.Mvc;
using Microsoft.EntityFrameworkCore;
using Microsoft.Extensions.Caching.Memory;
using ZKTecoADMS.Infrastructure;

namespace ZKTecoADMS.Api.Controllers;

/// <summary>
/// Link ngắn cho mã QR in trên catalog: /v/{mã} → 302 tới video (Google Drive) hoặc trang bất kỳ.
/// QR đã in thì không sửa được, nên mã QR chỉ chứa link ngắn; muốn đổi đích (thay video, đổi chỗ lưu)
/// thì sửa thiết lập hệ thống «short_links» (StoreId = null, giá trị JSON {"mã": "https://..."}) — dòng này
/// ghi đè / thêm vào danh sách mặc định bên dưới, có hiệu lực sau tối đa 1 phút, không cần deploy.
/// Mã không có → về trang chủ của tên miền. Mỗi lượt quét ghi log «ShortLink» (và nằm trong access log nginx).
/// </summary>
[ApiController]
[AllowAnonymous]
public class ShortLinkController(ZKTecoDbContext db, IMemoryCache cache, ILogger<ShortLinkController> log) : ControllerBase
{
    public const string SettingKey = "short_links";
    const string CacheKey = "short_links:map";

    /// <summary>Danh sách mặc định (video catalog trên Google Drive, thư mục «SBOX Catalog Video»).</summary>
    static readonly Dictionary<string, string> Defaults = new(StringComparer.OrdinalIgnoreCase)
    {
        ["pos"] = "https://drive.google.com/file/d/15xNxsOCwyT-snsl0vAAbiLCr_RXNKMH6/view",  // SBOX POS - giới thiệu phần mềm bán hàng
        ["quy-trinh"] = "https://drive.google.com/file/d/115sTHj46ppVuqp5w_9o9jllaez8V3uFf/view",  // SBOX POS - quy trình bán hàng
        ["cafe"] = "https://drive.google.com/file/d/1mrf9wemr8QzH-v1ABMWDssC075pFVjxc/view",  // SBOX POS cho quán cafe - nhà hàng
        ["ban-le"] = "https://drive.google.com/file/d/1lrNXE-BPbbnuLTs8NHF26L2vtEBnIYBJ/view",  // SBOX POS cho cửa hàng bán lẻ - tạp hóa
        ["spa"] = "https://drive.google.com/file/d/1ePKi0kjpA694ejBy8hQOdf4fFivnEOHM/view",  // SBOX POS cho spa - salon
        ["karaoke"] = "https://drive.google.com/file/d/1laJ-PgskBbf1q7cZU_n-EzcZxWDcZk1c/view",  // SBOX POS cho karaoke - bida
        ["bida"] = "https://drive.google.com/file/d/1eeNz6tU92DtcGucfxIJcNb5mk-ldhm94/view",  // SBOX POS cho quán bida
        ["xay-dung"] = "https://drive.google.com/file/d/1lYpcL3s1Fqum0YpotybO9D3vdiDl35Sa/view",  // SBOX POS cho vật liệu xây dựng - thiết bị
        ["may-cu"] = "https://drive.google.com/file/d/1UYkLjn3ArJDT1A9jv5NGxMfSESMq0T6f/view",  // SBOX POS chạy trên máy cũ của quán
        ["khong-ken-may"] = "https://drive.google.com/file/d/1bhkaszWf_x2Nw6Bn_6MXr5w9rbA76yVw/view",  // SBOX POS không kén máy
        ["hrm"] = "https://drive.google.com/file/d/1_d9f_rTdOo7D03Lz1TBwIxH7RPPNNaA2/view",  // SBOX HRM - chấm công và tính lương
        ["hrm-cafe"] = "https://drive.google.com/file/d/1S5eYWpk8k-zpPyCyfVXfxIOQyuc67dYG/view",  // SBOX HRM cho nhà hàng - cafe
        ["hrm-chuoi"] = "https://drive.google.com/file/d/10Aql7NAiU63dYJ4Z6gs-7rEMSAaCXymg/view",  // SBOX HRM cho chuỗi cửa hàng
        ["hrm-nha-may"] = "https://drive.google.com/file/d/1tMJQ0cpuzgCEDLUZNPDQ2O8lomEhMhO5/view",  // SBOX HRM cho nhà máy
        ["zkteco"] = "https://drive.google.com/file/d/19gdYq2lQM-Q-EoFwXr0j9CmkcBCCrwdK/view",  // SBOX HRM với máy chấm công ZKTeco
        ["hd-cafe"] = "https://drive.google.com/file/d/16nOVMEZPjeSkvXWtvL0ub0cTDb0oKQBw/view",  // Hướng dẫn SBOX POS quán cafe - nhà hàng
        ["hd-tra-sua"] = "https://drive.google.com/drive/folders/15qrYxx1RBNYgbVH9qpTaILGENemcW9zZ",  // Hướng dẫn SBOX POS quán trà sữa (4 phần)
        ["hd-tap-hoa"] = "https://drive.google.com/drive/folders/1g6Uat1iyg6Aq1-of373iba-H9QgWqOdL",  // Hướng dẫn SBOX POS tạp hóa - siêu thị (4 phần)
        ["hd-spa"] = "https://drive.google.com/drive/folders/1lugurSa9uJgZlAlT7BpgEWBqYJG3QqPQ",  // Hướng dẫn SBOX POS spa (4 phần)
        ["hd-karaoke"] = "https://drive.google.com/drive/folders/1OfWKKhFEhpg5yDFFQfDjC4jbERuDHR__",  // Hướng dẫn SBOX POS karaoke (4 phần)
        ["hd-gym"] = "https://drive.google.com/drive/folders/1Xv4bxoeRxGf1OkbMbglPz4mR-qv3krio",  // Hướng dẫn SBOX POS phòng gym (5 video)
        ["hd-bao-gia"] = "https://drive.google.com/drive/folders/1CZAr1Y49t2dW2G_IcNexxUWHKHgLbQaj",  // Hướng dẫn SBOX POS báo giá - hợp đồng (4 phần)

        // Không phải video: bài giới thiệu app (Seo/Seed) có nút CH Play / App Store, và Zalo hỗ trợ.
        ["app-boss"] = "https://sboxpos.com/bai-viet/app-sbox-boss",
        ["app-nhan-vien"] = "https://sboxpos.com/bai-viet/app-sbox-nhan-vien",
        ["app-kds"] = "https://sboxpos.com/bai-viet/app-sbox-kds",
        ["dung-thu"] = "https://sboxpos.com/bai-viet/tai-app-sbox",  // 5 app + đăng ký dùng thử
        ["zalo"] = "https://zalo.me/0973024042",
    };

    [HttpGet("/v")]
    public IActionResult Root() => Redirect("/");

    [HttpGet("/v/{code}")]
    public async Task<IActionResult> Go(string code, CancellationToken ct)
    {
        var key = Normalize(code);
        var map = await Map(ct);
        // Không cache ở trình duyệt / proxy: mỗi lượt quét phải tới server (đếm được, đổi đích có hiệu lực ngay).
        Response.Headers.CacheControl = "no-store";
        if (key.Length == 0 || !map.TryGetValue(key, out var url))
        {
            log.LogInformation("ShortLink miss {Code}", key);
            return Redirect("/");
        }
        log.LogInformation("ShortLink {Code} -> {Url} ua={UA}", key, url, Request.Headers.UserAgent.ToString());
        return Redirect(url);
    }

    static string Normalize(string? code) => (code ?? "").Trim().Trim('/').ToLowerInvariant();

    /// <summary>Chỉ nhận URL tuyệt đối http(s) hoặc đường dẫn trong site («/huong-dan/...»), tránh chuyển hướng lạ.</summary>
    static bool ValidTarget(string? url) =>
        !string.IsNullOrWhiteSpace(url)
        && ((url.StartsWith('/') && !url.StartsWith("//"))
            || (Uri.TryCreate(url, UriKind.Absolute, out var u) && (u.Scheme == Uri.UriSchemeHttps || u.Scheme == Uri.UriSchemeHttp)));

    async Task<Dictionary<string, string>> Map(CancellationToken ct)
    {
        if (cache.TryGetValue(CacheKey, out Dictionary<string, string>? hit) && hit != null) return hit;

        var map = new Dictionary<string, string>(Defaults, StringComparer.OrdinalIgnoreCase);
        try
        {
            var json = await db.AppSettings.AsNoTracking()
                .Where(x => x.StoreId == null && x.Key == SettingKey)
                .Select(x => x.Value).FirstOrDefaultAsync(ct);
            foreach (var (k, v) in Parse(json))
            {
                var key = Normalize(k);
                if (key.Length == 0) continue;
                if (string.IsNullOrWhiteSpace(v)) map.Remove(key);      // "mã": "" → tắt mã mặc định
                else if (ValidTarget(v)) map[key] = v.Trim();
            }
        }
        catch (Exception ex) when (ex is not OperationCanceledException)
        {
            log.LogWarning(ex, "ShortLink: không đọc được thiết lập {Key}, dùng danh sách mặc định", SettingKey);
        }

        cache.Set(CacheKey, map, new MemoryCacheEntryOptions { AbsoluteExpirationRelativeToNow = TimeSpan.FromMinutes(1), Size = 1 });
        return map;
    }

    internal static IEnumerable<KeyValuePair<string, string?>> Parse(string? json)
    {
        if (string.IsNullOrWhiteSpace(json)) return [];
        try
        {
            return JsonSerializer.Deserialize<Dictionary<string, string?>>(json) ?? [];
        }
        catch (JsonException)
        {
            return [];
        }
    }
}
