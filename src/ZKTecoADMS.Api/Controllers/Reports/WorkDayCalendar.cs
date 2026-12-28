using Microsoft.EntityFrameworkCore;
using ZKTecoADMS.Application.Helpers;
using ZKTecoADMS.Application.Leaves;
using ZKTecoADMS.Domain.Enums;
using ZKTecoADMS.Infrastructure;
using ZKTecoADMS.Infrastructure.Helpers;

namespace ZKTecoADMS.Api.Controllers.Reports;

/// <summary>
/// «Ngày này nhân viên có phải đi làm không» — MỘT quy tắc cho mọi báo cáo công máy chủ (ngày / tháng / cá nhân /
/// phòng ban / chuyên cần / vắng). Trước đây mỗi báo cáo tự xét: chỉ báo cáo ngày biết lịch xếp ca nên ngày «Nghỉ»
/// trên lịch bị báo cáo tháng đếm vắng, còn người được xếp ca vào ngày nghỉ tuần mà không tới thì không ai báo vắng.
/// <list type="bullet">
/// <item>Ngày lễ (áp cho nhân viên) → nghỉ.</item>
/// <item>Có xếp ca ngày đó → phải đi làm, kể cả rơi vào ngày nghỉ tuần.</item>
/// <item>Lịch ghi «Nghỉ» (không kèm ca nào) → nghỉ.</item>
/// <item>Chưa xếp lịch ngày đó → theo ngày nghỉ tuần của thiết lập lương.</item>
/// </list>
/// </summary>
public sealed class WorkDayCalendar
{
    public sealed record Person(Guid Id, string? Code, Guid? UserId);

    public sealed record LeaveRow(DateTime Start, DateTime End, bool IsHalfShift, bool CountAsWork)
    {
        public bool Covers(DateTime day) => Start.Date <= day.Date && End.Date >= day.Date;
    }

    readonly Dictionary<(Guid, DateTime), bool> _dayOffBySchedule;
    readonly Dictionary<(Guid, DateTime), TimeSpan> _firstStart;
    readonly ILookup<Guid, LeaveRow> _leaves;
    readonly HolidayCalendar _holidays;
    readonly Dictionary<Guid, string?> _codes;
    readonly ShiftAssignmentResolver? _shifts;
    readonly TimeSpan _now;

    public WeeklyOffCalendar WeeklyOff { get; }
    public HolidayCalendar Holidays => _holidays;

    /// <summary>Hôm nay theo giờ Việt Nam — ngày sau hôm nay chưa thể gọi là vắng.</summary>
    public DateTime Today { get; }

    WorkDayCalendar(Dictionary<(Guid, DateTime), bool> dayOffBySchedule, Dictionary<(Guid, DateTime), TimeSpan> firstStart,
        ILookup<Guid, LeaveRow> leaves, HolidayCalendar holidays, WeeklyOffCalendar weeklyOff, Dictionary<Guid, string?> codes,
        ShiftAssignmentResolver? shifts, DateTime nowVn)
    {
        _dayOffBySchedule = dayOffBySchedule;
        _firstStart = firstStart;
        _leaves = leaves;
        _holidays = holidays;
        WeeklyOff = weeklyOff;
        _codes = codes;
        _shifts = shifts;
        Today = nowVn.Date;
        _now = nowVn.TimeOfDay;
    }

