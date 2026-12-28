using Microsoft.EntityFrameworkCore;
using ZKTecoADMS.Application.Helpers;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Infrastructure;

namespace ZKTecoADMS.Api.Controllers.Reports;

/// <summary>
/// Ca được gán cho từng nhân viên (giống báo cáo «Đi muộn / về sớm» và tab Flutter «Tổng hợp theo ca»):
/// mức lương ca (ShiftSalaryLevel.EmployeeIds) + hồ sơ lương «shifts:Ca A,Ca B». Đi muộn chỉ tính theo ca được gán
/// (NV chưa gán ca không tính muộn); «ca khớp nhất» để so giờ bất thường vẫn xét mọi ca đang dùng khi chưa gán.
/// Dùng để tính đi muộn theo ĐÚNG CA thay cho ngưỡng cố định 08:30 (ca chiều / ca đêm bị tính muộn oan).
/// </summary>
public sealed class ShiftAssignmentResolver
{
    /// <summary>Ngưỡng cũ — chỉ dùng khi cửa hàng chưa tạo ca nào.</summary>
    public static readonly TimeSpan LegacyLateThreshold = new(8, 30, 0);

    readonly Dictionary<Guid, List<ShiftMatchHelper.Candidate>> _byEmployee;
    readonly List<ShiftMatchHelper.Candidate> _all;
    readonly HashSet<Guid> _noShiftTiming;

    ShiftAssignmentResolver(Dictionary<Guid, List<ShiftMatchHelper.Candidate>> byEmployee, List<ShiftMatchHelper.Candidate> all,
        HashSet<Guid>? noShiftTiming = null)
    {
        _byEmployee = byEmployee;
        _all = all;
        _noShiftTiming = noShiftTiming ?? [];
    }

    /// <summary>Dựng trực tiếp (test).</summary>
    public static ShiftAssignmentResolver Create(
        Dictionary<Guid, List<ShiftMatchHelper.Candidate>> byEmployee, IEnumerable<ShiftMatchHelper.Candidate>? all = null,
        IEnumerable<Guid>? noShiftTiming = null) =>
        new(byEmployee, (all ?? byEmployee.Values.SelectMany(v => v)).Distinct().ToList(), noShiftTiming?.ToHashSet());

    /// <summary>
    /// Hồ sơ lương chấm công tự do (free2 / fullday / any): báo cáo late-early máy chủ không tính trễ / sớm
    /// (bộ máy tính công gộp riêng ở app).
    /// </summary>
    public bool SkipsLateEarly(Guid employeeId) => _noShiftTiming.Contains(employeeId);

    /// <summary>
    /// Ca dùng để tính trễ / sớm: ca gán trong thiết lập lương, bỏ ca «Tăng ca»; NV chấm tự do → rỗng.
    /// </summary>
    public IReadOnlyList<ShiftMatchHelper.Candidate> SalaryShiftsFor(Guid employeeId) =>
        _noShiftTiming.Contains(employeeId) || !_byEmployee.TryGetValue(employeeId, out var list)
            ? []
            : list.Where(c => !IsOvertimeShiftType(c.ShiftType)).ToList();

    /// <summary>
    /// Mốc muộn nhất hôm nay còn coi là «chưa tới giờ» với người chưa chấm công: có lịch xếp ca → ca sớm nhất hôm đó; không
    /// có → ca trong thiết lập lương (gán nhiều ca thì chờ tới ca muộn nhất, vì chưa biết hôm nay làm ca nào); không biết ca
    /// nào → 08:30. Dùng chung cho Tổng quan và mọi báo cáo công.
    /// </summary>
    public TimeSpan LatestStart(Guid employeeId, TimeSpan? scheduledStart) =>
        scheduledStart ?? SalaryShiftsFor(employeeId).Max(c => (TimeSpan?)c.StartTime) ?? LegacyLateThreshold;

    /// <summary>Trễ / sớm của một ngày công theo ca gán trong thiết lập lương (xem <see cref="AttendanceReportRules.ComputeDay"/>).</summary>
    public AttendanceReportRules.DayLateEarly DayLateEarly(Guid employeeId,
        IEnumerable<(DateTime Time, ZKTecoADMS.Domain.Enums.AttendanceStates State)> dayPunches) =>
        AttendanceReportRules.ComputeDay(SalaryShiftsFor(employeeId), dayPunches);

