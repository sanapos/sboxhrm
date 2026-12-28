using System.Text.Json.Serialization;
using Microsoft.EntityFrameworkCore;
using ZKTecoADMS.Application.DTOs.Dashboard;
using ZKTecoADMS.Application.Helpers;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Domain.Enums;
using ZKTecoADMS.Infrastructure;

namespace ZKTecoADMS.Api.Controllers.Reports;

/// <summary>
/// Chuyên cần theo ngày của trang Tổng quan (ô số hôm nay + biểu đồ), cùng quy tắc với các báo cáo công:
/// ngày công cắt theo ca đêm (<see cref="WorkDayCut"/>), ngày lễ / nghỉ tuần / nghỉ phép (<see cref="WorkDayCalendar"/>),
/// ngày vào làm / nghỉ việc, trễ chỉ theo ca trong thiết lập lương (<see cref="ShiftAssignmentResolver"/>).
/// Trước đây Tổng quan tính riêng theo ngày lịch 0h–24h, bỏ qua ngày lễ và ngày vào làm → vắng / có mặt lệch với báo cáo:
/// giờ ra 06:05 của ca đêm thành một ngày có mặt, ngày lễ cả cửa hàng thành vắng, mới 7 giờ sáng đã báo vắng người ca 8 giờ.
/// </summary>
public static class OverviewAttendanceBuilder
{
    public const string NoShiftLabel = "Chưa gán ca";
    public const string FreeModeLabel = "Chấm công tự do";
    public const string OutsideShiftLabel = "Ngoài giờ ca";

    /// <summary>Trạng thái một người trong ngày (app dịch và lọc theo các giá trị này).</summary>
    public const string StPresent = "Present", StLate = "Late", StAbsent = "Absent", StLeave = "On Leave", StOff = "Off",
        StNotYet = "Not Yet";

    public sealed record PersonRow(
        Guid EmployeeId, string EmployeeCode, string FullName, string? Department,
        string? ShiftName, string? ShiftStart, string? ShiftEnd,
        string? CheckIn, string? CheckOut, string Status, int LateMinutes, string? Note = null);

    public sealed record ShiftStat(string ShiftName, int Present, int Late, int EarlyLeave);

    public sealed record LateRow(string Pin, string Name, string CheckIn, int LateMinutes, string Shift);

    public sealed record EarlyRow(string Pin, string Name, string CheckOut, int EarlyMinutes, string Shift);

    public sealed record Day(
        string Date, int Present, int OnTime, int Late, int EarlyLeave, int Absent, int OnLeave,
        /* Hôm nay: phải đi làm nhưng chưa tới giờ vào ca — chưa thể gọi là vắng. */
        int NotYet,
        /* Người phải đi làm (kể cả nghỉ phép, chưa tới giờ) + người đi làm ngoài lịch. */
        int Total,
        int Headcount, int OffDuty, bool IsHoliday, double AttendanceRate,
        IReadOnlyList<ShiftStat> ShiftBreakdown, IReadOnlyList<LateRow> LateEmployees, IReadOnlyList<EarlyRow> EarlyEmployees,
        /* Hôm nay: mọi người. Ngày trước: chỉ người trễ / vắng / nghỉ phép (bấm cột biểu đồ ra danh sách). */
        IReadOnlyList<PersonRow> Employees,
        bool StoreHasShifts, int NoShiftEmployeeCount, IReadOnlyList<NoShiftEmployeeDto>? NoShiftEmployees)
    {
        /// <summary>Tổng giờ từ lượt vào đầu tới lượt ra cuối, và số lượt người có đủ vào – ra.</summary>
        [JsonIgnore] public (double Hours, int Count) Worked { get; init; }
    }

    sealed record Emp(Guid Id, string Code, Guid? UserId, string Name, string? Department,
        DateTime? Join, DateTime? Resign, EmployeeWorkStatus Status);

    sealed record Sched(DateTime Date, bool IsDayOff, TimeSpan? Start, TimeSpan? End, string? Name);

    static string? Hm(TimeSpan? t) => t is TimeSpan v ? $"{v.Hours:00}:{v.Minutes:00}" : null;

    static DateTime WeekStart(DateTime d) => d.Date.AddDays(-(((int)d.DayOfWeek + 6) % 7));

