using System.Globalization;
using System.Text;
using System.Text.Json;
using ZKTecoADMS.Domain.Entities;

namespace ZKTecoADMS.Api.Seo;

/// <summary>
/// Dựng HTML phía server cho bài viết SEO (bot không cần chạy JavaScript): canonical theo tên miền,
/// Open Graph, JSON-LD Article / BreadcrumbList / CollectionPage, mục lục, bài liên quan; sitemap + robots theo site.
/// </summary>
public static partial class SeoPages
{
    public record SiteInfo(
        string Code, string Origin, string Brand, string Tagline, string Color, string ColorDark,
        string Logo, string DefaultImage, string Privacy, string? Terms, string CtaTitle, string CtaText,
        string BlogTitle, string BlogDescription);

    public static readonly SiteInfo Hrm = new(
        "hrm", "https://sboxhrm.com", "SBOX HRM", "Phần mềm chấm công & tính lương",
        "#0C56D0", "#0A3F99", "/images/landing/sbox-logo.png", "/images/landing/screenshot-01.jpg",
        "/privacy-policy.html", null,
        "Dùng thử SBOX HRM miễn phí",
        "Chấm công khuôn mặt, kết nối máy ZKTeco, xếp ca và tính lương tự động — triển khai trong 1–3 ngày.",
        "Kiến thức chấm công, tính lương & quản lý nhân sự",
        "Hướng dẫn chấm công, tính lương, bảo hiểm, thuế TNCN và quản lý nhân sự cho doanh nghiệp Việt Nam — từ đội ngũ SBOX HRM.");

    public static readonly SiteInfo Pos = new(
        "pos", "https://sboxpos.com", "SBOX POS", "Phần mềm bán hàng & quản lý cửa hàng",
        "#2E7D32", "#1B5E20", "/images/landing/sbox-pos-logo.png", "/images/landing/pos/sbox-pos-og.jpg?v=3",
        "/privacy-policy-pos.html", "/terms-pos.html",
        "Dùng thử SBOX POS miễn phí",
        "Bán tại quầy, sơ đồ bàn, in hóa đơn & phiếu bếp, quản lý kho và báo cáo doanh thu theo thời gian thực.",
        "Kiến thức bán hàng & quản lý cửa hàng",
        "Kinh nghiệm mở và vận hành quán cà phê, nhà hàng, cửa hàng bán lẻ: quản lý kho, giá vốn, khuyến mãi, hóa đơn điện tử — từ đội ngũ SBOX POS.");

    /// <summary>sboxpos.* → POS; còn lại (sboxhrm.com, localhost…) → HRM. ?site=pos|hrm để thử ở máy dev.</summary>
    public static SiteInfo Detect(string? host, string? siteQuery = null)
    {
        if (string.Equals(siteQuery, "pos", StringComparison.OrdinalIgnoreCase)) return Pos;
        if (string.Equals(siteQuery, "hrm", StringComparison.OrdinalIgnoreCase)) return Hrm;
        return (host ?? "").Contains("sboxpos", StringComparison.OrdinalIgnoreCase) ? Pos : Hrm;
    }

    static readonly CultureInfo Vi = CultureInfo.GetCultureInfo("vi-VN");
    static string E(string? s) => SeoMarkdown.Enc(s);
    static string Abs(SiteInfo site, string? url) =>
        string.IsNullOrWhiteSpace(url) ? site.Origin + site.DefaultImage
        : url.StartsWith("http", StringComparison.OrdinalIgnoreCase) ? url : site.Origin + (url.StartsWith('/') ? url : "/" + url);

    public static string ArticleUrl(SiteInfo site, SeoArticle a) => $"{site.Origin}/bai-viet/{a.Slug}";

    public static string Description(SeoArticle a)
    {
        var d = a.MetaDescription ?? a.Summary;
        if (string.IsNullOrWhiteSpace(d)) d = SeoMarkdown.PlainText(a.ContentMarkdown);
        d = d.Trim();
        return d.Length > 160 ? d[..157].TrimEnd() + "…" : d;
    }

    static int ReadingMinutes(string markdown) =>
        Math.Max(1, (int)Math.Round(SeoMarkdown.PlainText(markdown).Split(' ', StringSplitOptions.RemoveEmptyEntries).Length / 220.0));

