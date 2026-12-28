namespace ZKTecoADMS.Application.Helpers;

/// <summary>
/// Trong các lượt chấm của một nhân viên, lượt nào là VÀO ca (lượt đầu) và lượt nào là RA ca (lượt cuối). Đi trễ chỉ xét
/// lượt vào đầu, về sớm chỉ xét lượt ra cuối — như bảng công của app. Trước đây phạt xét từng lượt riêng lẻ: vào 07:55
/// đúng giờ rồi 08:30 quẹt lại thì bị phạt trễ 30 phút; ra ngoài lúc 15:00 rồi quay lại làm tới 17:03 vẫn bị phạt về sớm.
/// </summary>
public static class ShiftPunchRoles
{
    public readonly record struct Slot(TimeSpan Start, TimeSpan End);

    public sealed record Result(IReadOnlySet<DateTime> Arrivals, IReadOnlySet<DateTime> Departures);

    /// <param name="match">Ca khớp với lượt chấm khi coi là vào / khi coi là ra (null = ngoài cửa sổ mọi ca).</param>
    /// <param name="everyPunchIsOut">Chế độ «chỉ chấm ra».</param>
    public static Result Classify(
        IEnumerable<DateTime> punches, Func<DateTime, (Slot? In, Slot? Out)> match, bool everyPunchIsOut = false)
    {
        var arrive = new Dictionary<(DateTime Start, TimeSpan End), DateTime>();
        var leave = new Dictionary<(DateTime Start, TimeSpan End), DateTime>();
        foreach (var at in punches.Distinct().Order())
        {
            var (asIn, asOut) = match(at);
            if (asIn == null && asOut == null) continue;
            var inKey = asIn is { } i ? (Nearest(at, i.Start), i.End) : ((DateTime, TimeSpan)?)null;
            var outKey = asOut is { } o ? (Nearest(at, o.End) - Length(o), o.End) : ((DateTime, TimeSpan)?)null;
            var toStart = asIn is { } i2 ? Distance(at.TimeOfDay, i2.Start) : double.MaxValue;
            var toEnd = asOut is { } o2 ? Distance(at.TimeOfDay, o2.End) : double.MaxValue;
            var isIn = toStart <= toEnd;

            if (everyPunchIsOut)
            {
                leave[(isIn ? inKey : outKey)!.Value] = at;
                continue;
            }

            // Hai ca liền nhau (06–14, 14–22): lượt 14:10 cách đều giờ tan ca trước và giờ vào ca sau. Đang trong ca trước
            // chưa chấm ra thì đó là lượt ra — lượt kế tiếp mới là lượt vào ca sau.
            if (isIn && toStart == toEnd && outKey is { } open && open != inKey
                && arrive.ContainsKey(open) && !leave.ContainsKey(open))
                isIn = false;

            if (isIn) arrive.TryAdd(inKey!.Value, at);
            else leave[outKey!.Value] = at;
        }
        return new Result(arrive.Values.ToHashSet(), leave.Values.ToHashSet());
    }

    private static TimeSpan Length(Slot s) => s.End > s.Start ? s.End - s.Start : s.End - s.Start + TimeSpan.FromDays(1);

    /// <summary>Mốc giờ này ở ngày gần lượt chấm nhất (23:50 với ca vào 00:00 là của ngày hôm sau).</summary>
    private static DateTime Nearest(DateTime at, TimeSpan clock)
    {
        var t = at.Date + clock;
        if (t - at > TimeSpan.FromHours(12)) return t.AddDays(-1);
        return at - t > TimeSpan.FromHours(12) ? t.AddDays(1) : t;
    }

    private static double Distance(TimeSpan a, TimeSpan b)
    {
        var d = Math.Abs((a - b).TotalMinutes) % 1440;
        return Math.Min(d, 1440 - d);
    }
}
