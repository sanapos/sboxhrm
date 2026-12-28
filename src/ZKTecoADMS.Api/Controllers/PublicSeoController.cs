using Microsoft.AspNetCore.Authorization;
using Microsoft.AspNetCore.Mvc;
using Microsoft.AspNetCore.RateLimiting;
using Microsoft.EntityFrameworkCore;
using System.Text.RegularExpressions;
using ZKTecoADMS.Application.Authorization;
using ZKTecoADMS.Api.Seo;
using ZKTecoADMS.Api.Services;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Infrastructure;

namespace ZKTecoADMS.Api.Controllers;

/// <summary>
/// Trang bài viết SEO công khai, dựng HTML phía server theo tên miền (sboxhrm.com / sboxpos.com):
/// /bai-viet, /bai-viet/{slug}, /seo/sitemap.xml, /seo/robots.txt (nginx trỏ /sitemap.xml, /robots.txt vào đây),
/// /api/public/articles (khối «Bài viết mới» trên trang chủ); /tinh-nang, /tinh-nang/{slug} (trang giải pháp),
/// /bang-gia, /tai-lieu (tài liệu Excel tải miễn phí, đổi lấy SĐT → ConsultationRequests).
/// </summary>
[ApiController]
[AllowAnonymous]
public partial class PublicSeoController(ZKTecoDbContext db) : ControllerBase
{
    const int PageSize = 12;

    SeoPages.SiteInfo Site => SeoPages.Detect(
        Request.Headers["X-Forwarded-Host"].FirstOrDefault() ?? Request.Host.Host,
        Request.Query["site"].FirstOrDefault());

    IQueryable<SeoArticle> Published(string site) =>
        db.Set<SeoArticle>().AsNoTracking().Where(a => a.Site == site && a.IsPublished && a.Deleted == null
            && (a.PublishedAt == null || a.PublishedAt <= DateTime.UtcNow));

    IQueryable<SeoArticle> Posts(string site) => Published(site).Where(a => a.PageType != "feature");
    IQueryable<SeoArticle> Features(string site) => Published(site).Where(a => a.PageType == "feature");

    /// <summary>Đủ để xếp bài liên quan và dựng thẻ, không kéo nội dung của mọi bài về mỗi lượt xem.</summary>
    static IQueryable<SeoArticle> Brief(IQueryable<SeoArticle> q) => q.Select(x => new SeoArticle
    {
        Site = x.Site, PageType = x.PageType, Slug = x.Slug, Title = x.Title, Keywords = x.Keywords, Category = x.Category,
        Summary = x.Summary, MetaDescription = x.MetaDescription, CoverImageUrl = x.CoverImageUrl, SortOrder = x.SortOrder,
    });

    ContentResult Html(string html, int status = 200, int cacheSeconds = 300)
    {
        Response.Headers.CacheControl = $"public, max-age={cacheSeconds}";
        return new ContentResult { Content = html, ContentType = "text/html; charset=utf-8", StatusCode = status };
    }

    [HttpGet("/bai-viet")]
    public async Task<IActionResult> List([FromQuery(Name = "chuyen-muc")] string? category, [FromQuery(Name = "trang")] int page = 1, CancellationToken ct = default)
    {
        var s = Site;
        var q = Posts(s.Code);
        var categories = await q.Where(a => a.Category != null && a.Category != "")
            .Select(a => a.Category!).Distinct().OrderBy(c => c).ToListAsync(ct);
        if (!string.IsNullOrWhiteSpace(category))
        {
            category = category.Trim();
            if (!categories.Contains(category)) category = null;
            else q = q.Where(a => a.Category == category);
        }
        var total = await q.CountAsync(ct);
        var totalPages = Math.Max(1, (int)Math.Ceiling(total / (double)PageSize));
        page = Math.Clamp(page, 1, totalPages);
        var items = await q.OrderByDescending(a => a.SortOrder).ThenByDescending(a => a.PublishedAt ?? a.CreatedAt)
            .Skip((page - 1) * PageSize).Take(PageSize).ToListAsync(ct);
        return Html(SeoPages.ListPage(s, items, page, totalPages, category, categories));
    }