    static string Date(DateTime? d) => (d ?? DateTime.UtcNow).AddHours(7).ToString("dd/MM/yyyy", Vi);
    static string IsoDate(DateTime? d) => DateTime.SpecifyKind(d ?? DateTime.UtcNow, DateTimeKind.Utc).ToString("yyyy-MM-ddTHH:mm:ssZ");

    static string Json(object o) =>
        JsonSerializer.Serialize(o, new JsonSerializerOptions { Encoder = System.Text.Encodings.Web.JavaScriptEncoder.UnsafeRelaxedJsonEscaping })
            .Replace("</", "<\\/");

    static string Head(SiteInfo site, string title, string description, string canonical, string image,
        string ogType, string? keywords, IEnumerable<object> jsonLd, string? robots = null, string? extra = null)
    {
        var sb = new StringBuilder();
        sb.Append("<!DOCTYPE html>\n<html lang=\"vi\">\n<head>\n<meta charset=\"utf-8\">\n");
        sb.Append("<meta name=\"viewport\" content=\"width=device-width, initial-scale=1\">\n");
        sb.Append($"<title>{E(title)}</title>\n");
        sb.Append($"<meta name=\"description\" content=\"{E(description)}\">\n");
        if (!string.IsNullOrWhiteSpace(keywords)) sb.Append($"<meta name=\"keywords\" content=\"{E(keywords)}\">\n");
        sb.Append($"<meta name=\"robots\" content=\"{robots ?? "index, follow, max-image-preview:large, max-snippet:-1"}\">\n");
        sb.Append($"<link rel=\"canonical\" href=\"{E(canonical)}\">\n");
        sb.Append($"<link rel=\"alternate\" hreflang=\"vi\" href=\"{E(canonical)}\">\n");
        sb.Append($"<meta name=\"theme-color\" content=\"{site.Color}\">\n");
        sb.Append($"<meta property=\"og:type\" content=\"{ogType}\">\n<meta property=\"og:locale\" content=\"vi_VN\">\n");
        sb.Append($"<meta property=\"og:site_name\" content=\"{E(site.Brand)}\">\n");
        sb.Append($"<meta property=\"og:title\" content=\"{E(title)}\">\n");
        sb.Append($"<meta property=\"og:description\" content=\"{E(description)}\">\n");
        sb.Append($"<meta property=\"og:url\" content=\"{E(canonical)}\">\n");
        sb.Append($"<meta property=\"og:image\" content=\"{E(image)}\">\n");
        // Ảnh bìa bài viết luôn 1200x630: khai kích thước để Zalo, Facebook hiện thẻ lớn ngay lần chia sẻ đầu.
        if (image.Contains("/images/blog/")) sb.Append("<meta property=\"og:image:width\" content=\"1200\">\n<meta property=\"og:image:height\" content=\"630\">\n");
        if (extra != null) sb.Append(extra);
        sb.Append("<meta name=\"twitter:card\" content=\"summary_large_image\">\n");
        sb.Append($"<meta name=\"twitter:title\" content=\"{E(title)}\">\n");
        sb.Append($"<meta name=\"twitter:description\" content=\"{E(description)}\">\n");
        sb.Append($"<meta name=\"twitter:image\" content=\"{E(image)}\">\n");
        sb.Append("<link rel=\"icon\" type=\"image/png\" href=\"/favicon.png\">\n");
        foreach (var f in new[] { "Regular", "ExtraBold" })
            sb.Append($"<link rel=\"preload\" as=\"font\" type=\"font/woff2\" href=\"{FontBase(site)}{f}.woff2\" crossorigin>\n");
        foreach (var ld in jsonLd)
            sb.Append("<script type=\"application/ld+json\">").Append(Json(ld)).Append("</script>\n");
        sb.Append("<style>").Append(Css(site)).Append(ArticleCss).Append("</style>\n</head>\n<body>\n");
        sb.Append(Header(site));
        return sb.ToString();
    }

