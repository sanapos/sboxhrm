namespace ZKTecoADMS.Application.Helpers;

/// <summary>Ca đang có của cửa hàng (so trùng giờ / trùng tên).</summary>
public sealed record ExistingShift(Guid Id, string Name, TimeSpan Start, TimeSpan End, bool IsActive);

/// <summary>
/// Một ca trong kế hoạch. <see cref="ExistingId"/> có = ca cùng giờ đã có, không tạo lại. Days: 1 = Thứ Hai … 7 = Chủ nhật.
/// </summary>
public sealed record PlannedShift(
    string Name, TimeSpan Start, TimeSpan End, int BreakMinutes, TimeSpan? LunchStart, TimeSpan? LunchEnd,
    string ShiftType, IReadOnlyList<int> Days, Guid? ExistingId = null, string? ExistingName = null)
{
    public bool Overnight => End <= Start;
    public double Hours => ((Overnight ? End.Add(TimeSpan.FromDays(1)) : End) - Start).TotalHours;
}

public sealed record ShiftPlan(List<PlannedShift> Shifts, string Explanation, List<string> Warnings);

/// <summary>
/// Chia giờ mở cửa thành ca làm (quy tắc cố định, mã tính — AI chỉ trích giờ từ lời nói):
/// <list type="bullet">
/// <item>Tổng giờ mở H ≤ giờ chuẩn + 1: 1 ca; H ≤ 2 × giờ chuẩn: 2 ca nối nhau; hơn nữa: 3 ca. Người dùng nói số ca thì theo đó.</item>
/// <item>Chia đều, mốc giữa làm tròn 30 phút; ca cuối kết thúc đúng giờ đóng cửa.</item>
/// <item>Ngày giờ khác nhau (cuối tuần đóng muộn): chia từng nhóm ngày rồi gộp ca trùng giờ — ca khác giờ thành ca riêng
///   («Ca tối T7, CN»).</item>
/// <item>Ca kết thúc qua nửa đêm = loại «Qua đêm» (không đặt thì chấm công ghép sai ngày).</item>
/// <item>Ca cùng giờ với ca đang có → dùng lại; trùng tên khác giờ → thêm hậu tố ngày / số.</item>
/// </list>
/// </summary>
public static class ShiftPlanBuilder
{
    public const int MaxShifts = 4;

    /// <param name="week">7 ngày (Day 1..7), ngày nghỉ Open/Close null.</param>
    /// <param name="standardHours">Giờ công chuẩn / ngày (Thiết lập lương).</param>
    /// <param name="shiftCount">Số ca người dùng nói (null = tự chia).</param>
    /// <param name="breakMinutes">Nghỉ giữa ca mỗi ca (null = 0; ca 1 ca dài có giờ nghỉ trưa thì theo nghỉ trưa).</param>
    public static ShiftPlan Build(IReadOnlyList<DayHours> week, double standardHours, int? shiftCount, int? breakMinutes,
        TimeSpan? lunchStart, TimeSpan? lunchEnd, IReadOnlyList<ExistingShift> existing)
    {
        var warnings = new List<string>();
        if (standardHours is < 1 or > 16) standardHours = 8;
        var open = week.Where(d => !d.Closed).ToList();
        if (open.Count == 0) return new([], "Không có ngày mở cửa.", ["Không có ngày nào mở cửa."]);

        // Nhóm ngày cùng giờ; nhóm nhiều ngày nhất quyết định số ca (các nhóm khác theo cùng số ca cho dễ xếp lịch).
        var groups = open.GroupBy(d => (d.Open!.Value, d.Close!.Value))
            .Select(g => (Open: g.Key.Item1, Close: g.Key.Item2, Days: g.Select(x => x.Day).OrderBy(x => x).ToList(), Hours: g.First().Hours))
            .OrderByDescending(g => g.Days.Count).ThenBy(g => g.Days[0])
            .ToList();
        var main = groups[0];
        // Nghỉ trưa (văn phòng 8:00–17:30 nghỉ 12:00–13:30) không tính vào giờ làm khi quyết định số ca.
        var lunchHours = lunchStart is { } l0 && lunchEnd is { } l1 && l1 > l0 ? (l1 - l0).TotalHours : 0;
        var n = shiftCount is >= 1 ? Math.Min(shiftCount.Value, MaxShifts) : AutoCount(main.Hours - lunchHours, standardHours);
        if (shiftCount > MaxShifts) warnings.Add($"Chia tối đa {MaxShifts} ca một lần.");

        // (start, end) → ngày áp dụng
        var slots = new List<(TimeSpan Start, TimeSpan End, List<int> Days, bool Main)>();
        var mainCuts = Split(main.Open, main.Hours, n).Skip(1).Select(x => x.Start).ToList();
        foreach (var (g, gi) in groups.Select((g, i) => (g, i)))
        {
            // Nhóm ngày khác giờ giữ mốc đổi ca của nhóm chính (chỉ ca đầu / ca cuối dài ngắn theo giờ mở / đóng) — đỡ sinh
            // thêm ca sáng chỉ lệch 30 phút.
            var segs = gi == 0 ? Split(g.Open, g.Hours, n).ToList() : SplitAt(g.Open, g.Hours, mainCuts) ?? Split(g.Open, g.Hours, n).ToList();
            foreach (var (s, e) in segs)
            {
                var same = slots.FirstOrDefault(x => x.Start == s && x.End == e);
                if (same.Days != null) same.Days.AddRange(g.Days);
                else slots.Add((s, e, [.. g.Days], gi == 0));
            }
        }

        var lunch = n == 1 && lunchStart is { } ls && lunchEnd is { } le && le > ls ? (ls, le) : ((TimeSpan, TimeSpan)?)null;
        var lunchMinutes = lunch is { } l ? (int)(l.Item2 - l.Item1).TotalMinutes : 0;
        var used = new HashSet<string>(existing.Select(x => x.Name.Trim().ToLowerInvariant()));
        var shifts = new List<PlannedShift>();
        foreach (var sl in slots.OrderBy(x => !x.Main).ThenBy(x => x.Start))
        {
            var days = sl.Days.Distinct().OrderBy(x => x).ToList();
            var overnight = sl.End <= sl.Start;
            var type = overnight ? "QuaDem" : "HanhChinh";
            var brk = lunch != null ? lunchMinutes : Math.Clamp(breakMinutes ?? 0, 0, 180);
            var match = existing.FirstOrDefault(x => x.Start == sl.Start && x.End == sl.End);
            if (match != null)
            {
                if (!match.IsActive) warnings.Add($"Ca «{match.Name}» cùng giờ đang tắt — bật lại ở Thiết lập SBOX › Ca làm việc.");
                shifts.Add(new PlannedShift(match.Name, sl.Start, sl.End, brk, lunch?.Item1, lunch?.Item2, type, days, match.Id, match.Name));
                continue;
            }
            var name = n == 1 && !overnight && lunch != null ? "Ca hành chính" : BaseName(sl.Start, overnight);
            if (!sl.Main || shifts.Any(x => x.Name.Equals(name, StringComparison.OrdinalIgnoreCase)))
                name += " " + BranchWeeklyHours.DaysLabel(days);
            var unique = name;
            for (var i = 2; used.Contains(unique.ToLowerInvariant()); i++) unique = $"{name} {i}";
            used.Add(unique.ToLowerInvariant());
            shifts.Add(new PlannedShift(unique, sl.Start, sl.End, brk, lunch?.Item1, lunch?.Item2, type, days));
        }

        var reason = shiftCount is >= 1
            ? $"chia {n} ca theo yêu cầu"
            : n == 1
                ? $"mở {Fmt(main.Hours)} tiếng{(lunchHours > 0 ? $" (trừ nghỉ trưa còn {Fmt(main.Hours - lunchHours)} tiếng)" : "")}, không quá giờ chuẩn {Fmt(standardHours)} tiếng + 1 nên để 1 ca"
                : $"mở {Fmt(main.Hours)} tiếng, giờ chuẩn {Fmt(standardHours)} tiếng/ngày nên chia {n} ca nối nhau";
        var extra = groups.Count > 1 ? "; ngày giờ khác nhau có ca riêng" : "";
        var longShift = shifts.Where(s => s.ExistingId == null && s.Hours - s.BreakMinutes / 60.0 > standardHours + 0.01).ToList();
        if (longShift.Count > 0)
            warnings.Add($"{string.Join(", ", longShift.Select(s => s.Name))} dài hơn giờ chuẩn {Fmt(standardHours)} tiếng — phần dư có thể tính tăng ca.");
        return new(shifts, char.ToUpper(reason[0]) + reason[1..] + extra + ".", warnings);
    }