    [HttpGet("/bai-viet/{slug}")]
    public async Task<IActionResult> Article(string slug, CancellationToken ct = default)
    {
        var s = Site;
        var key = (slug ?? "").Trim().ToLowerInvariant();
        var a = await Published(s.Code).FirstOrDefaultAsync(x => x.Slug == key, ct);
        if (a == null) return Html(SeoPages.NotFoundPage(s), 404, 60);
        if (a.PageType == "feature") return RedirectPermanent("/tinh-nang/" + a.Slug);

        var all = await Brief(Published(s.Code)).ToListAsync(ct);
        var related = SeoPages.Related(a, all.Where(x => x.PageType != "feature").ToList());
        var features = SeoPages.Closest(a, all.Where(x => x.PageType == "feature").ToList(), 3, keep: 0.45);

        try
        {
            await db.Set<SeoArticle>().Where(x => x.Id == a.Id)
                .ExecuteUpdateAsync(u => u.SetProperty(x => x.ViewCount, x => x.ViewCount + 1), ct);
        }
        catch { /* đếm lượt xem không được làm hỏng trang */ }

        return Html(SeoPages.ArticlePage(s, a, related, features));
    }

    [HttpGet("/seo/sitemap.xml")]
    public async Task<IActionResult> Sitemap(CancellationToken ct = default)
    {
        var s = Site;
        var items = await Published(s.Code).OrderByDescending(a => a.PublishedAt ?? a.CreatedAt).Take(5000).ToListAsync(ct);
        Response.Headers.CacheControl = "public, max-age=900";
        var devices = s.Code == "hrm" ? await Devices(ct) : [];
        return Content(SeoPages.Sitemap(s, items, devices), "application/xml; charset=utf-8");
    }

    [HttpGet("/seo/robots.txt")]
    public IActionResult Robots()
    {
        Response.Headers.CacheControl = "public, max-age=3600";
        return Content(SeoPages.Robots(Site), "text/plain; charset=utf-8");
    }

    [HttpGet("/tinh-nang")]
    public async Task<IActionResult> FeatureList(CancellationToken ct = default)
    {
        var s = Site;
        var items = await Features(s.Code).OrderByDescending(a => a.SortOrder).ThenBy(a => a.Title).ToListAsync(ct);
        return Html(SeoPages.FeatureIndexPage(s, items));
    }

    [HttpGet("/tinh-nang/{slug}")]
    public async Task<IActionResult> Feature(string slug, CancellationToken ct = default)
    {
        var s = Site;
        var key = (slug ?? "").Trim().ToLowerInvariant();
        var a = await Published(s.Code).FirstOrDefaultAsync(x => x.Slug == key, ct);
        if (a == null) return Html(SeoPages.NotFoundPage(s), 404, 60);
        if (a.PageType != "feature") return RedirectPermanent("/bai-viet/" + a.Slug);
        var all = await Brief(Published(s.Code)).ToListAsync(ct);
        var others = all.Where(x => x.PageType == "feature" && x.Slug != a.Slug)
            .OrderByDescending(x => x.SortOrder).ThenBy(x => x.Title, StringComparer.Ordinal).ToList();
        var articles = SeoPages.Closest(a, all.Where(x => x.PageType != "feature").ToList(), 6);
        try
        {
            await db.Set<SeoArticle>().Where(x => x.Id == a.Id)
                .ExecuteUpdateAsync(u => u.SetProperty(x => x.ViewCount, x => x.ViewCount + 1), ct);
        }
        catch { /* đếm lượt xem không được làm hỏng trang */ }
        return Html(SeoPages.FeaturePage(s, a, others, articles));
    }

    [HttpGet("/bang-gia")]
    public async Task<IActionResult> Pricing(CancellationToken ct = default)
    {
        var s = Site;
        var rows = await db.ServicePackages.AsNoTracking()
            .Where(p => p.IsActive && p.IsPublic && (p.ProductLine == s.Code || p.ProductLine == "both"))
            .OrderBy(p => p.SortOrder).ThenBy(p => p.Name).ToListAsync(ct);
        var plans = rows.Select(p =>
        {
            var mods = FeatureModuleCatalog.DescribePublicModules(
                Infrastructure.Helpers.StorePackageHelper.DeserializeModules(p.AllowedModules));
            return new SeoPages.PricingPlan(
                p.Name, p.Description, p.MonthlyPrice, p.YearlyPrice,
                // Đăng ký tự phục vụ: số ngày dùng thử = thời hạn mặc định của gói (RegisterCommandHandler).
                p.TrialDays > 0 ? p.TrialDays : p.DefaultDurationDays,
                p.MaxUsers, p.MaxDevices, p.MaxBranches, p.Badge, p.IsFeatured,
                string.IsNullOrWhiteSpace(p.Highlights) ? [] : p.Highlights.Split('\n', StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries),
                mods.GroupBy(m => m.Category)
                    .Select(g => (g.Key, (IReadOnlyList<string>)g.Select(m => m.DisplayName).Distinct().ToList()))
                    .ToList());
        }).ToList();
        return Html(SeoPages.PricingPage(s, plans));
    }

