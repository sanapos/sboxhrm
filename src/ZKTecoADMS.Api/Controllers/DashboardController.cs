using Microsoft.AspNetCore.Authorization;
using Microsoft.AspNetCore.Mvc;
using Microsoft.EntityFrameworkCore;
using ZKTecoADMS.Api.Authorization;
using ZKTecoADMS.Api.Controllers.Base;
using ZKTecoADMS.Api.Controllers.Reports;
using ZKTecoADMS.Api.Models.Responses;
using ZKTecoADMS.Application.Constants;
using ZKTecoADMS.Application.DTOs.Dashboard;
using ZKTecoADMS.Application.Models;
using ZKTecoADMS.Application.Queries.Dashboard.GetManagerDashboard;
using ZKTecoADMS.Application.Queries.Dashboard.GetEmployeeDashboard;
using ZKTecoADMS.Application.Queries.Dashboard.GetTodayShift;
using ZKTecoADMS.Application.Queries.Dashboard.GetNextShift;
using ZKTecoADMS.Application.Queries.Dashboard.GetCurrentAttendance;
using ZKTecoADMS.Application.Queries.Dashboard.GetAttendanceStats;
using ZKTecoADMS.Domain.Enums;
using ZKTecoADMS.Infrastructure;
using ZKTecoADMS.Infrastructure.Services;

namespace ZKTecoADMS.Api.Controllers;

