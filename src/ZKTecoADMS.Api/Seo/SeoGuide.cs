using System.Reflection;
using System.Text;
using System.Text.Json;
using System.Text.RegularExpressions;

namespace ZKTecoADMS.Api.Seo;

/// <summary>
/// Hướng dẫn sử dụng trên web: /huong-dan (mục lục) và /huong-dan/{slug} (mỗi bước một trang, kèm ảnh màn thật
/// và video YouTube). Nội dung lấy từ HelpCorpus/landing-guide.json — cùng nguồn với màn Hướng dẫn trong app,
/// guide.html và trợ lý AI; slug + video ở HelpCorpus/guide-web.json (scripts/guide_web_sync.py).
/// </summary>
public static partial class SeoPages
{
    public const string GuideBase = "/huong-dan";

    public sealed record GuideShot(string Name, int AfterBullet, string Caption);
    public sealed record GuideVideo(string Youtube, string Title, string? Uploaded, int? Seconds);
    public sealed record GuideStep(
        string StepId, string Area, string Group, string Title, string Desc, string[] Bullets, string Tip,
        GuideShot[] Shots, string Slug, GuideVideo[] Videos);
    public sealed record GuideGroup(string Id, string Title, string Subtitle, List<GuideStep> Steps);
    public sealed record GuideArea(string Id, string Title, List<GuideGroup> Groups);
    public sealed record GuideBook(List<GuideArea> Areas, List<GuideStep> Steps)
    {
        public GuideStep? BySlug(string slug) => Steps.FirstOrDefault(s => s.Slug == slug);
        public GuideStep? ByStepId(string id) => Steps.FirstOrDefault(s => s.StepId == id);
        public GuideArea Area(GuideStep s) => Areas.First(a => a.Id == s.Area);
        public GuideGroup Group(GuideStep s) => Area(s).Groups.First(g => g.Id == s.Group);
    }

    static readonly Lazy<GuideBook> GuideLazy = new(() => LoadGuide(
        ReadResource("Sbox.HelpCorpus.landing-guide.json"), ReadResource("Sbox.HelpCorpus.guide-web.json")));

    public static GuideBook Guide => GuideLazy.Value;

    static string ReadResource(string name)
    {
        using var st = Assembly.GetExecutingAssembly().GetManifestResourceStream(name)
            ?? throw new InvalidOperationException("Thiếu tài nguyên " + name);
        using var r = new StreamReader(st, Encoding.UTF8);
        return r.ReadToEnd();
    }

    static readonly Regex StepPrefix = new(@"^Bước \d+\s*[—-]\s*", RegexOptions.Compiled);