    /// <summary>Lắp đặt máy chấm công theo tỉnh — chỉ trên sboxhrm.com (sboxpos chuyển hướng sang).</summary>
    [HttpGet("/lap-dat-may-cham-cong")]
    public async Task<IActionResult> LocalHub(CancellationToken ct = default) => Site.Code == "pos"
        ? RedirectPermanent(SeoPages.Hrm.Origin + "/lap-dat-may-cham-cong")
        : Html(SeoPages.LocalHubPage(await Devices(ct)), cacheSeconds: 600);

    [HttpGet("/lap-dat-may-cham-cong/{slug}")]
    public async Task<IActionResult> Local(string slug, CancellationToken ct = default)
    {
        var p = SeoPages.FindProvince(slug ?? "");
        if (p == null) return Html(SeoPages.NotFoundPage(SeoPages.Hrm), 404, 60);
        if (Site.Code == "pos") return RedirectPermanent($"{SeoPages.Hrm.Origin}/lap-dat-may-cham-cong/{p.Slug}");
        return Html(SeoPages.LocalPage(p, await Devices(ct)), cacheSeconds: 600);
    }

    /// <summary>Trang sản phẩm máy chấm công (từ «Sản phẩm thiết bị»), thay cho liên kết sang website khác.</summary>
    [HttpGet("/lap-dat-may-cham-cong/san-pham/{slug}")]
    public async Task<IActionResult> Device(string slug, CancellationToken ct = default)
    {
        var key = (slug ?? "").Trim().ToLowerInvariant();
        if (Site.Code == "pos") return RedirectPermanent($"{SeoPages.Hrm.Origin}/lap-dat-may-cham-cong/san-pham/{key}");
        var all = await Devices(ct);
        var d = all.FirstOrDefault(x => SeoPages.DeviceSlug(x.Name) == key);
        if (d == null) return Html(SeoPages.NotFoundPage(SeoPages.Hrm), 404, 60);
        return Html(SeoPages.DevicePage(d, all), cacheSeconds: 600);
    }

    /// <summary>Bảng giá máy trên trang lắp đặt = danh sách «Sản phẩm thiết bị» của trang chủ (landing_products).</summary>
    async Task<List<SeoPages.DeviceOffer>> Devices(CancellationToken ct) =>
        SeoPages.ParseDevices(await db.AppSettings.AsNoTracking()
            // StoreId = null: nội dung trang chủ là thiết lập cấp hệ thống, không lấy dòng của cửa hàng.
            .Where(x => x.StoreId == null && x.Key == AppSettingKeys.LandingProducts)
            .Select(x => x.Value).FirstOrDefaultAsync(ct));

    /// <summary>Hướng dẫn sử dụng: mục lục + mỗi bước một trang (ảnh màn thật, video YouTube).</summary>
    [HttpGet("/huong-dan")]
    public IActionResult GuideIndex() => Html(SeoPages.GuideIndexPage(Site), cacheSeconds: 600);

    [HttpGet("/huong-dan/{slug}")]
    public IActionResult GuideStep(string slug)
    {
        var key = (slug ?? "").Trim().ToLowerInvariant();
        var step = SeoPages.Guide.BySlug(key);
        if (step == null)
        {
            // Mã bước của app (/huong-dan/pos_products) → đường dẫn chính thức.
            var byId = SeoPages.Guide.ByStepId(key.Replace('-', '_'));
            return byId != null ? RedirectPermanent($"{SeoPages.GuideBase}/{byId.Slug}") : RedirectPermanent(SeoPages.GuideBase);
        }
        return Html(SeoPages.GuideStepPage(Site, step), cacheSeconds: 600);
    }

