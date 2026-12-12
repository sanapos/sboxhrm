using Microsoft.EntityFrameworkCore;
using ZKTecoADMS.Application.Helpers;
using ZKTecoADMS.Domain.Enums;
using ZKTecoADMS.Infrastructure;

namespace ZKTecoADMS.Api.Controllers.Reports;

/// <summary>
/// Quy tắc chung cho các báo cáo công máy chủ (ngày / tháng / cá nhân / phòng ban / đi trễ về sớm / chuyên cần)
/// — để cùng một số liệu ở hai báo cáo ra cùng một con số.
/// </summary>
public static class AttendanceReportRules
{
    /// <summary>Hai lượt chấm cách nhau dưới mốc này coi là quẹt trùng (máy ghi 2 lần) — chỉ giữ lượt đầu.</summary>
    public static readonly TimeSpan DuplicatePunchWindow = TimeSpan.FromMinutes(1);

    /// <summary>NV đang làm việc vào ngày <paramref name="day"/> (sau ngày vào làm, không sau ngày nghỉ việc).</summary>
    public static bool IsEmployedOn(DateTime? joinDate, DateTime? resignationDate, DateTime day)
    {
        var d = day.Date;
        if (joinDate.HasValue && d < joinDate.Value.Date) return false;
        if (resignationDate.HasValue && d > resignationDate.Value.Date) return false;
        return true;
    }

    /// <summary>
    /// Như <see cref="IsEmployedOn(DateTime?, DateTime?, DateTime)"/>, thêm: trạng thái «Nghỉ việc» mà chưa nhập ngày nghỉ
    /// → coi như không còn làm (giống Tổng quan).
    /// </summary>
    public static bool IsEmployedOn(DateTime? joinDate, DateTime? resignationDate, EmployeeWorkStatus status, DateTime day) =>
        (status != EmployeeWorkStatus.Resigned || resignationDate.HasValue) && IsEmployedOn(joinDate, resignationDate, day);

    /// <summary>Bỏ lượt chấm trùng (cùng giờ hoặc cách nhau &lt; 1 phút), sắp theo giờ.</summary>
    public static List<(DateTime Time, AttendanceStates State)> Dedup(IEnumerable<(DateTime Time, AttendanceStates State)> punches)
    {
        var sorted = punches.OrderBy(p => p.Time).ToList();
        var result = new List<(DateTime Time, AttendanceStates State)>(sorted.Count);
        foreach (var p in sorted)
        {
            if (result.Count > 0)
            {
                var last = result[^1];
                if (p.Time - last.Time < DuplicatePunchWindow && p.State == last.State) continue;
            }
            result.Add(p);
        }
        return result;
    }

    /// <summary>
    /// Ghép cặp vào / ra trong một ngày công: máy ghi đủ loại vào/ra → mỗi giờ vào lấy giờ ra kế tiếp;
    /// máy không ghi loại (hoặc lẫn loại khác) → ghép lẻ / chẵn theo thứ tự giờ.
    /// </summary>
    public static List<(DateTime? In, DateTime? Out)> PairPunches(IEnumerable<(DateTime Time, AttendanceStates State)> dayPunches)
    {
        var list = Dedup(dayPunches);
        var ins = list.Where(a => a.State == AttendanceStates.CheckIn).ToList();
        var outs = list.Where(a => a.State == AttendanceStates.CheckOut).ToList();
        var pairs = new List<(DateTime? In, DateTime? Out)>();
        if (ins.Count > 0 && outs.Count > 0 && ins.Count + outs.Count == list.Count)
        {
            var remainingOuts = outs.Select(o => o.Time).ToList();
            foreach (var inP in ins)
            {
                var idx = remainingOuts.FindIndex(o => o >= inP.Time);
                if (idx >= 0)
                {
                    pairs.Add((inP.Time, remainingOuts[idx]));
                    remainingOuts.RemoveAt(idx);
                }
                else pairs.Add((inP.Time, null));
            }
            foreach (var o in remainingOuts) pairs.Add((null, o));
        }
        else
        {
            for (var i = 0; i < list.Count; i += 2)
                pairs.Add((list[i].Time, i + 1 < list.Count ? list[i + 1].Time : null));
        }
        return pairs;
    }

    public readonly record struct DayLateEarly(int LateCount, int LateMinutes, int EarlyCount, int EarlyMinutes)
    {
        public bool IsLate => LateMinutes > 0;
        public bool IsEarly => EarlyMinutes > 0;
    }

