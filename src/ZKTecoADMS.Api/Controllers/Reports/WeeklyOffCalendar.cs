using Microsoft.EntityFrameworkCore;
using ZKTecoADMS.Infrastructure;

namespace ZKTecoADMS.Api.Controllers.Reports;

/// <summary>
/// Ngày nghỉ tuần của TỪNG nhân viên theo thiết lập lương (giống Tổng quan): bản ghi EmployeeBenefit có
/// EffectiveDate mới nhất ≤ cuối kỳ (chưa xóa) → Benefit.WeeklyOffDays / PaidLeaveType.
/// NV chưa có thiết lập lương → nghỉ Chủ nhật; kiểu «theo lịch / nghỉ N ngày bất kỳ / phép» → không có thứ nghỉ cố định.
/// Trước đây các báo cáo công máy chủ cố định thứ 7 + Chủ nhật là ngày nghỉ với mọi cửa hàng.
/// Lịch làm việc (WorkSchedule) trong ngày — nếu báo cáo có dùng — vẫn xử lý riêng ở từng báo cáo.
/// </summary>
public sealed class WeeklyOffCalendar
{
    /// <summary>Mặc định khi NV chưa có thiết lập lương: nghỉ Chủ nhật.</summary>
    public static IReadOnlySet<DayOfWeek> DefaultWeeklyOff { get; } = new HashSet<DayOfWeek> { DayOfWeek.Sunday };

    readonly Dictionary<Guid, HashSet<DayOfWeek>> _byEmployee;

    WeeklyOffCalendar(Dictionary<Guid, HashSet<DayOfWeek>> byEmployee) => _byEmployee = byEmployee;

    public static WeeklyOffCalendar Empty { get; } = new([]);

    /// <summary>Ngày nghỉ tuần từ thiết lập lương: WeeklyOffDays («Saturday,Sunday») hoặc kiểu nghỉ có lương.</summary>
    public static HashSet<DayOfWeek> ParseWeeklyOff(string? weeklyOffDays, string? paidLeaveType)
    {
        var set = new HashSet<DayOfWeek>();
        foreach (var part in (weeklyOffDays ?? "").Split([',', ';', ' '], StringSplitOptions.RemoveEmptyEntries))
            if (Enum.TryParse<DayOfWeek>(part.Trim(), true, out var dow)) set.Add(dow);
        if (set.Count > 0) return set;
        return (paidLeaveType ?? "").Trim().ToLowerInvariant() switch
        {
            "sunday" or "sat-afternoon-sun" => [DayOfWeek.Sunday],
            "saturday" => [DayOfWeek.Saturday],
            "sat-sun" => [DayOfWeek.Saturday, DayOfWeek.Sunday],
            // Theo lịch phân ca / nghỉ N ngày bất kỳ / phép: không có thứ nghỉ cố định.
            "schedule" or "off-1" or "off-2" or "off-3" or "off-4" or "leave" => [],
            _ => [DayOfWeek.Sunday],
        };
    }

    /// <summary>Dựng từ các bản ghi thiết lập lương (lấy bản có EffectiveDate mới nhất của mỗi NV).</summary>
    public static WeeklyOffCalendar FromRows(
        IEnumerable<(Guid EmployeeId, DateTime EffectiveDate, string? WeeklyOffDays, string? PaidLeaveType)> rows) =>
        new(rows.GroupBy(r => r.EmployeeId).ToDictionary(g => g.Key, g =>
        {
            var cur = g.OrderByDescending(x => x.EffectiveDate).First();
            return ParseWeeklyOff(cur.WeeklyOffDays, cur.PaidLeaveType);
        }));

    /// <summary>Nạp một lần cho danh sách NV — thiết lập lương có hiệu lực tới hết ngày <paramref name="periodEnd"/>.</summary>
    public static async Task<WeeklyOffCalendar> LoadAsync(
        ZKTecoDbContext db, IReadOnlyCollection<Guid> employeeIds, DateTime periodEnd, CancellationToken ct = default)
    {
        if (employeeIds.Count == 0) return Empty;
        var ids = employeeIds.Distinct().ToList();
        // EffectiveDate có thể kèm giờ (tạo lúc 14:29 cùng ngày) → so với đầu ngày hôm sau.
        var endExclusive = periodEnd.Date.AddDays(1);
        var rows = await db.EmployeeBenefits.AsNoTracking()
            .Where(eb => ids.Contains(eb.EmployeeId) && eb.Deleted == null && eb.EffectiveDate < endExclusive)
            .Select(eb => new { eb.EmployeeId, eb.EffectiveDate, eb.Benefit.WeeklyOffDays, eb.Benefit.PaidLeaveType })
            .ToListAsync(ct);
        return FromRows(rows.Select(r => (r.EmployeeId, r.EffectiveDate, r.WeeklyOffDays, r.PaidLeaveType)));
    }

    /// <summary>NV có thiết lập lương (có hiệu lực trong kỳ).</summary>
    public bool HasSalaryProfile(Guid employeeId) => _byEmployee.ContainsKey(employeeId);

    /// <summary>Thứ nghỉ cố định của NV (chưa có thiết lập lương → Chủ nhật).</summary>
    public IReadOnlySet<DayOfWeek> For(Guid employeeId) =>
        _byEmployee.TryGetValue(employeeId, out var set) ? set : DefaultWeeklyOff;

    public bool IsWeeklyOff(Guid employeeId, DateTime day) => For(employeeId).Contains(day.DayOfWeek);

    /// <summary>
    /// Thứ nghỉ cho các số «ngày công chuẩn» cấp cửa hàng (WorkingDays / StandardDays): kiểu nghỉ tuần phổ biến nhất
    /// trong các NV của báo cáo (số ngày công của từng NV vẫn tính theo thiết lập lương của NV đó).
    /// Hòa → ưu tiên kiểu ít ngày nghỉ hơn rồi tới thứ tự ngày; không có NV → nghỉ Chủ nhật.
    /// </summary>
    public IReadOnlySet<DayOfWeek> MostCommon(IEnumerable<Guid> employeeIds)
    {
        var best = employeeIds
            .Select(For)
            .GroupBy(s => string.Join(",", s.OrderBy(d => d)))
            .OrderByDescending(g => g.Count())
            .ThenBy(g => g.First().Count)
            .ThenBy(g => g.Key, StringComparer.Ordinal)
            .FirstOrDefault();
        return best?.First() ?? DefaultWeeklyOff;
    }
}