    /// <param name="employees">Nhân viên người xem được phép thấy (đã lọc chi nhánh, phạm vi quản lý), kể cả đã nghỉ việc.</param>
    public static async Task<List<Day>> BuildAsync(
        ZKTecoDbContext db, Guid storeId, IQueryable<Employee> employees, DateTime nowVn, int days, CancellationToken ct = default)
    {
        nowVn = DateTime.SpecifyKind(nowVn, DateTimeKind.Unspecified); // giờ tường VN như cột AttendanceTime
        var today = nowVn.Date;
        var start = today.AddDays(-(days - 1));

        var staff = (await employees.AsNoTracking()
                .Select(e => new
                {
                    e.Id, e.EmployeeCode, e.ApplicationUserId, e.FirstName, e.LastName, e.Department,
                    e.JoinDate, e.ResignationDate, e.WorkStatus,
                })
                .ToListAsync(ct))
            .Select(e => new Emp(e.Id, e.EmployeeCode ?? "", e.ApplicationUserId, $"{e.LastName} {e.FirstName}".Trim(), e.Department,
                e.JoinDate, e.ResignationDate, e.WorkStatus))
            // Đã nghỉ trước kỳ xem (hoặc «Nghỉ việc» mà chưa nhập ngày nghỉ) → không liên quan.
            .Where(e => (e.Status != EmployeeWorkStatus.Resigned || e.Resign.HasValue)
                && (e.Resign == null || e.Resign.Value.Date >= start)
                && (e.Join == null || e.Join.Value.Date <= today))
            .ToList();
        var ids = staff.Select(e => e.Id).ToList();

        var shifts = await ShiftAssignmentResolver.LoadAsync(db, storeId, ids, ct);
        var cut = await WorkDayCut.LoadAsync(db, storeId, shifts, ids, ct);
        var calendar = await WorkDayCalendar.LoadAsync(db, storeId,
            staff.Select(e => new WorkDayCalendar.Person(e.Id, e.Code, e.UserId)), start, today, ct);
        var punches = await LoadPunchesAsync(db, storeId, staff, start, today, cut, ct);
        var schedules = await LoadSchedulesAsync(db, storeId, staff, start, today, ct);
        // Tuần có xếp lịch: ngày không có ca trong tuần đó = không phải đi làm. Xét theo tuần của từng ngày — trước đây xét
        // cả kỳ đang xem nên cùng một ngày, xem «7 ngày» và «30 ngày» ra số vắng khác nhau.
        var scheduledWeeks = schedules
            .SelectMany(g => g.Select(s => (g.Key, WeekStart(s.Date))))
            .ToHashSet();
        var hourly = (await db.EmployeeBenefits.AsNoTracking()
                .Where(eb => ids.Contains(eb.EmployeeId) && eb.Deleted == null && eb.EffectiveDate < today.AddDays(1))
                .Select(eb => new { eb.EmployeeId, eb.EffectiveDate, eb.Benefit.RateType })
                .ToListAsync(ct))
            .GroupBy(b => b.EmployeeId)
            .Where(g => g.OrderByDescending(x => x.EffectiveDate).First().RateType == SalaryRateType.Hourly)
            .Select(g => g.Key)
            .ToHashSet();

        // Lý do không phải đi làm ngày d; null = phải đi làm.
        string? OffReason(Emp e, DateTime d)
        {
            if (calendar.IsHoliday(e.Id, d)) return "Nghỉ lễ";
            if (calendar.HasSchedule(e.Id, d)) return calendar.IsScheduledOff(e.Id, d) ? "Nghỉ theo lịch" : null;
            if (scheduledWeeks.Contains((e.Id, WeekStart(d)))) return "Chưa xếp ca hôm nay";
            if (hourly.Contains(e.Id)) return "Lương giờ, chưa xếp ca";
            return calendar.WeeklyOff.IsWeeklyOff(e.Id, d) ? "Ngày nghỉ tuần" : null;
        }

        var result = new List<Day>(days);
        for (var d = start; d <= today; d = d.AddDays(1))
        {
            var isToday = d == today;
            int present = 0, late = 0, early = 0, absent = 0, leave = 0, notYet = 0, off = 0;
            (double Hours, int Count) worked = (0, 0);
            var stats = new Dictionary<string, (int Present, int Late, int Early)>();
            var lateRows = new List<LateRow>();
            var earlyRows = new List<EarlyRow>();
            var people = new List<PersonRow>();
            var working = staff.Where(e => AttendanceReportRules.IsEmployedOn(e.Join, e.Resign, e.Status, d)).ToList();

            foreach (var e in working)
            {
                if (punches.TryGetValue((e.Id, d), out var list))
                {
                    present++;
                    var p = ReadDay(shifts, e.Id, list, isToday ? nowVn : null);
                    if (p.Out is DateTime outAt && outAt > p.In) worked = (worked.Hours + (outAt - p.In).TotalHours, worked.Count + 1);
                    if (p.Late > 0)
                    {
                        late++;
                        lateRows.Add(new LateRow(e.Code, e.Name, p.In.ToString("HH:mm"), p.Late, p.ShiftName));
                    }
                    if (p.Early > 0)
                    {
                        early++;
                        earlyRows.Add(new EarlyRow(e.Code, e.Name, p.Out!.Value.ToString("HH:mm"), p.Early, p.ShiftName));
                    }
                    var s = stats.GetValueOrDefault(p.ShiftName);
                    stats[p.ShiftName] = (s.Present + 1, s.Late + (p.Late > 0 ? 1 : 0), s.Early + (p.Early > 0 ? 1 : 0));
                    if (isToday || p.Late > 0)
                        people.Add(new PersonRow(e.Id, e.Code, e.Name, e.Department, p.ShiftName, Hm(p.Start), Hm(p.End),
                            p.In.ToString("HH:mm"), p.Out?.ToString("HH:mm"), p.Late > 0 ? StLate : StPresent, p.Late));
                    continue;
                }

                var reason = OffReason(e, d);
                var onLeave = calendar.LeavesOf(e.Id).Any(l => l.Covers(d));
                if (reason != null)
                {
                    off++;
                    if (isToday)
                        people.Add(new PersonRow(e.Id, e.Code, e.Name, e.Department, null, null, null, null, null,
                            onLeave ? StLeave : StOff, 0, reason));
                    continue;
                }

                var (name, from, to, latest) = ExpectedShift(shifts, schedules[e.Id], e.Id, d);
                string status;
                if (onLeave) { leave++; status = StLeave; }
                else if (isToday && nowVn.TimeOfDay <= latest) { notYet++; status = StNotYet; }
                else { absent++; status = StAbsent; }
                people.Add(new PersonRow(e.Id, e.Code, e.Name, e.Department, name, Hm(from), Hm(to), null, null, status, 0));
            }

            var total = present + absent + leave + notYet;
            var due = total - notYet;
            var noShift = NoShiftNotice.Build(shifts.HasShifts, working.Where(e => shifts.LacksSalaryShift(e.Id))
                .Select(e => (e.Id, e.Code, e.Name)));
            result.Add(new Day(d.ToString("yyyy-MM-dd"), present, present - late, late, early, absent, leave, notYet, total,
                working.Count, off, calendar.Holidays.IsHoliday(d),
                due > 0 ? Math.Round((double)present / due * 100, 1) : 0.0,
                stats.OrderBy(kv => kv.Key).Select(kv => new ShiftStat(kv.Key, kv.Value.Present, kv.Value.Late, kv.Value.Early)).ToList(),
                lateRows, earlyRows, people,
                noShift.StoreHasShifts, noShift.Count, isToday ? noShift.Employees : null) { Worked = worked });
        }
        return result;
    }