    [HttpGet("/tai-lieu")]
    public IActionResult Resources() => Html(SeoPages.ResourcesPage(Site), cacheSeconds: 600);

    /// <summary>Tải file Excel (liên kết trả về sau khi điền form; robots chặn thư mục này).</summary>
    [HttpGet("/tai-lieu/tai/{slug}")]
    public IActionResult Download(string slug)
    {
        var r = SeoResources.Find(Site.Code, slug) ?? SeoResources.All.FirstOrDefault(x => x.Slug == slug);
        if (r == null) return Html(SeoPages.NotFoundPage(Site), 404, 60);
        using var wb = r.Build();
        using var ms = new MemoryStream();
        wb.SaveAs(ms);
        Response.Headers["X-Robots-Tag"] = "noindex";
        return File(ms.ToArray(), "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet", r.FileName);
    }

    /// <param name="Page">Đường dẫn trang khách đang xem.</param>
    /// <param name="Place">Nút / ô khách đã bấm trên trang.</param>
    /// <param name="Need">Ý khách bấm chọn («Cần: Báo giá phần mềm», «Quy mô: 20 đến 100 người»…).</param>
    /// <param name="From">Nơi khách đến từ (google.com, facebook.com, utm_source).</param>
    public record LeadDto(string? Name, string? Phone, string? Company, string? InterestedPlan, string? Notes, string? Website,
        string? Page = null, string? Place = null, string? Need = null, string? From = null);

    /// <summary>Form tư vấn / báo giá trên trang bài viết, tính năng, bảng giá và trang chủ.</summary>
    [HttpPost("/api/public/leads")]
    [EnableRateLimiting("public-form")]
    public Task<IActionResult> Lead([FromBody] LeadDto dto, CancellationToken ct = default) =>
        SaveLeadAsync(dto, Site.Code == "pos" ? "SeoPos" : "SeoHrm", dto.InterestedPlan, null, null, ct);

    /// <summary>Đổi SĐT lấy liên kết tải tài liệu.</summary>
    [HttpPost("/api/public/resources/{slug}")]
    [EnableRateLimiting("public-form")]
    public async Task<IActionResult> ResourceLead(string slug, [FromBody] LeadDto dto, CancellationToken ct = default)
    {
        var r = SeoResources.Find(Site.Code, slug) ?? SeoResources.All.FirstOrDefault(x => x.Slug == slug);
        if (r == null) return NotFound(new { isSuccess = false, message = "Không tìm thấy tài liệu" });
        return await SaveLeadAsync(dto, "TaiLieu", r.Title, $"Tải tài liệu: {r.Title}", "/tai-lieu/tai/" + r.Slug, ct);
    }

