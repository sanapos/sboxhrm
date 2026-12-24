using System.Text.RegularExpressions;
using ZKTecoADMS.Application.DTOs.Permissions;
using ZKTecoADMS.Application.Helpers;

namespace ZKTecoADMS.Api.Services;

public sealed record AiAssistantParsedReply(
    string Text,
    List<string> Actions,
    List<string> Creates,
    List<string> Guides,
    List<AiChart>? Charts = null);

/// <summary>Biểu đồ nhỏ trong câu trả lời: bar (cột) / line (đường) / pie (tròn); OpenModule = màn báo cáo đầy đủ.</summary>
public sealed record AiChart(string Type, string Title, List<string> Labels, List<decimal> Values, string? OpenModule);

/// <summary>Gỡ thẻ [[ACTION]] / [[CREATE]] / [[GUIDE]] / [[CHART]] khỏi câu trả lời (Gemini hoặc bot rule).</summary>
public static class AiAssistantReplyParser
{
    public const int MaxChartPoints = 12;

    /// <summary>
    /// [[CHART:loại|Tiêu đề|Nhãn=số;Nhãn=số|MãMàn]] → biểu đồ. Sai cú pháp / dưới 2 điểm → bỏ (không làm hỏng câu trả lời).
    /// </summary>
    public static AiChart? ParseChart(string tag, IReadOnlyDictionary<string, ModulePermissionDto> permMap, bool isSuperUser)
    {
        var parts = tag.Split('|');
        if (parts.Length < 3) return null;
        var type = parts[0].Trim().ToLowerInvariant() switch { "line" => "line", "pie" => "pie", _ => "bar" };
        var labels = new List<string>();
        var values = new List<decimal>();
        foreach (var p in parts[2].Split(';', StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries))
        {
            var eq = p.LastIndexOf('=');
            if (eq <= 0) continue;
            if (ChartNumber(p[(eq + 1)..].Trim()) is not decimal v) continue;
            labels.Add(p[..eq].Trim());
            values.Add(v);
            if (labels.Count >= MaxChartPoints) break;
        }
        if (labels.Count < 2) return null;
        string? open = null;
        if (parts.Length > 3 && parts[3].Trim() is { Length: > 0 } code && AiAssistantMenuMap.Paths.ContainsKey(code)
            && (isSuperUser || (permMap.TryGetValue(code, out var mp) && mp.CanView)))
            open = code;
        return new AiChart(type, parts[1].Trim(), labels, values, open);
    }

    /// <summary>Số thô (1250000, -3.5) hoặc kiểu nói / viết tiền Việt (1.250.000, 1tr25, 500k).</summary>
    static decimal? ChartNumber(string raw) =>
        decimal.TryParse(raw, System.Globalization.NumberStyles.AllowDecimalPoint | System.Globalization.NumberStyles.AllowLeadingSign,
            System.Globalization.CultureInfo.InvariantCulture, out var v)
            ? v
            : AiAssistantActions.ParseMoney(raw);

