using System.Globalization;
using System.Text.Json;
using System.Text.RegularExpressions;

namespace ZKTecoADMS.Application.Helpers;

/// <summary>Giờ mở cửa một ngày trong tuần. Day: 1 = Thứ Hai … 7 = Chủ nhật (ISO). Open/Close null = nghỉ.</summary>
public sealed record DayHours(int Day, TimeSpan? Open, TimeSpan? Close)
{
    public bool Closed => Open == null || Close == null;

    /// <summary>Số giờ mở (qua đêm: đóng ≤ mở → cộng 24 giờ).</summary>
    public double Hours => Closed ? 0 : ((Close!.Value <= Open!.Value ? Close.Value.Add(TimeSpan.FromDays(1)) : Close.Value) - Open.Value).TotalHours;
}

/// <summary>
/// Giờ mở cửa theo thứ của chi nhánh (cột Branches.WeeklyHoursJson). Lưu dạng
/// <c>[{"day":1,"open":"07:00","close":"22:00"},{"day":7,"closed":true}]</c>; ngày không ghi = theo giờ chung OpenTime / CloseTime.
/// </summary>
public static class BranchWeeklyHours
{
    public static readonly string[] DayNames = ["", "Thứ 2", "Thứ 3", "Thứ 4", "Thứ 5", "Thứ 6", "Thứ 7", "Chủ nhật"];
    static readonly string[] ShortNames = ["", "T2", "T3", "T4", "T5", "T6", "T7", "CN"];

    sealed class Row
    {
        public int Day { get; set; }
        public string? Open { get; set; }
        public string? Close { get; set; }
        public bool? Closed { get; set; }
    }

    static readonly JsonSerializerOptions Opts = new() { PropertyNamingPolicy = JsonNamingPolicy.CamelCase, PropertyNameCaseInsensitive = true };

    public static TimeSpan? ParseTime(string? s)
    {
        s = s?.Trim().ToLowerInvariant().Replace('h', ':').Replace('g', ':');
        if (string.IsNullOrEmpty(s)) return null;
        if (s.EndsWith(':')) s += "00";
        if (!s.Contains(':')) s += ":00";
        var p = s.Split(':', StringSplitOptions.TrimEntries);
        if (p.Length < 2 || !int.TryParse(p[0], out var h) || !int.TryParse(p[1].Length == 0 ? "0" : p[1], out var m)) return null;
        if (h == 24 && m == 0) h = 0;
        return h is >= 0 and < 24 && m is >= 0 and < 60 ? new TimeSpan(h, m, 0) : null;
    }

    public static string Hm(TimeSpan t) => t.ToString(@"hh\:mm", CultureInfo.InvariantCulture);

    /// <summary>Đọc JSON đã lưu (sai định dạng → danh sách rỗng, coi như chưa đặt giờ theo thứ).</summary>
    public static List<DayHours> Parse(string? json)
    {
        if (string.IsNullOrWhiteSpace(json)) return [];
        try
        {
            return (JsonSerializer.Deserialize<List<Row>>(json, Opts) ?? [])
                .Where(r => r.Day is >= 1 and <= 7)
                .GroupBy(r => r.Day).Select(g => g.Last())
                .Select(r => r.Closed == true ? new DayHours(r.Day, null, null) : new DayHours(r.Day, ParseTime(r.Open), ParseTime(r.Close)))
                .OrderBy(d => d.Day)
                .ToList();
        }
        catch (JsonException)
        {
            return [];
        }
    }

    /// <summary>Chuẩn hóa để lưu (null = không có ngày nào). Ngày thiếu giờ mở / đóng = nghỉ.</summary>
    public static string? Serialize(IEnumerable<DayHours>? days)
    {
        var list = days?.Where(d => d.Day is >= 1 and <= 7).GroupBy(d => d.Day).Select(g => g.Last()).OrderBy(d => d.Day).ToList();
        if (list is not { Count: > 0 }) return null;
        return JsonSerializer.Serialize(list.Select(d => d.Closed
            ? new Row { Day = d.Day, Closed = true }
            : new Row { Day = d.Day, Open = Hm(d.Open!.Value), Close = Hm(d.Close!.Value) }), new JsonSerializerOptions
        {
            PropertyNamingPolicy = JsonNamingPolicy.CamelCase,
            DefaultIgnoreCondition = System.Text.Json.Serialization.JsonIgnoreCondition.WhenWritingNull,
        });
    }

    /// <summary>
    /// Chuẩn hóa JSON app gửi lên: rỗng → null (xóa giờ theo thứ), sai định dạng → lỗi để báo người dùng.
    /// </summary>
    public static (string? Json, string? Error) Normalize(string? json)
    {
        if (string.IsNullOrWhiteSpace(json)) return (null, null);
        try
        {
            var rows = JsonSerializer.Deserialize<List<Row>>(json, Opts) ?? [];
            foreach (var r in rows)
            {
                if (r.Day is < 1 or > 7) return (null, "Giờ mở cửa theo thứ: ngày không hợp lệ.");
                if (r.Closed == true) continue;
                if (ParseTime(r.Open) == null || ParseTime(r.Close) == null)
                    return (null, $"Giờ mở cửa {DayNames[r.Day]} chưa đủ giờ mở / giờ đóng (HH:mm).");
            }
            return (Serialize(Parse(json)), null);
        }
        catch (JsonException)
        {
            return (null, "Giờ mở cửa theo thứ sai định dạng.");
        }
    }