    async Task<IActionResult> SaveLeadAsync(LeadDto dto, string source, string? plan, string? notes, string? downloadUrl, CancellationToken ct)
    {
        if (!string.IsNullOrWhiteSpace(dto.Website)) return BadRequest(new { isSuccess = false, message = "Yêu cầu không hợp lệ" });
        var phone = LeadContact.Phone(dto.Phone);
        if (phone == null) return BadRequest(new { isSuccess = false, message = "Số điện thoại cần đủ 10 số, ví dụ 0912 345 678." });

        var s = Site;
        var name = LeadContact.Line(dto.Name, 150);
        var company = LeadContact.Line(dto.Company, 200);
        var page = PagePathRx().IsMatch(dto.Page ?? "") ? s.Origin + dto.Page : LeadContact.Line(Request.Headers.Referer.ToString(), 250);
        static string? Labeled(string label, string? v) => v == null ? null : $"{label}: {v}";
        var parts = new[]
        {
            notes,
            LeadContact.Line(dto.Need, 120),
            LeadContact.Line(dto.Notes, 600),
            Labeled("Bấm ở", LeadContact.Line(dto.Place, 80)),
            Labeled("Trang", page),
            Labeled("Đến từ", LeadContact.Line(dto.From, 60)),
        }.OfType<string>().Select(x => x.Replace(ContactZaloNotifier.NoteSeparator, ", ")).ToList();

        // Cùng SĐT gửi lại trong 30 phút (chọn thêm nhu cầu, để lại tên, tải thêm file): ghép vào liên hệ vừa tạo,
        // chỉ nhắn Zalo khi có điều mới.
        var since = DateTime.UtcNow.AddMinutes(-30);
        var lead = await db.ConsultationRequests.AsTracking()
            .Where(x => x.NormalizedPhone == phone && x.CreatedBy == LeadCreator && x.CreatedAt >= since)
            .OrderByDescending(x => x.CreatedAt).FirstOrDefaultAsync(ct);
        var notifier = HttpContext.RequestServices?.GetService<ContactZaloNotifier>();
        var host = new Uri(s.Origin).Host;
        if (lead == null)
        {
            lead = new ConsultationRequest
            {
                Id = Guid.NewGuid(),
                Name = name ?? LeadContact.NoName,
                Phone = LeadContact.Line(dto.Phone, 30)!,
                NormalizedPhone = phone,
                Company = company,
                InterestedPlan = LeadContact.Line(plan, 100),
                Notes = JoinNotes(null, parts),
                Status = "New",
                Source = source,
                ClientIp = HttpContext.Connection.RemoteIpAddress?.ToString(),
                UserAgent = LeadContact.Line(Request.Headers.UserAgent.ToString(), 500),
                IsActive = true,
                CreatedAt = DateTime.UtcNow,
                CreatedBy = LeadCreator,
            };
            db.ConsultationRequests.Add(lead);
            await db.SaveChangesAsync(ct);
            if (notifier != null) await notifier.PostAsync(lead, host, ct: ct);
        }
        else
        {
            var known = (lead.Notes ?? "").Split(ContactZaloNotifier.NoteSeparator);
            var added = parts.Where(x => !known.Contains(x)).ToList();
            // Chỉ khác nơi bấm / nơi đến thì chưa có gì mới để gọi lại.
            var news = added.Any(x => !x.StartsWith("Bấm ở: ", StringComparison.Ordinal) && !x.StartsWith("Đến từ: ", StringComparison.Ordinal));
            if (name != null && name != lead.Name) { lead.Name = name; news = true; }
            if (company != null && company != lead.Company) { lead.Company = company; news = true; }
            if (news)
            {
                lead.Notes = JoinNotes(lead.Notes, added);
                lead.UpdatedAt = DateTime.UtcNow;
                await db.SaveChangesAsync(ct);
                if (notifier != null) await notifier.PostAsync(lead, host, added, ct);
            }
        }
        return Ok(new { isSuccess = true, data = new { downloadUrl } });
    }

    const string LeadCreator = "PublicSeo";

    /// <summary>Cột Notes tối đa 1000 ký tự: ý nào không còn chỗ thì bỏ trọn ý, không cắt ngang.</summary>
    static string? JoinNotes(string? current, IEnumerable<string> parts)
    {
        var sb = new System.Text.StringBuilder(current);
        foreach (var p in parts)
        {
            if (sb.Length + ContactZaloNotifier.NoteSeparator.Length + p.Length > 1000) continue;
            if (sb.Length > 0) sb.Append(ContactZaloNotifier.NoteSeparator);
            sb.Append(p);
        }
        return sb.Length == 0 ? null : sb.ToString();
    }

    [GeneratedRegex(@"^/(?!/)[\w\-/]{0,200}$")] private static partial Regex PagePathRx();

    /// <summary>Bài viết mới cho trang chủ (JSON).</summary>
    [HttpGet("/api/public/articles")]
    public async Task<IActionResult> Latest([FromQuery] int take = 6, CancellationToken ct = default)
    {
        var s = Site;
        take = Math.Clamp(take, 1, 12);
        var items = await Posts(s.Code).OrderByDescending(a => a.SortOrder).ThenByDescending(a => a.PublishedAt ?? a.CreatedAt)
            .Take(take).ToListAsync(ct);
        Response.Headers.CacheControl = "public, max-age=300";
        return Ok(new
        {
            isSuccess = true,
            data = items.Select(a => new
            {
                a.Slug,
                a.Title,
                description = SeoPages.Description(a),
                a.Category,
                coverImageUrl = string.IsNullOrWhiteSpace(a.CoverImageUrl) ? s.DefaultImage : a.CoverImageUrl,
                publishedAt = a.PublishedAt ?? a.CreatedAt,
                url = "/bai-viet/" + a.Slug,
            }),
        });
    }
}