    /// <summary>
    /// Số chuyên cần của MỘT nhân viên (Tổng quan cá nhân, trang chủ SBOX Nhân Viên), cùng cách tính với Tổng quan của quản
    /// lý. Trước đây tính riêng theo bảng ca đăng ký: ngày lễ, ngày nghỉ, ngày phép và ca hôm nay chưa bắt đầu đều thành
    /// «vắng»; người không có dòng ca nào thì vắng luôn bằng 0.
    /// </summary>
    /// <param name="period">week = 7 ngày, month = 30 ngày, year = 12 tháng qua (tính cả hôm nay).</param>
    public static async Task<AttendanceStatsDto> StatsForAsync(
        ZKTecoDbContext db, Guid storeId, Guid employeeId, DateTime nowVn, string? period, CancellationToken ct = default)
    {
        period = (period ?? "").Trim().ToLowerInvariant() is "week" or "year" ? period!.Trim().ToLowerInvariant() : "month";
        var span = period switch { "week" => 7, "year" => 365, _ => 30 };
        var days = await BuildAsync(db, storeId, db.Employees.Where(e => e.Id == employeeId && e.StoreId == storeId), nowVn, span, ct);
        int present = days.Sum(d => d.Present), absent = days.Sum(d => d.Absent), late = days.Sum(d => d.Late);
        var total = present + absent;
        var worked = (Hours: days.Sum(d => d.Worked.Hours), Count: days.Sum(d => d.Worked.Count));
        return new AttendanceStatsDto
        {
            Period = period,
            TotalWorkDays = total,
            PresentDays = present,
            AbsentDays = absent,
            LateCheckIns = late,
            EarlyCheckOuts = days.Sum(d => d.EarlyLeave),
            AttendanceRate = total > 0 ? Math.Round(present * 100.0 / total, 2) : 0,
            PunctualityRate = present > 0 ? Math.Round((present - late) * 100.0 / present, 2) : 100,
            AverageWorkHours = (worked.Count > 0 ? worked.Hours / worked.Count : 0)
                .ToString("F1", System.Globalization.CultureInfo.InvariantCulture),
        };
    }