[ApiController]
[Route("api/[controller]")]
public class DashboardController(
    IMediator mediator,
    ILogger<DashboardController> logger,
    ZKTecoDbContext dbContext
) : AuthenticatedControllerBase
{
    /// <summary>
    /// Get manager dashboard with core information
    /// </summary>
    /// <param name="date">Date for the dashboard data (optional, defaults to today)</param>
    /// <returns>Dashboard data with employees on leave, absent, late, and attendance rate</returns>
    [HttpGet("manager")]
    // Kế toán có quyền Tổng quan cũng xem được số chuyên cần (trước đây 403 → phần nhân sự trống).
    [Authorize(Policy = PolicyNames.ManagerOrAccountant)]
    [RequireModulePermission("Dashboard", ModulePermissionAction.View)]
    [ProducesResponseType(typeof(AppResponse<ManagerDashboardDto>), StatusCodes.Status200OK)]
    [ProducesResponseType(StatusCodes.Status401Unauthorized)]
    [ProducesResponseType(StatusCodes.Status403Forbidden)]
    public async Task<ActionResult<AppResponse<ManagerDashboardDto>>> GetManagerDashboard(
        [FromQuery] DateTime? date = null)
    {
        try
        {
            // Default to VN-local today (server may run in UTC — DateTime.Today would be wrong).
            var targetDate = date?.Date ?? DateTime.UtcNow.AddHours(7).Date;

            var query = new GetManagerDashboardQuery(
                CurrentUserId,
                targetDate,
                CurrentUserRole,
                CurrentStoreId
            );

            var result = await mediator.Send(query);

            return Ok(result);
        }
        catch (Exception ex)
        {
            logger.LogError(ex, "Error retrieving manager dashboard data");
            return StatusCode(500, AppResponse<ManagerDashboardDto>.Fail("An error occurred while retrieving manager dashboard data"));
        }
    }

    // Employee Dashboard Endpoints

    /// <summary>
    /// Get complete employee dashboard data
    /// </summary>
    /// <param name="period">Period for attendance stats (week, month, year)</param>
    [HttpGet("employee")]
    [Authorize(Policy = PolicyNames.AtLeastEmployee)]
    [RequireModulePermission("Dashboard", ModulePermissionAction.View)]
    [ProducesResponseType(typeof(AppResponse<EmployeeDashboardDto>), StatusCodes.Status200OK)]
    [ProducesResponseType(StatusCodes.Status401Unauthorized)]
    public async Task<ActionResult<AppResponse<EmployeeDashboardDto>>> GetEmployeeDashboard([FromQuery] string period = "week")
    {
        try
        {
            var query = new GetEmployeeDashboardQuery(CurrentUserId, period);
            var result = await mediator.Send(query);
            return Ok(result);
        }
        catch (Exception ex)
        {
            logger.LogError(ex, "Error retrieving employee dashboard");
            return StatusCode(500, AppResponse<EmployeeDashboardDto>.Fail("An error occurred while retrieving employee dashboard"));
        }
    }

    /// <summary>
    /// Get Current Shift information
    /// </summary>
    [HttpGet("shifts/today")]
    [Authorize(Policy = PolicyNames.AtLeastEmployee)]
    [RequireModulePermission("Dashboard", ModulePermissionAction.View)]
    [ProducesResponseType(typeof(AppResponse<ShiftInfoDto>), StatusCodes.Status200OK)]
    [ProducesResponseType(StatusCodes.Status401Unauthorized)]
    public async Task<ActionResult<AppResponse<ShiftInfoDto>>> GetTodayShift()
    {
        try
        {
            var query = new GetTodayShiftQuery(CurrentUserId);
            var result = await mediator.Send(query);
            return Ok(result);
        }
        catch (Exception ex)
        {
            logger.LogError(ex, "Error retrieving Current Shift");
            return StatusCode(500, AppResponse<ShiftInfoDto>.Fail("An error occurred while retrieving Current Shift"));
        }
    }

    /// <summary>
    /// Get next upcoming shift
    /// </summary>
    [HttpGet("shifts/next")]
    [Authorize(Policy = PolicyNames.AtLeastEmployee)]
    [RequireModulePermission("Dashboard", ModulePermissionAction.View)]
    [ProducesResponseType(typeof(AppResponse<ShiftInfoDto>), StatusCodes.Status200OK)]
    [ProducesResponseType(StatusCodes.Status401Unauthorized)]
    public async Task<ActionResult<AppResponse<ShiftInfoDto>>> GetNextShift()
    {
        try
        {
            var query = new GetNextShiftQuery(CurrentUserId);
            var result = await mediator.Send(query);
            return Ok(result);
        }
        catch (Exception ex)
        {
            logger.LogError(ex, "Error retrieving next shift");
            return StatusCode(500, AppResponse<ShiftInfoDto>.Fail("An error occurred while retrieving next shift"));
        }
    }

    /// <summary>
    /// Get current day attendance status
    /// </summary>
    [HttpGet("attendance/current")]
    [Authorize(Policy = PolicyNames.AtLeastEmployee)]
    [RequireModulePermission("Dashboard", ModulePermissionAction.View)]
    [ProducesResponseType(typeof(AppResponse<AttendanceInfoDto>), StatusCodes.Status200OK)]
    [ProducesResponseType(StatusCodes.Status401Unauthorized)]
    public async Task<ActionResult<AppResponse<AttendanceInfoDto>>> GetCurrentAttendance()
    {
        try
        {
            var query = new GetCurrentAttendanceQuery(CurrentUserId);
            var result = await mediator.Send(query);
            return Ok(result);
        }
        catch (Exception ex)
        {
            logger.LogError(ex, "Error retrieving current attendance");
            return StatusCode(500, AppResponse<AttendanceInfoDto>.Fail("An error occurred while retrieving current attendance"));
        }
    }

    /// <summary>
    /// Get attendance statistics for a period
    /// </summary>
    /// <param name="period">Period for stats (week, month, year)</param>
    [HttpGet("attendance/stats")]
    [Authorize(Policy = PolicyNames.AtLeastEmployee)]
    [RequireModulePermission("Dashboard", ModulePermissionAction.View)]
    [ProducesResponseType(typeof(AppResponse<AttendanceStatsDto>), StatusCodes.Status200OK)]
    [ProducesResponseType(StatusCodes.Status400BadRequest)]
    [ProducesResponseType(StatusCodes.Status401Unauthorized)]
    public async Task<ActionResult<AppResponse<AttendanceStatsDto>>> GetAttendanceStats([FromQuery] string period = "week")
    {
        try
        {
            var query = new GetAttendanceStatsQuery(CurrentUserId, period);
            var result = await mediator.Send(query);
            return Ok(result);
        }
        catch (Exception ex)
        {
            logger.LogError(ex, "Error retrieving attendance stats");
            return StatusCode(500, AppResponse<AttendanceStatsDto>.Fail("An error occurred while retrieving attendance stats"));
        }
    }

    /// <summary>Một dòng «Nhân viên hôm nay» — theo chấm công thực tế (giờ VN, «HH:mm»).</summary>
    public sealed record TodayEmployeeRow(
        Guid EmployeeId, string EmployeeCode, string FullName, string? Department,
        string? ShiftName, string? ShiftStart, string? ShiftEnd,
        string? CheckIn, string? CheckOut, string Status, int LateMinutes, string? Note = null);

    /// <summary>Lịch theo (id, ngày) — thêm khóa Employee.Id ↔ ApplicationUserId tương ứng để tra theo cách nào cũng khớp.</summary>
    private static Dictionary<(Guid, DateTime), T> BuildScheduleIndex<T>(
        IEnumerable<T> rows, Func<T, Guid> id, Func<T, DateTime> date,
        IReadOnlyDictionary<Guid, Guid> userIdByEmp, IReadOnlyDictionary<Guid, Guid> empIdByUser)
    {
        var map = new Dictionary<(Guid, DateTime), T>();
        foreach (var r in rows)
        {
            var key = id(r);
            var day = date(r);
            map.TryAdd((key, day), r);
            if (userIdByEmp.TryGetValue(key, out var u)) map.TryAdd((u, day), r);
            if (empIdByUser.TryGetValue(key, out var e)) map.TryAdd((e, day), r);
        }
        return map;
    }

    /// <summary>
    /// Get attendance trends for the last N days
    /// </summary>
    [HttpGet("attendance-trends")]
    [Authorize(Policy = PolicyNames.ManagerOrAccountant)]
    [RequireModulePermission("Dashboard", ModulePermissionAction.View)]
    public async Task<IActionResult> GetAttendanceTrends(
        [FromQuery] int days = 30,
        [FromQuery] Guid? branchId = null,
        [FromQuery] bool includeChildBranches = true)
    {
        try
        {
            var storeId = RequiredStoreId;
            days = Math.Clamp(days, 1, 90);
            var endDate = DateTime.UtcNow.AddHours(7).Date;
            // N ngày tính cả hôm nay (trước AddDays(-days) ra N+1 ngày: «7 ngày gần nhất» vẽ 8 cột).
            var startDate = endDate.AddDays(-(days - 1));
            var rangeStart = startDate;
            var rangeEnd = endDate.AddDays(1);

            // Load employees with ApplicationUserId for WorkSchedule lookup — bỏ NV đã nghỉ việc
            // (trước đây cộng vào tổng / vắng).
            var employeesQuery = dbContext.Employees
                .Where(e => e.StoreId == storeId && e.Deleted == null && e.WorkStatus != EmployeeWorkStatus.Resigned);
            // Chi nhánh đang xem (như số bán hàng ở Tổng quan): ?branchId= hoặc chi nhánh lọc của request,
            // và chỉ chi nhánh người xem được phép.
            var bctx = HttpContext.BranchContext();
            branchId ??= bctx?.StoreUsesBranches == true ? bctx.FilterBranchId : null;
            employeesQuery = await BranchQueryHelper.ApplyBranchFilterAsync(
                employeesQuery, dbContext, storeId, branchId, includeChildBranches);
            if (bctx is { StoreUsesBranches: true, AllowedBranchIds: { } allowedBranches })
            {
                var allowedList = allowedBranches.ToList();
                var hqForScope = bctx.HeadquarterBranchId ?? Guid.Empty;
                employeesQuery = employeesQuery.Where(e => allowedList.Contains(e.BranchId ?? hqForScope));
            }

            var employeeData = await employeesQuery
                .Select(e => new { e.Id, e.EmployeeCode, e.ApplicationUserId, e.FirstName, e.LastName, e.Department })
                .ToListAsync();

            var empIds = employeeData.Select(e => e.Id).ToList();
            var deviceUsers = await dbContext.DeviceUsers
                .AsNoTracking()
                .Where(du => du.EmployeeId.HasValue && empIds.Contains(du.EmployeeId.Value))
                .Select(du => new { du.Pin, EmployeeId = du.EmployeeId!.Value })
                .ToListAsync();

            // PIN máy → Employee.Id (DeviceUser đã gán mã NV + EmployeeCode tương thích)
            var pinToEmpId = new Dictionary<string, Guid>(StringComparer.OrdinalIgnoreCase);
            foreach (var du in deviceUsers)
            {
                if (string.IsNullOrWhiteSpace(du.Pin)) continue;
                if (!pinToEmpId.ContainsKey(du.Pin))
                    pinToEmpId[du.Pin] = du.EmployeeId;
            }
            foreach (var e in employeeData)
            {
                if (string.IsNullOrWhiteSpace(e.EmployeeCode)) continue;
                if (!pinToEmpId.ContainsKey(e.EmployeeCode))
                    pinToEmpId[e.EmployeeCode] = e.Id;
            }

            var empById = employeeData.ToDictionary(e => e.Id);
            var allPins = pinToEmpId.Keys.ToList();
            var pinToUserId = new Dictionary<string, Guid>(StringComparer.OrdinalIgnoreCase);
            var pinToName = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
            var pinToEmpCode = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
            foreach (var kv in pinToEmpId)
            {
                if (!empById.TryGetValue(kv.Value, out var emp)) continue;
                if (emp.ApplicationUserId.HasValue)
                    pinToUserId[kv.Key] = emp.ApplicationUserId.Value;
                pinToName[kv.Key] = $"{emp.LastName} {emp.FirstName}".Trim();
                pinToEmpCode[kv.Key] = emp.EmployeeCode;
            }

            var attendances = await dbContext.AttendanceLogs
                .Where(a => a.Device != null && a.Device.StoreId == storeId
                    && a.AttendanceTime >= rangeStart
                    && a.AttendanceTime < rangeEnd
                    && allPins.Contains(a.PIN))
                .Select(a => new { a.PIN, a.AttendanceTime, a.AttendanceState })
                .ToListAsync();

            // AttendanceTime = giờ tường VN trong DB (máy ZKTeco / mobile).
            var vnAttendances = attendances
                .Select(a => new { a.PIN, VnTime = a.AttendanceTime, a.AttendanceState })
                .ToList();

            // Load ShiftTemplates for the store (used as fallback when no WorkSchedule exists)
            var shiftTemplates = await dbContext.ShiftTemplates
                .Where(st => st.StoreId == storeId && st.IsActive)
                .Select(st => new {
                    st.Id, st.Name, st.StartTime, st.EndTime,
                    st.LateGraceMinutes, st.EarlyLeaveGraceMinutes, st.EarlyCheckInMinutes
                })
                .ToListAsync();

            // Load WorkSchedules with ShiftTemplate for the date range
            var userIds = pinToUserId.Values.ToList();
            // Lịch làm việc lưu theo Employee.Id (bản ghi cũ có thể theo tài khoản) — tra cả hai.
            var scheduleKeys = userIds.Concat(employeeData.Select(e => e.Id)).Distinct().ToList();
            var workScheduleData = await dbContext.WorkSchedules
                .Where(ws => ws.Date >= startDate && ws.Date < endDate.AddDays(1)
                    && scheduleKeys.Contains(ws.EmployeeUserId))
                .Select(ws => new {
                    ws.EmployeeUserId,
                    Date = ws.Date.Date,
                    ws.IsDayOff,
                    OverrideStart = ws.StartTime,
                    OverrideEnd = ws.EndTime,
                    ShiftStart = ws.Shift != null ? ws.Shift.StartTime : (TimeSpan?)null,
                    ShiftEnd = ws.Shift != null ? (TimeSpan?)ws.Shift.EndTime : null,
                    LateGraceMinutes = ws.Shift != null ? ws.Shift.LateGraceMinutes : 5,
                    EarlyLeaveGraceMinutes = ws.Shift != null ? ws.Shift.EarlyLeaveGraceMinutes : 5,
                    ShiftName = ws.Shift != null ? ws.Shift.Name : null
                })
                .ToListAsync();

            // Index: (id, date) → lịch — khóa theo CẢ Employee.Id lẫn ApplicationUserId của NV đó, để mọi chỗ tra
            // (theo PIN → tài khoản, hay theo NV) đều khớp.
            var userIdByEmp = employeeData.Where(e => e.ApplicationUserId != null)
                .ToDictionary(e => e.Id, e => e.ApplicationUserId!.Value);
            var empIdByUser = employeeData.Where(e => e.ApplicationUserId != null)
                .GroupBy(e => e.ApplicationUserId!.Value)
                .ToDictionary(g => g.Key, g => g.First().Id);
            var scheduleIndex = BuildScheduleIndex(workScheduleData, w => w.EmployeeUserId, w => w.Date, userIdByEmp, empIdByUser);

            var defaultStart = new TimeSpan(8, 30, 0);
            var trends = new List<object>();

            // ── Ai phải đi làm ngày d (để tính vắng): lịch làm việc nếu NV có xếp lịch trong kỳ;
            // không thì theo ngày nghỉ tuần của thiết lập lương (chưa có thiết lập lương → nghỉ Chủ nhật).
            // Trước đây bỏ qua thứ 7 / Chủ nhật với mọi cửa hàng và coi mọi NV không chấm công là vắng.
            var empIdsList = employeeData.Select(e => e.Id).ToList();
            var benefitRows = await dbContext.EmployeeBenefits.AsNoTracking()
                .Where(eb => empIdsList.Contains(eb.EmployeeId) && eb.Deleted == null && eb.EffectiveDate <= endDate.AddDays(1))
                .Select(eb => new { eb.EmployeeId, eb.EffectiveDate, eb.Benefit.WeeklyOffDays, eb.Benefit.PaidLeaveType, eb.Benefit.RateType, eb.Benefit.Description, eb.Benefit.AttendanceMode })
                .ToListAsync();

            // Ca tính đi trễ / về sớm: CHỈ ca gán trong thiết lập lương — mẫu lương («shifts:Ca sáng,Ca chiều»)
            // và bậc lương ca (danh sách NV) — như bảng công, báo cáo Đi trễ / Về sớm và bảng lương (payroll_engine).
            // Lịch xếp ca không dùng để tính trễ (trước đây Tổng quan lấy ca theo lịch → báo trễ trong khi báo cáo ra 0).
            static string NormShift(string? s) =>
                System.Text.RegularExpressions.Regex.Replace((s ?? string.Empty).Trim().ToLowerInvariant(), @"\s+", " ");
            var templateByName = shiftTemplates
                .Where(st => !string.IsNullOrWhiteSpace(st.Name))
                .GroupBy(st => NormShift(st.Name))
                .ToDictionary(g => g.Key, g => g.First());
            var templateById = shiftTemplates.ToDictionary(st => st.Id);
            var empIdSet = empIdsList.ToHashSet();
            var assignedShiftIds = new Dictionary<Guid, List<Guid>>();
            void AssignShift(Guid empId, Guid shiftId)
            {
                if (!empIdSet.Contains(empId) || !templateById.ContainsKey(shiftId)) return;
                if (!assignedShiftIds.TryGetValue(empId, out var list)) assignedShiftIds[empId] = list = new List<Guid>();
                if (!list.Contains(shiftId)) list.Add(shiftId);
            }
            foreach (var g in benefitRows.GroupBy(b => b.EmployeeId))
            {
                var desc = g.OrderByDescending(x => x.EffectiveDate).First().Description;
                var shiftsField = string.Empty;
                foreach (var part in (desc ?? string.Empty).Split('|'))
                {
                    var idx = part.IndexOf(':');
                    if (idx > 0 && string.Equals(part[..idx].Trim(), "shifts", StringComparison.OrdinalIgnoreCase))
                    {
                        shiftsField = part[(idx + 1)..].Trim();
                        break;
                    }
                }
                foreach (var raw in shiftsField.Split(',', StringSplitOptions.TrimEntries | StringSplitOptions.RemoveEmptyEntries))
                    if (templateByName.TryGetValue(NormShift(raw), out var st)) AssignShift(g.Key, st.Id);
            }
            var shiftLevels = await dbContext.Set<ZKTecoADMS.Domain.Entities.ShiftSalaryLevel>().AsNoTracking()
                .Where(l => (l.StoreId == storeId || l.StoreId == null) && l.EmployeeIds != null && l.EmployeeIds != "")
                .Select(l => new { l.ShiftTemplateId, l.EmployeeIds })
                .ToListAsync();
            foreach (var lvl in shiftLevels)
            {
                List<string>? ids = null;
                try { ids = System.Text.Json.JsonSerializer.Deserialize<List<string>>(lvl.EmployeeIds!); } catch { /* JSON hỏng */ }
                foreach (var raw in ids ?? [])
                    if (Guid.TryParse(raw, out var eg)) AssignShift(eg, lvl.ShiftTemplateId);
            }
            const string NoShiftLabel = "Chưa gán ca";
            // NV chưa gán ca → không tính trễ / sớm: báo cho khách biết vì sao (bỏ NV chấm tự do free2 / fullday / any
            // — không tính trễ có chủ đích, như báo cáo Đi trễ / Về sớm).
            var freeModeEmpIds = benefitRows
                .GroupBy(b => b.EmployeeId)
                .Where(g => g.OrderByDescending(x => x.EffectiveDate).First().AttendanceMode is { } mode
                    && (mode.Equals("free2", StringComparison.OrdinalIgnoreCase)
                        || mode.Equals("fullday", StringComparison.OrdinalIgnoreCase)
                        || mode.Equals("any", StringComparison.OrdinalIgnoreCase)))
                .Select(g => g.Key)
                .ToHashSet();
            var noShift = NoShiftNotice.Build(shiftTemplates.Count > 0, employeeData
                .Where(e => !freeModeEmpIds.Contains(e.Id)
                    && (!assignedShiftIds.TryGetValue(e.Id, out var sl) || sl.Count == 0))
                .Select(e => (e.Id, e.EmployeeCode, $"{e.LastName} {e.FirstName}".Trim())));
            // NV lương theo giờ: không có lịch ngày đó thì không phải đi làm (không tính «Vắng»).
            var hourlyEmpIds = benefitRows
                .GroupBy(b => b.EmployeeId)
                .Where(g => g.OrderByDescending(x => x.EffectiveDate).First().RateType == SalaryRateType.Hourly)
                .Select(g => g.Key)
                .ToHashSet();
            // Ngày nghỉ tuần theo thiết lập lương — dùng chung với các báo cáo công (WeeklyOffCalendar).
            var weeklyOff = WeeklyOffCalendar.FromRows(
                benefitRows.Select(b => (b.EmployeeId, b.EffectiveDate, b.WeeklyOffDays, b.PaidLeaveType)));
            var usersWithSchedule = new HashSet<Guid>(workScheduleData.Select(w => w.EmployeeUserId));
            foreach (var id in usersWithSchedule.ToList())
            {
                if (userIdByEmp.TryGetValue(id, out var u2)) usersWithSchedule.Add(u2);
                if (empIdByUser.TryGetValue(id, out var e2)) usersWithSchedule.Add(e2);
            }
            var leaveRows = await dbContext.Leaves.AsNoTracking()
                .Where(l => l.Status == LeaveStatus.Approved && l.StartDate < rangeEnd && l.EndDate >= rangeStart
                            && userIds.Contains(l.EmployeeUserId))
                .Select(l => new { l.EmployeeUserId, l.StartDate, l.EndDate })
                .ToListAsync();

            bool ExpectedToWork(Guid empId, Guid? userId, DateTime day)
            {
                if (usersWithSchedule.Contains(empId))
                    return scheduleIndex.TryGetValue((empId, day), out var se) && !se.IsDayOff;
                if (userId is Guid u && usersWithSchedule.Contains(u))
                    return scheduleIndex.TryGetValue((u, day), out var s) && !s.IsDayOff;
                if (hourlyEmpIds.Contains(empId)) return false;
                return !weeklyOff.IsWeeklyOff(empId, day);
            }

            // Lý do NV không phải đi làm ngày d (Tổng quan trả lời «các bạn còn lại đâu»).
            string OffReason(Guid empId, Guid? userId, DateTime day)
            {
                var hasSched = usersWithSchedule.Contains(empId) || (userId is Guid u0 && usersWithSchedule.Contains(u0));
                if (hasSched)
                {
                    var found = scheduleIndex.TryGetValue((empId, day), out var se)
                        || (userId is Guid u1 && scheduleIndex.TryGetValue((u1, day), out se));
                    return found && se!.IsDayOff ? "Nghỉ theo lịch" : "Chưa xếp ca hôm nay";
                }
                if (hourlyEmpIds.Contains(empId)) return "Lương giờ, chưa xếp ca";
                return "Ngày nghỉ tuần";
            }

            var leavesByUser = leaveRows.ToLookup(l => l.EmployeeUserId);
            bool OnLeave(Guid? userId, DateTime day) =>
                userId is Guid u && leavesByUser[u].Any(l => l.StartDate.Date <= day && l.EndDate.Date >= day);

            // Chia sẵn lượt chấm theo ngày, rồi theo nhân viên trong ngày. Trước đây mỗi ngày quét lại mọi lượt chấm của
            // cả kỳ và mỗi nhân viên quét lại mọi lượt trong ngày (số lượt × số NV × số ngày) → công ty 500 người đợi lâu.
            var attendancesByDay = vnAttendances.ToLookup(a => a.VnTime.Date);

            for (var d = startDate; d <= endDate; d = d.AddDays(1))
            {

                var dayAttendances = attendancesByDay[d].ToList();
                var dayByEmp = dayAttendances
                    .Where(a => pinToEmpId.ContainsKey(a.PIN))
                    .ToLookup(a => pinToEmpId[a.PIN]);
                // Gộp theo Employee.Id — một NV có nhiều PIN máy chỉ tính 1 lần có mặt.
                var presentEmpIds = dayAttendances
                    .Select(a => pinToEmpId.TryGetValue(a.PIN, out var id) ? id : (Guid?)null)
                    .Where(id => id.HasValue)
                    .Select(id => id!.Value)
                    .Distinct()
                    .ToList();
                var lateCount = 0;
                var onTimeCount = 0;
                var earlyLeaveCount = 0;

                // shiftName → (present, late, earlyLeave)
                var shiftStats = new Dictionary<string, (int Present, int Late, int EarlyLeave)>();
                var lateEmps = new List<object>();
                var earlyEmps = new List<object>();
                // «Nhân viên hôm nay» trên Tổng quan: theo chấm công thực tế (chỉ ngày cuối = hôm nay).
                var dayRows = d == endDate ? new List<TodayEmployeeRow>() : null;

                foreach (var empId in presentEmpIds)
                {
                    var mine = dayByEmp[empId].ToList();
                    // Lượt vào; máy / app không ghi loại vào-ra → lần chấm đầu ngày (trước đây NV này
                    // được tính có mặt nhưng không vào «đúng giờ» lẫn «trễ» → cột biểu đồ hụt).
                    var checkIn = mine
                        .Where(a => a.AttendanceState == AttendanceStates.CheckIn)
                        .OrderBy(a => a.VnTime)
                        .FirstOrDefault()
                        ?? mine.OrderBy(a => a.VnTime).FirstOrDefault();
                    if (checkIn == null) continue;

                    var resolvePin = checkIn.PIN;

                    // Resolve per-employee shift start/end time
                    var threshold = defaultStart;
                    var graceMin = 5;
                    var shiftLabel = (string?)null;
                    TimeSpan? shiftEnd = null;
                    var earlyGraceMin = 5;

                    // Ca gán trong thiết lập lương: chọn ca có giờ vào gần lượt chấm nhất (trong cửa sổ ca).
                    // Chưa gán ca / chấm ngoài mọi ca → có mặt, không tính trễ / sớm (như bảng công).
                    if (assignedShiftIds.TryGetValue(empId, out var myShiftIds) && myShiftIds.Count > 0)
                    {
                        var checkInMins = checkIn.VnTime.TimeOfDay.TotalMinutes;
                        var best = myShiftIds.Select(id => templateById[id])
                            .Where(st => {
                                var windowStart = st.StartTime.TotalMinutes - st.EarlyCheckInMinutes;
                                return checkInMins >= windowStart && checkInMins <= st.StartTime.TotalMinutes + 180;
                            })
                            .OrderBy(st => Math.Abs(st.StartTime.TotalMinutes - checkInMins))
                            .FirstOrDefault();
                        if (best != null)
                        {
                            shiftLabel = best.Name;
                            threshold = best.StartTime;
                            graceMin = best.LateGraceMinutes;
                            shiftEnd = best.EndTime;
                            earlyGraceMin = best.EarlyLeaveGraceMinutes;
                        }
                    }

                    var hasShift = shiftLabel != null;
                    shiftLabel ??= NoShiftLabel;

                    if (!shiftStats.ContainsKey(shiftLabel))
                        shiftStats[shiftLabel] = (0, 0, 0);

                    var isLate = hasShift && checkIn.VnTime.TimeOfDay > threshold + TimeSpan.FromMinutes(graceMin);

                    // Kiểm tra về sớm: lấy lần checkout cuối cùng trong ngày
                    var checkOut = mine
                        .Where(a => a.AttendanceState == AttendanceStates.CheckOut)
                        .OrderByDescending(a => a.VnTime)
                        .FirstOrDefault();
                    if (dayRows != null)
                    {
                        // Giờ ra hiển thị: lượt ra cuối; máy không ghi loại vào/ra → lần chấm cuối (nếu khác lần vào).
                        var lastPunch = checkOut ?? mine
                            .Where(a => a.VnTime > checkIn.VnTime)
                            .OrderByDescending(a => a.VnTime).FirstOrDefault();
                        var emp = empById[empId];
                        // Ân hạn chỉ quyết định CÓ tính trễ hay không; số phút trễ tính từ giờ vào ca
                        // (ca 7:00, ân hạn 5 phút, vào 7:07 → trễ 7 phút — như bảng công / phiếu phạt).
                        // Trước đây trừ cả ân hạn → hiện «trễ 2 phút».
                        var lateBy = checkIn.VnTime.TimeOfDay - threshold;
                        var lateRow = isLate;
                        dayRows.Add(new TodayEmployeeRow(
                            emp.Id, emp.EmployeeCode, $"{emp.LastName} {emp.FirstName}".Trim(), emp.Department,
                            shiftLabel, hasShift ? threshold.ToString(@"hh\:mm") : null, shiftEnd?.ToString(@"hh\:mm"),
                            checkIn.VnTime.ToString("HH:mm"), lastPunch?.VnTime.ToString("HH:mm"),
                            lateRow ? "Late" : "Present",
                            lateRow ? (int)lateBy.TotalMinutes : 0));
                    }
                    var isEarly = hasShift && checkOut != null && shiftEnd.HasValue
                        && checkOut.VnTime.TimeOfDay < shiftEnd.Value - TimeSpan.FromMinutes(earlyGraceMin);

                    if (isLate) lateCount++;
                    else onTimeCount++;
                    if (isEarly) earlyLeaveCount++;

                    var cur = shiftStats[shiftLabel];
                    shiftStats[shiftLabel] = (
                        cur.Present + 1,
                        cur.Late + (isLate ? 1 : 0),
                        cur.EarlyLeave + (isEarly ? 1 : 0)
                    );

                    // Track employee details for late/early lists (mã NV, không phải PIN máy)
                    var empCode = pinToEmpCode.TryGetValue(resolvePin, out var code) ? code : resolvePin;
                    var empName = pinToName.TryGetValue(resolvePin, out var n2) ? n2 : empCode;
                    if (isLate)
                    {
                        var lateMins = (int)(checkIn.VnTime.TimeOfDay - threshold).TotalMinutes;
                        lateEmps.Add(new { pin = empCode, name = empName, checkIn = checkIn.VnTime.ToString("HH:mm"), lateMinutes = lateMins, shift = shiftLabel });
                    }
                    if (isEarly && checkOut != null && shiftEnd.HasValue)
                    {
                        // Như đi trễ: ân hạn chỉ quyết định có tính về sớm, số phút tính tới giờ hết ca.
                        var earlyMins = (int)(shiftEnd.Value - checkOut.VnTime.TimeOfDay).TotalMinutes;
                        earlyEmps.Add(new { pin = empCode, name = empName, checkOut = checkOut.VnTime.ToString("HH:mm"), earlyMinutes = earlyMins, shift = shiftLabel });
                    }
                }

                // Tổng = người phải đi làm hôm đó (kể cả nghỉ phép) + người đi làm ngoài lịch.
                var presentSet = presentEmpIds.ToHashSet();
                var expected = employeeData.Where(e => ExpectedToWork(e.Id, e.ApplicationUserId, d)).ToList();
                var leaveCount = expected.Count(e => !presentSet.Contains(e.Id) && OnLeave(e.ApplicationUserId, d));
                var absentCount = expected.Count(e => !presentSet.Contains(e.Id) && !OnLeave(e.ApplicationUserId, d));
                var presentCount = presentSet.Count;
                var expectedIds = expected.Select(e => e.Id).ToHashSet();
                var totalEmp = expected.Count + presentSet.Count(id => !expectedIds.Contains(id));
                var rate = totalEmp > 0 ? Math.Round((double)presentCount / totalEmp * 100, 1) : 0.0;

                if (dayRows != null)
                {
                    // Người phải đi làm mà chưa chấm công: nghỉ phép / vắng (ca theo lịch nếu có).
                    foreach (var e in expected.Where(e => !presentSet.Contains(e.Id)))
                    {
                        string? sName = null, sStart = null, sEnd = null;
                        if (scheduleIndex.TryGetValue((e.Id, d), out var s)
                            || (e.ApplicationUserId is Guid u && scheduleIndex.TryGetValue((u, d), out s)))
                        {
                            sName = s.ShiftName;
                            sStart = (s.OverrideStart ?? s.ShiftStart)?.ToString(@"hh\:mm");
                            sEnd = (s.OverrideEnd ?? s.ShiftEnd)?.ToString(@"hh\:mm");
                        }
                        dayRows.Add(new TodayEmployeeRow(
                            e.Id, e.EmployeeCode, $"{e.LastName} {e.FirstName}".Trim(), e.Department,
                            sName, sStart, sEnd, null, null,
                            OnLeave(e.ApplicationUserId, d) ? "On Leave" : "Absent", 0));
                    }
                    // Không phải đi làm hôm nay và chưa chấm công: nghỉ theo lịch / chưa xếp ca / nghỉ tuần.
                    foreach (var e in employeeData.Where(e => !expectedIds.Contains(e.Id) && !presentSet.Contains(e.Id)))
                    {
                        dayRows.Add(new TodayEmployeeRow(
                            e.Id, e.EmployeeCode, $"{e.LastName} {e.FirstName}".Trim(), e.Department,
                            null, null, null, null, null,
                            OnLeave(e.ApplicationUserId, d) ? "On Leave" : "Off", 0, OffReason(e.Id, e.ApplicationUserId, d)));
                    }
                }

                trends.Add(new
                {
                    date = d.ToString("yyyy-MM-dd"),
                    present = presentCount,
                    onTime = onTimeCount,
                    late = lateCount,
                    earlyLeave = earlyLeaveCount,
                    absent = absentCount,
                    onLeave = leaveCount,
                    total = totalEmp,
                    // Tổng NV đang làm (phạm vi đang xem) và số không phải đi làm ngày này mà chưa chấm công.
                    headcount = employeeData.Count,
                    offDuty = employeeData.Count(e => !expectedIds.Contains(e.Id) && !presentSet.Contains(e.Id)),
                    attendanceRate = rate,
                    shiftBreakdown = shiftStats
                        .OrderBy(kv => kv.Key)
                        .Select(kv => new { shiftName = kv.Key, present = kv.Value.Present, late = kv.Value.Late, earlyLeave = kv.Value.EarlyLeave })
                        .ToList(),
                    lateEmployees = lateEmps,
                    earlyEmployees = earlyEmps,
                    employees = dayRows,
                    // NV chưa gán ca (không tính trễ / sớm); danh sách gọn chỉ gửi ở ngày cuối (hôm nay).
                    storeHasShifts = noShift.StoreHasShifts,
                    noShiftEmployeeCount = noShift.Count,
                    noShiftEmployees = d == endDate ? noShift.Employees : null,
                });
            }

            return Ok(AppResponse<object>.Success(trends));
        }
        catch (Exception ex)
        {
            logger.LogError(ex, "Error getting attendance trends");
            return StatusCode(500, AppResponse<object>.Fail("Error getting attendance trends"));
        }
    }
}