    static string Header(SiteInfo s) => $"""
<header class="top"><div class="wrap">
<a class="logo" href="/"><img src="{s.Logo}" alt="{E(s.Brand)}" width="36" height="36"><span>{E(s.Brand)}</span></a>
<nav class="menu" aria-label="Điều hướng"><a class="hide-m" href="/tinh-nang">Tính năng</a><a class="hide-m" href="/bang-gia">Bảng giá</a><a href="/bai-viet">Bài viết</a><a href="/huong-dan">Hướng dẫn</a><a class="hide-m" href="/tai-lieu">Tài liệu</a><a class="hide-m" href="/login-app">Đăng nhập</a><a class="btn" href="/register">Dùng thử miễn phí</a></nav>
</div></header>
""";

    /// <summary>Liên kết sang tên miền còn lại (crawl được, không nofollow) — sboxpos.com mới không có liên kết vào nào
    /// nên Google chưa khám phá; mỗi trang SEO của site này dẫn sang trang chủ site kia.</summary>
    static string SisterLink(SiteInfo s) => s.Code == "hrm"
        ? $"<a href=\"{Pos.Origin}/\">SBOX POS – phần mềm bán hàng, quản lý cửa hàng</a>"
        : $"<a href=\"{Hrm.Origin}/\">SBOX HRM – phần mềm chấm công, tính lương</a>";

    static string Footer(SiteInfo s) => $"""
<footer><div class="wrap">
<div><strong>{E(s.Brand)}</strong> — {E(s.Tagline)}<br>Hotline / Zalo: <a href="tel:+84973024042">0973 024 042</a> · Email: <a href="mailto:support@sboxhrm.com">support@sboxhrm.com</a><br>184 Nam Cao, Hòa Khánh, Đà Nẵng<br>Cùng hệ sinh thái SBOX: {SisterLink(s)}</div>
<div><a href="/">Trang chủ</a><a href="/tinh-nang">Tính năng</a><a href="/bang-gia">Bảng giá</a><a href="/bai-viet">Bài viết</a><a href="/huong-dan">Hướng dẫn sử dụng</a><a href="/tai-lieu">Tài liệu</a>{(s.Code == "hrm" ? "<a href=\"/lap-dat-may-cham-cong\">Lắp đặt máy chấm công</a>" : "")}<a href="{s.Privacy}">Chính sách bảo mật</a>{(s.Terms == null ? "" : $"<a href=\"{s.Terms}\">Điều khoản</a>")}</div>
</div></footer>
{LeadDialog(s)}</body>
</html>
""";

    static object Organization(SiteInfo s) => new Dictionary<string, object>
    {
        ["@type"] = "Organization",
        ["@id"] = s.Origin + "/#organization",
        ["name"] = s.Brand,
        ["url"] = s.Origin + "/",
        ["logo"] = new Dictionary<string, object> { ["@type"] = "ImageObject", ["url"] = s.Origin + s.Logo },
        ["email"] = "support@sboxhrm.com",
        ["telephone"] = "+84-973-024-042",
        ["address"] = new Dictionary<string, object>
        {
            ["@type"] = "PostalAddress", ["streetAddress"] = "184 Nam Cao", ["addressLocality"] = "Hòa Khánh",
            ["addressRegion"] = "Đà Nẵng", ["addressCountry"] = "VN",
        },
    };