    sealed record DayRead(DateTime In, DateTime? Out, int Late, int Early, string ShiftName, TimeSpan? Start, TimeSpan? End);

    /// <summary>Giờ vào / ra, trễ / sớm và ca của một ngày công. <paramref name="now"/> ≠ null: ngày đang diễn ra.</summary>
    static DayRead ReadDay(ShiftAssignmentResolver shifts, Guid employeeId,
        List<(DateTime Time, AttendanceStates State)> list, DateTime? now)
    {
        var sorted = AttendanceReportRules.Dedup(list);
        var checkIn = sorted.Where(p => p.State == AttendanceStates.CheckIn).Select(p => (DateTime?)p.Time).FirstOrDefault()
            ?? sorted[0].Time;
        // Lượt ra cuối; máy không ghi loại vào / ra → lượt chấm cuối (nếu khác lượt vào).
        var checkOut = sorted.Where(p => p.State == AttendanceStates.CheckOut && p.Time > checkIn)
                .Select(p => (DateTime?)p.Time).LastOrDefault()
            ?? sorted.Where(p => p.Time > checkIn).Select(p => (DateTime?)p.Time).LastOrDefault();

        var mine = shifts.SalaryShiftsFor(employeeId);
        var fit = mine.Count == 0 ? null
            : ShiftMatchHelper.FindBestForCheckIn(mine, VnTimeHelper.AttendanceWallClock(checkIn).TimeOfDay);
        var day = shifts.DayLateEarly(employeeId, sorted);
        // Chưa có cặp vào–ra nào (đang làm, hoặc quên chấm ra): trễ xét theo giờ vào.
        var paired = AttendanceReportRules.PairPunches(sorted).Any(p => p.In.HasValue && p.Out.HasValue);
        var late = paired ? day.LateMinutes : fit?.EffectiveLateIn ?? 0;
        var early = checkOut == null ? 0 : day.EarlyMinutes;
        // Ngày đang diễn ra mà ca chưa hết: ra giữa ca (ăn trưa, giao hàng) chưa phải về sớm.
        if (now is DateTime n && fit != null)
        {
            var end = checkIn.Date + fit.Shift.EndTime;
            if (ShiftMatchHelper.IsOvernight(fit.Shift.StartTime, fit.Shift.EndTime)) end = end.AddDays(1);
            if (n < end) early = 0;
        }
        var label = fit?.Shift.Name
            ?? (shifts.SkipsLateEarly(employeeId) ? FreeModeLabel : mine.Count == 0 ? NoShiftLabel : OutsideShiftLabel);
        return new DayRead(checkIn, checkOut, late, early, label, fit?.Shift.StartTime, fit?.Shift.EndTime);
    }

    /// <summary>
    /// Ca của người chưa chấm công + mốc muộn nhất còn coi là «chưa tới giờ»: có lịch xếp ca → ca sớm nhất hôm đó;
    /// không có → ca trong thiết lập lương (gán nhiều ca thì chờ tới ca muộn nhất, vì chưa biết hôm nay làm ca nào);
    /// không biết ca nào → 08:30.
    /// </summary>
    static (string? Name, TimeSpan? Start, TimeSpan? End, TimeSpan Latest) ExpectedShift(
        ShiftAssignmentResolver shifts, IEnumerable<Sched> schedules, Guid employeeId, DateTime day)
    {
        var s = schedules.Where(x => x.Date == day && !x.IsDayOff && x.Start.HasValue).OrderBy(x => x.Start).FirstOrDefault();
        if (s != null) return (s.Name, s.Start, s.End, s.Start!.Value);
        var mine = shifts.SalaryShiftsFor(employeeId).OrderBy(c => c.StartTime).ToList();
        if (mine.Count == 0) return (null, null, null, ShiftAssignmentResolver.LegacyLateThreshold);
        return (mine.Count == 1 ? mine[0].Name : string.Join(" / ", mine.Select(c => c.Name)),
            mine[0].StartTime, mine.Count == 1 ? mine[0].EndTime : null, mine[^1].StartTime);
    }

