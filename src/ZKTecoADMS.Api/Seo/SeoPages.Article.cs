using System.Text;
using System.Text.RegularExpressions;
using ZKTecoADMS.Domain.Entities;

namespace ZKTecoADMS.Api.Seo;

/// <summary>Các mảnh dựng bài viết và trang tính năng: mở bài có hình, mục lục, hình minh họa, bài liên quan theo nội dung.</summary>
public static partial class SeoPages
{
    static string OpenHero(SiteInfo s, SeoArticle a, SeoMedia.Pick pick, string crumb, string meta, string actions, string? note = null)
    {
        var h = pick.Hero;
        var clip = h.Clip == null ? "" : $" data-clip=\"{E(h.Clip)}\"{(h.At > 0 ? $" data-at=\"{h.At.ToString(System.Globalization.CultureInfo.InvariantCulture)}\"" : "")}";
        // Ảnh trang chủ mới nằm ở gói web; gói web nào thiếu thì lùi về ảnh bìa của bài.
        var back = E(string.IsNullOrWhiteSpace(a.CoverImageUrl) ? s.DefaultImage : a.CoverImageUrl!);
        var sb = new StringBuilder("<section class=\"ahero\"><div class=\"wrap g\"><div>");
        sb.Append($"<div class=\"crumb\">{crumb}</div><h1>{E(a.Title)}</h1>");
        if (!string.IsNullOrWhiteSpace(a.Summary)) sb.Append($"<p class=\"lead\">{E(a.Summary)}</p>");
        if (meta.Length > 0) sb.Append($"<div class=\"meta\">{meta}</div>");
        sb.Append($"<div class=\"lp-actions\">{actions}</div>");
        if (note != null) sb.Append($"<p class=\"lp-note\">{E(note)}</p>");
        sb.Append($"</div><figure class=\"art\"{clip}><img src=\"{h.Src}\" alt=\"{E(h.Alt)}\" width=\"{h.W}\" height=\"{h.H}\" fetchpriority=\"high\" onerror=\"this.onerror=null;this.src='{back}'\"></figure></div></section>\n");
        return sb.ToString();
    }

    /// <summary>Cột bên: mục lục bám theo khi cuộn (điện thoại: gập lại ở đầu bài) và ô để lại số.</summary>
    static string SideHtml(SiteInfo s, string title, IReadOnlyList<SeoMarkdown.Heading> headings, string plan, string place)
    {
        var toc = headings.Where(h => h.Level == 2).ToList();
        var sb = new StringBuilder("<aside><div class=\"side\">\n");
        if (toc.Count >= 2)
        {
            sb.Append($"<details class=\"box muc\" open><summary>{E(title)}</summary><ol>");
            foreach (var h in toc) sb.Append($"<li><a href=\"#{h.Id}\">{E(h.Text)}</a></li>");
            sb.Append("</ol></details><script>if(innerWidth<901)document.querySelector('.muc').open=false</script>\n");
        }
        sb.Append("<div class=\"box hoi\"><h2>Hỏi người thật cho nhanh</h2><p>Để lại số, SBOX gọi lại trong giờ làm việc.</p>");
        sb.Append(QuickForm(s, "/api/public/leads", "Gọi lại cho tôi", place, plan, inline: false)).Append("</div>\n</div></aside>\n");
        return sb.ToString();
    }

    /// <summary>Hình trong bài: màn phần mềm hoặc máy thật, kèm liên kết sang bước hướng dẫn. Bài đã tự có hình thì thôi.</summary>
    static string FigureHtml(SeoMedia.Pick pick, string body)
    {
        if (pick.Figure is not { } f || body.Contains("<figure")) return "";
        var step = pick.StepId == null ? null : Guide.ByStepId(pick.StepId);
        var link = step == null ? "" : $" <a href=\"{GuideBase}/{step.Slug}\">Xem hướng dẫn: {E(step.Title)}</a>";
        return $"<figure class=\"fig {f.Kind}\"><img src=\"{f.Src}\" alt=\"{E(f.Alt)}\" width=\"{f.W}\" height=\"{f.H}\" loading=\"lazy\" decoding=\"async\"><figcaption>{E(f.Alt)}.{link}</figcaption></figure>\n";
    }

    [GeneratedRegex("(?=<h2 id=\")")] private static partial Regex SectionRx();
    [GeneratedRegex("<h3 id=\"([^\"]+)\">(.*?)</h3>\n?", RegexOptions.Singleline)] private static partial Regex QuestionRx();

    /// <summary>
    /// Ghép thân bài: hình sau mục đầu, ô để lại số khoảng 60% bài (không sát hình, không nằm trong phần hỏi đáp),
    /// «Câu hỏi thường gặp» thành các ô bấm mở. Nội dung vẫn nằm đủ trong HTML cho công cụ tìm kiếm.
    /// </summary>
    static string Compose(string body, IReadOnlyList<SeoMarkdown.Heading> headings, string figure, string ask)
    {
        var parts = SectionRx().Split(body).Where(p => p.Length > 0).ToList();
        var intro = parts.Count > 0 && !parts[0].StartsWith("<h2 id=\"") ? 1 : 0;
        var h2 = headings.Where(h => h.Level == 2).ToList();
        bool IsFaq(int section) => section < h2.Count && FaqHeadingRx().IsMatch("## " + h2[section].Text);
        var sections = parts.Count - intro;
        var main = Enumerable.Range(0, sections).Count(i => !IsFaq(i));
        var figureAt = Math.Min(1, main);
        var askAt = Math.Min(main, Math.Max(figureAt + 1, (int)Math.Round(main * 0.6)));
        var sb = new StringBuilder();
        for (var i = 0; i < intro; i++) sb.Append(parts[i]);
        if (figureAt == 0) sb.Append(figure);
        if (askAt == 0) sb.Append(ask);
        var seen = 0;
        for (var i = 0; i < sections; i++)
        {
            var html = parts[intro + i];
            if (IsFaq(i)) { sb.Append(FaqHtml(html)); continue; }
            sb.Append(html);
            seen++;
            if (seen == figureAt) sb.Append(figure);
            if (seen == askAt) sb.Append(ask);
        }
        return sb.ToString();
    }

    static string FaqHtml(string section)
    {
        var qs = QuestionRx().Matches(section);
        if (qs.Count == 0) return section;
        var sb = new StringBuilder(section[..qs[0].Index]);
        for (var i = 0; i < qs.Count; i++)
        {
            var from = qs[i].Index + qs[i].Length;
            var answer = section[from..(i + 1 < qs.Count ? qs[i + 1].Index : section.Length)].TrimEnd('\n');
            // Lời mời cuối bài nằm sau câu trả lời cuối cùng: để ngoài ô hỏi đáp.
            var tail = "";
            if (i == qs.Count - 1 && answer.LastIndexOf("\n<p>", StringComparison.Ordinal) is > 0 and var cut
                && answer[cut..].Contains("href=\"/register\""))
                (answer, tail) = (answer[..cut], answer[cut..].TrimStart('\n') + "\n");
            sb.Append($"<details class=\"qa\" id=\"{qs[i].Groups[1].Value}\"{(i == 0 ? " open" : "")}><summary><h3>{qs[i].Groups[2].Value}</h3></summary><div>{answer}</div></details>\n{tail}");
        }
        return sb.ToString();
    }

    static string FeatureLinks(IEnumerable<SeoArticle> features) =>
        "<div class=\"tn\">" + string.Concat(features.Select(f => $"<a href=\"/tinh-nang/{E(f.Slug)}\">{E(f.Title)}{ArrowIcon}</a>")) + "</div>\n";

    static HashSet<string> Pairs(SeoArticle a)
    {
        var set = new HashSet<string>();
        foreach (var phrase in $"{a.Title},{a.Keywords}".Split([',', ':', '?', '–', '(', ')'], StringSplitOptions.RemoveEmptyEntries))
        {
            var w = SeoMarkdown.Slugify(phrase).Split('-', StringSplitOptions.RemoveEmptyEntries);
            for (var i = 0; i + 1 < w.Length; i++) set.Add(w[i] + "-" + w[i + 1]);
        }
        return set;
    }

    /// <summary>
    /// Xếp bài theo độ gần nội dung (cụm hai tiếng chung trong tiêu đề và từ khóa, cụm càng hiếm càng nặng, cùng chuyên mục
    /// được cộng thêm), thay cho «mới nhất» vốn dồn mọi liên kết về vài bài. <paramref name="keep"/>: bỏ bài kém bài gần nhất
    /// quá tỷ lệ này (luôn còn ít nhất một).
    /// </summary>
    public static List<SeoArticle> Closest(SeoArticle a, IReadOnlyList<SeoArticle> all, int take, double keep = 0)
    {
        var mine = Pairs(a);
        var pairs = all.Where(x => x.Slug != a.Slug).Select(x => (Item: x, Set: Pairs(x))).ToList();
        var seen = pairs.SelectMany(x => x.Set).GroupBy(x => x).ToDictionary(g => g.Key, g => g.Count());
        double Score((SeoArticle Item, HashSet<string> Set) x) =>
            x.Set.Where(mine.Contains).Sum(p => Math.Log(1.0 + pairs.Count / (double)seen[p])) / Math.Sqrt(x.Set.Count + 4.0)
            + (x.Item.Category == a.Category ? 0.6 : 0);
        var ranked = pairs.Select(x => (x.Item, Points: Score(x))).OrderByDescending(x => x.Points)
            .ThenBy(x => x.Item.Slug, StringComparer.Ordinal).Take(take).ToList();
        return ranked.Where((x, i) => i == 0 || x.Points >= ranked[0].Points * keep).Select(x => x.Item).ToList();
    }

    /// <summary>Bài gần nhất, luôn kèm bài kế tiếp trong vòng chuyên mục: nhờ vậy bài nào cũng có liên kết trỏ vào.</summary>
    public static List<SeoArticle> Related(SeoArticle a, IReadOnlyList<SeoArticle> all, int take = 6)
    {
        var ring = all.OrderBy(x => x.Category, StringComparer.Ordinal).ThenBy(x => x.Slug, StringComparer.Ordinal).ToList();
        var at = ring.FindIndex(x => x.Slug == a.Slug);
        var next = ring.Count > 1 ? ring[(at + 1) % ring.Count] : null;
        var list = Closest(a, all, take);
        if (next != null && next.Slug != a.Slug && list.All(x => x.Slug != next.Slug))
        {
            if (list.Count >= take) list.RemoveAt(list.Count - 1);
            list.Add(next);
        }
        return list;
    }
}