    public static string ArticlePage(SiteInfo s, SeoArticle a, IReadOnlyList<SeoArticle> related, IReadOnlyList<SeoArticle>? features = null)
    {
        var url = ArticleUrl(s, a);
        var title = string.IsNullOrWhiteSpace(a.MetaTitle) ? $"{a.Title} | {s.Brand}" : a.MetaTitle!;
        var desc = Description(a);
        var image = Abs(s, a.CoverImageUrl);
        var body = SeoMarkdown.Render(a.ContentMarkdown, out var headings);
        var published = a.PublishedAt ?? a.CreatedAt;
        var modified = a.UpdatedAt ?? published;
        var pick = SeoMedia.For(s.Code, a.Slug, a.Category);
        var figure = FigureHtml(pick, body);
        var categoryUrl = string.IsNullOrWhiteSpace(a.Category) ? null : "/bai-viet?chuyen-muc=" + Uri.EscapeDataString(a.Category!);

        var articleLd = new Dictionary<string, object>
        {
            ["@context"] = "https://schema.org",
            ["@type"] = "BlogPosting",
            ["headline"] = a.Title.Length > 110 ? a.Title[..110] : a.Title,
            ["description"] = desc,
            ["image"] = new[] { image, s.Origin + pick.Hero.Src }.Concat(figure.Length > 0 ? [s.Origin + pick.Figure!.Src] : []).ToArray(),
            ["datePublished"] = IsoDate(published),
            ["dateModified"] = IsoDate(modified),
            ["inLanguage"] = "vi-VN",
            ["wordCount"] = SeoMarkdown.PlainText(a.ContentMarkdown).Split(' ', StringSplitOptions.RemoveEmptyEntries).Length,
            ["isPartOf"] = new Dictionary<string, object> { ["@type"] = "Blog", ["@id"] = s.Origin + "/bai-viet", ["name"] = s.BlogTitle },
            ["mainEntityOfPage"] = new Dictionary<string, object> { ["@type"] = "WebPage", ["@id"] = url },
            ["author"] = new Dictionary<string, object> { ["@type"] = "Organization", ["name"] = a.AuthorName ?? s.Brand, ["url"] = s.Origin + "/" },
            ["publisher"] = Organization(s),
        };
        if (!string.IsNullOrWhiteSpace(a.Keywords)) articleLd["keywords"] = a.Keywords!;
        if (!string.IsNullOrWhiteSpace(a.Category)) articleLd["articleSection"] = a.Category!;
        // Khớp đường dẫn hiện trên trang: Trang chủ › Bài viết › Chuyên mục › Bài.
        var trail = new List<(string, string)> { ("Trang chủ", s.Origin + "/"), ("Bài viết", s.Origin + "/bai-viet") };
        if (categoryUrl != null) trail.Add((a.Category!, s.Origin + categoryUrl));
        trail.Add((a.Title, url));
        var crumbs = Crumbs(s, [.. trail]);

        var ld = new List<object> { articleLd, crumbs };
        if (FaqLd(Faq(a.ContentMarkdown)) is { } faqLd) ld.Add(faqLd);
        var extra = $"<meta property=\"article:published_time\" content=\"{IsoDate(published)}\">\n<meta property=\"article:modified_time\" content=\"{IsoDate(modified)}\">\n"
            + (categoryUrl == null ? "" : $"<meta property=\"article:section\" content=\"{E(a.Category)}\">\n");
        var sb = new StringBuilder(Head(s, title, desc, url, image, "article", a.Keywords, ld, extra: extra));
        sb.Append("<i class=\"prog\" aria-hidden=\"true\"></i>");
        var tag = categoryUrl == null ? "" : $"<a class=\"tag\" href=\"{categoryUrl}\">{E(a.Category)}</a>";
        var time = modified.Date > published.Date
            ? $"<span>Cập nhật <time datetime=\"{IsoDate(modified)}\">{Date(modified)}</time></span>"
            : $"<time datetime=\"{IsoDate(published)}\">{Date(published)}</time>";
        var file = SeoMedia.ResourceFor(s.Code, a.Slug, a.Title, a.Category);
        sb.Append(OpenHero(s, a, pick,
            $"<a href=\"/\">Trang chủ</a> › <a href=\"/bai-viet\">Bài viết</a>{(categoryUrl == null ? "" : $" › <a href=\"{categoryUrl}\">{E(a.Category)}</a>")}",
            $"{tag}{time}<span>{ReadingMinutes(a.ContentMarkdown)} phút đọc</span><span>{E(a.AuthorName ?? s.Brand)}</span>",
            (file != null
                ? "<a class=\"btn\" href=\"#tai-file\">Tải file Excel miễn phí</a>"
                : "<a class=\"btn\" href=\"#tu-van\" data-goi=\"Đầu bài viết\">Để SBOX gọi lại</a>")
            + "<a class=\"btn ghost\" href=\"/register\">Dùng thử miễn phí</a>"));
        sb.Append("<main class=\"wrap\">\n<div class=\"layout art-l\">\n<article>\n<div class=\"content\">\n");
        sb.Append(Compose(body, headings, figure, AskBox(s, a, allowFile: true))).Append("</div>\n");
        if (features is { Count: > 0 })
            sb.Append($"<section class=\"lp-sec\"><h2 class=\"t\">Làm việc này trên {E(s.Brand)}</h2>").Append(FeatureLinks(features)).Append("</section>\n");
        sb.Append("</article>\n").Append(SideHtml(s, "Nội dung bài viết", headings, a.Title, "Cột bên bài viết")).Append("</div>\n");
        sb.Append(LeadPanel(s, a.Title, "Cuối bài viết"));
        if (related.Count > 0)
        {
            sb.Append("<section class=\"more\"><h2>Đọc tiếp</h2><div class=\"cards\">\n");
            var covers = SeoMedia.Covers(s.Code, related.Select(x => (x.Slug, x.Category)).ToList(), pick.Hero.Src);
            foreach (var (x, cover) in related.Zip(covers))
                sb.Append(Card($"/bai-viet/{x.Slug}", cover, x.Title, Description(x), x.Category, h3: true));
            sb.Append("</div></section>\n");
        }
        if (s.Code == "hrm" && $"{a.Title} {a.Keywords}".Contains("máy chấm công", StringComparison.OrdinalIgnoreCase))
        {
            // Bài về máy chấm công → trang lắp đặt theo tỉnh (liên kết nội bộ cho từ khóa địa phương).
            sb.Append("<section class=\"lp-sec\"><h2 class=\"t\">Lắp đặt máy chấm công tận nơi</h2><div class=\"cats\">");
            foreach (var slug in new[] { "da-nang", "ha-noi", "ho-chi-minh", "hai-phong", "hue", "can-tho" })
                if (FindProvince(slug) is { } p) sb.Append($"<a class=\"tag\" href=\"{LocalBase}/{p.Slug}\">Máy chấm công {E(p.Name)}</a>");
            sb.Append($"<a class=\"tag\" href=\"{LocalBase}\">Tất cả 34 tỉnh thành</a></div></section>\n");
        }
        sb.Append("</main>\n");
        sb.Append(Footer(s));
        return sb.ToString();
    }

    /// <summary>
    /// Mô tả riêng cho từng chuyên mục (meta description + đoạn giới thiệu) — tránh mọi trang
    /// /bai-viet?chuyen-muc=… dùng chung một mô tả. Khóa «site|Chuyên mục»; chuyên mục mới chưa khai báo dùng mô tả blog.
    /// </summary>
    static readonly Dictionary<string, string> CategoryDescriptions = new()
    {
        ["hrm|Máy chấm công"] = "Chọn mua, lắp đặt và kết nối máy chấm công vân tay, khuôn mặt ZKTeco qua Internet; phần mềm quản lý máy chấm công trên điện thoại, MacBook và cloud.",
        ["hrm|Chấm công"] = "Kiến thức chấm công cho doanh nghiệp: chọn phần mềm chấm công, chấm công cloud, chấm công trên MacBook, chống chấm công hộ và mẫu bảng chấm công.",
        ["hrm|Chấm công điện thoại"] = "Chấm công qua điện thoại bằng khuôn mặt, GPS, WiFi, mã QR: cách hoạt động, độ chính xác, cách cài đặt và chống gian lận cho cửa hàng, nhân viên thị trường.",
        ["hrm|Tính lương"] = "Cách tính lương theo ngày công, tăng ca, BHXH, thuế TNCN, lương tối thiểu vùng 2026 và mẫu bảng lương Excel cho doanh nghiệp Việt Nam.",
        ["hrm|Theo ngành"] = "Giải pháp chấm công và tính lương theo ngành: quán cà phê, nhà hàng, spa, xưởng sản xuất, văn phòng, nhân viên sale thị trường và kỹ thuật làm ngoài.",
        ["hrm|Ca làm việc"] = "Cách xếp ca xoay, ca gãy, ca đêm công bằng cho nhân viên; quản lý lịch làm việc theo ca cho chuỗi cửa hàng, nhà hàng và nhà máy.",
        ["hrm|Nghỉ phép"] = "Quy định nghỉ phép năm theo Bộ luật Lao động, cách tính ngày phép, phép thâm niên và quản lý đơn nghỉ phép online.",
        ["hrm|Quản lý nhân sự"] = "Kinh nghiệm quản lý nhân sự cho doanh nghiệp vừa và nhỏ: onboarding nhân viên mới, nội quy đi muộn về sớm, hồ sơ và quy trình nhân sự.",
        ["pos|Kinh nghiệm kinh doanh"] = "Kinh nghiệm mở và vận hành quán cà phê, nhà hàng, cửa hàng bán lẻ: vốn, mặt bằng, giá bán, khuyến mãi và tăng doanh thu.",
        ["pos|Quản lý cửa hàng"] = "Cách quản lý cửa hàng hiệu quả: thu ngân, chốt ca, chống thất thoát, báo cáo doanh thu và quản lý nhiều chi nhánh bằng phần mềm bán hàng.",
        ["pos|Thiết bị bán hàng"] = "Chọn máy POS, máy in hóa đơn nhiệt, máy quét mã vạch, cân điện tử phù hợp cho quán cà phê, nhà hàng và cửa hàng bán lẻ.",
        ["pos|Nhà hàng & quán ăn"] = "Quản lý nhà hàng, quán ăn: sơ đồ bàn, gọi món tại bàn, phiếu bếp, định lượng món và kiểm soát giá vốn.",
        ["pos|Cà phê & đồ uống"] = "Quản lý quán cà phê, trà sữa: order nhanh, size – topping, định lượng nguyên liệu và tính lãi từng ly.",
        ["pos|Bán lẻ"] = "Quản lý cửa hàng bán lẻ, tạp hóa, siêu thị mini: mã vạch, tồn kho, giá vốn, nhà cung cấp và khuyến mãi.",
        ["pos|Kho hàng"] = "Quản lý kho hàng nhập – xuất – tồn, kiểm kê, giá vốn bình quân, hạn sử dụng và cảnh báo tồn kho thấp.",
        ["pos|Thuế & hóa đơn"] = "Thuế và hóa đơn điện tử cho hộ kinh doanh, cửa hàng: quy định mới, cách xuất hóa đơn từ máy tính tiền.",
        ["pos|Spa, salon & gym"] = "Quản lý spa, salon, phòng gym: lịch hẹn theo kỹ thuật viên, gói liệu trình, thẻ thành viên và hoa hồng nhân viên.",
        ["pos|Bi-a & karaoke"] = "Quản lý quán bi-a, karaoke: tính tiền giờ theo bàn, phòng, gọi đồ uống và báo cáo doanh thu theo ca.",
        ["pos|Lưu trú"] = "Quản lý nhà nghỉ, homestay, khách sạn nhỏ: đặt phòng, tính tiền phòng theo giờ, ngày và dịch vụ đi kèm.",
    };

    public static string ListPage(SiteInfo s, IReadOnlyList<SeoArticle> items, int page, int totalPages,
        string? category, IReadOnlyList<string> categories)
    {
        var baseUrl = s.Origin + "/bai-viet";
        string PageUrl(int p) =>
            "/bai-viet" + (category != null || p > 1
                ? "?" + string.Join("&", new[]
                {
                    category == null ? null : "chuyen-muc=" + Uri.EscapeDataString(category),
                    p > 1 ? "trang=" + p : null,
                }.Where(x => x != null))
                : "");
        var canonical = s.Origin + PageUrl(page);
        var title = category == null
            ? (page > 1 ? $"{s.BlogTitle} – Trang {page} | {s.Brand}" : $"{s.BlogTitle} | {s.Brand}")
            : $"{category} – Bài viết{(page > 1 ? $" – Trang {page}" : "")} | {s.Brand}";
        var desc = category != null && CategoryDescriptions.TryGetValue($"{s.Code}|{category}", out var cd)
            ? cd : s.BlogDescription;
        var ld = new Dictionary<string, object>
        {
            ["@context"] = "https://schema.org",
            ["@type"] = "CollectionPage",
            ["name"] = title,
            ["description"] = desc,
            ["url"] = canonical,
            ["inLanguage"] = "vi-VN",
            ["publisher"] = Organization(s),
            ["mainEntity"] = new Dictionary<string, object>
            {
                ["@type"] = "ItemList",
                ["itemListElement"] = items.Select((a, i) => (object)new Dictionary<string, object>
                {
                    ["@type"] = "ListItem",
                    ["position"] = (page - 1) * 12 + i + 1,
                    ["url"] = ArticleUrl(s, a),
                    ["name"] = a.Title,
                }).ToArray(),
            },
        };
        var sb = new StringBuilder(Head(s, title, desc, canonical, s.Origin + s.DefaultImage, "website", null, [ld]));
        sb.Append("<section class=\"hero\"><div class=\"wrap\">");
        sb.Append("<div class=\"crumb\" style=\"margin-top:0\"><a href=\"/\">Trang chủ</a> › Bài viết</div>");
        sb.Append($"<h1>{E(category ?? s.BlogTitle)}</h1><p>{E(desc)}</p>");
        if (categories.Count > 0)
        {
            sb.Append("<div class=\"cats\">");
            sb.Append($"<a class=\"tag\" href=\"/bai-viet\"{(category == null ? " aria-current=\"page\"" : "")}>Tất cả</a>");
            foreach (var c in categories)
                sb.Append($"<a class=\"tag\" href=\"/bai-viet?chuyen-muc={Uri.EscapeDataString(c)}\"{(c == category ? " aria-current=\"page\"" : "")}>{E(c)}</a>");
            sb.Append("</div>");
        }
        sb.Append("</div></section>\n<main class=\"wrap\">\n");
        if (items.Count == 0)
            sb.Append("<p style=\"margin:40px 0\">Chưa có bài viết.</p>\n");
        else
        {
            sb.Append("<div class=\"cards\">\n");
            var covers = SeoMedia.Covers(s.Code, items.Select(x => (x.Slug, x.Category)).ToList());
            for (var i = 0; i < items.Count; i++)
            {
                var (a, img) = (items[i], covers[i]);
                sb.Append("<div class=\"card\">");
                sb.Append($"<a href=\"/bai-viet/{E(a.Slug)}\" tabindex=\"-1\"><img src=\"{img.Src}\" alt=\"{E(img.Alt)}\"{img.FocusStyle}{(i < 3 ? "" : " loading=\"lazy\"")} width=\"600\" height=\"400\"></a>");
                sb.Append("<div class=\"in\">");
                if (!string.IsNullOrWhiteSpace(a.Category)) sb.Append($"<span><span class=\"tag\">{E(a.Category)}</span></span>");
                sb.Append($"<h2><a href=\"/bai-viet/{E(a.Slug)}\">{E(a.Title)}</a></h2>");
                sb.Append($"<p>{E(Description(a))}</p>");
                sb.Append($"<div class=\"meta\">{Date(a.PublishedAt ?? a.CreatedAt)} · {ReadingMinutes(a.ContentMarkdown)} phút đọc</div>");
                sb.Append("</div></div>\n");
            }
            sb.Append("</div>\n");
        }
        if (totalPages > 1)
        {
            sb.Append("<nav class=\"pager\" aria-label=\"Phân trang\">");
            for (var p = 1; p <= totalPages; p++)
                sb.Append(p == page ? $"<span>{p}</span>" : $"<a href=\"{E(PageUrl(p))}\">{p}</a>");
            sb.Append("</nav>\n");
        }
        sb.Append(LeadPanel(s, category == null ? "Trang bài viết" : "Bài viết: " + category, "Cuối trang danh sách bài"));
        sb.Append("</main>\n");
        sb.Append(Footer(s));
        return sb.ToString();
    }

    public static string NotFoundPage(SiteInfo s)
    {
        var sb = new StringBuilder(Head(s, $"Không tìm thấy bài viết | {s.Brand}", "Bài viết không tồn tại hoặc đã được gỡ.",
            s.Origin + "/bai-viet", s.Origin + s.DefaultImage, "website", null, [], "noindex, follow"));
        sb.Append("<main class=\"wrap\" style=\"padding:60px 20px\"><h1>Không tìm thấy bài viết</h1><p>Bài viết không tồn tại hoặc đã được gỡ. <a href=\"/bai-viet\">Xem các bài viết khác</a>.</p></main>");
        sb.Append(Footer(s));
        return sb.ToString();
    }

    public static string Sitemap(SiteInfo s, IReadOnlyList<SeoArticle> all, IReadOnlyList<DeviceOffer>? devices = null)
    {
        var articles = all.Where(a => a.PageType != "feature").ToList();
        var features = all.Where(a => a.PageType == "feature").ToList();
        var sb = new StringBuilder("<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<urlset xmlns=\"http://www.sitemaps.org/schemas/sitemap/0.9\" xmlns:image=\"http://www.google.com/schemas/sitemap-image/1.1\">\n");
        var latest = articles.Count == 0 ? DateTime.UtcNow : articles.Max(a => a.UpdatedAt ?? a.PublishedAt ?? a.CreatedAt);
        void Url(string loc, DateTime? mod, string freq, string prio, IEnumerable<string>? images = null)
        {
            sb.Append("  <url><loc>").Append(System.Security.SecurityElement.Escape(loc)).Append("</loc>");
            if (mod.HasValue) sb.Append("<lastmod>").Append(mod.Value.ToString("yyyy-MM-dd")).Append("</lastmod>");
            sb.Append("<changefreq>").Append(freq).Append("</changefreq><priority>").Append(prio).Append("</priority>");
            foreach (var i in images ?? []) sb.Append("<image:image><image:loc>").Append(System.Security.SecurityElement.Escape(i)).Append("</image:loc></image:image>");
            sb.Append("</url>\n");
        }
        // lastmod phải là ngày đổi thật: ghi «hôm nay» mỗi lần đọc thì Google bỏ qua lastmod của cả sitemap.
        Url(s.Origin + "/", latest, "weekly", "1.0");
        Url(s.Origin + "/bai-viet", latest, "daily", "0.9");
        Url(s.Origin + "/tinh-nang", null, "weekly", "0.9");
        IEnumerable<string> Images(SeoArticle a)
        {
            var p = SeoMedia.For(s.Code, a.Slug, a.Category);
            return new[] { string.IsNullOrWhiteSpace(a.CoverImageUrl) ? null : Abs(s, a.CoverImageUrl), s.Origin + p.Hero.Src, p.Figure == null ? null : s.Origin + p.Figure.Src }.OfType<string>();
        }
        foreach (var f in features)
            Url(FeatureUrl(s, f), f.UpdatedAt ?? f.PublishedAt ?? f.CreatedAt, "monthly", "0.9", Images(f));
        Url(s.Origin + "/bang-gia", null, "monthly", "0.8");
        Url(s.Origin + "/tai-lieu", null, "monthly", "0.7");
        if (s.Code == "hrm")
        {
            Url(s.Origin + "/lap-dat-may-cham-cong", null, "monthly", "0.8");
            foreach (var p in Provinces) Url($"{s.Origin}/lap-dat-may-cham-cong/{p.Slug}", null, "monthly", "0.7");
            foreach (var d in devices ?? []) Url(DeviceUrl(s, d), null, "monthly", "0.8");
        }
        if (s.Code == "hrm") Url(s.Origin + "/guide.html", null, "monthly", "0.7");
        Url(s.Origin + GuideBase, null, "weekly", "0.8");
        foreach (var g in Guide.Steps.Where(x => GuideHome(x).Code == s.Code))
            Url(GuideUrl(s, g), null, "monthly", "0.7");
        foreach (var a in articles)
            Url(ArticleUrl(s, a), a.UpdatedAt ?? a.PublishedAt ?? a.CreatedAt, "monthly", "0.8", Images(a));
        // Trang chính sách / điều khoản POS bị nginx gắn X-Robots-Tag noindex — đưa vào sitemap là tín hiệu mâu thuẫn.
        if (s.Code == "hrm")
        {
            Url(s.Origin + s.Privacy, null, "yearly", "0.3");
            if (s.Terms != null) Url(s.Origin + s.Terms, null, "yearly", "0.3");
        }
        sb.Append("</urlset>\n");
        return sb.ToString();
    }

    public static string Robots(SiteInfo s) => $"""
User-agent: *
Allow: /
Allow: /bai-viet
Allow: /tinh-nang
Allow: /bang-gia
Allow: /tai-lieu
Allow: /huong-dan
Allow: /lap-dat-may-cham-cong
Allow: /images/
Allow: /icons/

# App SPA — không index (tránh trùng trang chủ SEO)
Disallow: /index.html
Disallow: /home.html
Disallow: /api/
Disallow: /hubs/
Disallow: /iclock/
Disallow: /admin
Disallow: /login-app
Disallow: /register
Disallow: /landing
Disallow: /main.dart.js
Disallow: /app-code/
Disallow: /v/
Disallow: /flutter.js
Disallow: /flutter_bootstrap.js
Disallow: /canvaskit/
Disallow: /o/
Disallow: /tai-lieu/tai/

Sitemap: {s.Origin}/sitemap.xml
""";
}