    /// <summary>Lịch xếp ca của cả tuần đầu tới hết tuần này (bản ghi cũ lưu theo tài khoản → về đúng nhân viên).</summary>
    static async Task<ILookup<Guid, Sched>> LoadSchedulesAsync(ZKTecoDbContext db, Guid storeId, List<Emp> staff,
        DateTime start, DateTime today, CancellationToken ct)
    {
        var from = WeekStart(start);
        var to = WeekStart(today).AddDays(7);
        var empOf = staff.Where(e => e.UserId.HasValue).GroupBy(e => e.UserId!.Value).ToDictionary(g => g.Key, g => g.First().Id);
        foreach (var e in staff) empOf[e.Id] = e.Id;
        var keys = empOf.Keys.ToList();
        var rows = await db.WorkSchedules.AsNoTracking()
            .Where(w => w.StoreId == storeId && w.Deleted == null && w.Date >= from && w.Date < to && keys.Contains(w.EmployeeUserId))
            .Select(w => new
            {
                w.EmployeeUserId, w.Date, w.IsDayOff,
                Start = w.StartTime ?? (w.Shift != null ? w.Shift.StartTime : (TimeSpan?)null),
                End = w.EndTime ?? (w.Shift != null ? w.Shift.EndTime : (TimeSpan?)null),
                Name = w.Shift != null ? w.Shift.Name : null,
            })
            .ToListAsync(ct);
        return rows.ToLookup(r => empOf[r.EmployeeUserId], r => new Sched(r.Date.Date, r.IsDayOff, r.Start, r.End, r.Name));
    }

    /// <summary>
    /// Lượt chấm công theo (nhân viên, ngày công). Ghép người theo hồ sơ trên đúng máy đã chấm trước, rồi mới theo mã nhân viên /
    /// mã máy: hai máy có cùng một mã cho hai người khác nhau trước đây bị tính cho một người.
    /// </summary>
    static async Task<Dictionary<(Guid, DateTime), List<(DateTime Time, AttendanceStates State)>>> LoadPunchesAsync(
        ZKTecoDbContext db, Guid storeId, List<Emp> staff, DateTime start, DateTime today, WorkDayCut cut, CancellationToken ct)
    {
        var inScope = staff.Select(e => e.Id).ToHashSet();
        // Lấy cả hồ sơ của người ngoài phạm vi xem để không gán nhầm lượt chấm của họ cho người trùng mã.
        var deviceUsers = await db.DeviceUsers.AsNoTracking()
            .Where(u => u.EmployeeId != null && u.Deleted == null
                && db.Devices.Any(x => x.Id == u.DeviceId && x.StoreId == storeId))
            .Select(u => new { u.Id, u.DeviceId, u.Pin, EmployeeId = u.EmployeeId!.Value })
            .ToListAsync(ct);
        var byUser = deviceUsers.ToDictionary(u => u.Id, u => u.EmployeeId);
        var byDevicePin = new Dictionary<(Guid, string), Guid>();
        var byPin = new Dictionary<string, Guid>(StringComparer.OrdinalIgnoreCase);
        foreach (var u in deviceUsers.Where(u => !string.IsNullOrWhiteSpace(u.Pin)))
        {
            byDevicePin.TryAdd((u.DeviceId, u.Pin.Trim().ToLowerInvariant()), u.EmployeeId);
            if (inScope.Contains(u.EmployeeId)) byPin.TryAdd(u.Pin.Trim(), u.EmployeeId);
        }
        foreach (var e in staff.Where(e => e.Code.Length > 0)) byPin.TryAdd(e.Code.Trim(), e.Id);

        var loadTo = today.AddDays(1).Add(cut.Max);
        var rows = await db.AttendanceLogs.AsNoTracking()
            .Where(a => a.Device != null && a.Device.StoreId == storeId && a.AttendanceTime >= start && a.AttendanceTime < loadTo)
            .Select(a => new { a.DeviceId, a.EmployeeId, a.PIN, a.AttendanceTime, a.AttendanceState })
            .ToListAsync(ct);
        var map = new Dictionary<(Guid, DateTime), List<(DateTime, AttendanceStates)>>();
        foreach (var r in rows)
        {
            var pin = (r.PIN ?? "").Trim();
            Guid emp;
            if (!(r.EmployeeId is Guid du && byUser.TryGetValue(du, out emp))
                && !byDevicePin.TryGetValue((r.DeviceId, pin.ToLowerInvariant()), out emp)
                && !byPin.TryGetValue(pin, out emp)) continue;
            if (!inScope.Contains(emp)) continue;
            var day = cut.WorkDate(emp, r.AttendanceTime);
            if (day < start || day > today) continue;
            if (!map.TryGetValue((emp, day), out var list)) map[(emp, day)] = list = [];
            list.Add((r.AttendanceTime, r.AttendanceState));
        }
        return map;
    }
}