    public static GuideBook LoadGuide(string corpusJson, string webJson)
    {
        using var corpus = JsonDocument.Parse(corpusJson);
        using var web = JsonDocument.Parse(webJson);
        var webSteps = web.RootElement.GetProperty("steps");
        static string Str(JsonElement e, string p) => e.TryGetProperty(p, out var v) && v.ValueKind == JsonValueKind.String ? v.GetString() ?? "" : "";

        var steps = new List<GuideStep>();
        foreach (var s in corpus.RootElement.GetProperty("steps").EnumerateArray())
        {
            var id = Str(s, "stepId");
            var slug = id.Replace('_', '-');
            var videos = new List<GuideVideo>();
            if (webSteps.TryGetProperty(id, out var w))
            {
                if (Str(w, "slug") is { Length: > 0 } sl) slug = sl;
                if (w.TryGetProperty("videos", out var vs))
                    foreach (var v in vs.EnumerateArray())
                        if (Str(v, "youtube") is { Length: > 0 } yt)
                            videos.Add(new GuideVideo(yt, Str(v, "title"), Str(v, "uploaded") is { Length: > 0 } up ? up : null,
                                v.TryGetProperty("seconds", out var sec) && sec.ValueKind == JsonValueKind.Number ? sec.GetInt32() : null));
            }
            var shots = s.TryGetProperty("shots", out var sh) && sh.ValueKind == JsonValueKind.Array
                ? sh.EnumerateArray().Select(x => new GuideShot(Str(x, "name"), x.GetProperty("afterBullet").GetInt32(), Str(x, "caption"))).ToArray()
                : [];
            var bullets = s.TryGetProperty("bullets", out var b) && b.ValueKind == JsonValueKind.Array
                ? b.EnumerateArray().Select(x => StepPrefix.Replace(x.GetString() ?? "", "")).ToArray()
                : [];
            steps.Add(new GuideStep(id, Str(s, "area"), Str(s, "group"), Str(s, "title"), Str(s, "desc"), bullets, Str(s, "tip"),
                shots, slug, videos.ToArray()));
        }

        var areas = new List<GuideArea>();
        foreach (var a in corpus.RootElement.GetProperty("areas").EnumerateArray())
        {
            var area = new GuideArea(Str(a, "id"), Str(a, "title"), []);
            foreach (var g in a.GetProperty("groups").EnumerateArray())
            {
                var grp = new GuideGroup(Str(g, "id"), Str(g, "title"), Str(g, "subtitle"),
                    steps.Where(x => x.Area == area.Id && x.Group == Str(g, "id")).ToList());
                if (grp.Steps.Count > 0) area.Groups.Add(grp);
            }
            if (area.Groups.Count > 0) areas.Add(area);
        }
        // Thứ tự đọc = thứ tự mục lục (khu → nhóm → bước) để «bài trước / bài sau» đi đúng mạch.
        var ordered = areas.SelectMany(a => a.Groups).SelectMany(g => g.Steps).ToList();
        return new GuideBook(areas, ordered);
    }

    /// <summary>Khu HRM thuộc sboxhrm.com; POS và Ngành hàng thuộc sboxpos.com (canonical + sitemap theo tên miền).</summary>
    static SiteInfo GuideHome(GuideStep s) => s.Area == "hrm" ? Hrm : Pos;

    public static string GuideUrl(SiteInfo site, GuideStep s) => $"{site.Origin}{GuideBase}/{s.Slug}";

    static string AreaLabel(GuideArea a) => a.Id switch
    {
        "hrm" => "SBOX HRM — Chấm công, ca làm & tính lương",
        "pos" => "SBOX POS — Bán hàng & quản lý cửa hàng",
        "industry" => "SBOX POS theo ngành hàng",
        _ => a.Title,
    };

    static IEnumerable<GuideArea> AreasFor(SiteInfo s) =>
        s.Code == "hrm" ? Guide.Areas.OrderBy(a => a.Id == "hrm" ? 0 : 1) : Guide.Areas.OrderBy(a => a.Id == "hrm" ? 1 : 0);