    public static bool IsOvertimeShiftType(string? shiftType)
    {
        if (string.IsNullOrWhiteSpace(shiftType)) return false;
        var raw = shiftType.Trim().ToLowerInvariant();
        return raw.Contains("tăng ca") || raw.Contains("tang ca") || raw.Contains("tangca") || raw.Contains("overtime");
    }

    public bool HasShifts => _all.Count > 0;

    /// <summary>
    /// NV chưa được gán ca (ngoài ca tăng ca) trong thiết lập lương nên KHÔNG tính trễ / sớm — để báo cho khách biết.
    /// NV chấm tự do (free2 / fullday / any) không tính trễ / sớm có chủ đích → không thuộc nhóm này.
    /// </summary>
    public bool LacksSalaryShift(Guid employeeId) =>
        !_noShiftTiming.Contains(employeeId) && SalaryShiftsFor(employeeId).Count == 0;

    /// <summary>Chỉ ca gán trong thiết lập lương; NV chưa gán → rỗng.</summary>
    public IReadOnlyList<ShiftMatchHelper.Candidate> AssignedFor(Guid employeeId) =>
        _byEmployee.TryGetValue(employeeId, out var list) ? list : [];

    public IReadOnlyList<ShiftMatchHelper.Candidate> CandidatesFor(Guid employeeId) =>
        _byEmployee.TryGetValue(employeeId, out var list) && list.Count > 0 ? list : _all;

    /// <summary>
    /// Số phút đi muộn của giờ vào đầu tiên trong ngày công, theo ca được gán khớp nhất (quá ân hạn thì tính đủ phút
    /// từ giờ vào ca, kể cả muộn quá «muộn tối đa»). Chưa có ca nào → so ngưỡng 08:30 như trước.
    /// NV chưa gán ca, hoặc giờ vào cách giờ vào ca quá 3 giờ → không tính muộn.
    /// </summary>
    public int LateMinutes(Guid employeeId, TimeSpan firstIn)
    {
        if (!HasShifts)
            return firstIn > LegacyLateThreshold ? (int)(firstIn - LegacyLateThreshold).TotalMinutes : 0;
        if (!_byEmployee.TryGetValue(employeeId, out var assigned) || assigned.Count == 0) return 0;
        return ShiftMatchHelper.FindBestForCheckIn(assigned, firstIn)?.EffectiveLateIn ?? 0;
    }

    /// <summary>Ca có giờ vào gần giờ chấm nhất (vòng 24h), tối đa 3 giờ — dùng khi không ca nào khớp theo luật ca.</summary>
    public ShiftMatchHelper.Candidate? NearestByStart(Guid employeeId, TimeSpan punch) =>
        CandidatesFor(employeeId)
            .Select(c => (c, d: ShiftMatchHelper.CircularMinutes(punch, c.StartTime)))
            .Where(x => x.d <= 180)
            .OrderBy(x => x.d)
            .Select(x => x.c)
            .FirstOrDefault();

    /// <summary>Ca khớp nhất cho cặp vào / ra (để so «đến sớm / về muộn bất thường» theo giờ ca).</summary>
    public ShiftMatchHelper.Candidate? BestShift(Guid employeeId, TimeSpan firstIn, TimeSpan? lastOut) =>
        HasShifts
            ? ShiftMatchHelper.FindBest(CandidatesFor(employeeId), firstIn, lastOut)?.Shift ?? NearestByStart(employeeId, firstIn)
            : null;