    /// <param name="shifts">Ca gán trong thiết lập lương — cần cho <see cref="IsDue"/> với người không xếp lịch hôm nay.</param>
    /// <param name="nowVn">Giờ Việt Nam lúc xem (test); bỏ trống = bây giờ.</param>
    public static async Task<WorkDayCalendar> LoadAsync(ZKTecoDbContext db, Guid storeId, IEnumerable<Person> people,
        DateTime from, DateTime to, CancellationToken ct = default, ShiftAssignmentResolver? shifts = null, DateTime? nowVn = null)
    {
        var list = people.DistinctBy(p => p.Id).ToList();
        var ids = list.Select(p => p.Id).ToList();
        var f = from.Date;
        var toEx = to.Date.AddDays(1);

        var schedules = await db.WorkSchedules.AsNoTracking()
            .Where(ws => ws.StoreId == storeId && ws.Deleted == null
                && ws.Date >= f && ws.Date < toEx && ids.Contains(ws.EmployeeUserId))
            .Select(ws => new
            {
                ws.EmployeeUserId, ws.Date, ws.IsDayOff,
                Start = ws.StartTime ?? (ws.Shift != null ? ws.Shift.StartTime : (TimeSpan?)null),
            })
            .ToListAsync(ct);
        var dayOff = schedules
            .GroupBy(s => (s.EmployeeUserId, s.Date.Date))
            .ToDictionary(g => g.Key, g => g.All(s => s.IsDayOff));
        var firstStart = schedules
            .Where(s => !s.IsDayOff && s.Start.HasValue)
            .GroupBy(s => (s.EmployeeUserId, s.Date.Date))
            .ToDictionary(g => g.Key, g => g.Min(s => s.Start!.Value));

        return new WorkDayCalendar(dayOff, firstStart,
            await LoadLeavesAsync(db, storeId, list, f, to.Date, ct),
            await HolidayCalendar.LoadAsync(db, storeId, ct),
            await WeeklyOffCalendar.LoadAsync(db, ids, to, ct),
            list.ToDictionary(p => p.Id, p => p.Code),
            shifts, nowVn ?? VnTimeHelper.NowVn());
    }

    /// <summary>
    /// Đơn nghỉ đã duyệt chạm [from, to], xếp theo Employee.Id. Đơn tạo hộ người không có tài khoản cũng về đúng
    /// nhân viên (xem <see cref="LeaveOwner"/>).
    /// </summary>
    public static async Task<ILookup<Guid, LeaveRow>> LoadLeavesAsync(ZKTecoDbContext db, Guid storeId,
        IReadOnlyCollection<Person> people, DateTime from, DateTime to, CancellationToken ct = default)
    {
        var ids = people.Select(p => p.Id).ToList();
        var byUser = people.Where(p => p.UserId.HasValue)
            .GroupBy(p => p.UserId!.Value).ToDictionary(g => g.Key, g => g.First().Id);
        var f = from.Date;
        var toEx = to.Date.AddDays(1);
        var rows = await db.Leaves.AsNoTracking()
            .Where(l => l.StoreId == storeId && l.Deleted == null && l.Status == LeaveStatus.Approved
                && l.StartDate < toEx && l.EndDate >= f)
            .Where(LeaveOwner.In(ids, byUser.Keys.ToList()))
            .Select(l => new { l.EmployeeId, l.EmployeeUserId, l.StartDate, l.EndDate, l.IsHalfShift, l.CountAsWork })
            .ToListAsync(ct);
        return rows
            .Select(l => (Emp: LeaveOwner.EmployeeIdOf(l.EmployeeId, l.EmployeeUserId, byUser),
                Row: new LeaveRow(l.StartDate, l.EndDate, l.IsHalfShift, l.CountAsWork)))
            .Where(x => x.Emp.HasValue)
            .ToLookup(x => x.Emp!.Value, x => x.Row);
    }

    public bool HasSchedule(Guid employeeId, DateTime day) => _dayOffBySchedule.ContainsKey((employeeId, day.Date));

    /// <summary>Lịch xếp ca ghi «Nghỉ» ngày đó (không kèm ca nào).</summary>
    public bool IsScheduledOff(Guid employeeId, DateTime day) =>
        _dayOffBySchedule.TryGetValue((employeeId, day.Date), out var off) && off;

    public bool IsHoliday(Guid employeeId, DateTime day) =>
        _holidays.IsHolidayFor(day, employeeId, _codes.GetValueOrDefault(employeeId));

    /// <summary>Ngày nghỉ của nhân viên: theo lịch xếp ca nếu ngày đó có lịch, không thì theo ngày nghỉ tuần.</summary>
    public bool IsDayOff(Guid employeeId, DateTime day) =>
        _dayOffBySchedule.TryGetValue((employeeId, day.Date), out var off) ? off : WeeklyOff.IsWeeklyOff(employeeId, day);

    public bool IsWorkingDay(Guid employeeId, DateTime day) => !IsDayOff(employeeId, day) && !IsHoliday(employeeId, day);