    static string ShotFigure(GuideStep s, GuideShot shot, bool eager = false)
    {
        var src = $"/images/guide/{shot.Name}";
        return $"<figure class=\"shot\"><a href=\"{src}.webp\" target=\"_blank\" rel=\"noopener\"><picture>"
            + $"<source media=\"(max-width: 600px)\" srcset=\"{src}-mobile.webp\" width=\"390\" height=\"844\">"
            + $"<img src=\"{src}.webp\" width=\"1280\" height=\"800\"{(eager ? "" : " loading=\"lazy\"")} decoding=\"async\" alt=\"{E(s.Title + ": " + shot.Caption)}\">"
            + $"</picture></a><figcaption>{E(shot.Caption)}</figcaption></figure>";
    }

    static string VideoEmbed(GuideStep s, GuideVideo v) =>
        $"<div class=\"gvid\"><iframe src=\"https://www.youtube-nocookie.com/embed/{E(v.Youtube)}?rel=0&amp;modestbranding=1\" "
        + $"title=\"{E(string.IsNullOrWhiteSpace(v.Title) ? "Video hướng dẫn: " + s.Title : v.Title)}\" loading=\"lazy\" "
        + "allow=\"accelerometer; autoplay; clipboard-write; encrypted-media; gyroscope; picture-in-picture; web-share\" "
        + "referrerpolicy=\"strict-origin-when-cross-origin\" allowfullscreen></iframe></div>";

    static string GuideDescription(GuideStep s)
    {
        var d = !string.IsNullOrWhiteSpace(s.Desc) ? s.Desc : string.Join(" ", s.Bullets.Take(2));
        d = $"Hướng dẫn {s.Title.TrimEnd('.')}: {d}".Trim();
        return d.Length > 160 ? d[..157].TrimEnd() + "…" : d;
    }

    const string GuideCss = """
.gvid{position:relative;aspect-ratio:16/9;border-radius:14px;overflow:hidden;background:#0f172a;margin:6px 0 10px}.gvid iframe{position:absolute;inset:0;width:100%;height:100%;border:0}
.gvlabel{font-size:14px;color:var(--m);margin:0 0 22px}
.steps{padding-left:22px}.steps>li{margin:0 0 14px;padding-left:4px}.steps>li::marker{font-weight:800;color:var(--c)}
figure.shot{margin:14px 0 6px}figure.shot img{border-radius:12px;border:1px solid var(--b);display:block;width:100%}figure.shot figcaption{font-size:14px;color:var(--m);margin-top:6px}
.tipbox{background:#fffbeb;border:1px solid #fde68a;border-radius:12px;padding:12px 16px;margin:22px 0;font-size:16px}
.pn{display:grid;grid-template-columns:1fr 1fr;gap:14px;margin:30px 0}.pn a{border:1px solid var(--b);border-radius:12px;padding:12px 16px;text-decoration:none;color:var(--t);font-weight:700;font-size:15px;line-height:1.4}.pn a span{display:block;font-weight:600;color:var(--m);font-size:13px}.pn a.next{text-align:right;grid-column:2}
.gsteps{list-style:none;padding:0;margin:0;font-size:15px}.gsteps li{margin:0 0 8px;line-height:1.4}.gsteps a{text-decoration:none;color:var(--t)}.gsteps a:hover{color:var(--c)}.gsteps li.on a{color:var(--c);font-weight:700}
.vb{display:inline-block;font-size:12px;font-weight:700;color:#b91c1c;background:#fee2e2;border-radius:6px;padding:1px 6px;margin-left:6px;vertical-align:middle}
.gchips{display:flex;gap:8px;flex-wrap:wrap;margin-top:16px}
.garea{margin:34px 0 8px;font-size:26px;line-height:1.3}.ggroup{margin:26px 0 4px;font-size:20px}.ggroup+p{margin:0 0 10px;color:var(--m);font-size:15px}
.gcards{display:grid;grid-template-columns:repeat(auto-fill,minmax(260px,1fr));gap:16px;margin:12px 0 10px}
.gcard{border:1px solid var(--b);border-radius:14px;overflow:hidden;text-decoration:none;color:var(--t);display:flex;flex-direction:column;background:#fff;transition:box-shadow .15s}.gcard:hover{box-shadow:0 8px 24px rgba(15,23,42,.08)}
.gcard .th{aspect-ratio:16/10;background:var(--bg);position:relative;overflow:hidden}.gcard .th img{width:100%;height:100%;object-fit:cover;object-position:top left;display:block}
.gcard .th .pl{position:absolute;right:10px;bottom:10px;background:rgba(220,38,38,.92);color:#fff;font-size:13px;font-weight:700;border-radius:20px;padding:3px 10px}
.gcard .th.noimg{display:flex;align-items:center;justify-content:center;font-size:40px}
.gcard .in{padding:12px 14px 14px}.gcard h4{margin:0 0 4px;font-size:16px;line-height:1.35}.gcard p{margin:0;color:var(--m);font-size:14px;line-height:1.5}
@media(max-width:900px){.pn{grid-template-columns:1fr}.pn a.next{grid-column:1}.gcards{grid-template-columns:1fr 1fr;gap:12px}.gcard p{display:none}}
@media(max-width:520px){.gcards{grid-template-columns:1fr}}
""";

    static string GuideHead(SiteInfo s, string title, string desc, string canonical, string image, IEnumerable<object> ld) =>
        Head(s, title, desc, canonical, image, "article", null, ld).Replace("</style>", GuideCss + "</style>");

    public static string GuideIndexPage(SiteInfo s)
    {
        var url = s.Origin + GuideBase;
        var title = $"Hướng dẫn sử dụng {s.Brand} — từng bước, có ảnh và video | {s.Brand}";
        var total = Guide.Steps.Count;
        var withVideo = Guide.Steps.Count(x => x.Videos.Length > 0);
        var desc = $"{total} bài hướng dẫn sử dụng SBOX HRM, SBOX POS theo từng bước với ảnh màn hình thật"
            + (withVideo > 0 ? $" và {withVideo} video" : "") + ": chấm công, ca làm, tính lương, bán hàng, kho, hóa đơn điện tử.";
        var areas = AreasFor(s).ToList();
        var list = new Dictionary<string, object>
        {
            ["@context"] = "https://schema.org",
            ["@type"] = "ItemList",
            ["name"] = "Hướng dẫn sử dụng SBOX",
            ["itemListElement"] = areas.SelectMany(a => a.Groups).SelectMany(g => g.Steps).Select((x, i) => new Dictionary<string, object>
            {
                ["@type"] = "ListItem", ["position"] = i + 1, ["name"] = x.Title, ["url"] = GuideUrl(GuideHome(x), x),
            }).ToArray(),
        };
        var crumbs = Crumbs(s, ("Trang chủ", s.Origin + "/"), ("Hướng dẫn sử dụng", url));
        var sb = new StringBuilder(GuideHead(s, title, desc, url, s.Origin + s.DefaultImage, [list, crumbs]));
        sb.Append("<section class=\"hero\"><div class=\"wrap\">\n");
        sb.Append("<div class=\"crumb\" style=\"margin-top:0\"><a href=\"/\">Trang chủ</a> › Hướng dẫn sử dụng</div>\n");
        sb.Append("<h1>Hướng dẫn sử dụng SBOX</h1>\n");
        sb.Append($"<p>{total} bài hướng dẫn từng bước, ảnh chụp từ màn hình thật của phần mềm"
            + (withVideo > 0 ? $", {withVideo} bài có video thao tác" : "") + ". Bấm vào bài cần xem — mỗi bài có đường dẫn riêng để gửi cho nhân viên.</p>\n");
        sb.Append("<div class=\"gchips\">");
        foreach (var a in areas) sb.Append($"<a class=\"tag\" href=\"#{a.Id}\">{E(AreaLabel(a))}</a>");
        sb.Append("<a class=\"tag\" href=\"/guide.html\">Xem tất cả trên một trang</a></div>\n");
        sb.Append("</div></section>\n<main class=\"wrap\">\n");
        foreach (var a in areas)
        {
            sb.Append($"<h2 class=\"garea\" id=\"{a.Id}\">{E(AreaLabel(a))}</h2>\n");
            foreach (var g in a.Groups)
            {
                sb.Append($"<h3 class=\"ggroup\" id=\"{E(g.Id)}\">{E(g.Title)}</h3>\n");
                if (!string.IsNullOrWhiteSpace(g.Subtitle)) sb.Append($"<p>{E(g.Subtitle)}</p>\n");
                sb.Append("<div class=\"gcards\">\n");
                foreach (var x in g.Steps)
                {
                    var href = $"{GuideBase}/{x.Slug}";
                    var shot = x.Shots.FirstOrDefault();
                    var play = x.Videos.Length > 0 ? "<span class=\"pl\">▶ Video</span>" : "";
                    var th = shot == null
                        ? $"<div class=\"th noimg\">📘{play}</div>"
                        : $"<div class=\"th\"><img src=\"/images/guide/{shot.Name}.webp\" width=\"1280\" height=\"800\" loading=\"lazy\" decoding=\"async\" alt=\"{E(x.Title)}\">{play}</div>";
                    var d = string.IsNullOrWhiteSpace(x.Desc) ? x.Bullets.FirstOrDefault() ?? "" : x.Desc;
                    if (d.Length > 120) d = d[..117].TrimEnd() + "…";
                    sb.Append($"<a class=\"gcard\" href=\"{href}\">{th}<div class=\"in\"><h4>{E(x.Title)}</h4><p>{E(d)}</p></div></a>\n");
                }
                sb.Append("</div>\n");
            }
        }
        sb.Append(Cta(s));
        sb.Append("</main>\n");
        sb.Append(Footer(s));
        return sb.ToString();
    }

    public static string GuideStepPage(SiteInfo s, GuideStep x)
    {
        var home = GuideHome(x);
        var url = GuideUrl(home, x);
        var area = Guide.Area(x);
        var group = Guide.Group(x);
        var title = $"Hướng dẫn {x.Title} | {(x.Area == "hrm" ? "SBOX HRM" : "SBOX POS")}";
        var desc = GuideDescription(x);
        var image = x.Shots.Length > 0 ? $"{s.Origin}/images/guide/{x.Shots[0].Name}.webp" : s.Origin + s.DefaultImage;
        var shotsByBullet = x.Shots.GroupBy(h => h.AfterBullet).ToDictionary(g => g.Key, g => g.ToList());

        var howTo = new Dictionary<string, object>
        {
            ["@context"] = "https://schema.org",
            ["@type"] = "HowTo",
            ["name"] = x.Title,
            ["description"] = desc,
            ["inLanguage"] = "vi-VN",
            ["image"] = image,
            ["step"] = x.Bullets.Select((b, i) =>
            {
                var st = new Dictionary<string, object> { ["@type"] = "HowToStep", ["position"] = i + 1, ["text"] = b, ["url"] = $"{url}#b{i + 1}" };
                if (shotsByBullet.TryGetValue(i + 1, out var hs)) st["image"] = $"{home.Origin}/images/guide/{hs[0].Name}.webp";
                return st;
            }).ToArray(),
        };
        var ld = new List<object> { howTo, Crumbs(s, ("Trang chủ", s.Origin + "/"), ("Hướng dẫn sử dụng", s.Origin + GuideBase), (x.Title, url)) };
        foreach (var v in x.Videos)
        {
            var vo = new Dictionary<string, object>
            {
                ["@context"] = "https://schema.org",
                ["@type"] = "VideoObject",
                ["name"] = string.IsNullOrWhiteSpace(v.Title) ? "Video hướng dẫn: " + x.Title : v.Title,
                ["description"] = desc,
                ["thumbnailUrl"] = $"https://i.ytimg.com/vi/{v.Youtube}/hqdefault.jpg",
                ["embedUrl"] = $"https://www.youtube.com/embed/{v.Youtube}",
                ["url"] = $"https://www.youtube.com/watch?v={v.Youtube}",
                ["inLanguage"] = "vi-VN",
            };
            if (v.Uploaded != null) vo["uploadDate"] = v.Uploaded;
            if (v.Seconds is int sec) vo["duration"] = $"PT{sec / 60}M{sec % 60}S";
            ld.Add(vo);
        }

        var sb = new StringBuilder(GuideHead(s, title, desc, url, image, ld));
        sb.Append("<main class=\"wrap\">\n");
        sb.Append($"<div class=\"crumb\"><a href=\"/\">Trang chủ</a> › <a href=\"{GuideBase}\">Hướng dẫn</a> › <a href=\"{GuideBase}#{area.Id}\">{E(area.Id == "industry" ? "Ngành hàng" : area.Title)}</a> › <a href=\"{GuideBase}#{E(group.Id)}\">{E(group.Title)}</a></div>\n");
        sb.Append("<div class=\"layout\">\n<article>\n");
        sb.Append($"<h1>{E(x.Title)}</h1>\n");
        if (!string.IsNullOrWhiteSpace(x.Desc)) sb.Append($"<p class=\"lead\">{E(x.Desc)}</p>\n");
        foreach (var v in x.Videos)
        {
            sb.Append(VideoEmbed(x, v)).Append('\n');
            sb.Append($"<p class=\"gvlabel\">▶ {E(string.IsNullOrWhiteSpace(v.Title) ? "Video hướng dẫn" : v.Title)} — <a href=\"https://www.youtube.com/watch?v={E(v.Youtube)}\" target=\"_blank\" rel=\"noopener\">xem trên YouTube</a></p>\n");
        }
        sb.Append("<div class=\"content\">\n");
        // Ảnh gắn sau bước 0 (trước khi bắt đầu) đặt ngay đầu bài.
        if (shotsByBullet.TryGetValue(0, out var top)) foreach (var h in top) sb.Append(ShotFigure(x, h, x.Videos.Length == 0)).Append('\n');
        if (x.Bullets.Length > 0)
        {
            sb.Append("<ol class=\"steps\">\n");
            for (var i = 0; i < x.Bullets.Length; i++)
            {
                sb.Append($"<li id=\"b{i + 1}\">{E(x.Bullets[i])}");
                if (shotsByBullet.TryGetValue(i + 1, out var hs))
                    foreach (var h in hs) sb.Append(ShotFigure(x, h, x.Videos.Length == 0 && i == 0));
                sb.Append("</li>\n");
            }
            sb.Append("</ol>\n");
        }
        if (!string.IsNullOrWhiteSpace(x.Tip)) sb.Append($"<p class=\"tipbox\">💡 {E(x.Tip)}</p>\n");
        sb.Append("</div>\n");

        var idx = Guide.Steps.IndexOf(x);
        var prev = idx > 0 && Guide.Steps[idx - 1].Area == x.Area ? Guide.Steps[idx - 1] : null;
        var next = idx < Guide.Steps.Count - 1 && Guide.Steps[idx + 1].Area == x.Area ? Guide.Steps[idx + 1] : null;
        if (prev != null || next != null)
        {
            sb.Append("<nav class=\"pn\" aria-label=\"Bài trước, bài sau\">");
            if (prev != null) sb.Append($"<a class=\"prev\" href=\"{GuideBase}/{prev.Slug}\"><span>← Bài trước</span>{E(prev.Title)}</a>");
            if (next != null) sb.Append($"<a class=\"next\" href=\"{GuideBase}/{next.Slug}\"><span>Bài tiếp theo →</span>{E(next.Title)}</a>");
            sb.Append("</nav>\n");
        }
        sb.Append(Cta(s));
        sb.Append("</article>\n<aside>\n");
        sb.Append($"<div class=\"box\"><h2>{E(group.Title)}</h2><ul class=\"gsteps\">");
        foreach (var g in group.Steps)
            sb.Append($"<li{(g == x ? " class=\"on\"" : "")}><a href=\"{GuideBase}/{g.Slug}\">{E(g.Title)}</a>{(g.Videos.Length > 0 ? "<span class=\"vb\">▶</span>" : "")}</li>");
        sb.Append("</ul></div>\n");
        sb.Append($"<div class=\"box\"><h2>Mục lục hướng dẫn</h2><ul class=\"gsteps\">");
        foreach (var g in area.Groups)
            sb.Append($"<li><a href=\"{GuideBase}#{E(g.Id)}\">{E(g.Title)}</a> <span style=\"color:var(--m);font-size:13px\">({g.Steps.Count})</span></li>");
        sb.Append($"<li><a href=\"{GuideBase}\"><strong>Tất cả hướng dẫn →</strong></a></li></ul></div>\n");
        sb.Append($"<div class=\"box\"><h2>{E(s.Brand)}</h2><p style=\"margin:0 0 12px;font-size:15px;color:var(--m)\">{E(s.CtaText)}</p><a class=\"btn\" href=\"/register\">Dùng thử miễn phí</a></div>\n");
        sb.Append("</aside>\n</div>\n</main>\n");
        sb.Append(Footer(s));
        return sb.ToString();
    }
}