    public static async Task<ShiftAssignmentResolver> LoadAsync(
        ZKTecoDbContext db, Guid storeId, IReadOnlyCollection<Guid> employeeIds, CancellationToken ct = default)
    {
        var templates = await db.ShiftTemplates.AsNoTracking()
            .Where(s => s.StoreId == storeId && s.IsActive)
            .Select(s => new
            {
                s.Id, s.Name, s.StartTime, s.EndTime, s.LateGraceMinutes, s.EarlyLeaveGraceMinutes,
                s.MaximumAllowedLateMinutes, s.EarlyCheckInMinutes, s.MaximumAllowedEarlyLeaveMinutes, s.ShiftType,
            })
            .ToListAsync(ct);
        var all = templates.Select(s => new ShiftMatchHelper.Candidate(
                s.Id, s.StartTime, s.EndTime, s.LateGraceMinutes, s.EarlyLeaveGraceMinutes,
                s.MaximumAllowedLateMinutes > 0 ? s.MaximumAllowedLateMinutes : 30,
                s.EarlyCheckInMinutes > 0 ? s.EarlyCheckInMinutes : 30,
                s.MaximumAllowedEarlyLeaveMinutes > 0 ? s.MaximumAllowedEarlyLeaveMinutes : 120,
                s.ShiftType, s.Name))
            .ToList();
        var byId = all.ToDictionary(c => c.Id);
        static string Norm(string? s) =>
            System.Text.RegularExpressions.Regex.Replace((s ?? string.Empty).Trim().ToLowerInvariant(), @"\s+", " ");
        var byName = all.Where(c => !string.IsNullOrWhiteSpace(c.Name))
            .GroupBy(c => Norm(c.Name)).ToDictionary(g => g.Key, g => g.First());

        var empSet = employeeIds.ToHashSet();
        var map = new Dictionary<Guid, List<ShiftMatchHelper.Candidate>>();
        void Add(Guid emp, Guid shiftId)
        {
            if (!empSet.Contains(emp) || !byId.TryGetValue(shiftId, out var c)) return;
            if (!map.TryGetValue(emp, out var list)) map[emp] = list = [];
            if (!list.Contains(c)) list.Add(c);
        }

        // Chỉ mức lương ca của ca thuộc cửa hàng (trước đây tải mức lương ca của MỌI cửa hàng).
        var templateIds = byId.Keys.ToList();
        var levels = await db.Set<ShiftSalaryLevel>().AsNoTracking()
            .Where(l => templateIds.Contains(l.ShiftTemplateId))
            .Select(l => new { l.ShiftTemplateId, l.EmployeeIds })
            .ToListAsync(ct);
        foreach (var lvl in levels)
        {
            if (string.IsNullOrWhiteSpace(lvl.EmployeeIds)) continue;
            List<string>? ids = null;
            try { ids = System.Text.Json.JsonSerializer.Deserialize<List<string>>(lvl.EmployeeIds); } catch { /* JSON lỗi */ }
            foreach (var raw in ids ?? [])
                if (Guid.TryParse(raw, out var g)) Add(g, lvl.ShiftTemplateId);
        }

        var benefits = await (
            from eb in db.Set<EmployeeBenefit>()
            join b in db.Set<Benefit>() on eb.BenefitId equals b.Id
            where b.StoreId == storeId && empSet.Contains(eb.EmployeeId)
            select new { eb.EmployeeId, b.Description, b.AttendanceMode, eb.EffectiveDate }
        ).ToListAsync(ct);
        var noShiftTiming = new HashSet<Guid>();
        foreach (var g in benefits.GroupBy(x => x.EmployeeId))
        {
            var latest = g.OrderByDescending(x => x.EffectiveDate).First();
            var desc = latest.Description;
            if (IsFreeAttendanceMode(latest.AttendanceMode)) noShiftTiming.Add(g.Key);
            var shifts = DescField(desc, "shifts");
            foreach (var raw in shifts.Split(',', StringSplitOptions.TrimEntries | StringSplitOptions.RemoveEmptyEntries))
                if (byName.TryGetValue(Norm(raw), out var c)) Add(g.Key, c.Id);
        }
        return new ShiftAssignmentResolver(map, all, noShiftTiming);
    }

    static bool IsFreeAttendanceMode(string? mode) =>
        string.Equals(mode, "free2", StringComparison.OrdinalIgnoreCase)
        || string.Equals(mode, "fullday", StringComparison.OrdinalIgnoreCase)
        || string.Equals(mode, "any", StringComparison.OrdinalIgnoreCase);

    static string DescField(string? description, string key)
    {
        if (string.IsNullOrEmpty(description)) return string.Empty;
        foreach (var part in description.Split('|'))
        {
            var idx = part.IndexOf(':');
            if (idx > 0 && string.Equals(part[..idx].Trim(), key, StringComparison.Ordinal))
                return part[(idx + 1)..].Trim();
        }
        return string.Empty;
    }
}