    public static AiAssistantParsedReply Parse(
        string reply,
        IReadOnlyDictionary<string, ModulePermissionDto> permMap,
        bool isSuperUser,
        IReadOnlyList<string> suggestedGuides,
        string userQuery)
    {
        var actions = new List<string>();
        var creates = new List<string>();
        var guides = new List<string>();
        var cleaned = reply ?? string.Empty;

        var start = 0;
        while (true)
        {
            var i = cleaned.IndexOf("[[ACTION:", start, StringComparison.Ordinal);
            if (i < 0) break;
            var j = cleaned.IndexOf("]]", i, StringComparison.Ordinal);
            if (j < 0) break;
            var tag = cleaned.Substring(i + 9, j - (i + 9)).Trim();
            if (!string.IsNullOrWhiteSpace(tag)) actions.Add(tag);
            cleaned = cleaned.Remove(i, j - i + 2);
            start = i;
        }

        var cStart = 0;
        while (true)
        {
            var ci = cleaned.IndexOf("[[CREATE:", cStart, StringComparison.Ordinal);
            if (ci < 0) break;
            var cj = cleaned.IndexOf("]]", ci, StringComparison.Ordinal);
            if (cj < 0) break;
            var ctag = cleaned.Substring(ci + 9, cj - (ci + 9)).Trim();
            if (!string.IsNullOrWhiteSpace(ctag))
            {
                var validated = AiAssistantCreateValidator.ExtractAndValidate(
                    ctag, permMap, isSuperUser, out _);
                creates.AddRange(validated);
            }
            cleaned = cleaned.Remove(ci, cj - ci + 2);
            cStart = ci;
        }

        // [[OPEN:MãChứcNăng]] — mở màn bất kỳ trong ĐƯỜNG DẪN MENU (khi không có thẻ ACTION riêng).
        var oStart = 0;
        while (true)
        {
            var oi = cleaned.IndexOf("[[OPEN:", oStart, StringComparison.Ordinal);
            if (oi < 0) break;
            var oj = cleaned.IndexOf("]]", oi, StringComparison.Ordinal);
            if (oj < 0) break;
            var code = cleaned.Substring(oi + 7, oj - (oi + 7)).Trim();
            if (AiAssistantMenuMap.Paths.ContainsKey(code)
                && (isSuperUser || (permMap.TryGetValue(code, out var mp) && mp.CanView)))
                actions.Add("open:" + code);
            cleaned = cleaned.Remove(oi, oj - oi + 2);
            oStart = oi;
        }

        var gStart = 0;
        while (true)
        {
            var gi = cleaned.IndexOf("[[GUIDE:", gStart, StringComparison.Ordinal);
            if (gi < 0) break;
            var gj = cleaned.IndexOf("]]", gi, StringComparison.Ordinal);
            if (gj < 0) break;
            var gtag = cleaned.Substring(gi + 8, gj - (gi + 8)).Trim();
            if (AiAssistantHelpCorpus.TryParseGuideTag(gtag, out var mode, out var stepId))
                guides.Add($"{mode}/{stepId}");
            cleaned = cleaned.Remove(gi, gj - gi + 2);
            gStart = gi;
        }

        var charts = new List<AiChart>();
        var chStart = 0;
        while (true)
        {
            var hi = cleaned.IndexOf("[[CHART:", chStart, StringComparison.Ordinal);
            if (hi < 0) break;
            var hj = cleaned.IndexOf("]]", hi, StringComparison.Ordinal);
            if (hj < 0) break;
            if (charts.Count < 2 && ParseChart(cleaned.Substring(hi + 8, hj - (hi + 8)), permMap, isSuperUser) is { } chart)
                charts.Add(chart);
            cleaned = cleaned.Remove(hi, hj - hi + 2);
            chStart = hi;
        }

        if (guides.Count == 0 && suggestedGuides.Count > 0 && LooksLikeHowTo(userQuery))
            guides.Add(suggestedGuides[0]);

        actions = actions
            .Where(a => a.StartsWith("open:", StringComparison.Ordinal) || AiAssistantPermissionRules.CanAction(a, permMap, isSuperUser))
            .Distinct()
            .ToList();
        creates = creates.Distinct().ToList();
        guides = guides.Distinct().Take(2).ToList();

        return new AiAssistantParsedReply(LeftoverTags.Replace(cleaned, "").Trim(), actions, creates, guides, charts);
    }

    /// <summary>
    /// Bảng chi tiết lương (thẻ «table») dựng THẲNG từ diễn giải của bộ tính lương — không qua lời AI, số luôn khớp phiếu lương.
    /// Mỗi nhân viên một bảng (tối đa 2): nhãn khoản → số tiền; khoản khấu trừ là số âm; dòng tổng có tiền tố «= ».
    /// </summary>
    public static List<AiChart> SalaryTables(IEnumerable<AiReportRun> runs)
    {
        var list = new List<AiChart>();
        foreach (var run in runs.Where(r => r.ReportId == "hr_salary_explain"))
        {
            if (run.Data?["employees"] is not System.Text.Json.Nodes.JsonArray emps) continue;
            foreach (var e in emps)
            {
                if (list.Count >= 2 || e?["steps"] is not System.Text.Json.Nodes.JsonArray steps) break;
                var labels = new List<string>();
                var values = new List<decimal>();
                foreach (var st in steps)
                {
                    if (st?["amount"] is not System.Text.Json.Nodes.JsonValue av || !av.TryGetValue<decimal>(out var amount)) continue;
                    var group = st["group"]?.ToString();
                    if (amount == 0 && group != "tong") continue;
                    labels.Add((group == "tong" ? "= " : "") + (st["label"]?.ToString() ?? ""));
                    values.Add(group == "khau_tru" ? -Math.Abs(amount) : amount);
                }
                if (labels.Count == 0) continue;
                var title = $"Lương {e["employee"]} · {e["period"]}";
                list.Add(new AiChart("table", title, labels, values, "Payroll"));
            }
        }
        return list;
    }

    /// <summary>Thẻ AI viết sai tên hoặc bị cắt giữa chừng — không để hiện và bị đọc thành tiếng trong câu trả lời.</summary>
    static readonly Regex LeftoverTags = new(@"\[\[[A-Za-z_]+(:[^\]]*)?(\]\]|$)", RegexOptions.Compiled);

    /// <summary>Hỏi cách dùng / chỗ bấm (hẹp hơn bộ dò nạp hướng dẫn — không có «tại sao», «chức năng»). So không dấu, nguyên từ.</summary>
    public static bool LooksLikeHowTo(string query)
    {
        var f = " " + string.Join(' ', VnSearch.FoldText(query).Split([' ', ',', '.', '?', '!'], StringSplitOptions.RemoveEmptyEntries)) + " ";
        return HowToKeys.Any(k => f.Contains(" " + k + " "));
    }

    static readonly string[] HowToKeys =
        ["cach", "huong dan", "lam sao", "the nao", "o dau", "menu nao", "mo dau", "howto", "help"];
}