    static int AutoCount(double hours, double std) =>
        hours <= std + 1 ? 1 : hours <= 2 * std ? 2 : Math.Min(MaxShifts, Math.Max(3, (int)Math.Ceiling(hours / std)));

    /// <summary>Chia [open, open + hours) thành n đoạn đều, mốc giữa làm tròn 30 phút.</summary>
    static IEnumerable<(TimeSpan Start, TimeSpan End)> Split(TimeSpan open, double hours, int n)
    {
        var total = (int)Math.Round(hours * 60);
        var marks = new List<int> { 0 };
        for (var i = 1; i < n; i++) marks.Add((int)(Math.Round(total * i / (double)n / 30.0) * 30));
        marks.Add(total);
        for (var i = 0; i < n; i++)
        {
            if (marks[i + 1] <= marks[i]) continue;
            yield return (Wrap(open + TimeSpan.FromMinutes(marks[i])), Wrap(open + TimeSpan.FromMinutes(marks[i + 1])));
        }
    }

    /// <summary>Chia theo đúng các mốc giờ cho trước (mốc phải nằm trong giờ mở và cách hai đầu ≥ 2 tiếng); không được → null.</summary>
    static List<(TimeSpan Start, TimeSpan End)>? SplitAt(TimeSpan open, double hours, List<TimeSpan> cuts)
    {
        var total = (int)Math.Round(hours * 60);
        var offsets = cuts.Select(c => (int)Wrap(c - open).TotalMinutes).OrderBy(x => x).ToList();
        var points = new List<int> { 0 };
        points.AddRange(offsets);
        points.Add(total);
        for (var i = 1; i < points.Count; i++)
            if (points[i] - points[i - 1] < 120) return null;
        var list = new List<(TimeSpan, TimeSpan)>();
        for (var i = 0; i + 1 < points.Count; i++)
            list.Add((Wrap(open + TimeSpan.FromMinutes(points[i])), Wrap(open + TimeSpan.FromMinutes(points[i + 1]))));
        return list;
    }

    static TimeSpan Wrap(TimeSpan t) => TimeSpan.FromMinutes(((int)t.TotalMinutes % 1440 + 1440) % 1440);

    static string BaseName(TimeSpan start, bool overnight) => start.Hours switch
    {
        _ when overnight && start.Hours >= 18 => "Ca đêm",
        < 4 => "Ca đêm",
        < 11 => "Ca sáng",
        < 17 => "Ca chiều",
        < 21 => "Ca tối",
        _ => "Ca đêm",
    };

    static string Fmt(double h) => h % 1 == 0 ? ((int)h).ToString() : h.ToString("0.#", System.Globalization.CultureInfo.GetCultureInfo("vi-VN"));
}