    /// <summary>
    /// Trễ / sớm của MỘT ngày công theo ca gán trong thiết lập lương (quy tắc chốt 11/11/2026):
    /// mỗi cặp vào/ra khớp ca gần nhất; trễ quá «giới hạn đi trễ» vẫn tính đủ phút. NV chưa gán ca → 0.
    /// Cùng cách tính với /api/Reports/late-early — báo cáo ngày / tháng / phòng ban / chuyên cần dùng chung.
    /// </summary>
    public static DayLateEarly ComputeDay(
        IReadOnlyList<ShiftMatchHelper.Candidate> salaryShifts,
        IEnumerable<(DateTime Time, AttendanceStates State)> dayPunches)
    {
        if (salaryShifts.Count == 0) return default;
        int lateCount = 0, lateMins = 0, earlyCount = 0, earlyMins = 0;
        var pairIndex = 0;
        foreach (var (punchIn, punchOut) in PairPunches(dayPunches))
        {
            if (punchIn == null || punchOut == null) continue;
            var inTs = VnTimeHelper.AttendanceWallClock(punchIn.Value).TimeOfDay;
            var outTs = VnTimeHelper.AttendanceWallClock(punchOut.Value).TimeOfDay;
            var fit = ShiftMatchHelper.FindBest(salaryShifts, inTs, outTs, pairIndex);
            if (fit == null) continue;
            pairIndex++;
            if (fit.EffectiveLateIn > 0) { lateCount++; lateMins += fit.EffectiveLateIn; }
            if (fit.EffectiveEarlyOut > 0) { earlyCount++; earlyMins += fit.EffectiveEarlyOut; }
        }
        return new DayLateEarly(lateCount, lateMins, earlyCount, earlyMins);
    }

    /// <summary>Số ngày nghỉ phép nằm trong [from, to] — nghỉ nửa ca = 0,5 ngày (khớp báo cáo nghỉ phép).</summary>
    public static double LeaveDaysInRange(DateTime leaveStart, DateTime leaveEnd, bool isHalfShift, DateTime from, DateTime to,
        Func<DateTime, bool>? countDay = null)
    {
        var s = leaveStart.Date < from.Date ? from.Date : leaveStart.Date;
        var t = leaveEnd.Date > to.Date ? to.Date : leaveEnd.Date;
        var days = 0;
        for (var d = s; d <= t; d = d.AddDays(1))
            if (countDay == null || countDay(d)) days++;
        return isHalfShift ? days * 0.5 : days;
    }
}

/// <summary>
/// Ngày lễ của cửa hàng (kèm ngày lễ chung StoreId = null), có lặp lại hằng năm (IsRecurring) và giới hạn theo NV (EmployeeIds).
/// Trước đây báo cáo tháng / phòng ban / tăng ca / chuyên cần chỉ lấy ngày lễ có Date nằm trong kỳ → ngày lễ lặp lại
/// tạo từ năm trước (Tết dương lịch, 30/4, 2/9…) bị bỏ qua và tính thành ngày vắng.
/// </summary>
public sealed class HolidayCalendar
{
    readonly List<(DateTime Date, bool Recurring, HashSet<string>? Employees)> _items;

    HolidayCalendar(List<(DateTime Date, bool Recurring, HashSet<string>? Employees)> items) => _items = items;

    public static HolidayCalendar Empty { get; } = new([]);

    public static HolidayCalendar FromRows(IEnumerable<(DateTime Date, bool IsRecurring, string? EmployeeIds)> rows) =>
        new(rows.Select(r => (r.Date.Date, r.IsRecurring, ParseEmployees(r.EmployeeIds))).ToList());

    public static async Task<HolidayCalendar> LoadAsync(ZKTecoDbContext db, Guid storeId, CancellationToken ct = default)
    {
        var rows = await db.Holidays.AsNoTracking()
            .Where(h => h.IsActive && (h.StoreId == storeId || h.StoreId == null))
            .Select(h => new { h.Date, h.IsRecurring, h.EmployeeIds })
            .ToListAsync(ct);
        return FromRows(rows.Select(r => (r.Date, r.IsRecurring, r.EmployeeIds)));
    }

    static HashSet<string>? ParseEmployees(string? raw)
    {
        if (string.IsNullOrWhiteSpace(raw)) return null;
        var set = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        var s = raw.Trim();
        if (s.StartsWith('['))
        {
            try
            {
                foreach (var t in System.Text.Json.JsonSerializer.Deserialize<List<string>>(s) ?? []) set.Add(t.Trim());
                return set.Count > 0 ? set : null;
            }
            catch { /* rơi xuống tách dấu phẩy */ }
        }
        foreach (var t in s.Trim('[', ']').Split(',', StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries))
            set.Add(t.Trim('"'));
        return set.Count > 0 ? set : null;
    }

    static bool Matches(DateTime holiday, bool recurring, DateTime day) =>
        holiday == day.Date || (recurring && holiday.Month == day.Month && holiday.Day == day.Day && holiday.Year <= day.Year);

    /// <summary>Ngày lễ chung cho mọi NV (không giới hạn EmployeeIds).</summary>
    public bool IsHoliday(DateTime day) =>
        _items.Any(h => h.Employees == null && Matches(h.Date, h.Recurring, day));

    /// <summary>Ngày lễ áp cho NV (chung, hoặc NV nằm trong EmployeeIds theo Id / mã).</summary>
    public bool IsHolidayFor(DateTime day, Guid employeeId, string? employeeCode) =>
        _items.Any(h => Matches(h.Date, h.Recurring, day)
            && (h.Employees == null
                || h.Employees.Contains(employeeId.ToString())
                || (!string.IsNullOrEmpty(employeeCode) && h.Employees.Contains(employeeCode))));

    /// <summary>Tập ngày lễ chung trong [from, to].</summary>
    public HashSet<DateTime> DatesIn(DateTime from, DateTime to)
    {
        var set = new HashSet<DateTime>();
        for (var d = from.Date; d <= to.Date; d = d.AddDays(1))
            if (IsHoliday(d)) set.Add(d);
        return set;
    }
}