    /// <summary>
    /// Đã tới lúc phải có mặt chưa: ngày đã qua → rồi; ngày sau → chưa; hôm nay → khi đã qua giờ vào ca (cùng mốc «chưa tới
    /// giờ» với Tổng quan). Trước đây các báo cáo tính cả hôm nay từ 0 giờ: sáng sớm mở ra thấy cả cửa hàng «Vắng không phép».
    /// </summary>
    public bool IsDue(Guid employeeId, DateTime day)
    {
        if (day.Date != Today) return day.Date < Today;
        TimeSpan? scheduled = _firstStart.TryGetValue((employeeId, Today), out var start) ? start : null;
        return _now > (_shifts?.LatestStart(employeeId, scheduled) ?? scheduled ?? ShiftAssignmentResolver.LegacyLateThreshold);
    }

    /// <summary>Ngày tính vào mẫu số «tới nay»: đã tới giờ, hoặc hôm nay mà đã chấm công / đang nghỉ «vẫn tính công».</summary>
    public bool CountsSoFar(Guid employeeId, DateTime day, bool hasPunch) =>
        IsDue(employeeId, day) || (day.Date == Today && (hasPunch || OnLeaveCountedAsWork(employeeId, day)));

    public IEnumerable<LeaveRow> LeavesOf(Guid employeeId) => _leaves[employeeId];

    /// <summary>Nghỉ phép cả ngày đã duyệt (kể cả đơn «vẫn tính công») → không phải vắng.</summary>
    public bool OnFullLeave(Guid employeeId, DateTime day) =>
        _leaves[employeeId].Any(l => !l.IsHalfShift && l.Covers(day));

    /// <summary>Đơn nghỉ cả ngày được duyệt «vẫn tính công» (đi công tác, học việc…): không chấm công vẫn là một ngày công.</summary>
    public bool OnLeaveCountedAsWork(Guid employeeId, DateTime day) =>
        _leaves[employeeId].Any(l => l.CountAsWork && !l.IsHalfShift && l.Covers(day));
}

/// <summary>
/// Mốc cắt ngày công của từng nhân viên: «Giờ kết thúc ngày» của cửa hàng, hoặc giờ tan ca đêm + 3 giờ của người được
/// gán ca qua đêm — lấy mốc muộn hơn (giống bảng tổng hợp công trên app). Trước đây cửa hàng chưa đặt giờ kết thúc ngày
/// thì ca 22:00–06:00 bị báo cáo máy chủ cắt làm hai ngày: thừa một ngày công, sai giờ làm, sai đi trễ.
/// </summary>
public sealed class WorkDayCut
{
    readonly TimeSpan _store;
    readonly Dictionary<Guid, TimeSpan> _byEmployee;

    WorkDayCut(TimeSpan store, Dictionary<Guid, TimeSpan> byEmployee)
    {
        _store = store;
        _byEmployee = byEmployee;
        Max = byEmployee.Count == 0 ? store : byEmployee.Values.Append(store).Max();
    }

    /// <summary>Mốc muộn nhất — để tải dư chấm công của sáng hôm sau rồi mới xếp về đúng ngày.</summary>
    public TimeSpan Max { get; }

    public static WorkDayCut Create(TimeSpan storeDayEnd, ShiftAssignmentResolver shifts, IEnumerable<Guid> employeeIds)
    {
        var map = new Dictionary<Guid, TimeSpan>();
        foreach (var id in employeeIds.Distinct())
        {
            var tail = OvernightDayEnd.For(shifts.AssignedFor(id)
                .Where(c => !ShiftAssignmentResolver.IsOvertimeShiftType(c.ShiftType))
                .Select(c => (c.StartTime, c.EndTime)));
            if (tail > storeDayEnd) map[id] = tail;
        }
        return new WorkDayCut(storeDayEnd, map);
    }

    public static async Task<WorkDayCut> LoadAsync(ZKTecoDbContext db, Guid storeId, ShiftAssignmentResolver shifts,
        IEnumerable<Guid> employeeIds, CancellationToken ct = default) =>
        Create(await AppSettingsOperationalHelper.ResolveDayEndTimeAsync(db, storeId, ct) ?? TimeSpan.Zero, shifts, employeeIds);

    public TimeSpan For(Guid employeeId) => _byEmployee.TryGetValue(employeeId, out var t) ? t : _store;

    /// <summary>Ngày công của một lượt chấm.</summary>
    public DateTime WorkDate(Guid employeeId, DateTime punch) => ReportHelpers.AttendanceWorkDate(punch, For(employeeId));
}
