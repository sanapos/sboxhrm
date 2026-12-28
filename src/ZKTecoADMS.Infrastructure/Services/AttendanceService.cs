using Microsoft.EntityFrameworkCore;
using Microsoft.Extensions.Logging;
using ZKTecoADMS.Application.Helpers;
using ZKTecoADMS.Application.Interfaces;
using ZKTecoADMS.Application.Leaves;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Domain.Enums;
using ZKTecoADMS.Domain.Repositories;

namespace ZKTecoADMS.Infrastructure.Services;


public class AttendanceService(
    IRepository<Attendance> attendanceRepository,
    IRepository<Device> deviceRepository,
    IRepository<DeviceUser> employeeRepository,
    IRepository<Shift> shiftRepository,
    IRepository<WorkSchedule> workScheduleRepository,
    IRepository<PenaltySetting> penaltySettingRepository,
    IRepository<Employee> employeeEntityRepository,
    IRepository<PenaltyTicket> penaltyTicketRepository,
    IRepository<EmployeeBenefit> employeeBenefitRepository,
    IRepository<ShiftTemplate> shiftTemplateRepository,
    IRepository<AppSettings> appSettingsRepository,
    IRepository<Leave> leaveRepository,
    IRepository<ShiftSalaryLevel> shiftSalaryLevelRepository,
    IRepository<Holiday> holidayRepository,
    ILogger<AttendanceService> logger
)
    : IAttendanceService
{
    /// <summary>
    /// Benefit.AttendanceMode = "Chấm 2 lần bất kỳ trong ngày": bỏ qua ca,
    /// không phạt đi trễ/về sớm — công được tính riêng ở client (shift_records_calculator.dart).
    /// Phải khớp <c>kFreeTwoPunchAttendanceMode</c> bên Flutter.
    /// </summary>
    private const string FreeTwoPunchAttendanceMode = "free2";

    /// <summary>
    /// Benefit.AttendanceMode = "Chấm vào 1 lần/ca": vẫn phạt đi trễ theo giờ bắt đầu ca;
    /// không phạt về sớm (giờ ra = hết ca). Khớp <c>kOncePerShiftAttendanceMode</c> Flutter.
    /// </summary>
    private const string OncePerShiftAttendanceMode = "once";

    /// <summary>
    /// Alias UI «Chấm vào» — cùng ngữ nghĩa once. Khớp <c>kCheckInOnlyAttendanceMode</c> Flutter.
    /// </summary>
    private const string CheckInOnlyAttendanceMode = "checkin";

    /// <summary>
    /// Chỉ chấm ra: phạt về sớm, không phạt đi trễ / quên chấm. Khớp <c>kCheckOutOnlyAttendanceMode</c>.
    /// </summary>
    private const string CheckOutOnlyAttendanceMode = "checkout";

    /// <summary>
    /// Ca nguyên ngày (~24h): vào ngày N → ra ngày N+1 = 1 công. Công/trễ/sớm tính ở Flutter
    /// (<c>kFullDayShiftAttendanceMode</c>); server bỏ phạt theo day_end_time (dễ lệch cặp).
    /// </summary>
    private const string FullDayShiftAttendanceMode = "fullday";

    private static bool IsOncePerShiftMode(string? mode) =>
        string.Equals(mode, OncePerShiftAttendanceMode, StringComparison.OrdinalIgnoreCase)
        || string.Equals(mode, CheckInOnlyAttendanceMode, StringComparison.OrdinalIgnoreCase);

    private static bool IsCheckOutOnlyMode(string? mode) =>
        string.Equals(mode, CheckOutOnlyAttendanceMode, StringComparison.OrdinalIgnoreCase);

    /// <summary>once / checkin / checkout — đủ 1 lần chấm/ca, không tạo ForgotCheck In/Out.</summary>
    private static bool IsSinglePunchAttendanceMode(string? mode) =>
        IsOncePerShiftMode(mode) || IsCheckOutOnlyMode(mode);

    /// <summary>
    /// «Chấm bất kỳ trong ca»: một lần chấm trong khung ca = đủ ca — không đi trễ / về sớm / quên chấm.
    /// Khớp <c>kAnyPunchInShiftAttendanceMode</c> Flutter.
    /// </summary>
    private const string AnyPunchInShiftAttendanceMode = "any";

    private static bool IsClientGroupedAttendanceMode(string? mode) =>
        string.Equals(mode, FreeTwoPunchAttendanceMode, StringComparison.OrdinalIgnoreCase)
        || string.Equals(mode, FullDayShiftAttendanceMode, StringComparison.OrdinalIgnoreCase)
        || string.Equals(mode, AnyPunchInShiftAttendanceMode, StringComparison.OrdinalIgnoreCase);

    public async Task<IEnumerable<Attendance>> GetAttendanceByDeviceAsync(
        Guid deviceId, DateTime? startDate, DateTime? endDate)
    {
        return await attendanceRepository.GetAllAsync(
            a => a.DeviceId == deviceId && a.AttendanceTime.Date >= startDate && a.AttendanceTime.Date <= endDate,
            orderBy: query => query.OrderByDescending(a => a.AttendanceTime.Date)
        );
    }

    public async Task<IEnumerable<Attendance>> GetAttendanceByEmployeeAsync(
        Guid deviceId, Guid employeeId, DateTime? startDate, DateTime? endDate)
    {
        return await attendanceRepository.GetAllAsync(
            a => a.DeviceId == deviceId && a.AttendanceTime.Date >= startDate && a.AttendanceTime.Date <= endDate && a.EmployeeId == employeeId,
            orderBy: query => query.OrderByDescending(a => a.AttendanceTime.Date)
        );    }

    public async Task<bool> LogExistsAsync(Guid deviceId, string pin, DateTime attendanceTime)
    {
        return await attendanceRepository.ExistsAsync(a => 
            a.DeviceId == deviceId && 
            a.PIN == pin && 
            a.AttendanceTime == attendanceTime);
    }

    public async Task<List<Attendance>> CreateAttendancesAsync(IEnumerable<Attendance> attendances)
    {
        var list = attendances.ToList();
        if (list.Count == 0)
        {
            return new List<Attendance>();
        }

        static string Key(Attendance a) =>
            $"{a.DeviceId}|{a.PIN}|{a.AttendanceTime:yyyy-MM-dd HH:mm:ss}";

        var seen = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        var candidates = new List<Attendance>();
        foreach (var a in list)
        {
            if (seen.Add(Key(a)))
            {
                candidates.Add(a);
            }
        }

        if (candidates.Count == 0)
        {
            return new List<Attendance>();
        }

        var toInsert = new List<Attendance>();
        foreach (var deviceGroup in candidates.GroupBy(c => c.DeviceId))
        {
            var deviceId = deviceGroup.Key;
            var pins = deviceGroup.Select(c => c.PIN).Distinct().ToList();
            var minTime = deviceGroup.Min(c => c.AttendanceTime)
                .AddSeconds(-AttendanceLogResolveHelper.NearDuplicateWindowSeconds);
            var maxTime = deviceGroup.Max(c => c.AttendanceTime)
                .AddSeconds(AttendanceLogResolveHelper.NearDuplicateWindowSeconds);

            var existing = (await attendanceRepository.GetAllAsync(
                a => a.DeviceId == deviceId
                     && pins.Contains(a.PIN)
                     && a.AttendanceTime >= minTime
                     && a.AttendanceTime <= maxTime)).ToList();

            var existingKeys = existing
                .Select(a => $"{a.PIN}|{a.AttendanceTime:yyyy-MM-dd HH:mm:ss}")
                .ToHashSet(StringComparer.OrdinalIgnoreCase);

            var acceptedOnDevice = new List<Attendance>(existing);

            foreach (var att in deviceGroup.OrderBy(a => a.AttendanceTime))
            {
                var pinTimeKey = $"{att.PIN}|{att.AttendanceTime:yyyy-MM-dd HH:mm:ss}";
                if (existingKeys.Contains(pinTimeKey))
                    continue;
                if (AttendanceLogResolveHelper.IsNearDuplicateOfExisting(att, acceptedOnDevice))
                    continue;

                toInsert.Add(att);
                acceptedOnDevice.Add(att);
                existingKeys.Add(pinTimeKey);
            }
        }

        if (toInsert.Count == 0)
        {
            logger.LogInformation(
                "CreateAttendancesAsync: all {Count} rows were duplicates (skipped insert)",
                list.Count);
            return toInsert;
        }

        if (toInsert.Count < list.Count)
        {
            logger.LogInformation(
                "CreateAttendancesAsync: inserting {Insert} of {Total} rows ({Skipped} duplicates skipped)",
                toInsert.Count, list.Count, list.Count - toInsert.Count);
        }

        await attendanceRepository.AddRangeAsync(toInsert);
        return toInsert;
    }

    public async Task<bool> UpdateShiftAttendancesAsync(IEnumerable<Attendance> attendances, Device device)
    {
        var attendanceList = attendances.OrderBy(a => a.AttendanceTime).ToList();
        if (attendanceList.Count == 0) return true;

        // Người dùng máy của đúng các PIN trong lô (một truy vấn) — trước đây mỗi lượt chấm nạp mọi người dùng trên máy.
        // Không có chỉ mục duy nhất (DeviceId, Pin): 2 dòng trùng PIN (đồng bộ lặp / sửa tay) trước đây làm ToDictionary
        // ném lỗi → cả lô chấm công không được xử lý ca / phạt. Trùng thì lấy dòng có gắn nhân viên, mới cập nhật nhất.
        var batchPins = attendanceList.Select(a => a.PIN).Distinct().ToList();
        var deviceUsers = (await employeeRepository.GetAllAsync(
            filter: e => e.DeviceId == device.Id && batchPins.Contains(e.Pin)
        ))
            .GroupBy(e => e.Pin)
            .ToDictionary(g => g.Key, g => g
                .OrderByDescending(e => e.EmployeeId != null)
                .ThenByDescending(e => e.UpdatedAt ?? e.CreatedAt)
                .First());
        // Attendance.EmployeeId = DeviceUser.Id — tra theo id trước (có thể là DeviceUser của MÁY KHÁC: chấm qua điện
        // thoại dùng hồ sơ máy chấm công của nhân viên). Trước đây chỉ tra PIN trên máy đang xử lý → nhân viên có trên
        // máy ZK chấm bằng điện thoại không bao giờ bị xét trễ / sớm, hoặc trùng PIN với người khác thì phạt nhầm.
        var linkedDeviceUserIds = attendanceList.Where(a => a.EmployeeId.HasValue).Select(a => a.EmployeeId!.Value)
            .Distinct().ToList();
        var deviceUsersById = linkedDeviceUserIds.Count == 0
            ? new Dictionary<Guid, DeviceUser>()
            : (await employeeRepository.GetAllAsync(filter: e => linkedDeviceUserIds.Contains(e.Id)))
                .ToDictionary(e => e.Id);
        DeviceUser? DeviceUserOf(Attendance a) =>
            a.EmployeeId is Guid duId && deviceUsersById.TryGetValue(duId, out var byId) ? byId
            : deviceUsers.TryGetValue(a.PIN, out var byPin) ? byPin : null;

        // Pre-load PenaltySetting for this store; auto-create defaults if missing.
        var penaltySetting = await EnsurePenaltySettingAsync(device.StoreId);

        // Load store's day_end_time to correctly determine logical working date for overnight shifts.
        // E.g. if day_end_time = 05:00, a punch at 03:00 May 3 belongs to the working day May 2.
        var dayEndSetting = await appSettingsRepository.GetSingleAsync(
            s => s.StoreId == device.StoreId && s.Key == "day_end_time"
        );
        var storesDayEnd = TimeSpan.Zero;
        if (dayEndSetting?.Value != null && TimeSpan.TryParse(dayEndSetting.Value, out var parsedDayEnd))
            storesDayEnd = parsedDayEnd;

        // Collect unique dates and employee IDs for batch loading
        var pins = attendanceList.Select(a => a.PIN).Distinct().ToList();
        var employeeIds = attendanceList
            .Select(DeviceUserOf)
            .Where(du => du?.EmployeeId != null)
            .Select(du => du!.EmployeeId!.Value)
            .Distinct()
            .ToList();

        // Compute logical dates: for overnight shifts, a punch before day_end_time
        // belongs to the PREVIOUS calendar day.
        var dates = attendanceList.Select(a => GetLogicalDate(a.AttendanceTime, storesDayEnd)).Distinct().ToList();
        var minDate = dates.Min();
        var maxDate = dates.Max();

        // Pre-load WorkSchedules for all relevant employees and dates
        var schedules = (await workScheduleRepository.GetAllAsync(
            filter: ws => employeeIds.Contains(ws.EmployeeUserId)
                && ws.Date.Date >= minDate && ws.Date.Date <= maxDate
                && ws.Deleted == null
                && ws.StoreId == device.StoreId,
            includeProperties: ["Shift"]
        )).ToList();
        var schedulesByEmployeeDate = schedules
            .GroupBy(ws => (ws.EmployeeUserId, ws.Date.Date))
            // Giữ cả dòng «Ngày nghỉ»: trước đây lọc bỏ nên ngày chỉ có dòng nghỉ thành «chưa xếp lịch» → vẫn bị phạt vắng.
            .ToDictionary(g => g.Key, g => g.ToList());

        // Pre-load Employees for ApplicationUserId lookup
        var employees = (await employeeEntityRepository.GetAllAsync(
            filter: e => employeeIds.Contains(e.Id)
        )).ToDictionary(e => e.Id, e => e);

        // Pre-load existing PenaltyTickets to avoid duplicate auto-creation per (employee, date, type)
        // and to compute next sequential TicketCode per day.
        // Từ đầu tháng của ngày sớm nhất: đếm tái phạm trong tháng cần cả phiếu các ngày trước (trước đây chỉ nạp
        // đúng các ngày trong lô → chấm mobile từng lần không bao giờ thấy lần vi phạm trước, không cộng tái phạm).
        // Tới maxDate + 1: ngày công ca nguyên ngày là ngày lịch của lần vào, có thể sau ngày logic.
        var ticketWindowStart = new DateTime(minDate.Year, minDate.Month, 1);
        var ticketWindowEnd = maxDate.AddDays(1);
        var existingTickets = (await penaltyTicketRepository.GetAllAsync(
            filter: t => employeeIds.Contains(t.EmployeeId)
                && t.ViolationDate >= ticketWindowStart
                && t.ViolationDate <= ticketWindowEnd
        )).ToList();

        // Pre-load store-wide ticket sequence for current day window so we can generate
        // sequential TicketCode (PP-YYYYMMDD-XXXX) without N+1 round-trips.
        // Số lớn nhất trong mã (không phải số phiếu): xóa một phiếu chờ duyệt ở giữa ngày thì đếm + 1 ra mã của phiếu
        // còn hiệu lực → trùng chỉ mục duy nhất, lỗi cả lượt xử lý chấm công.
        var ticketCountsByDate = (await penaltyTicketRepository.GetAllAsync(
            filter: t => t.StoreId == device.StoreId
                && t.ViolationDate >= minDate
                && t.ViolationDate <= ticketWindowEnd
        )).GroupBy(t => t.ViolationDate.Date)
          .ToDictionary(g => g.Key, g => (int)Math.Max(g.Count(),
              DocCodeSeq.Max(g.Select(t => t.TicketCode), $"PP-{g.Key:yyyyMMdd}-")));

        // Pre-load Benefits (SalaryProfile) for fallback when WorkSchedule is missing.
        // The "Tổng hợp theo ca" tab uses these to determine shift assignment.
        var employeeBenefits = (await employeeBenefitRepository.GetAllAsync(
            filter: eb => employeeIds.Contains(eb.EmployeeId)
                && eb.EffectiveDate <= maxDate
                && (eb.EndDate == null || eb.EndDate >= minDate),
            includeProperties: ["Benefit"]
        )).GroupBy(eb => eb.EmployeeId)
          .ToDictionary(g => g.Key, g => g.OrderByDescending(x => x.EffectiveDate).First());

        // Pre-load ShiftTemplates for this store, indexed by normalized name.
        var storeShiftTemplates = (await shiftTemplateRepository.GetAllAsync(
            filter: st => st.StoreId == device.StoreId && st.IsActive
        )).ToList();
        var shiftTemplatesByName = storeShiftTemplates
            .GroupBy(st => NormalizeShiftName(st.Name))
            .ToDictionary(g => g.Key, g => g.First());

        // Ca gán qua «Mức lương ca» (ShiftSalaryLevel.EmployeeIds) — cùng với «shifts:» của mẫu lương
        // là nguồn ca duy nhất để tính đi trễ / về sớm (không theo lịch xếp ca).
        var levelShiftsByEmployee = await LoadLevelShiftsAsync(device.StoreId, employeeIds, storeShiftTemplates);

        // Đơn nghỉ đã duyệt (cả nửa ca): ngày có phép thì không phạt đi trễ / về sớm — trước đây phép nửa ca chiều
        // về lúc 12h vẫn bị lập phiếu «về sớm» (chỉ phạt cuối ngày mới xét đơn nghỉ).
        var leaveWindowEnd = maxDate.AddDays(1);
        var approvedLeavesForPunch = (await leaveRepository.GetAllAsync(
            filter: l => l.StoreId == device.StoreId
                && l.Status == LeaveStatus.Approved
                && l.EndDate.Date >= minDate
                && l.StartDate.Date <= leaveWindowEnd
        )).ToList();

        // Lượt vào đầu / ra cuối của từng ca, xét trên MỌI lượt chấm của nhân viên (mọi máy, cả điện thoại), rồi hủy phiếu
        // trễ / sớm lập từ lượt không còn là lượt đầu / cuối (quay lại làm tiếp, máy khác gửi bù lượt sớm hơn).
        var rolesByEmployee = await LoadPunchRolesAsync(employeeIds, minDate, maxDate, storesDayEnd,
            employeeBenefits, shiftTemplatesByName, levelShiftsByEmployee, existingTickets);

        foreach (var attendance in attendanceList)
        {
            if (attendance.EmployeeId == null)
            {
                logger.LogWarning("{DeviceSN}:Attendance with ID {AttendanceId} has no associated EmployeeId.", device.SerialNumber, attendance.Id);
                continue;
            }

            var employeeUser = DeviceUserOf(attendance);
            if (employeeUser == null)
            {
                logger.LogWarning("{DeviceSN}:No employee found for Attendance ID {AttendanceId} with PIN {PIN}.", device.SerialNumber, attendance.Id, attendance.PIN);
                continue;
            }

            try
            {
                await ProcessPenaltyForAttendanceBatchAsync(attendance, employeeUser, device,
                    penaltySetting, employees,
                    existingTickets, ticketCountsByDate,
                    employeeBenefits, shiftTemplatesByName, levelShiftsByEmployee, storesDayEnd,
                    approvedLeavesForPunch, rolesByEmployee);
            }
            catch (Exception ex)
            {
                logger.LogError(ex, "{DeviceSN}:Error processing penalty for Attendance {AttendanceId}", device.SerialNumber, attendance.Id);
            }
        }

        try
        {
            await ProcessDayCompletionPenaltiesAsync(device, employeeIds, dates, minDate, maxDate,
                penaltySetting, schedulesByEmployeeDate, employees, existingTickets, ticketCountsByDate,
                employeeBenefits, shiftTemplatesByName, storesDayEnd);
        }
        catch (Exception ex)
        {
            logger.LogError(ex, "{DeviceSN}: Error processing day-completion penalties", device.SerialNumber);
        }

        return true;
    }

    /// <summary>
    /// Returns the logical working date for a punch: if the punch falls before the store's
    /// day_end_time cutoff (e.g. 05:00), it belongs to the PREVIOUS calendar day.
    /// </summary>
    private async Task<PenaltySetting> EnsurePenaltySettingAsync(Guid? storeId)
    {
        if (!storeId.HasValue)
            return new PenaltySetting();

        var setting = await penaltySettingRepository.GetSingleAsync(
            filter: ps => ps.StoreId == storeId);
        if (setting != null)
            return setting;

        setting = new PenaltySetting { StoreId = storeId };
        return await penaltySettingRepository.AddAsync(setting);
    }

    private static DateTime GetLogicalDate(DateTime punchTime, TimeSpan storesDayEnd)
    {
        var vnTime = ToVietnamLocal(punchTime);
        if (storesDayEnd > TimeSpan.Zero && vnTime.TimeOfDay < storesDayEnd)
            return vnTime.Date.AddDays(-1);
        return vnTime.Date;
    }

    private static DateTime ToVietnamLocal(DateTime punchTime)
        => VnTimeHelper.AttendanceWallClock(punchTime);

    private static TimeSpan GetPunchTimeOfDay(DateTime punchTime)
        => ToVietnamLocal(punchTime).TimeOfDay;

    /// <summary>Ca gán qua «Mức lương ca»: EmployeeIds (JSON) của mức lương → ca đang dùng của cửa hàng.</summary>
    private async Task<Dictionary<Guid, List<ShiftTemplate>>> LoadLevelShiftsAsync(
        Guid? storeId, IReadOnlyCollection<Guid> employeeIds, IReadOnlyCollection<ShiftTemplate> storeShiftTemplates)
    {
        var result = new Dictionary<Guid, List<ShiftTemplate>>();
        if (employeeIds.Count == 0 || storeShiftTemplates.Count == 0) return result;
        var templateIds = storeShiftTemplates.Select(t => t.Id).ToList();
        var templatesById = storeShiftTemplates.ToDictionary(t => t.Id);
        var levels = await shiftSalaryLevelRepository.GetAllAsync(
            filter: l => templateIds.Contains(l.ShiftTemplateId) && (l.StoreId == storeId || l.StoreId == null));
        var empSet = employeeIds.ToHashSet();
        foreach (var lvl in levels)
        {
            if (string.IsNullOrWhiteSpace(lvl.EmployeeIds)) continue;
            List<string>? ids = null;
            try { ids = System.Text.Json.JsonSerializer.Deserialize<List<string>>(lvl.EmployeeIds); } catch { /* JSON lỗi */ }
            foreach (var raw in ids ?? [])
            {
                if (!Guid.TryParse(raw, out var emp) || !empSet.Contains(emp)) continue;
                if (!templatesById.TryGetValue(lvl.ShiftTemplateId, out var st)) continue;
                if (!result.TryGetValue(emp, out var list)) result[emp] = list = [];
                if (list.All(x => x.Id != st.Id)) list.Add(st);
            }
        }
        return result;
    }

    private async Task<Dictionary<Guid, ShiftPunchRoles.Result>> LoadPunchRolesAsync(
        List<Guid> employeeIds, DateTime minDate, DateTime maxDate, TimeSpan storesDayEnd,
        Dictionary<Guid, EmployeeBenefit> employeeBenefits,
        Dictionary<string, ShiftTemplate> shiftTemplatesByName,
        Dictionary<Guid, List<ShiftTemplate>> levelShiftsByEmployee,
        List<PenaltyTicket> existingTickets)
    {
        var result = new Dictionary<Guid, ShiftPunchRoles.Result>();
        // Ca nguyên ngày tự ghép cặp; free2 / any không phạt trễ sớm.
        var targets = employeeIds.Where(id => employeeBenefits.TryGetValue(id, out var eb)
            && !IsClientGroupedAttendanceMode(eb.Benefit?.AttendanceMode)
            && !string.Equals(eb.Benefit?.AttendanceMode, FullDayShiftAttendanceMode, StringComparison.OrdinalIgnoreCase)).ToList();
        if (targets.Count == 0) return result;

        var employeeByUser = (await employeeRepository.GetAllAsync(
                du => du.EmployeeId.HasValue && targets.Contains(du.EmployeeId.Value)))
            .ToDictionary(du => du.Id, du => du.EmployeeId!.Value);
        var userIds = employeeByUser.Keys.ToList();
        var from = minDate.AddDays(-1);
        var to = maxDate.AddDays(3);
        var punches = (await attendanceRepository.GetAllAsync(
                a => a.EmployeeId.HasValue && userIds.Contains(a.EmployeeId.Value)
                     && a.AttendanceTime >= from && a.AttendanceTime < to))
            .Select(a => (a.Id, Employee: employeeByUser[a.EmployeeId!.Value], At: ToVietnamLocal(a.AttendanceTime),
                Main: IsShiftPunchState(a.AttendanceState)))
            .ToLookup(x => x.Employee);

        foreach (var employeeId in targets)
        {
            // Như app: lượt đi ăn / nghỉ giữa ca không phải vào ra ca (trừ khi máy chỉ gửi toàn trạng thái đó).
            var mine = punches[employeeId].ToList();
            if (mine.Any(x => x.Main)) mine = mine.Where(x => x.Main).ToList();
            levelShiftsByEmployee.TryGetValue(employeeId, out var levelShifts);

            ShiftPunchRoles.Slot? Match(DateTime at, AttendanceStates state) =>
                ResolveFallbackShift(employeeId, GetLogicalDate(at, storesDayEnd), at.TimeOfDay, state,
                    employeeBenefits, shiftTemplatesByName, levelShifts) is { } m
                    ? new ShiftPunchRoles.Slot(m.start, m.end) : null;

            var roles = ShiftPunchRoles.Classify(mine.Select(x => x.At),
                at => (Match(at, AttendanceStates.CheckIn), Match(at, AttendanceStates.CheckOut)),
                IsCheckOutOnlyMode(employeeBenefits[employeeId].Benefit?.AttendanceMode));
            result[employeeId] = roles;

            var timeById = mine.ToDictionary(x => x.Id, x => x.At);
            foreach (var ticket in existingTickets.Where(t => t.EmployeeId == employeeId
                         && t.Status == PenaltyTicketStatus.Pending
                         && (t.Type is PenaltyTicketType.Late or PenaltyTicketType.EarlyLeave)
                         && AutoPenaltyTickets.IsAuto(t)).ToList())
            {
                if (ticket.AttendanceId is not Guid punchId || !timeById.TryGetValue(punchId, out var at)
                    || at < minDate || at >= maxDate.AddDays(2)) continue;
                var stillCounts = ticket.Type == PenaltyTicketType.Late ? roles.Arrivals.Contains(at) : roles.Departures.Contains(at);
                if (stillCounts) continue;
                ticket.Status = PenaltyTicketStatus.Cancelled;
                ticket.CancellationReason = ticket.Type == PenaltyTicketType.Late
                    ? $"{AutoPenaltyTickets.SystemCancelPrefix}: có lượt vào ca sớm hơn {at:HH:mm}"
                    : $"{AutoPenaltyTickets.SystemCancelPrefix}: có lượt ra ca muộn hơn {at:HH:mm}";
                ticket.UpdatedAt = DateTime.UtcNow;
                await penaltyTicketRepository.UpdateAsync(ticket);
                logger.LogInformation("Hủy phiếu phạt {Code}: {Reason}", ticket.TicketCode, ticket.CancellationReason);
            }
        }
        return result;
    }

    private async Task ProcessPenaltyForAttendanceBatchAsync(
        Attendance attendance, DeviceUser deviceUser, Device device,
        PenaltySetting? penaltySetting,
        Dictionary<Guid, Employee> employees,
        List<PenaltyTicket> existingTickets,
        Dictionary<DateTime, int> ticketCountsByDate,
        Dictionary<Guid, EmployeeBenefit> employeeBenefits,
        Dictionary<string, ShiftTemplate> shiftTemplatesByName,
        Dictionary<Guid, List<ShiftTemplate>> levelShiftsByEmployee,
        TimeSpan storesDayEnd,
        List<Leave>? approvedLeaves,
        Dictionary<Guid, ShiftPunchRoles.Result> rolesByEmployee)
    {
        if (!deviceUser.EmployeeId.HasValue)
        {
            logger.LogWarning("{DeviceSN}: DeviceUser {Pin} chưa liên kết Employee, bỏ qua phạt.", device.SerialNumber, deviceUser.Pin);
            return;
        }

        var employeeId = deviceUser.EmployeeId.Value;

        if (approvedLeaves is { Count: > 0 })
        {
            var leaveDate = GetLogicalDate(attendance.AttendanceTime, storesDayEnd);
            employees.TryGetValue(employeeId, out var leaveEmp);
            if (HasApprovedLeave(approvedLeaves, employeeId, leaveEmp?.ApplicationUserId, leaveDate))
                return;
        }

        employeeBenefits.TryGetValue(employeeId, out var employeeBenefit);

        // Ca nguyên ngày: app có tính trễ / về sớm (ghép cặp ~24h) → phạt theo đúng cách đó.
        if (string.Equals(employeeBenefit?.Benefit?.AttendanceMode, FullDayShiftAttendanceMode, StringComparison.OrdinalIgnoreCase))
        {
            levelShiftsByEmployee.TryGetValue(employeeId, out var fullDayLevelShifts);
            await ProcessFullDayPenaltyAsync(attendance, deviceUser, device, employeeId, penaltySetting,
                employeeBenefit, fullDayLevelShifts, existingTickets, ticketCountsByDate, shiftTemplatesByName);
            return;
        }

        // free2 «chấm 2 lần trong ngày» / any «chấm bất kỳ trong ca»: theo thiết kế không tính đi trễ / về sớm
        // (app cũng không hiện) → không phạt.
        if (IsClientGroupedAttendanceMode(employeeBenefit?.Benefit?.AttendanceMode))
        {
            return;
        }

        // Use logical date so that overnight punches (before day_end_time) are assigned
        // to the correct working day rather than the calendar date.
        var violationDate = GetLogicalDate(attendance.AttendanceTime, storesDayEnd);
        var punchTime = GetPunchTimeOfDay(attendance.AttendanceTime);

        // Ca chỉ lấy từ thiết lập lương («shifts:» của mẫu lương + mức lương ca), giống bảng công,
        // bảng lương và Tổng quan — lịch xếp ca không quyết định đi trễ / về sớm.
        levelShiftsByEmployee.TryGetValue(employeeId, out var levelShifts);
        // Vào hay ra xác định theo VỊ TRÍ lần chấm so với ca (như app), không theo trạng thái máy gửi: máy chấm công
        // thường gửi mọi lần là «vào» (state 0). Trước đây lần chấm 17:02 của ca 08–17 bị tính «đi trễ 542 phút».
        var asIn = ResolveFallbackShift(employeeId, violationDate, punchTime,
            AttendanceStates.CheckIn, employeeBenefits, shiftTemplatesByName, levelShifts);
        var asOut = ResolveFallbackShift(employeeId, violationDate, punchTime,
            AttendanceStates.CheckOut, employeeBenefits, shiftTemplatesByName, levelShifts);
        var effectiveState = PickPunchRole(punchTime, asIn, asOut);
        var matched = effectiveState == AttendanceStates.CheckIn ? asIn : asOut;
        if (matched == null) return;
        var shiftStart = matched.Value.start;
        var shiftEnd = matched.Value.end;
        var lateGraceMinutes = matched.Value.lateGrace;
        var earlyLeaveGraceMinutes = matched.Value.earlyLeaveGrace;
        var matchedShiftType = matched.Value.shiftType;
        // PenaltyTicket.ShiftId trỏ bảng Shift cũ — ca mẫu không ghi vào đây (giờ ca lưu trong phiếu).
        Guid? shiftIdForTicket = null;

        if (penaltySetting == null)
            return;

        employeeBenefits.TryGetValue(employeeId, out var modeBenefit);
        var attendanceMode = modeBenefit?.Benefit?.AttendanceMode;

        if (rolesByEmployee.TryGetValue(employeeId, out var roles))
        {
            var wall = ToVietnamLocal(attendance.AttendanceTime);
            var counts = effectiveState == AttendanceStates.CheckIn && !IsCheckOutOnlyMode(attendanceMode)
                ? roles.Arrivals.Contains(wall)
                : roles.Departures.Contains(wall);
            if (!counts) return;
        }

        // checkout: mọi lần chấm = ra ca — phạt về sớm, không đi trễ (máy thường gửi CheckIn).
        if (IsCheckOutOnlyMode(attendanceMode))
        {
            if (IsOvertimeShiftType(matchedShiftType))
                return;

            var earlyMinutesCheckout = MinutesEarlyBeforeEnd(punchTime, shiftStart, shiftEnd);
            if (earlyMinutesCheckout <= 0) return;
            if (earlyMinutesCheckout <= earlyLeaveGraceMinutes) return;

            var (earlyTier, earlyAmount) = CalculateEarlyPenalty(earlyMinutesCheckout, penaltySetting);
            if (earlyAmount <= 0) return;
            if (HasActiveTicket(existingTickets, employeeId, violationDate, PenaltyTicketType.EarlyLeave))
                return;

            var earlyRepeatCount = CountMonthRepeatViolations(existingTickets, employeeId, violationDate);
            var earlyRepeatPenalty = CalculateRepeatPenalty(earlyRepeatCount + 1, penaltySetting);
            var earlyDesc = $"Về sớm {earlyMinutesCheckout} phút (bậc {earlyTier}: {earlyAmount:N0}đ"
                + (earlyRepeatPenalty > 0 ? $", tái phạm lần {earlyRepeatCount + 1}: +{earlyRepeatPenalty:N0}đ" : "")
                + ")";

            await CreatePenaltyTicketAsync(employeeId, device.StoreId, violationDate,
                PenaltyTicketType.EarlyLeave, earlyTier, earlyMinutesCheckout, earlyAmount + earlyRepeatPenalty,
                earlyRepeatCount + 1, earlyRepeatPenalty, shiftStart, shiftEnd, punchTime,
                attendance, shiftIdForTicket, earlyDesc, existingTickets, ticketCountsByDate);

            logger.LogInformation("{DeviceSN}: Tạo phiếu phạt về sớm (checkout) NV {Pin} - {Minutes} phút - {Amount}đ",
                device.SerialNumber, deviceUser.Pin, earlyMinutesCheckout, earlyAmount + earlyRepeatPenalty);
            return;
        }

        if (effectiveState == AttendanceStates.CheckIn)
        {
            // Ca Tăng ca: không phạt đi trễ (khớp logic tab Tổng hợp theo ca).
            if (IsOvertimeShiftType(matchedShiftType))
                return;

            var lateMinutes = MinutesLateAfterStart(punchTime, shiftStart, shiftEnd);
            if (lateMinutes <= 0) return;

            // Within grace period → no penalty (e.g. "Tính đi trễ sau: 5 phút")
            if (lateMinutes <= lateGraceMinutes) return;

            var (tier, amount) = CalculateLatePenalty(lateMinutes, penaltySetting);
            if (amount <= 0) return;

            if (HasActiveTicket(existingTickets, employeeId, violationDate, PenaltyTicketType.Late))
                return;

            var repeatCount = CountMonthRepeatViolations(existingTickets, employeeId, violationDate);
            var repeatPenalty = CalculateRepeatPenalty(repeatCount + 1, penaltySetting);

            var description = $"Đi trễ {lateMinutes} phút (bậc {tier}: {amount:N0}đ"
                + (repeatPenalty > 0 ? $", tái phạm lần {repeatCount + 1}: +{repeatPenalty:N0}đ" : "")
                + ")";

            await CreatePenaltyTicketAsync(employeeId, device.StoreId, violationDate,
                PenaltyTicketType.Late, tier, lateMinutes, amount + repeatPenalty,
                repeatCount + 1, repeatPenalty, shiftStart, shiftEnd, punchTime,
                attendance, shiftIdForTicket, description, existingTickets, ticketCountsByDate);

            logger.LogInformation("{DeviceSN}: Tạo phiếu phạt đi trễ cho NV {Pin} - {Minutes} phút - {Amount}đ",
                device.SerialNumber, deviceUser.Pin, lateMinutes, amount + repeatPenalty);
        }
        else if (effectiveState == AttendanceStates.CheckOut)
        {
            // Mode once/checkin: không chấm ra thật — bỏ phạt về sớm.
            if (IsOncePerShiftMode(attendanceMode))
                return;

            var earlyMinutes = MinutesEarlyBeforeEnd(punchTime, shiftStart, shiftEnd);
            if (earlyMinutes <= 0) return;

            // Within grace period → no penalty (e.g. "Tính về sớm sau: 5 phút")
            if (earlyMinutes <= earlyLeaveGraceMinutes) return;

            var (tier, amount) = CalculateEarlyPenalty(earlyMinutes, penaltySetting);
            if (amount <= 0) return;

            if (HasActiveTicket(existingTickets, employeeId, violationDate, PenaltyTicketType.EarlyLeave))
                return;

            var repeatCount = CountMonthRepeatViolations(existingTickets, employeeId, violationDate);
            var repeatPenalty = CalculateRepeatPenalty(repeatCount + 1, penaltySetting);

            var description = $"Về sớm {earlyMinutes} phút (bậc {tier}: {amount:N0}đ"
                + (repeatPenalty > 0 ? $", tái phạm lần {repeatCount + 1}: +{repeatPenalty:N0}đ" : "")
                + ")";

            await CreatePenaltyTicketAsync(employeeId, device.StoreId, violationDate,
                PenaltyTicketType.EarlyLeave, tier, earlyMinutes, amount + repeatPenalty,
                repeatCount + 1, repeatPenalty, shiftStart, shiftEnd, punchTime,
                attendance, shiftIdForTicket, description, existingTickets, ticketCountsByDate);

            logger.LogInformation("{DeviceSN}: Tạo phiếu phạt về sớm cho NV {Pin} - {Minutes} phút - {Amount}đ",
                device.SerialNumber, deviceUser.Pin, earlyMinutes, amount + repeatPenalty);
        }
    }

    // ── Ca nguyên ngày (fullday) ─────────────────────────────────────────────────
    // Khớp shift_records_calculator.dart (buildFullDayShiftPairs + _fullDayLateEarly): ghép vào→ra theo thứ tự
    // thời gian, hai lần chấm cách 6–40 giờ là một cặp; chấm cách nhau ≤ 30 phút coi là trùng; ngày công = ngày
    // lịch (giờ VN) của lần vào; trễ tính từ giờ bắt đầu ca trên ngày đó, về sớm so với giờ kết thúc (qua đêm +1 ngày).
    private static readonly TimeSpan FullDayPairMinGap = TimeSpan.FromHours(6);
    private static readonly TimeSpan FullDayPairMaxGap = TimeSpan.FromHours(40);
    private static readonly TimeSpan FullDayDuplicateWindow = TimeSpan.FromMinutes(30);

    private static bool IsShiftPunchState(AttendanceStates s) =>
        s is AttendanceStates.CheckIn or AttendanceStates.CheckOut;

    private static bool IsOvertimeShift(ShiftTemplate s) => IsOvertimeShiftType(s.ShiftType);

    /// <summary>Ca của ca nguyên ngày: ca đầu (không phải tăng ca) gán trong thiết lập lương, giống app
    /// («shifts:» của mẫu lương, rồi mức lương ca); cuối cùng giờ vào / ra của thiết lập lương.
    /// Không theo lịch xếp ca.</summary>
    private static (TimeSpan start, TimeSpan end, int lateGrace, int earlyGrace, Guid? shiftId)? ResolveFullDayShift(
        EmployeeBenefit? employeeBenefit,
        Dictionary<string, ShiftTemplate> shiftTemplatesByName,
        List<ShiftTemplate>? levelShifts)
    {
        var benefit = employeeBenefit?.Benefit;
        var shiftsField = ParseDescField(benefit?.Description, "shifts");
        if (!string.IsNullOrWhiteSpace(shiftsField))
        {
            var assigned = shiftsField.Split(',', StringSplitOptions.TrimEntries | StringSplitOptions.RemoveEmptyEntries)
                .Select(n => shiftTemplatesByName.TryGetValue(NormalizeShiftName(n), out var st) ? st : null)
                .Where(st => st != null)
                .Select(st => st!)
                .ToList();
            var primary = assigned.FirstOrDefault(st => !IsOvertimeShift(st)) ?? assigned.FirstOrDefault();
            if (primary != null)
                return (primary.StartTime, primary.EndTime, primary.LateGraceMinutes, primary.EarlyLeaveGraceMinutes, null);
        }

        if (levelShifts is { Count: > 0 })
        {
            var byStart = levelShifts.OrderBy(st => st.StartTime).ToList();
            var lvl = byStart.FirstOrDefault(st => !IsOvertimeShift(st)) ?? byStart[0];
            return (lvl.StartTime, lvl.EndTime, lvl.LateGraceMinutes, lvl.EarlyLeaveGraceMinutes, null);
        }

        if (benefit?.CheckIn.HasValue == true && benefit.CheckOut.HasValue)
            return (benefit.CheckIn.Value.ToTimeSpan(), benefit.CheckOut.Value.ToTimeSpan(), 5, 5, null);
        return null;
    }

    private async Task ProcessFullDayPenaltyAsync(
        Attendance attendance, DeviceUser deviceUser, Device device, Guid employeeId,
        PenaltySetting? penaltySetting,
        EmployeeBenefit? employeeBenefit,
        List<ShiftTemplate>? levelShifts,
        List<PenaltyTicket> existingTickets,
        Dictionary<DateTime, int> ticketCountsByDate,
        Dictionary<string, ShiftTemplate> shiftTemplatesByName)
    {
        if (penaltySetting == null || !IsShiftPunchState(attendance.AttendanceState))
            return;

        // Lần chấm 7 ngày trước tới lần này (mọi máy / app của nhân viên) để biết đây là lần vào hay lần ra.
        var linked = (await employeeRepository.GetAllAsync(du => du.EmployeeId == employeeId)).ToList();
        var deviceUserIds = linked.Select(du => du.Id).ToHashSet();
        deviceUserIds.Add(deviceUser.Id);
        var windowStart = attendance.AttendanceTime.AddDays(-7);
        var punches = (await attendanceRepository.GetAllAsync(
                a => a.EmployeeId.HasValue && deviceUserIds.Contains(a.EmployeeId.Value)
                     && a.AttendanceTime >= windowStart
                     && a.AttendanceTime <= attendance.AttendanceTime))
            .Where(a => IsShiftPunchState(a.AttendanceState))
            .ToList();
        if (punches.All(a => a.Id != attendance.Id)) punches.Add(attendance);

        var sorted = punches
            .Select(a => (Att: a, Wall: ToVietnamLocal(a.AttendanceTime)))
            .OrderBy(x => x.Wall)
            .ToList();
        var collapsed = new List<(Attendance Att, DateTime Wall)>();
        foreach (var p in sorted)
        {
            if (collapsed.Count > 0 && (p.Wall - collapsed[^1].Wall).Duration() <= FullDayDuplicateWindow)
                continue; // quẹt trùng — giữ lần đầu
            collapsed.Add(p);
        }
        var idx = collapsed.FindIndex(x => x.Att.Id == attendance.Id);
        if (idx < 0) return; // trùng với lần chấm ngay trước → không xét

        // Ghép tham lam từ đầu cửa sổ, như app.
        DateTime? pairIn = null;
        var isCheckIn = false;
        var i = 0;
        while (i < collapsed.Count)
        {
            var hasOut = i + 1 < collapsed.Count
                && collapsed[i + 1].Wall - collapsed[i].Wall >= FullDayPairMinGap
                && collapsed[i + 1].Wall - collapsed[i].Wall <= FullDayPairMaxGap;
            if (i == idx) { isCheckIn = true; break; }
            if (hasOut && i + 1 == idx) { pairIn = collapsed[i].Wall; break; }
            i += hasOut ? 2 : 1;
        }
        if (!isCheckIn && pairIn == null) return;

        var punchWall = collapsed[idx].Wall;
        var checkInWall = isCheckIn ? punchWall : pairIn!.Value;
        var workDate = checkInWall.Date;
        var shift = ResolveFullDayShift(employeeBenefit, shiftTemplatesByName, levelShifts);
        if (shift == null) return;
        var (start, end, lateGrace, earlyGrace, shiftId) = shift.Value;
        var shiftStart = workDate.Add(start);

        var type = isCheckIn ? PenaltyTicketType.Late : PenaltyTicketType.EarlyLeave;
        int minutes;
        if (isCheckIn)
        {
            minutes = punchWall > shiftStart ? (int)(punchWall - shiftStart).TotalMinutes : 0;
            if (minutes <= lateGrace) return;
        }
        else
        {
            var shiftEnd = workDate.Add(end);
            if (start > end || shiftEnd <= shiftStart) shiftEnd = shiftEnd.AddDays(1);
            minutes = punchWall < shiftEnd ? (int)(shiftEnd - punchWall).TotalMinutes : 0;
            if (minutes <= earlyGrace) return;
        }

        var (tier, amount) = isCheckIn
            ? CalculateLatePenalty(minutes, penaltySetting)
            : CalculateEarlyPenalty(minutes, penaltySetting);
        if (amount <= 0) return;
        if (HasActiveTicket(existingTickets, employeeId, workDate, type)) return;
        // Ngày công có thể nằm ngoài khoảng đã nạp sẵn (ngày lịch của lần vào) → hỏi thẳng DB, tránh trùng phiếu.
        var dup = await penaltyTicketRepository.GetSingleAsync(
            t => t.EmployeeId == employeeId && t.ViolationDate.Date == workDate && t.Type == type
                 && t.Status != PenaltyTicketStatus.Cancelled);
        if (dup != null) return;

        var repeatCount = CountMonthRepeatViolations(existingTickets, employeeId, workDate);
        var repeatPenalty = CalculateRepeatPenalty(repeatCount + 1, penaltySetting);
        var label = isCheckIn ? "Đi trễ" : "Về sớm";
        var description = $"{label} {minutes} phút — ca nguyên ngày (bậc {tier}: {amount:N0}đ"
            + (repeatPenalty > 0 ? $", tái phạm lần {repeatCount + 1}: +{repeatPenalty:N0}đ" : "")
            + ")";

        await CreatePenaltyTicketAsync(employeeId, device.StoreId, workDate,
            type, tier, minutes, amount + repeatPenalty,
            repeatCount + 1, repeatPenalty, start, end, punchWall.TimeOfDay,
            attendance, shiftId, description, existingTickets, ticketCountsByDate);

        logger.LogInformation("{DeviceSN}: Tạo phiếu phạt {Label} (ca nguyên ngày) NV {Pin} - {Minutes} phút - {Amount}đ",
            device.SerialNumber, label, deviceUser.Pin, minutes, amount + repeatPenalty);
    }

    /// <summary>Late minutes after shift start; supports overnight (Start &gt; End).</summary>
    /// <summary>
    /// Lần chấm là vào hay ra ca: chỉ khớp được một phía → phía đó; khớp cả hai → phía gần mốc hơn (giờ vào ca so với
    /// giờ ra ca, tính vòng qua nửa đêm).
    /// </summary>
    private static AttendanceStates PickPunchRole(
        TimeSpan punch,
        (TimeSpan start, TimeSpan end, int lateGrace, int earlyLeaveGrace, int maxLate, int maxEarlyLeave, string? shiftType)? asIn,
        (TimeSpan start, TimeSpan end, int lateGrace, int earlyLeaveGrace, int maxLate, int maxEarlyLeave, string? shiftType)? asOut)
    {
        if (asIn == null) return AttendanceStates.CheckOut;
        if (asOut == null) return AttendanceStates.CheckIn;
        static double Dist(TimeSpan a, TimeSpan b)
        {
            var d = Math.Abs((a - b).TotalMinutes) % 1440;
            return Math.Min(d, 1440 - d);
        }
        return Dist(punch, asIn.Value.start) <= Dist(punch, asOut.Value.end)
            ? AttendanceStates.CheckIn
            : AttendanceStates.CheckOut;
    }

    private static int MinutesLateAfterStart(TimeSpan punch, TimeSpan start, TimeSpan end)
        => ShiftMatchHelper.MinutesLateAfterStart(punch, start, end);

    /// <summary>Early-leave minutes before shift end; supports overnight.</summary>
    private static int MinutesEarlyBeforeEnd(TimeSpan punch, TimeSpan start, TimeSpan end)
        => ShiftMatchHelper.MinutesEarlyBeforeEnd(punch, start, end);

    /// <summary>
    /// Tạo PenaltyTicket tự động từ chấm công. Idempotent theo (employee, date, type).
    /// </summary>
    private async Task CreatePenaltyTicketAsync(
        Guid employeeId,
        Guid? storeId,
        DateTime violationDate,
        PenaltyTicketType type,
        int tier,
        int minutesLateOrEarly,
        decimal totalAmount,
        int repeatCountInMonth,
        decimal repeatSurcharge,
        TimeSpan shiftStart,
        TimeSpan shiftEnd,
        TimeSpan punchTime,
        Attendance attendance,
        Guid? shiftId,
        string description,
        List<PenaltyTicket> existingTickets,
        Dictionary<DateTime, int> ticketCountsByDate)
    {
        // Idempotency: one ticket per (employee, date, type).
        if (existingTickets.Any(t => t.EmployeeId == employeeId
                && t.ViolationDate.Date == violationDate.Date
                && t.Type == type
                && t.Status != PenaltyTicketStatus.Cancelled))
        {
            return;
        }

        var dateKey = violationDate.Date;
        var nextSeq = (ticketCountsByDate.TryGetValue(dateKey, out var c) ? c : 0) + 1;
        var ticketCode = $"PP-{violationDate:yyyyMMdd}-{nextSeq:D4}";

        var ticket = new PenaltyTicket
        {
            Id = Guid.NewGuid(),
            TicketCode = ticketCode,
            EmployeeId = employeeId,
            Type = type,
            Status = PenaltyTicketStatus.Pending,
            Amount = totalAmount,
            ViolationDate = violationDate.Date,
            MinutesLateOrEarly = minutesLateOrEarly,
            ShiftStartTime = shiftStart,
            ShiftEndTime = shiftEnd,
            ActualPunchTime = attendance.AttendanceTime,
            PenaltyTier = tier,
            RepeatCountInMonth = repeatSurcharge > 0 ? repeatCountInMonth : null,
            Description = description,
            ShiftId = shiftId,
            AttendanceId = attendance.Id,
            StoreId = storeId,
            CreatedAt = DateTime.UtcNow,
        };

        await penaltyTicketRepository.AddAsync(ticket);
        existingTickets.Add(ticket);
        ticketCountsByDate[dateKey] = nextSeq;
    }

    private static (int tier, decimal amount) CalculateLatePenalty(int lateMinutes, PenaltySetting settings)
    {
        if (lateMinutes >= settings.LateMinutes3)
            return (3, settings.LatePenalty3);
        if (lateMinutes >= settings.LateMinutes2)
            return (2, settings.LatePenalty2);
        if (lateMinutes >= settings.LateMinutes1)
            return (1, settings.LatePenalty1);
        return (0, 0);
    }

    private static (int tier, decimal amount) CalculateEarlyPenalty(int earlyMinutes, PenaltySetting settings)
    {
        if (earlyMinutes >= settings.EarlyMinutes3)
            return (3, settings.EarlyPenalty3);
        if (earlyMinutes >= settings.EarlyMinutes2)
            return (2, settings.EarlyPenalty2);
        if (earlyMinutes >= settings.EarlyMinutes1)
            return (1, settings.EarlyPenalty1);
        return (0, 0);
    }

    private static decimal CalculateRepeatPenalty(int totalViolations, PenaltySetting settings)
    {
        if (totalViolations >= settings.RepeatCount3)
            return settings.RepeatPenalty3;
        if (totalViolations >= settings.RepeatCount2)
            return settings.RepeatPenalty2;
        if (totalViolations >= settings.RepeatCount1)
            return settings.RepeatPenalty1;
        return 0;
    }

    private static bool HasActiveTicket(
        List<PenaltyTicket> tickets, Guid employeeId, DateTime violationDate, PenaltyTicketType type)
        => tickets.Any(t => t.EmployeeId == employeeId
            && t.ViolationDate.Date == violationDate.Date
            && t.Type == type
            // Phiếu quản lý đã tự tay hủy (tha phạt) cũng chặn lập lại: máy chấm công gửi lại log cũ / tính lại phạt
            // không được dựng lại phiếu đã tha.
            && (t.Status != PenaltyTicketStatus.Cancelled || AutoPenaltyTickets.ForgivenByManager(t)));

    private static int CountMonthRepeatViolations(
        List<PenaltyTicket> tickets, Guid employeeId, DateTime violationDate)
    {
        var monthStart = new DateTime(violationDate.Year, violationDate.Month, 1);
        return tickets.Count(t => t.EmployeeId == employeeId
            && t.ViolationDate >= monthStart
            && t.ViolationDate < violationDate.Date
            && (t.Type == PenaltyTicketType.Late || t.Type == PenaltyTicketType.EarlyLeave)
            && t.Status != PenaltyTicketStatus.Cancelled);
    }

    /// <summary>
    /// Sau khi đồng bộ chấm công: quét các ngày đã qua để tạo phiếu quên chấm / nghỉ không phép.
    /// </summary>
    private async Task ProcessDayCompletionPenaltiesAsync(
        Device device,
        List<Guid> employeeIds,
        List<DateTime> dates,
        DateTime minDate,
        DateTime maxDate,
        PenaltySetting? penaltySetting,
        Dictionary<(Guid, DateTime), List<WorkSchedule>> schedulesByEmployeeDate,
        Dictionary<Guid, Employee> employees,
        List<PenaltyTicket> existingTickets,
        Dictionary<DateTime, int> ticketCountsByDate,
        Dictionary<Guid, EmployeeBenefit> employeeBenefits,
        Dictionary<string, ShiftTemplate> shiftTemplatesByName,
        TimeSpan storesDayEnd)
    {
        if (penaltySetting == null || employeeIds.Count == 0) return;

        var vnToday = DateTime.UtcNow.AddHours(7).Date;
        var scanDates = dates.Where(d => d.Date < vnToday).Distinct().ToList();
        if (scanDates.Count == 0) return;

        var rangeStart = scanDates.Min().AddDays(-1);
        var rangeEnd = scanDates.Max().AddDays(1);

        // Attendance.EmployeeId = DeviceUser.Id; map HR employee → device user ids trên MỌI máy của cửa hàng
        // (máy chấm công + máy «mobile»). Trước đây chỉ xét máy của lô đang đồng bộ: chấm vào bằng máy A, chấm ra
        // bằng điện thoại (hoặc lô duyệt mobile đồng bộ từng lần chấm) → phiếu «Quên chấm ra» sai rồi tự duyệt trừ lương.
        var storeDeviceIds = device.StoreId.HasValue
            ? (await deviceRepository.GetAllAsync(filter: d => d.StoreId == device.StoreId)).Select(d => d.Id).ToHashSet()
            : new HashSet<Guid>();
        storeDeviceIds.Add(device.Id);
        var deviceUsersOnDevice = (await employeeRepository.GetAllAsync(
            filter: du => storeDeviceIds.Contains(du.DeviceId) && du.EmployeeId.HasValue && employeeIds.Contains(du.EmployeeId.Value)
        )).ToList();
        var hrToDeviceUserIds = deviceUsersOnDevice
            .GroupBy(du => du.EmployeeId!.Value)
            .ToDictionary(g => g.Key, g => g.Select(du => du.Id).ToHashSet());

        var relevantDeviceUserIds = hrToDeviceUserIds.Values.SelectMany(s => s).ToHashSet();

        var storeAttendances = (await attendanceRepository.GetAllAsync(
            filter: a => a.EmployeeId.HasValue
                && relevantDeviceUserIds.Contains(a.EmployeeId.Value)
                && a.AttendanceTime >= rangeStart
                && a.AttendanceTime < rangeEnd.AddDays(1)
        )).ToList();

        var approvedLeaves = (await leaveRepository.GetAllAsync(
            filter: l => l.StoreId == device.StoreId
                && l.Status == LeaveStatus.Approved
                && l.EndDate.Date >= scanDates.Min()
                && l.StartDate.Date <= scanDates.Max()
        )).ToList();

        var storeHolidays = (await holidayRepository.GetAllAsync(
            filter: h => h.IsActive && (h.StoreId == null || h.StoreId == device.StoreId)
        )).ToList();
        var holidayYears = scanDates.Select(d => d.Year).Distinct().ToList();

        foreach (var employeeId in employeeIds)
        {
            if (!employees.TryGetValue(employeeId, out var employee))
                continue;
            var empUserId = employee.ApplicationUserId;
            if (!hrToDeviceUserIds.TryGetValue(employeeId, out var deviceUserIdsForEmp))
                continue;

            // free2 / fullday / once / checkin / checkout: không bắt buộc đủ In+Out → bỏ ForgotCheck.
            if (employeeBenefits.TryGetValue(employeeId, out var modeBenefitScan) &&
                (IsClientGroupedAttendanceMode(modeBenefitScan.Benefit?.AttendanceMode)
                 || IsSinglePunchAttendanceMode(modeBenefitScan.Benefit?.AttendanceMode)))
                continue;

            // Ca qua đêm (22:00–06:00) khi cửa hàng chưa đặt «giờ kết thúc ngày»: lần ra 06:00 rơi sang ngày dương lịch
            // sau → trước đây ngày làm chỉ có lần vào, tuần nào cũng «Quên chấm ra». Lần chấm trước giờ ra ca qua đêm
            // (+3 giờ) tính về ngày hôm trước.
            var overnightTail = storesDayEnd == TimeSpan.Zero
                ? OvernightTail(employeeBenefits.GetValueOrDefault(employeeId), shiftTemplatesByName)
                : TimeSpan.Zero;
            DateTime EmpLogicalDate(DateTime t) =>
                overnightTail > TimeSpan.Zero && t.TimeOfDay < overnightTail
                    ? t.Date.AddDays(-1)
                    : GetLogicalDate(t, storesDayEnd);

            var holidays = AnnualLeaveCalculator.HolidaySet(storeHolidays, holidayYears, employeeId);

            foreach (var workDate in scanDates)
            {
                // Chưa vào làm / đã nghỉ việc / thiết lập lương chưa hiệu lực → không phải ngày phải đi làm. Trước đây
                // đồng bộ lại log cũ (của người khác) làm quét cả những ngày trước khi người mới vào làm → mỗi ngày
                // một phiếu «Nghỉ không phép» tự duyệt trừ lương.
                if (employee.JoinDate.HasValue && workDate < employee.JoinDate.Value.Date) continue;
                if (employee.ResignationDate.HasValue && workDate > employee.ResignationDate.Value.Date) continue;
                if (employeeBenefits.TryGetValue(employeeId, out var effBenefit) && effBenefit.EffectiveDate.Date > workDate
                    && !(schedulesByEmployeeDate.TryGetValue((employeeId, workDate), out var effSch) && effSch.Any(s => !s.IsDayOff)))
                    continue;
                if (!IsExpectedWorkDay(employeeId, workDate,
                        schedulesByEmployeeDate, employeeBenefits))
                    continue;
                // Ngày lễ không phải đi làm: không phạt vắng / quên chấm (trước đây nghỉ Tết vẫn bị phiếu «Nghỉ không phép»).
                if (holidays.Contains(workDate.Date))
                    continue;

                if (HasApprovedLeave(approvedLeaves, employeeId, empUserId, workDate))
                    continue;

                var dayPunches = storeAttendances
                    .Where(a => a.EmployeeId.HasValue
                        && deviceUserIdsForEmp.Contains(a.EmployeeId.Value)
                        && EmpLogicalDate(a.AttendanceTime) == workDate)
                    .ToList();

                // Vào / ra theo THỨ TỰ chấm trong ngày (lần đầu = vào, lần sau = ra), không theo trạng thái máy gửi —
                // máy thường gửi mọi lần là «vào» → trước đây ngày nào cũng «Quên chấm ra». Bấm 2 lần liền nhau
                // (cách < 2 phút) tính là một lần.
                var distinctPunches = 0;
                DateTime? lastPunch = null;
                foreach (var t in dayPunches.Select(a => a.AttendanceTime).OrderBy(t => t))
                {
                    if (lastPunch == null || (t - lastPunch.Value).TotalMinutes >= 2) distinctPunches++;
                    lastPunch = t;
                }
                var hasIn = distinctPunches >= 1;
                var hasOut = distinctPunches >= 2;

                if (!hasIn && !hasOut)
                {
                    if (penaltySetting.UnauthorizedLeavePenalty <= 0) continue;
                    if (HasActiveTicket(existingTickets, employeeId, workDate, PenaltyTicketType.UnauthorizedLeave))
                        continue;

                    var desc = $"Nghỉ không phép ngày {workDate:dd/MM/yyyy}";
                    await CreateDayCompletionPenaltyTicketAsync(employeeId, device.StoreId, workDate,
                        PenaltyTicketType.UnauthorizedLeave, penaltySetting.UnauthorizedLeavePenalty,
                        desc, existingTickets, ticketCountsByDate);
                    logger.LogInformation("{DeviceSN}: Tạo phiếu nghỉ không phép NV {EmployeeId} ngày {Date}",
                        device.SerialNumber, employeeId, workDate.ToString("yyyy-MM-dd"));
                    continue;
                }

                if (hasIn && hasOut)
                {
                    // Lần chấm còn thiếu vừa về (máy đồng bộ trễ, duyệt chấm công mobile từng lần) → huỷ phiếu
                    // «Quên chấm» tự động còn chờ duyệt của ngày này, trước khi dịch vụ tự duyệt trừ lương.
                    foreach (var stale in existingTickets.Where(t => t.EmployeeId == employeeId
                                 && t.ViolationDate.Date == workDate.Date
                                 && t.Type == PenaltyTicketType.ForgotCheck
                                 && t.Status == PenaltyTicketStatus.Pending
                                 && (t.Description ?? "").StartsWith("Quên chấm", StringComparison.Ordinal)).ToList())
                    {
                        stale.Status = PenaltyTicketStatus.Cancelled;
                        await penaltyTicketRepository.UpdateAsync(stale);
                        logger.LogInformation("{DeviceSN}: Huỷ phiếu quên chấm NV {EmployeeId} ngày {Date} — đã đủ vào/ra",
                            device.SerialNumber, employeeId, workDate.ToString("yyyy-MM-dd"));
                    }
                    continue;
                }
                if (penaltySetting.ForgotCheckPenalty <= 0) continue;
                if (HasActiveTicket(existingTickets, employeeId, workDate, PenaltyTicketType.ForgotCheck))
                    continue;

                // Chỉ có một lần chấm: không biết chắc thiếu vào hay ra (máy không gửi đúng trạng thái).
                var onlyAt = dayPunches.Min(a => a.AttendanceTime);
                var forgotDesc = $"Quên chấm vào/ra ngày {workDate:dd/MM/yyyy} (chỉ có 1 lần chấm lúc {onlyAt:HH:mm})";
                await CreateDayCompletionPenaltyTicketAsync(employeeId, device.StoreId, workDate,
                    PenaltyTicketType.ForgotCheck, penaltySetting.ForgotCheckPenalty,
                    forgotDesc, existingTickets, ticketCountsByDate);
                logger.LogInformation("{DeviceSN}: Tạo phiếu quên chấm công NV {EmployeeId} ngày {Date}",
                    device.SerialNumber, employeeId, workDate.ToString("yyyy-MM-dd"));
            }
        }
    }

    private static bool HasApprovedLeave(
        List<Leave> leaves, Guid employeeId, Guid? employeeUserId, DateTime workDate)
        => leaves.Any(l =>
            l.StartDate.Date <= workDate && l.EndDate.Date >= workDate
            && LeaveOwner.Is(l, employeeId, employeeUserId));

    private static bool IsExpectedWorkDay(
        Guid employeeId,
        DateTime workDate,
        Dictionary<(Guid, DateTime), List<WorkSchedule>> schedulesByEmployeeDate,
        Dictionary<Guid, EmployeeBenefit> employeeBenefits)
    {
        if (schedulesByEmployeeDate.TryGetValue((employeeId, workDate), out var daySchedules)
            && daySchedules.Count > 0)
            return daySchedules.Any(s => !s.IsDayOff);

        if (!employeeBenefits.TryGetValue(employeeId, out var eb) || eb.Benefit == null)
            return false;

        // Chưa xếp lịch ngày này: thứ nghỉ theo thiết lập lương (cùng quy tắc báo cáo công). Người nghỉ theo lịch xếp ca /
        // nghỉ N ngày bất kỳ thì không biết chắc phải đi làm → không phạt.
        var benefit = eb.Benefit;
        if (WeeklyOffRules.Parse(benefit.WeeklyOffDays, benefit.PaidLeaveType).Contains(workDate.DayOfWeek))
            return false;
        if (string.IsNullOrWhiteSpace(benefit.WeeklyOffDays) && WeeklyOffRules.HasFloatingOffDays(benefit.PaidLeaveType))
            return false;

        return benefit.CheckIn.HasValue && benefit.CheckOut.HasValue
            || !string.IsNullOrWhiteSpace(ParseDescField(benefit.Description, "shifts"));
    }

    /// <summary>Mốc cắt ngày cho nhân viên có ca qua đêm trong thiết lập lương: giờ ra muộn nhất + 3 giờ (tối đa 12:00).</summary>
    private static TimeSpan OvernightTail(EmployeeBenefit? eb, Dictionary<string, ShiftTemplate> shiftTemplatesByName)
    {
        var shiftsField = ParseDescField(eb?.Benefit?.Description, "shifts");
        if (string.IsNullOrWhiteSpace(shiftsField)) return TimeSpan.Zero;
        return OvernightDayEnd.For(shiftsField
            .Split(',', StringSplitOptions.TrimEntries | StringSplitOptions.RemoveEmptyEntries)
            .Select(raw => shiftTemplatesByName.GetValueOrDefault(NormalizeShiftName(raw)))
            .Where(st => st != null)
            .Select(st => (st!.StartTime, st.EndTime)));
    }

    private async Task CreateDayCompletionPenaltyTicketAsync(
        Guid employeeId,
        Guid? storeId,
        DateTime violationDate,
        PenaltyTicketType type,
        decimal amount,
        string description,
        List<PenaltyTicket> existingTickets,
        Dictionary<DateTime, int> ticketCountsByDate)
    {
        if (HasActiveTicket(existingTickets, employeeId, violationDate, type))
            return;

        var dateKey = violationDate.Date;
        var nextSeq = (ticketCountsByDate.TryGetValue(dateKey, out var c) ? c : 0) + 1;
        var ticketCode = $"PP-{violationDate:yyyyMMdd}-{nextSeq:D4}";

        var ticket = new PenaltyTicket
        {
            Id = Guid.NewGuid(),
            TicketCode = ticketCode,
            EmployeeId = employeeId,
            Type = type,
            Status = PenaltyTicketStatus.Pending,
            Amount = amount,
            ViolationDate = violationDate.Date,
            PenaltyTier = 1,
            Description = description,
            StoreId = storeId,
            CreatedAt = DateTime.UtcNow,
        };

        await penaltyTicketRepository.AddAsync(ticket);
        existingTickets.Add(ticket);
        ticketCountsByDate[dateKey] = nextSeq;
    }

    private static bool IsOvertimeShiftType(string? shiftType)
    {
        if (string.IsNullOrWhiteSpace(shiftType)) return false;
        var raw = shiftType.Trim().ToLowerInvariant();
        return raw.Contains("tăng ca")
            || raw.Contains("tang ca")
            || raw.Contains("tangca")
            || raw == "tangca"
            || raw.Contains("overtime");
    }

    /// <summary>
    /// Ca để phạt đi trễ / về sớm: chỉ ca gán trong thiết lập lương («shifts:» của mẫu lương + mức lương ca),
    /// chọn ca khớp giờ chấm nhất. Đồng nhất với bảng công / «Tổng hợp theo ca» và Tổng quan.
    /// </summary>
    private static (TimeSpan start, TimeSpan end, int lateGrace, int earlyLeaveGrace, int maxLate, int maxEarlyLeave, string? shiftType)? ResolveFallbackShift(
        Guid employeeId, DateTime violationDate, TimeSpan punchTime,
        AttendanceStates state,
        Dictionary<Guid, EmployeeBenefit> employeeBenefits,
        Dictionary<string, ShiftTemplate> shiftTemplatesByName,
        List<ShiftTemplate>? levelShifts = null)
    {
        if (!employeeBenefits.TryGetValue(employeeId, out var eb)) return null;
        var benefit = eb.Benefit;
        if (benefit == null) return null;

        // Day-off check based on Benefit.WeeklyOffDays (e.g. "Sunday", "Saturday,Sunday").
        if (!string.IsNullOrWhiteSpace(benefit.WeeklyOffDays))
        {
            var dayName = violationDate.DayOfWeek.ToString();
            var offs = benefit.WeeklyOffDays.Split(',', StringSplitOptions.TrimEntries | StringSplitOptions.RemoveEmptyEntries);
            if (offs.Any(d => string.Equals(d, dayName, StringComparison.OrdinalIgnoreCase)))
                return null;
        }

        // Parse "shifts:Ca sáng, Ca chiều" from Description; map names → ShiftTemplate.
        var candidates = new List<ShiftTemplate>();
        var shiftsField = ParseDescField(benefit.Description, "shifts");
        if (!string.IsNullOrWhiteSpace(shiftsField))
        {
            foreach (var raw in shiftsField.Split(',', StringSplitOptions.TrimEntries | StringSplitOptions.RemoveEmptyEntries))
            {
                var key = NormalizeShiftName(raw);
                if (shiftTemplatesByName.TryGetValue(key, out var st))
                    candidates.Add(st);
            }
        }
        foreach (var st in levelShifts ?? [])
            if (candidates.All(c => c.Id != st.Id)) candidates.Add(st);

        if (candidates.Count == 0)
        {
            // Last-resort fallback: Benefit's own CheckIn/CheckOut times.
            if (benefit.CheckIn.HasValue && benefit.CheckOut.HasValue)
                return (benefit.CheckIn.Value.ToTimeSpan(), benefit.CheckOut.Value.ToTimeSpan(), 5, 5, 30, 30, null);
            return null;
        }

        // Ưu tiên ca không trễ/không về sớm (sau grace). Không ép chọn ca ngoài cửa sổ.
        var helperCandidates = candidates.Select(s => new ShiftMatchHelper.Candidate(
            Id: s.Id,
            StartTime: s.StartTime,
            EndTime: s.EndTime,
            LateGraceMinutes: s.LateGraceMinutes,
            EarlyLeaveGraceMinutes: s.EarlyLeaveGraceMinutes,
            MaximumAllowedLateMinutes: s.MaximumAllowedLateMinutes > 0 ? s.MaximumAllowedLateMinutes : 30,
            EarlyCheckInMinutes: s.EarlyCheckInMinutes > 0 ? s.EarlyCheckInMinutes : 30,
            MaximumAllowedEarlyLeaveMinutes: s.MaximumAllowedEarlyLeaveMinutes > 0
                ? s.MaximumAllowedEarlyLeaveMinutes
                : 120,
            ShiftType: s.ShiftType,
            Name: s.Name)).ToList();

        ShiftMatchHelper.Fit? fit = state == AttendanceStates.CheckIn
            ? ShiftMatchHelper.FindBestForCheckIn(helperCandidates, punchTime)
            : ShiftMatchHelper.FindBestForCheckOut(helperCandidates, punchTime);

        if (fit == null) return null;
        var chosen = candidates.First(s => s.Id == fit.Shift.Id);

        return (chosen.StartTime, chosen.EndTime,
            chosen.LateGraceMinutes, chosen.EarlyLeaveGraceMinutes,
            chosen.MaximumAllowedLateMinutes, chosen.MaximumAllowedEarlyLeaveMinutes,
            chosen.ShiftType);
    }

    private static string NormalizeShiftName(string s)
        => string.IsNullOrEmpty(s)
            ? string.Empty
            : System.Text.RegularExpressions.Regex.Replace(s.Trim().ToLowerInvariant(), @"\s+", " ");

    private static string ParseDescField(string? description, string key)
    {
        if (string.IsNullOrEmpty(description)) return string.Empty;
        foreach (var part in description.Split('|'))
        {
            var idx = part.IndexOf(':');
            if (idx <= 0) continue;
            if (string.Equals(part.Substring(0, idx).Trim(), key, StringComparison.Ordinal))
                return part.Substring(idx + 1).Trim();
        }
        return string.Empty;
    }

    public async Task RecalculatePenaltiesForEmployeeDateAsync(
        Guid storeId, Guid employeeId, DateTime logicalWorkDate, CancellationToken cancellationToken = default)
    {
        var (storesDayEnd, punchCut) = await EmployeeDayEndAsync(storeId, employeeId, logicalWorkDate.Date, cancellationToken);

        var scanStart = logicalWorkDate.Date.AddDays(-1);
        var scanEnd = logicalWorkDate.Date.AddDays(2);

        var linkedDeviceUsers = (await employeeRepository.GetAllAsync(
            du => du.EmployeeId == employeeId,
            cancellationToken: cancellationToken)).ToList();
        if (linkedDeviceUsers.Count == 0)
        {
            logger.LogWarning("RecalculatePenalties: no DeviceUser linked to employee {EmployeeId}", employeeId);
            return;
        }

        var deviceUserIds = linkedDeviceUsers.Select(du => du.Id).ToHashSet();
        var pins = linkedDeviceUsers.Select(du => du.Pin).Where(p => !string.IsNullOrWhiteSpace(p)).ToHashSet();

        var attendances = (await attendanceRepository.GetAllAsync(
            a => (a.EmployeeId.HasValue && deviceUserIds.Contains(a.EmployeeId.Value)
                  || pins.Contains(a.PIN))
                 && a.AttendanceTime >= scanStart
                 && a.AttendanceTime < scanEnd,
            cancellationToken: cancellationToken)).ToList();

        var dayPunches = attendances
            .Where(a => GetLogicalDate(a.AttendanceTime, punchCut) == logicalWorkDate.Date)
            .ToList();

        // Hủy phiếu tự động CHỜ DUYỆT của ngày này rồi lập lại theo lịch / phép / lượt chấm hiện tại — gồm cả «Quên chấm» và
        // «Nghỉ không phép» (trước đây chỉ trễ / sớm → đánh dấu nghỉ hoặc duyệt phép xong phiếu vắng vẫn còn, tự duyệt trừ lương).
        var stale = (await penaltyTicketRepository.GetAllAsync(
            t => t.EmployeeId == employeeId
                 && t.StoreId == storeId
                 && t.ViolationDate.Date == logicalWorkDate.Date
                 && t.Status == PenaltyTicketStatus.Pending
                 && (t.Type == PenaltyTicketType.Late || t.Type == PenaltyTicketType.EarlyLeave
                     || t.Type == PenaltyTicketType.ForgotCheck || t.Type == PenaltyTicketType.UnauthorizedLeave),
            cancellationToken: cancellationToken))
            .Where(AutoPenaltyTickets.IsAuto)
            .ToList();
        foreach (var ticket in stale)
        {
            ticket.Status = PenaltyTicketStatus.Cancelled;
            ticket.UpdatedAt = DateTime.UtcNow;
            ticket.UpdatedBy = "RecalculatePenalties";
            await penaltyTicketRepository.UpdateAsync(ticket, cancellationToken);
        }

        if (dayPunches.Count == 0)
        {
            // Không có lượt chấm: bộ xử lý theo lượt không chạy → tự xét «Nghỉ không phép» (gỡ ngày nghỉ, xóa lượt chấm,
            // hủy duyệt phép thì phiếu phải có lại).
            await ProcessEmptyDayAsync(storeId, employeeId, logicalWorkDate.Date, linkedDeviceUsers, storesDayEnd, cancellationToken);
            return;
        }

        foreach (var group in dayPunches.GroupBy(a => a.DeviceId))
        {
            var device = await deviceRepository.GetSingleAsync(
                d => d.Id == group.Key,
                cancellationToken: cancellationToken);
            if (device == null || device.StoreId != storeId)
                continue;
            await UpdateShiftAttendancesAsync(group.ToList(), device);
        }
    }

    public async Task<List<DateTime>> WorkDatesOfPunchesAsync(
        Guid storeId, Guid employeeId, IEnumerable<DateTime> punchTimes, CancellationToken cancellationToken = default)
    {
        var days = new List<DateTime>();
        foreach (var t in punchTimes)
        {
            var (_, cut) = await EmployeeDayEndAsync(storeId, employeeId, t.Date, cancellationToken);
            var day = GetLogicalDate(t, cut);
            if (!days.Contains(day)) days.Add(day);
        }
        return days;
    }

    /// <summary>
    /// «Giờ kết thúc ngày» của cửa hàng + mốc cắt ngày của nhân viên (cửa hàng chưa đặt thì theo ca đêm của người đó).
    /// </summary>
    private async Task<(TimeSpan Store, TimeSpan Employee)> EmployeeDayEndAsync(
        Guid storeId, Guid employeeId, DateTime day, CancellationToken ct)
    {
        var setting = await appSettingsRepository.GetSingleAsync(
            s => s.StoreId == storeId && s.Key == "day_end_time", cancellationToken: ct);
        if (setting?.Value != null && TimeSpan.TryParse(setting.Value, out var storeEnd) && storeEnd > TimeSpan.Zero)
            return (storeEnd, storeEnd);
        var next = day.Date.AddDays(1);
        var benefit = (await employeeBenefitRepository.GetAllAsync(
                eb => eb.EmployeeId == employeeId && eb.EffectiveDate < next && (eb.EndDate == null || eb.EndDate >= day.Date),
                includeProperties: ["Benefit"], cancellationToken: ct))
            .OrderByDescending(x => x.EffectiveDate).FirstOrDefault();
        if (string.IsNullOrWhiteSpace(ParseDescField(benefit?.Benefit?.Description, "shifts")))
            return (TimeSpan.Zero, TimeSpan.Zero);
        var templates = (await shiftTemplateRepository.GetAllAsync(
                st => st.StoreId == storeId && st.IsActive, cancellationToken: ct))
            .GroupBy(st => NormalizeShiftName(st.Name))
            .ToDictionary(g => g.Key, g => g.First());
        return (TimeSpan.Zero, OvernightTail(benefit, templates));
    }

    /// <summary>Xét phiếu cuối ngày cho MỘT nhân viên, MỘT ngày không có lượt chấm nào.</summary>
    private async Task ProcessEmptyDayAsync(
        Guid storeId, Guid employeeId, DateTime day, List<DeviceUser> linkedDeviceUsers, TimeSpan storesDayEnd,
        CancellationToken ct)
    {
        var deviceIds = linkedDeviceUsers.Select(du => du.DeviceId).Distinct().ToList();
        var device = await deviceRepository.GetSingleAsync(
            d => deviceIds.Contains(d.Id) && d.StoreId == storeId, cancellationToken: ct);
        if (device == null) return;

        var next = day.AddDays(1);
        List<Guid> ids = [employeeId];
        var schedules = (await workScheduleRepository.GetAllAsync(
                ws => ws.EmployeeUserId == employeeId && ws.Date >= day && ws.Date < next
                      && ws.Deleted == null && ws.StoreId == storeId, cancellationToken: ct))
            .GroupBy(ws => (ws.EmployeeUserId, ws.Date.Date))
            .ToDictionary(g => g.Key, g => g.ToList());
        var employees = (await employeeEntityRepository.GetAllAsync(e => e.Id == employeeId, cancellationToken: ct))
            .ToDictionary(e => e.Id);
        var dayTickets = (await penaltyTicketRepository.GetAllAsync(
            t => t.StoreId == storeId && t.ViolationDate >= day && t.ViolationDate < next, cancellationToken: ct)).ToList();
        var counts = new Dictionary<DateTime, int>
        {
            [day] = (int)Math.Max(dayTickets.Count, DocCodeSeq.Max(dayTickets.Select(t => t.TicketCode), $"PP-{day:yyyyMMdd}-")),
        };
        var benefits = (await employeeBenefitRepository.GetAllAsync(
                eb => eb.EmployeeId == employeeId && eb.EffectiveDate < next && (eb.EndDate == null || eb.EndDate >= day),
                includeProperties: ["Benefit"], cancellationToken: ct))
            .GroupBy(eb => eb.EmployeeId)
            .ToDictionary(g => g.Key, g => g.OrderByDescending(x => x.EffectiveDate).First());
        var templates = (await shiftTemplateRepository.GetAllAsync(
                st => st.StoreId == storeId && st.IsActive, cancellationToken: ct))
            .GroupBy(st => NormalizeShiftName(st.Name))
            .ToDictionary(g => g.Key, g => g.First());

        // Chỉ lập lại khi ngày này TỪNG có phiếu cuối ngày: sửa lịch cũ của người chưa từng bị phạt không được đẻ thêm phiếu.
        if (!dayTickets.Any(t => t.EmployeeId == employeeId && AutoPenaltyTickets.IsAuto(t)
                && t.Type is PenaltyTicketType.UnauthorizedLeave or PenaltyTicketType.ForgotCheck))
            return;

        await ProcessDayCompletionPenaltiesAsync(device, ids, [day], day, day,
            await EnsurePenaltySettingAsync(storeId), schedules, employees,
            dayTickets.Where(t => t.EmployeeId == employeeId).ToList(), counts, benefits, templates, storesDayEnd);
    }

    public async Task<int> BackfillPenaltyTicketsAsync(
        Guid storeId, DateTime fromDate, DateTime toDate, CancellationToken cancellationToken = default)
    {
        var from = fromDate.Date;
        var toExclusive = toDate.Date.AddDays(1);
        if (toExclusive <= from)
            return 0;

        var devices = (await deviceRepository.GetAllAsync(
            d => d.StoreId == storeId,
            cancellationToken: cancellationToken)).ToList();
        if (devices.Count == 0)
            return 0;

        var deviceIds = devices.Select(d => d.Id).ToList();
        var attendances = (await attendanceRepository.GetAllAsync(
            a => deviceIds.Contains(a.DeviceId)
                 && a.AttendanceTime >= from
                 && a.AttendanceTime < toExclusive,
            cancellationToken: cancellationToken)).ToList();

        var processed = 0;
        foreach (var group in attendances.GroupBy(a => a.DeviceId))
        {
            var device = devices.FirstOrDefault(d => d.Id == group.Key);
            if (device == null) continue;
            foreach (var batch in group.OrderBy(a => a.AttendanceTime).Chunk(200))
            {
                await UpdateShiftAttendancesAsync(batch, device);
                processed += batch.Length;
            }
        }

        logger.LogInformation(
            "BackfillPenaltyTickets: store {StoreId}, {From:yyyy-MM-dd}–{To:yyyy-MM-dd}, processed {Count} punches",
            storeId, from, toDate.Date, processed);
        return processed;
    }
}