    /// <summary>Giờ đủ 7 ngày: ngày có trong JSON theo JSON, ngày khác theo giờ chung (không có giờ chung = nghỉ).</summary>
    public static List<DayHours> Week(string? json, TimeSpan? open, TimeSpan? close)
    {
        var map = Parse(json).ToDictionary(d => d.Day);
        return Enumerable.Range(1, 7).Select(d => map.TryGetValue(d, out var h) ? h : new DayHours(d, open, close)).ToList();
    }

    /// <summary>
    /// Đọc lời / chuỗi AI trích: «2-6 07:00-22:00; 7,8 07:00-23:00; 8 nghỉ» (2 = Thứ Hai … 8 = Chủ nhật, «cn» cũng được),
    /// hoặc một khung «07:00-22:00» cho mọi ngày. Ngày không nhắc = nghỉ nếu có ít nhất một nhóm ngày, còn không thì như khung chung.
    /// </summary>
    public static (List<DayHours> Days, string? Error) ParseSpoken(string? text)
    {
        var src = (text ?? "").Trim().ToLowerInvariant();
        if (src.Length == 0) return ([], "Thiếu giờ mở cửa.");
        var result = new Dictionary<int, DayHours>();
        foreach (var partRaw in src.Split([';', '\n', '|'], StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries))
        {
            var part = partRaw.Replace("–", "-").Replace("—", "-").Replace(" đến ", "-").Replace(" tới ", "-");
            var m = Regex.Match(part, @"^(?<days>[0-9cn,\-\s]*?)\s*(?:[:=]\s*)?(?<hours>(?:\d{1,2}(?:[:hg]\d{0,2})?\s*-\s*\d{1,2}(?:[:hg]\d{0,2})?)|nghỉ|nghi|đóng|dong|closed)\s*$");
            if (!m.Success) return ([], $"Không hiểu «{partRaw}» — dạng «2-6 07:00-22:00; 8 nghỉ».");
            var days = ParseDays(m.Groups["days"].Value);
            if (days == null) return ([], $"Không hiểu thứ trong «{partRaw}» (2 = Thứ Hai … 8 = Chủ nhật).");
            if (days.Count == 0) days = Enumerable.Range(1, 7).ToList();
            var h = m.Groups["hours"].Value;
            DayHours mk(int d)
            {
                if (h is "nghỉ" or "nghi" or "đóng" or "dong" or "closed") return new DayHours(d, null, null);
                var hp = h.Split('-', StringSplitOptions.TrimEntries);
                return new DayHours(d, ParseTime(hp[0]), ParseTime(hp[1]));
            }
            foreach (var d in days)
            {
                var dh = mk(d);
                if (!dh.Closed && dh.Open == dh.Close) return ([], $"Giờ mở và giờ đóng {DayNames[d]} trùng nhau.");
                if (dh.Open == null && dh.Close != null || dh.Open != null && dh.Close == null) return ([], $"Giờ «{h}» không hợp lệ.");
                result[d] = dh;
            }
        }
        var all = Enumerable.Range(1, 7).Select(d => result.TryGetValue(d, out var x) ? x : new DayHours(d, null, null)).ToList();
        return all.All(d => d.Closed) ? ([], "Không có ngày nào mở cửa.") : (all, null);
    }

    static List<int>? ParseDays(string s)
    {
        s = s.Trim().Replace("cn", "8").Replace(" ", ",");
        var list = new List<int>();
        foreach (var tok in s.Split(',', StringSplitOptions.RemoveEmptyEntries))
        {
            var r = tok.Split('-', StringSplitOptions.TrimEntries);
            if (r.Length == 1)
            {
                if (!int.TryParse(r[0], out var n) || n is < 2 or > 8) return null;
                list.Add(n - 1);
            }
            else if (r.Length == 2 && int.TryParse(r[0], out var a) && int.TryParse(r[1], out var b) && a is >= 2 and <= 8 && b is >= 2 and <= 8 && a <= b)
                list.AddRange(Enumerable.Range(a - 1, b - a + 1));
            else return null;
        }
        return list.Distinct().ToList();
    }

    /// <summary>«T2–T6», «T7, CN», «Cả tuần» từ danh sách ngày ISO.</summary>
    public static string DaysLabel(IEnumerable<int> days)
    {
        var d = days.Distinct().OrderBy(x => x).ToList();
        if (d.Count == 7) return "Cả tuần";
        if (d.Count == 0) return "—";
        var parts = new List<string>();
        for (var i = 0; i < d.Count;)
        {
            var j = i;
            while (j + 1 < d.Count && d[j + 1] == d[j] + 1) j++;
            parts.Add(j - i >= 2 ? $"{ShortNames[d[i]]}–{ShortNames[d[j]]}" : string.Join(", ", d.Skip(i).Take(j - i + 1).Select(x => ShortNames[x])));
            i = j + 1;
        }
        return string.Join(", ", parts);
    }

    /// <summary>Mô tả ngắn cả tuần: «T2–T6 07:00–22:00; T7, CN 07:00–23:00».</summary>
    public static string Describe(IEnumerable<DayHours> week) => string.Join("; ", week
        .GroupBy(d => d.Closed ? "nghỉ" : $"{Hm(d.Open!.Value)}–{Hm(d.Close!.Value)}")
        .OrderBy(g => g.Min(x => x.Day))
        .Select(g => $"{DaysLabel(g.Select(x => x.Day))} {g.Key}"));
}
