using Microsoft.AspNetCore.Authorization;
using Microsoft.AspNetCore.Mvc;
using Microsoft.EntityFrameworkCore;
using System.Text;
using ClosedXML.Excel;
using ZKTecoADMS.Api.Authorization;
using ZKTecoADMS.Application.Constants;
using ZKTecoADMS.Application.Helpers;
using ZKTecoADMS.Application.Leaves;
using ZKTecoADMS.Application.Interfaces;
using ZKTecoADMS.Api.Controllers.Base;
using ZKTecoADMS.Api.Controllers.Reports;
using ZKTecoADMS.Application.Models;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Domain.Enums;
using ZKTecoADMS.Infrastructure;
using ZKTecoADMS.Infrastructure.Helpers;
using ZKTecoADMS.Infrastructure.Services;

namespace ZKTecoADMS.Api.Controllers;

[ApiController]
[Route("api/[controller]")]
[Authorize]
public class ReportsController(
    ZKTecoDbContext dbContext,
    ILogger<ReportsController> logger,
    IDataScopeService dataScopeService
) : AuthenticatedControllerBase
{
    private static WorkDayCalendar.Person DayPerson(Employee e) => new(e.Id, e.EmployeeCode, e.ApplicationUserId);

    private async Task<IQueryable<Employee>> FilterEmployeesQueryAsync(
        IQueryable<Employee> query,
        Guid storeId,
        string? department,
        Guid? branchId,
        bool includeChildBranches,
        string? employeeCodes,
        string? employeeCode = null,
        Guid? departmentId = null)
    {
        // Flutter gửi departmentId (GUID); API cũ nhận department (tên). Hỗ trợ cả hai.
        Guid? resolvedDeptId = departmentId is { } id && id != Guid.Empty ? id : null;
        string? resolvedDeptName = null;
        if (resolvedDeptId == null && !string.IsNullOrWhiteSpace(department))
        {
            if (Guid.TryParse(department.Trim(), out var deptGuid) && deptGuid != Guid.Empty)
                resolvedDeptId = deptGuid;
            else
                resolvedDeptName = department;
        }

        if (resolvedDeptId.HasValue || !string.IsNullOrWhiteSpace(resolvedDeptName))
        {
            query = await DepartmentQueryHelper.ApplyDepartmentFilterAsync(
                query, dbContext, storeId, resolvedDeptId, resolvedDeptName);
        }

        if (!string.IsNullOrEmpty(employeeCode))
            query = query.Where(e => e.EmployeeCode.Contains(employeeCode));

        query = await BranchQueryHelper.ApplyBranchFilterAsync(
            query, dbContext, storeId, branchId, includeChildBranches);

        // Phạm vi quản lý theo chi nhánh / cấp dưới (giống EmployeesController); kế toán xem cả cửa hàng.
        if (!SeesWholeStore)
        {
            if (IsEmployee && !IsManager)
            {
                query = EmployeeId.HasValue
                    ? query.Where(e => e.Id == EmployeeId.Value)
                    : query.Where(_ => false);
            }
            else
            {
                var subordinateIds = await dataScopeService
                    .GetSubordinateEmployeeIdsAsync(CurrentUserId, storeId);
                if (subordinateIds.Count == 0)
                    query = query.Where(_ => false);
                else
                    query = query.Where(e => subordinateIds.Contains(e.Id));

                // Chi nhánh yêu cầu phải nằm trong phạm vi quản lý (nếu có).
                if (branchId.HasValue)
                {
                    var managed = await dataScopeService
                        .GetManagedBranchIdsAsync(CurrentUserId, storeId);
                    if (managed.Count > 0)
                    {
                        var allowed = await BranchQueryHelper
                            .GetBranchIdsIncludingChildrenAsync(
                                dbContext, storeId, branchId.Value, includeChildBranches);
                        allowed.IntersectWith(managed);
                        if (allowed.Count == 0)
                            query = query.Where(_ => false);
                        else
                            query = BranchQueryHelper.FilterByBranchIds(query, allowed,
                                await BranchQueryHelper.HeadquarterIdAsync(dbContext, storeId));
                    }
                }
            }
        }

        var codeFilter = ReportsExportHelpers.ParseEmployeeCodes(employeeCodes);
        if (codeFilter is { Count: > 0 })
            query = query.Where(e => codeFilter.Contains(e.EmployeeCode));

        return query;
    }

    /// <summary>Giờ chuẩn / nghỉ trưa / hệ số OT cửa hàng từ AppSettings (salary).</summary>
    private async Task<(int standardHoursPerDay, int lunchBreakMinutes, OvertimeCalcHelper.OtRates otRates)> ResolveStoreWorkDayDefaultsAsync(Guid storeId)
    {
        var keys = new[]
        {
            "standard_work_hours", "lunch_break_minutes",
            "overtime_rate", "weekend_rate", "holiday_rate"
        };
        var settings = await dbContext.Set<AppSettings>()
            .AsNoTracking()
            .Where(s => s.StoreId == storeId && keys.Contains(s.Key))
            .Select(s => new { s.Key, s.Value })
            .ToListAsync();
        var map = settings.ToDictionary(s => s.Key, s => s.Value, StringComparer.OrdinalIgnoreCase);

        var hours = 8;
        if (map.TryGetValue("standard_work_hours", out var hRaw) &&
            double.TryParse(hRaw, System.Globalization.NumberStyles.Any,
                System.Globalization.CultureInfo.InvariantCulture, out var h) &&
            h > 0 && h <= 24)
        {
            hours = (int)Math.Round(h);
        }

        var lunch = 0;
        if (map.TryGetValue("lunch_break_minutes", out var lRaw) &&
            int.TryParse(lRaw, out var l) && l >= 0 && l < 8 * 60)
        {
            lunch = l;
        }

        static decimal? ParseDec(Dictionary<string, string?> m, string key)
        {
            if (!m.TryGetValue(key, out var raw) || string.IsNullOrWhiteSpace(raw)) return null;
            return decimal.TryParse(raw, System.Globalization.NumberStyles.Any,
                System.Globalization.CultureInfo.InvariantCulture, out var d) && d > 0
                ? d
                : null;
        }

        var otRates = OvertimeCalcHelper.OtRates.Resolve(
            null, null, null,
            ParseDec(map, "overtime_rate"),
            ParseDec(map, "weekend_rate"),
            ParseDec(map, "holiday_rate"));

        return (hours, lunch, otRates);
    }

    /// <summary>
    /// Map PIN máy chấm → Employee.Id qua DeviceUser đã gán mã NV (+ EmployeeCode tương thích cũ).
    /// Báo cáo phải dùng map này — không so AttendanceLogs.PIN == EmployeeCode thuần
    /// (PIN thiết bị thường là số ngắn, mã NV là SĐT).
    /// </summary>
    private async Task<Dictionary<string, Guid>> BuildPinToEmployeeIdMapAsync(
        IReadOnlyCollection<Employee> employees)
    {
        var pinToEmployeeId = new Dictionary<string, Guid>(StringComparer.OrdinalIgnoreCase);
        if (employees.Count == 0) return pinToEmployeeId;

        var employeeIds = employees.Select(e => e.Id).ToList();
        var deviceUsers = await dbContext.DeviceUsers
            .AsNoTracking()
            .Where(du => du.EmployeeId.HasValue && employeeIds.Contains(du.EmployeeId.Value))
            .Select(du => new { du.Pin, EmployeeId = du.EmployeeId!.Value })
            .ToListAsync();

        foreach (var du in deviceUsers)
        {
            if (string.IsNullOrWhiteSpace(du.Pin)) continue;
            if (!pinToEmployeeId.ContainsKey(du.Pin))
                pinToEmployeeId[du.Pin] = du.EmployeeId;
        }

        foreach (var emp in employees)
        {
            if (string.IsNullOrWhiteSpace(emp.EmployeeCode)) continue;
            if (!pinToEmployeeId.ContainsKey(emp.EmployeeCode))
                pinToEmployeeId[emp.EmployeeCode] = emp.Id;
        }

        return pinToEmployeeId;
    }

    /// <summary>NV còn làm việc ít nhất một ngày trong [from, to] (nghỉ việc chưa nhập ngày nghỉ → không).</summary>
    private static bool EmployedInPeriod(Employee e, DateTime from, DateTime to) =>
        (e.WorkStatus != EmployeeWorkStatus.Resigned || e.ResignationDate.HasValue)
        && !(e.JoinDate.HasValue && e.JoinDate.Value.Date > to.Date)
        && !(e.ResignationDate.HasValue && e.ResignationDate.Value.Date < from.Date);

    /// <summary>(id, mã, tên) của NV cho thông tin «chưa gán ca».</summary>
    private static (Guid Id, string Code, string Name) NoShiftKey(Employee e) =>
        (e.Id, e.EmployeeCode, $"{e.LastName} {e.FirstName}".Trim());

    private static List<string> PinsForEmployee(
        IReadOnlyDictionary<string, Guid> pinToEmployeeId, Guid employeeId) =>
        pinToEmployeeId.Where(kv => kv.Value == employeeId).Select(kv => kv.Key).ToList();

    private static string ParseDescFieldStatic(string? description, string key)
    {
        if (string.IsNullOrEmpty(description)) return string.Empty;
        foreach (var part in description.Split('|'))
        {
            var idx = part.IndexOf(':');
            if (idx <= 0) continue;
            if (string.Equals(part[..idx].Trim(), key, StringComparison.Ordinal))
                return part[(idx + 1)..].Trim();
        }
        return string.Empty;
    }

    #region Daily Attendance Report

    /// <summary>
    /// Get daily attendance report
    /// </summary>
    [HttpGet("attendance/daily")]
    [RequireAnyModulePermission(ModulePermissionAction.View, "AttendanceReport", "AttendanceSummary", "AttendanceByShift", "Attendance")]
    public async Task<ActionResult<AppResponse<DailyAttendanceReportDto>>> GetDailyAttendanceReport(
        [FromQuery] DateTime? date = null,
        [FromQuery] string? department = null,
        [FromQuery] string? employeeCode = null,
        [FromQuery] string? employeeCodes = null,
        [FromQuery] Guid? branchId = null,
        [FromQuery] bool includeChildBranches = true,
        [FromQuery] Guid? departmentId = null)
    {
        try
        {
            var storeId = RequiredStoreId;
            var targetDate = (date ?? VnTimeHelper.NowVn()).Date;

            var employeesQuery = dbContext.Employees
                .Where(e => e.StoreId == storeId && e.Deleted == null);

            employeesQuery = await FilterEmployeesQueryAsync(
                employeesQuery, storeId, department, branchId, includeChildBranches, employeeCodes, employeeCode, departmentId);

            // NV chưa vào làm / đã nghỉ việc vào ngày xem không tính (trước đây bị đếm «Vắng không phép»).
            var employees = (await employeesQuery.ToListAsync())
                .Where(e => AttendanceReportRules.IsEmployedOn(e.JoinDate, e.ResignationDate, e.WorkStatus, targetDate))
                .ToList();

            var employeeIds = employees.Select(e => e.Id).ToList();
            var pinToEmployeeId = await BuildPinToEmployeeIdMapAsync(employees);
            var allPins = pinToEmployeeId.Keys.ToList();

            // Trễ / sớm CHỈ theo ca gán trong thiết lập lương (mức lương ca + «shifts:» mẫu lương) — cùng cách
            // tính với /late-early và bộ máy tính công. Lịch xếp ca chỉ để biết ai phải đi làm (quy tắc chốt 11/11/2026).
            // Trước đây báo cáo ngày so với giờ của lịch xếp ca / giờ vào hồ sơ lương / mặc định 08:30 → NV chưa gán ca
            // vẫn bị tính trễ, và lệch với Báo cáo đi trễ về sớm.
            var shiftResolver = await ShiftAssignmentResolver.LoadAsync(dbContext, storeId, employeeIds);

            // AttendanceTime = giờ tường VN. Tải dư tới mốc cắt muộn nhất của sáng hôm sau rồi xếp về ngày công
            // của từng NV (ca đêm ra 06:05 sáng vẫn thuộc ngày vào ca).
            var cut = await WorkDayCut.LoadAsync(dbContext, storeId, shiftResolver, employeeIds);
            var loadTo = targetDate.AddDays(1).Add(cut.Max);
            var attendances = (await dbContext.AttendanceLogs
                .Where(a => a.Device != null && a.Device.StoreId == storeId
                    && a.AttendanceTime >= targetDate
                    && a.AttendanceTime < loadTo
                    && allPins.Contains(a.PIN))
                .OrderBy(a => a.AttendanceTime)
                .Select(a => new { a.PIN, a.AttendanceTime, a.AttendanceState, a.Note })
                .ToListAsync())
                .Where(a => pinToEmployeeId.TryGetValue(a.PIN, out var empId)
                    && cut.WorkDate(empId, a.AttendanceTime) == targetDate)
                .ToList();

            // Build attendance lookup by PIN for O(1) access
            var attendanceByPin = attendances.ToLookup(a => a.PIN);

            // Ngày lễ, lịch xếp ca, ngày nghỉ tuần, nghỉ phép — cùng quy tắc với báo cáo tháng / chuyên cần / vắng.
            var workDays = await WorkDayCalendar.LoadAsync(
                dbContext, storeId, employees.Select(DayPerson), targetDate, targetDate, shifts: shiftResolver);

            // Load active salary profile (Benefit) for each employee — used as a
            // fallback when no WorkSchedule exists. Salary profile defines:
            //   • WeeklyOffDays (e.g. "Saturday,Sunday") → those weekdays are rest
            //     days and NOT counted as absent when employee doesn't show up.
            //   • CheckIn/CheckOut → default expected hours.
            // Any other working weekday with no check-in and no approved leave is
            // counted as "Vắng không phép".
            // EffectiveDate may carry a time component (e.g. created at 14:29:30 of the
            // same day). Treat assignment as effective for the WHOLE day, so compare against
            // end-of-day rather than 00:00. Same for EndDate inclusivity.
            var dayEndExclusive = targetDate.Date.AddDays(1);
            var activeBenefits = await dbContext.EmployeeBenefits
                .Include(eb => eb.Benefit)
                .Where(eb => employeeIds.Contains(eb.EmployeeId)
                    && eb.EffectiveDate < dayEndExclusive
                    && (eb.EndDate == null || eb.EndDate >= targetDate.Date))
                .OrderByDescending(eb => eb.EffectiveDate)
                .ToListAsync();
            var benefitByEmployeeId = activeBenefits
                .GroupBy(eb => eb.EmployeeId)
                .ToDictionary(g => g.Key, g => g.First().Benefit);

            // Build report data
            var reportItems = new List<DailyAttendanceItemDto>();
            var totalLate = 0;
            var totalEarlyLeave = 0;
            var totalOnTime = 0;
            var totalAbsent = 0;
            var totalOnLeave = 0;
            var totalNotScheduled = 0;
            var totalNotYetDue = 0;
            var totalNoSalaryProfile = 0;

            foreach (var employee in employees)
            {
                var empAttendances = PinsForEmployee(pinToEmployeeId, employee.Id)
                    .SelectMany(pin => attendanceByPin[pin])
                    .ToList();
                var checkIn = empAttendances.Where(a => a.AttendanceState == AttendanceStates.CheckIn)
                    .OrderBy(a => a.AttendanceTime).FirstOrDefault()
                    ?? empAttendances.OrderBy(a => a.AttendanceTime).FirstOrDefault();
                // Máy không ghi loại vào / ra (mọi lượt là «vào»): lượt cuối ngày là giờ ra (giống Tổng quan).
                var checkOut = empAttendances.Where(a => a.AttendanceState == AttendanceStates.CheckOut)
                    .OrderByDescending(a => a.AttendanceTime).FirstOrDefault();
                if (checkOut == null && checkIn != null)
                {
                    var lastPunch = empAttendances.OrderByDescending(a => a.AttendanceTime).First();
                    if (lastPunch.AttendanceTime - checkIn.AttendanceTime >= AttendanceReportRules.DuplicatePunchWindow)
                        checkOut = lastPunch;
                }

                var hasSchedule = workDays.HasSchedule(employee.Id, targetDate);
                benefitByEmployeeId.TryGetValue(employee.Id, out var benefit);
                // Nghỉ theo lịch xếp ca, hoặc chưa xếp lịch mà rơi vào ngày nghỉ tuần của thiết lập lương.
                var isDayOff = (hasSchedule || benefit != null) && workDays.IsDayOff(employee.Id, targetDate);
                var isHolidayForEmp = workDays.IsHoliday(employee.Id, targetDate);

                // Nghỉ nửa ca mà vẫn chấm công → xét trễ / sớm như ngày làm. Đơn «vẫn tính công» mà vẫn đi làm → có mặt.
                var dayLeaves = workDays.LeavesOf(employee.Id).Where(l => l.Covers(targetDate)).ToList();
                var isOnLeave = checkIn == null
                    ? dayLeaves.Count > 0
                    : dayLeaves.Any(l => !l.IsHalfShift && !l.CountAsWork);

                // Calculate status
                var status = ReportLabels.Absent;
                var lateMinutes = 0;
                var earlyLeaveMinutes = 0;

                if (isHolidayForEmp && checkIn == null)
                {
                    // Public holiday and employee did not work → "Nghỉ lễ".
                    // If they DID check in on a holiday, fall through to normal
                    // attendance branches so OT/holiday-pay logic still applies.
                    status = ReportLabels.Holiday;
                    totalNotScheduled++;
                }
                else if (isOnLeave)
                {
                    status = ReportLabels.Leave;
                    totalOnLeave++;
                }
                else if (isDayOff && checkIn == null)
                {
                    // Ngày nghỉ theo lịch / nghỉ tuần. Có chấm công (đi làm ngày nghỉ) → tính có mặt ở nhánh dưới,
                    // trước đây người đi làm Chủ nhật vẫn hiện «Ngày nghỉ».
                    status = ReportLabels.DayOff;
                    totalNotScheduled++;
                }
                else if (!hasSchedule && benefit == null)
                {
                    // No WorkSchedule and no active salary profile — cannot infer working day.
                    status = ReportLabels.NoSalaryProfile;
                    totalNotScheduled++;
                    totalNoSalaryProfile++;
                }
                else if (checkIn != null)
                {
                    var day = shiftResolver.DayLateEarly(employee.Id,
                        empAttendances.Select(a => (a.AttendanceTime, a.AttendanceState)));
                    lateMinutes = day.LateMinutes;
                    earlyLeaveMinutes = day.EarlyMinutes;
                    if (lateMinutes > 0 && earlyLeaveMinutes > 0)
                    {
                        status = ReportLabels.LateAndEarly;
                        totalLate++;
                        totalEarlyLeave++;
                    }
                    else if (lateMinutes > 0)
                    {
                        status = ReportLabels.Late;
                        totalLate++;
                    }
                    else if (earlyLeaveMinutes > 0)
                    {
                        // Vào đúng giờ, về sớm: vẫn là «có mặt đúng giờ» (trước đây nhánh nhiều ca không đếm
                        // vào OnTime → Present = OnTime + Late thiếu người).
                        status = ReportLabels.Early;
                        totalEarlyLeave++;
                        totalOnTime++;
                    }
                    else
                    {
                        status = ReportLabels.OnTime;
                        totalOnTime++;
                    }
                }
                else if (!workDays.IsDue(employee.Id, targetDate))
                {
                    // Chưa tới giờ vào ca (hoặc xem ngày chưa tới): chưa thể nói «vắng», không tính vào tỷ lệ.
                    status = ReportLabels.NotYetDue;
                    totalNotYetDue++;
                }
                else
                {
                    // Today is a working day (per WorkSchedule or salary
                    // profile), no check-in, no approved leave → vắng không phép.
                    status = ReportLabels.AbsentUnexcused;
                    totalAbsent++;
                }

                var workedMinutes = ReportsExportHelpers.WorkedMinutesVn(
                    checkIn?.AttendanceTime, checkOut?.AttendanceTime);

                reportItems.Add(new DailyAttendanceItemDto
                {
                    EmployeeId = employee.Id,
                    EmployeeCode = employee.EmployeeCode,
                    EmployeeName = $"{employee.LastName} {employee.FirstName}".Trim(),
                    DepartmentName = employee.Department ?? "Chưa có phòng ban",
                    CheckInTime = checkIn?.AttendanceTime,
                    CheckOutTime = checkOut?.AttendanceTime,
                    LateMinutes = lateMinutes,
                    EarlyLeaveMinutes = earlyLeaveMinutes,
                    WorkedMinutes = workedMinutes,
                    Status = status,
                    Note = ReportLabels.ResolveAttendanceNote(
                        status, checkIn?.Note ?? checkOut?.Note)
                });
            }

            var scheduledCount = employees.Count - totalNotScheduled - totalNotYetDue;
            // Present = nhân viên có check-in (đúng giờ + đi muộn). "Về sớm" là sub-flag,
            // không cộng thêm vào Present để tránh đếm 2 lần người đi muộn-về sớm.
            var totalPresent = totalOnTime + totalLate;
            // Mẫu số của tỷ lệ chấm công bỏ qua người nghỉ phép hợp lệ để phản ánh
            // đúng mức độ "vắng ngoài dự kiến".
            var rateDenominator = scheduledCount - totalOnLeave;
            var report = new DailyAttendanceReportDto
            {
                Date = targetDate,
                TotalEmployees = employees.Count,
                Present = totalPresent,
                OnTime = totalOnTime,
                Late = totalLate,
                EarlyLeave = totalEarlyLeave,
                Absent = totalAbsent,
                OnLeave = totalOnLeave,
                NotYetDue = totalNotYetDue,
                NoSalaryProfile = totalNoSalaryProfile,
                AttendanceRate = rateDenominator > 0
                    ? Math.Round((double)totalPresent / rateDenominator * 100, 2)
                    : 0,
                Items = reportItems.OrderBy(i => i.DepartmentName).ThenBy(i => i.EmployeeCode).ToList()
            };
            // NV chưa gán ca → không tính trễ / sớm: báo cho khách biết vì sao.
            NoShiftNotice.From(shiftResolver, employees.Select(NoShiftKey)).ApplyTo(report);

            return Ok(AppResponse<DailyAttendanceReportDto>.Success(report));
        }
        catch (Exception ex)
        {
            logger.LogError(ex, "Error generating daily attendance report");
            return StatusCode(500, AppResponse<DailyAttendanceReportDto>.Fail("Error generating report"));
        }
    }

    #endregion

    #region Monthly Summary Report

    /// <summary>
    /// Get monthly attendance summary report
    /// </summary>
    [HttpGet("attendance/monthly")]
    [RequireAnyModulePermission(ModulePermissionAction.View, "AttendanceReport", "AttendanceSummary", "AttendanceByShift", "Attendance")]
    public async Task<ActionResult<AppResponse<MonthlyAttendanceReportDto>>> GetMonthlyAttendanceReport(
        [FromQuery] int? year = null,
        [FromQuery] int? month = null,
        [FromQuery] string? department = null,
        [FromQuery] string? employeeCodes = null,
        [FromQuery] Guid? branchId = null,
        [FromQuery] bool includeChildBranches = true,
        [FromQuery] Guid? departmentId = null)
    {
        try
        {
            var targetYear = year ?? DateTime.UtcNow.AddHours(7).Year;
            var targetMonth = month ?? DateTime.UtcNow.AddHours(7).Month;
            if (targetMonth is < 1 or > 12 || targetYear is < 2000 or > 2100)
                return BadRequest(AppResponse<MonthlyAttendanceReportDto>.Fail("Tháng / năm không hợp lệ"));
            var storeId = RequiredStoreId;

            // VN calendar month boundaries (local) + UTC query window.
            var startDate = new DateTime(targetYear, targetMonth, 1);
            var endDate = startDate.AddMonths(1).AddDays(-1);

            var employeesQuery = dbContext.Employees
                .Where(e => e.StoreId == storeId && e.Deleted == null);

            employeesQuery = await FilterEmployeesQueryAsync(
                employeesQuery, storeId, department, branchId, includeChildBranches, employeeCodes,
                departmentId: departmentId);

            var employees = await employeesQuery.ToListAsync();

            var pinToEmployeeId = await BuildPinToEmployeeIdMapAsync(employees);
            var allPins = pinToEmployeeId.Keys.ToList();

            var employeeIds = employees.Select(e => e.Id).ToList();
            // Đi muộn theo CA gán trong thiết lập lương (cùng cách tính với /late-early; NV chưa gán ca không tính muộn).
            var shiftResolver = await ShiftAssignmentResolver.LoadAsync(dbContext, storeId, employeeIds);

            // AttendanceLogs = giờ tường VN — tải dư tới mốc cắt muộn nhất của sáng đầu tháng sau rồi lọc theo NGÀY CÔNG
            // của từng NV (ca đêm 22h→6h của ngày cuối tháng vẫn thuộc tháng này).
            var cut = await WorkDayCut.LoadAsync(dbContext, storeId, shiftResolver, employeeIds);
            var loadTo = endDate.AddDays(1).Add(cut.Max);
            var rawAttendances = await dbContext.AttendanceLogs
                .Where(a => a.Device != null && a.Device.StoreId == storeId
                    && a.AttendanceTime >= startDate
                    && a.AttendanceTime < loadTo
                    && allPins.Contains(a.PIN))
                .Select(a => new { a.PIN, a.AttendanceTime, a.AttendanceState })
                .ToListAsync();

            // Project once to VN-local time so all Date/TimeOfDay compares are correct.
            var attendances = rawAttendances
                .Select(a => new
                {
                    a.PIN,
                    a.AttendanceTime,
                    VnTime = VnTimeHelper.AttendanceWallClock(a.AttendanceTime),
                    WorkDay = cut.WorkDate(pinToEmployeeId[a.PIN], a.AttendanceTime),
                    a.AttendanceState,
                })
                .Where(a => a.WorkDay >= startDate && a.WorkDay <= endDate)
                .ToList();

            // Build attendance lookup by PIN for O(1) access
            var attendanceByPin = attendances.ToLookup(a => a.PIN);

            // Ngày lễ, lịch xếp ca, ngày nghỉ tuần, nghỉ phép của từng NV — cùng quy tắc với báo cáo ngày.
            var workDays = await WorkDayCalendar.LoadAsync(
                dbContext, storeId, employees.Select(DayPerson), startDate, endDate, shifts: shiftResolver);

            var reportItems = new List<MonthlyAttendanceItemDto>();
            var totalNoSalaryProfile = 0;

            var monthEndExclusive = endDate.Date.AddDays(1);
            var activeBenefits = await dbContext.EmployeeBenefits
                .Include(eb => eb.Benefit)
                .Where(eb => employeeIds.Contains(eb.EmployeeId)
                    && eb.EffectiveDate < monthEndExclusive
                    && (eb.EndDate == null || eb.EndDate >= startDate.Date))
                .OrderByDescending(eb => eb.EffectiveDate)
                .ToListAsync();
            var benefitByEmployeeId = activeBenefits
                .GroupBy(eb => eb.EmployeeId)
                .ToDictionary(g => g.Key, g => g.First().Benefit);

            foreach (var employee in employees)
            {
                var empAttendances = PinsForEmployee(pinToEmployeeId, employee.Id)
                    .SelectMany(pin => attendanceByPin[pin])
                    .ToList();

                // Ngày công chuẩn của riêng NV: chỉ tính các ngày đã vào làm và chưa nghỉ việc
                // (trước đây NV vào giữa tháng bị tính vắng cả những ngày trước khi vào làm).
                bool Employed(DateTime d) => AttendanceReportRules.IsEmployedOn(
                    employee.JoinDate, employee.ResignationDate, employee.WorkStatus, d);
                bool IsWorkingDay(DateTime d) => workDays.IsWorkingDay(employee.Id, d);
                var dayGroups = empAttendances.GroupBy(a => a.WorkDay).ToList();
                var presentDates = dayGroups.Select(g => g.Key).ToHashSet();
                var personalWorkingDays = 0;
                // Tháng đang chạy: tỷ lệ và số vắng chỉ xét tới hôm nay (ngày chưa tới, ca chưa tới giờ không phải là vắng).
                var workingDaysSoFar = 0;
                for (var d = startDate; d <= endDate; d = d.AddDays(1))
                {
                    if (!IsWorkingDay(d) || !Employed(d)) continue;
                    personalWorkingDays++;
                    if (workDays.CountsSoFar(employee.Id, d, presentDates.Contains(d))) workingDaysSoFar++;
                }
                if (personalWorkingDays == 0 && empAttendances.Count == 0)
                    continue; // không làm việc ngày nào trong tháng

                // Đơn nghỉ được duyệt «vẫn tính công»: không chấm công vẫn là một ngày công (bảng lương đã trả ngày này).
                for (var d = startDate; d <= endDate && d <= workDays.Today; d = d.AddDays(1))
                    if (IsWorkingDay(d) && Employed(d) && workDays.OnLeaveCountedAsWork(employee.Id, d)) presentDates.Add(d);
                var daysPresent = presentDates.Count;

                // Ngày đi muộn: ngày công có trễ theo ca gán (mỗi cặp vào / ra khớp ca), giống /late-early.
                var lateDays = dayGroups.Count(g => shiftResolver.DayLateEarly(employee.Id,
                    g.Select(a => (a.AttendanceTime, a.AttendanceState))).IsLate);

                // Ngày nghỉ phép: chỉ ngày làm việc trong thời gian làm việc của NV; nghỉ nửa ca = 0,5.
                var leaveDaysExact = workDays.LeavesOf(employee.Id).Where(l => !l.CountAsWork).Sum(l => AttendanceReportRules.LeaveDaysInRange(
                    l.Start, l.End, l.IsHalfShift, startDate, endDate,
                    d => IsWorkingDay(d) && Employed(d)));
                var leaveDays = (int)Math.Round(leaveDaysExact, MidpointRounding.AwayFromZero);

                // Giờ làm — gom theo NGÀY CÔNG (ca 22:00→06:00: vào và ra cùng một ngày công).
                // Máy không ghi loại vào / ra → lượt đầu / lượt cuối ngày.
                var totalWorkedMinutes = 0;
                foreach (var dayGroup in dayGroups)
                {
                    var ordered = dayGroup.OrderBy(a => a.VnTime).ToList();
                    var dayCheckIn = ordered.FirstOrDefault(a => a.AttendanceState == AttendanceStates.CheckIn) ?? ordered[0];
                    var dayCheckOut = ordered.LastOrDefault(a => a.AttendanceState == AttendanceStates.CheckOut)
                        ?? (ordered.Count > 1 ? ordered[^1] : null);

                    if (dayCheckOut != null && dayCheckOut.VnTime > dayCheckIn.VnTime)
                    {
                        totalWorkedMinutes += (int)(dayCheckOut.VnTime - dayCheckIn.VnTime).TotalMinutes;
                    }
                }

                // Vắng = ngày làm việc (trong thời gian làm việc) không chấm công và không nghỉ phép cả ngày.
                var absentDays = 0;
                for (var d = startDate; d <= endDate && d <= workDays.Today; d = d.AddDays(1))
                {
                    if (!IsWorkingDay(d) || !Employed(d) || !workDays.IsDue(employee.Id, d)) continue;
                    if (presentDates.Contains(d) || workDays.OnFullLeave(employee.Id, d)) continue;
                    absentDays++;
                }

                var hasSalaryProfile = benefitByEmployeeId.ContainsKey(employee.Id);
                if (!hasSalaryProfile) totalNoSalaryProfile++;

                // Tỷ lệ: ngày có mặt trong ngày làm việc / ngày công chuẩn của NV (không vượt 100%).
                var presentOnWorkingDays = presentDates.Count(d => IsWorkingDay(d) && Employed(d));
                reportItems.Add(new MonthlyAttendanceItemDto
                {
                    EmployeeId = employee.Id,
                    EmployeeCode = employee.EmployeeCode,
                    EmployeeName = $"{employee.LastName} {employee.FirstName}".Trim(),
                    DepartmentName = employee.Department ?? "Chưa có phòng ban",
                    HasSalaryProfile = hasSalaryProfile,
                    Note = hasSalaryProfile ? null : ReportLabels.SalarySetupReminder,
                    TotalDaysWorked = daysPresent,
                    TotalLateDays = lateDays,
                    TotalLeaveDays = leaveDays,
                    TotalAbsentDays = absentDays,
                    TotalWorkedHours = Math.Round(totalWorkedMinutes / 60.0, 2),
                    AttendanceRate = workingDaysSoFar > 0
                        ? Math.Round(Math.Min(100.0, (double)presentOnWorkingDays / workingDaysSoFar * 100), 2)
                        : 0
                });
            }

            // «Số ngày làm việc» cấp cửa hàng: theo kiểu nghỉ tuần phổ biến nhất của các NV trong báo cáo
            // (ngày công chuẩn / vắng của từng NV vẫn theo thiết lập lương của NV đó).
            var reportEmpIds = reportItems.Select(i => i.EmployeeId).ToList();
            var workingDays = ReportHelpers.CountWorkingDays(startDate, endDate,
                workDays.Holidays.DatesIn(startDate, endDate), workDays.WeeklyOff.MostCommon(reportEmpIds));

            var report = new MonthlyAttendanceReportDto
            {
                Year = targetYear,
                Month = targetMonth,
                WorkingDays = workingDays,
                TotalEmployees = reportItems.Count,
                NoSalaryProfile = totalNoSalaryProfile,
                Items = reportItems.OrderBy(i => i.DepartmentName).ThenBy(i => i.EmployeeCode).ToList()
            };
            var reportEmpSet = reportEmpIds.ToHashSet();
            NoShiftNotice.From(shiftResolver, employees.Where(e => reportEmpSet.Contains(e.Id)).Select(NoShiftKey))
                .ApplyTo(report);

            return Ok(AppResponse<MonthlyAttendanceReportDto>.Success(report));
        }
        catch (Exception ex)
        {
            logger.LogError(ex, "Error generating monthly attendance report");
            return StatusCode(500, AppResponse<MonthlyAttendanceReportDto>.Fail("Error generating report"));
        }
    }

    #endregion

    #region Employee Attendance Report

    /// <summary>
    /// Get individual employee attendance report
    /// </summary>
    [HttpGet("attendance/employee/{employeeId}")]
    [RequireAnyModulePermission(ModulePermissionAction.View, "AttendanceReport", "AttendanceSummary", "AttendanceByShift", "Attendance")]
    public async Task<ActionResult<AppResponse<EmployeeAttendanceReportDto>>> GetEmployeeAttendanceReport(
        Guid employeeId,
        [FromQuery] DateTime? startDate = null,
        [FromQuery] DateTime? endDate = null)
    {
        try
        {
            var storeId = RequiredStoreId;
            // Ngày theo giờ VN (máy chủ chạy UTC: DateTime.Today lệch ngày trước 7 giờ sáng).
            var todayVn = VnTimeHelper.NowVn().Date;
            var start = (startDate ?? todayVn.AddMonths(-1)).Date;
            var end = (endDate ?? todayVn).Date;
            if (end < start)
                return BadRequest(AppResponse<EmployeeAttendanceReportDto>.Fail("Ngày bắt đầu phải trước ngày kết thúc"));
            if ((end - start).TotalDays > 366)
                return BadRequest(AppResponse<EmployeeAttendanceReportDto>.Fail("Kỳ báo cáo tối đa 1 năm"));

            // Cùng phạm vi như các báo cáo khác: nhân viên chỉ xem mình, quản lý xem cấp dưới / chi nhánh.
            var scoped = employeeId == EmployeeId
                ? dbContext.Employees.Where(e => e.StoreId == storeId)
                : await FilterEmployeesQueryAsync(
                    dbContext.Employees.Where(e => e.StoreId == storeId), storeId, null, null, true, null);
            var employee = await scoped.FirstOrDefaultAsync(e => e.Id == employeeId && e.Deleted == null);

            if (employee == null)
            {
                return NotFound(AppResponse<EmployeeAttendanceReportDto>.Fail("Employee not found"));
            }

            var pinToEmployeeId = await BuildPinToEmployeeIdMapAsync([employee]);
            var employeePins = PinsForEmployee(pinToEmployeeId, employee.Id);
            if (employeePins.Count == 0 && !string.IsNullOrWhiteSpace(employee.EmployeeCode))
                employeePins.Add(employee.EmployeeCode);

            // Đi muộn / về sớm theo ca gán trong thiết lập lương (trước đây cố định 08:30 / 18:00).
            var shiftResolver = await ShiftAssignmentResolver.LoadAsync(dbContext, storeId, [employee.Id]);
            // Kỳ ngày công theo mốc cắt ngày của NV (ca qua đêm ngày cuối kỳ không mất giờ ra).
            var cut = await WorkDayCut.LoadAsync(dbContext, storeId, shiftResolver, [employee.Id]);
            var rangeFrom = start.Add(cut.Max);
            var rangeTo = end.AddDays(1).Add(cut.Max);
            var attendances = await dbContext.AttendanceLogs
                .Where(a => a.Device != null && a.Device.StoreId == storeId
                    && employeePins.Contains(a.PIN)
                    && a.AttendanceTime >= rangeFrom
                    && a.AttendanceTime < rangeTo)
                .OrderBy(a => a.AttendanceTime)
                .Select(a => new { a.AttendanceTime, a.AttendanceState, a.Note })
                .ToListAsync();
            var byWorkDay = attendances.ToLookup(a => cut.WorkDate(employee.Id, a.AttendanceTime));

            // Ngày lễ, lịch xếp ca, ngày nghỉ tuần, nghỉ phép — cùng quy tắc với báo cáo ngày / tháng.
            var workDays = await WorkDayCalendar.LoadAsync(dbContext, storeId, [DayPerson(employee)], start, end,
                shifts: shiftResolver);

            // Build daily records
            var dailyRecords = new List<EmployeeAttendanceDayDto>();
            var totalWorkedMinutes = 0;
            var totalLateDays = 0;
            var totalEarlyLeaveDays = 0;
            var totalPresentDays = 0;
            var totalAbsentDays = 0;
            var totalLeaveDays = 0;
            var workingDays = 0;
            // Tỷ lệ chỉ xét tới hôm nay; đi làm ngày nghỉ không bù cho ngày vắng (giống báo cáo tháng).
            var workingDaysSoFar = 0;
            var presentOnWorkingDays = 0;

            for (var d = start; d <= end; d = d.AddDays(1))
            {
                var dayAttendances = byWorkDay[d].OrderBy(a => a.AttendanceTime).ToList();
                var isWeeklyOff = workDays.IsDayOff(employee.Id, d);
                var employed = AttendanceReportRules.IsEmployedOn(
                    employee.JoinDate, employee.ResignationDate, employee.WorkStatus, d);
                // Ngày nghỉ tuần / ngoài thời gian làm việc: chỉ hiện khi có chấm công.
                if ((isWeeklyOff || !employed) && dayAttendances.Count == 0)
                {
                    continue;
                }

                var isHoliday = workDays.IsHoliday(employee.Id, d);
                var dayLeaves = workDays.LeavesOf(employee.Id).Where(l => l.Covers(d)).ToList();
                var isOnLeave = dayLeaves.Count > 0;
                var isFullDayLeave = dayLeaves.Any(l => !l.IsHalfShift && !l.CountAsWork);
                var isLeaveAsWork = dayLeaves.Any(l => !l.IsHalfShift && l.CountAsWork);
                var isWorkingDay = !isWeeklyOff && !isHoliday && employed;
                if (isWorkingDay)
                {
                    workingDays++;
                    if (workDays.CountsSoFar(employee.Id, d, dayAttendances.Count > 0)) workingDaysSoFar++;
                }
                // Ngày chưa tới / hôm nay chưa tới giờ vào ca: chỉ hiện khi đã biết trước (lễ / nghỉ phép) — không ghi «Vắng».
                if (!workDays.IsDue(employee.Id, d) && dayAttendances.Count == 0 && !isHoliday && !isOnLeave) continue;

                var checkIn = dayAttendances.FirstOrDefault(a => a.AttendanceState == AttendanceStates.CheckIn)
                    ?? dayAttendances.FirstOrDefault();
                var checkOut = dayAttendances.LastOrDefault(a => a.AttendanceState == AttendanceStates.CheckOut)
                    ?? (dayAttendances.Count > 1 ? dayAttendances[^1] : null);
                if (checkOut != null && checkIn != null
                    && checkOut.AttendanceTime - checkIn.AttendanceTime < AttendanceReportRules.DuplicatePunchWindow)
                    checkOut = null;

                var status = ReportLabels.Absent;
                var workedMinutes = 0;
                var isLate = false;
                var isEarlyLeave = false;

                if (checkIn == null && isHoliday)
                {
                    status = ReportLabels.Holiday;
                }
                else if (checkIn == null && isOnLeave)
                {
                    status = ReportLabels.Leave;
                    if (!isLeaveAsWork) totalLeaveDays++;
                    else if (d <= workDays.Today)
                    {
                        // Đơn duyệt «vẫn tính công»: không chấm công vẫn là một ngày công.
                        totalPresentDays++;
                        if (isWorkingDay) presentOnWorkingDays++;
                    }
                }
                else if (checkIn != null)
                {
                    totalPresentDays++;
                    if (isWorkingDay) presentOnWorkingDays++;
                    if (isFullDayLeave) totalLeaveDays++;
                    var lateEarly = shiftResolver.DayLateEarly(employee.Id,
                        dayAttendances.Select(a => (a.AttendanceTime, a.AttendanceState)));
                    isLate = lateEarly.IsLate;
                    isEarlyLeave = lateEarly.IsEarly;
                    if (isLate) totalLateDays++;
                    if (isEarlyLeave) totalEarlyLeaveDays++;
                    status = isLate && isEarlyLeave ? ReportLabels.LateAndEarly
                        : isLate ? ReportLabels.Late
                        : isEarlyLeave ? ReportLabels.Early
                        : ReportLabels.OnTime;

                    if (checkOut != null)
                    {
                        workedMinutes = ReportsExportHelpers.WorkedMinutesVn(
                            checkIn.AttendanceTime, checkOut.AttendanceTime);
                        totalWorkedMinutes += workedMinutes;
                    }
                }
                else
                {
                    totalAbsentDays++;
                }

                dailyRecords.Add(new EmployeeAttendanceDayDto
                {
                    Date = d,
                    DayOfWeek = GetDayOfWeekVN(d.DayOfWeek),
                    CheckInTime = checkIn?.AttendanceTime,
                    CheckOutTime = checkOut?.AttendanceTime,
                    WorkedMinutes = workedMinutes,
                    IsLate = isLate,
                    IsEarlyLeave = isEarlyLeave,
                    IsHoliday = isHoliday,
                    IsOnLeave = isOnLeave,
                    IsWeeklyOff = isWeeklyOff,
                    Status = status
                });
            }

            var report = new EmployeeAttendanceReportDto
            {
                EmployeeId = employee.Id,
                EmployeeCode = employee.EmployeeCode,
                EmployeeName = $"{employee.LastName} {employee.FirstName}".Trim(),
                DepartmentName = employee.Department ?? "Chưa có phòng ban",
                Position = employee.Position ?? "N/A",
                StartDate = start,
                EndDate = end,
                TotalWorkingDays = workingDays,
                TotalPresentDays = totalPresentDays,
                TotalAbsentDays = totalAbsentDays,
                TotalLeaveDays = totalLeaveDays,
                TotalLateDays = totalLateDays,
                TotalEarlyLeaveDays = totalEarlyLeaveDays,
                TotalWorkedHours = Math.Round(totalWorkedMinutes / 60.0, 2),
                AttendanceRate = workingDaysSoFar > 0
                    ? Math.Round(Math.Min(100.0, (double)presentOnWorkingDays / workingDaysSoFar * 100), 2)
                    : 0,
                DailyRecords = dailyRecords
            };

            return Ok(AppResponse<EmployeeAttendanceReportDto>.Success(report));
        }
        catch (Exception ex)
        {
            logger.LogError(ex, "Error generating employee attendance report");
            return StatusCode(500, AppResponse<EmployeeAttendanceReportDto>.Fail("Error generating report"));
        }
    }

    #endregion

    #region Late/Early Report

    /// <summary>
    /// Get late arrival and early leaving report
    /// </summary>
    [HttpGet("late-early")]
    [RequireAnyModulePermission(ModulePermissionAction.View, "AttendanceReport", "AttendanceSummary", "AttendanceByShift", "Attendance")]
    public async Task<ActionResult<AppResponse<LateEarlyReportDto>>> GetLateEarlyReport(
        [FromQuery] DateTime? startDate = null,
        [FromQuery] DateTime? endDate = null,
        [FromQuery] string? department = null,
        [FromQuery] string? employeeCodes = null,
        [FromQuery] Guid? branchId = null,
        [FromQuery] bool includeChildBranches = true,
        [FromQuery] Guid? departmentId = null)
    {
        try
        {
            var storeId = RequiredStoreId;
            var todayVn = VnTimeHelper.NowVn().Date;
            var start = (startDate ?? todayVn.AddMonths(-1)).Date;
            var end = (endDate ?? todayVn).Date;
            if (end < start)
                return BadRequest(AppResponse<LateEarlyReportDto>.Fail("Ngày bắt đầu phải trước ngày kết thúc"));

            var employeesQuery = dbContext.Employees
                .Where(e => e.StoreId == storeId && e.Deleted == null);

            employeesQuery = await FilterEmployeesQueryAsync(
                employeesQuery, storeId, department, branchId, includeChildBranches, employeeCodes,
                departmentId: departmentId);

            var employees = await employeesQuery.ToListAsync();

            // ─── Loại bỏ NV chưa thiết lập bảng lương (giống tab "Tổng hợp theo ca") ─
            // Tab Flutter chỉ tính trễ/sớm cho NV nằm trong SalaryProfile thuộc
            // store hiện tại (BenefitsController.GetAllProfiles filter Benefit.StoreId).
            var candidateIds = employees.Select(e => e.Id).ToList();
            var salaryProfileEmpIds = await (
                from eb in dbContext.Set<EmployeeBenefit>()
                join b in dbContext.Set<Benefit>() on eb.BenefitId equals b.Id
                where b.StoreId == storeId && candidateIds.Contains(eb.EmployeeId)
                select eb.EmployeeId
            ).Distinct().ToListAsync();
            var salaryProfileEmpIdSet = salaryProfileEmpIds.ToHashSet();
            // NV trong phạm vi còn làm việc trong kỳ — để báo ai chưa gán ca (kể cả NV chưa có thiết lập lương).
            var scopeEmployees = employees.Where(e => EmployedInPeriod(e, start, end)).ToList();
            employees = employees.Where(e => salaryProfileEmpIdSet.Contains(e.Id)).ToList();

            var pinToEmployeeId = await BuildPinToEmployeeIdMapAsync(employees);
            var employeePins = pinToEmployeeId.Keys.ToList();

            // Ca gán trong thiết lập lương (mức lương ca + «shifts:» của mẫu lương); bỏ ca tăng ca; NV chấm tự do
            // (free2 / fullday / any) không tính — dùng chung với báo cáo ngày / tháng / phòng ban / chuyên cần.
            var shiftResolver = await ShiftAssignmentResolver.LoadAsync(
                dbContext, storeId, candidateIds);

            // Kỳ theo NGÀY CÔNG của từng NV: tải dư tới mốc cắt muộn nhất rồi bỏ ngày công ngoài kỳ khi gom.
            var cut = await WorkDayCut.LoadAsync(dbContext, storeId, shiftResolver, candidateIds);
            var lateEarlyFrom = start;
            var lateEarlyTo = end.AddDays(1).Add(cut.Max);

            var attendances = await dbContext.AttendanceLogs
                .Where(a => a.Device != null && a.Device.StoreId == storeId
                    && a.AttendanceTime >= lateEarlyFrom
                    && a.AttendanceTime < lateEarlyTo
                    && employeePins.Contains(a.PIN))
                .Select(a => new { a.PIN, a.AttendanceTime, a.AttendanceState })
                .ToListAsync();
            var attendanceByPin = attendances.ToLookup(a => a.PIN);

            var reportItems = new List<LateEarlyItemDto>();
            var totalLateCount = 0;
            var totalEarlyCount = 0;
            var totalLateMinutes = 0;
            var totalEarlyMinutes = 0;

            foreach (var employee in employees)
            {
                // free2 / fullday: trễ/sớm gộp ở client (shift_records_calculator); any: không tính trễ/sớm.
                // NV chưa gán ca không tính trễ / sớm.
                if (shiftResolver.SalaryShiftsFor(employee.Id).Count == 0)
                    continue;

                var empAttendances = PinsForEmployee(pinToEmployeeId, employee.Id)
                    .SelectMany(pin => attendanceByPin[pin])
                    .ToList();
                if (empAttendances.Count == 0) continue;

                var lateCount = 0;
                var earlyCount = 0;
                var lateMins = 0;
                var earlyMins = 0;

                // Gom theo NGÀY CÔNG: ca 22:00→06:00 có giờ vào và giờ ra cùng một ngày.
                foreach (var dayGroup in empAttendances.GroupBy(a => cut.WorkDate(employee.Id, a.AttendanceTime)))
                {
                    if (dayGroup.Key < start || dayGroup.Key > end) continue;
                    var day = shiftResolver.DayLateEarly(employee.Id,
                        dayGroup.Select(a => (a.AttendanceTime, a.AttendanceState)));
                    lateCount += day.LateCount;
                    lateMins += day.LateMinutes;
                    earlyCount += day.EarlyCount;
                    earlyMins += day.EarlyMinutes;
                }

                if (lateCount > 0 || earlyCount > 0)
                {
                    reportItems.Add(new LateEarlyItemDto
                    {
                        EmployeeId = employee.Id,
                        EmployeeCode = employee.EmployeeCode,
                        EmployeeName = $"{employee.LastName} {employee.FirstName}".Trim(),
                        DepartmentName = employee.Department ?? "Chưa có phòng ban",
                        LateCount = lateCount,
                        TotalLateMinutes = lateMins,
                        EarlyLeaveCount = earlyCount,
                        TotalEarlyMinutes = earlyMins
                    });
                    totalLateCount += lateCount;
                    totalEarlyCount += earlyCount;
                    totalLateMinutes += lateMins;
                    totalEarlyMinutes += earlyMins;
                }
            }

            var report = new LateEarlyReportDto
            {
                StartDate = start,
                EndDate = end,
                TotalEmployees = employees.Count,
                EmployeesWithIssues = reportItems.Count,
                TotalLateCount = totalLateCount,
                TotalLateMinutes = totalLateMinutes,
                TotalEarlyLeaveCount = totalEarlyCount,
                TotalEarlyMinutes = totalEarlyMinutes,
                Items = reportItems.OrderByDescending(i => i.LateCount + i.EarlyLeaveCount).ToList()
            };
            // NV chưa gán ca (hoặc cửa hàng chưa tạo ca) không tính trễ / sớm → báo lý do cho khách.
            NoShiftNotice.From(shiftResolver, scopeEmployees.Select(NoShiftKey)).ApplyTo(report);

            return Ok(AppResponse<LateEarlyReportDto>.Success(report));
        }
        catch (Exception ex)
        {
            logger.LogError(ex, "Error generating late/early report");
            return StatusCode(500, AppResponse<LateEarlyReportDto>.Fail("Error generating report"));
        }
    }

    #endregion

    #region No-shift notice

    /// <summary>
    /// NV chưa gán ca trong thiết lập lương (không tính đi trễ / về sớm) và cửa hàng đã tạo ca chưa — cùng phạm vi lọc
    /// với /late-early. Màn app tự tính trễ / sớm ở máy (Đi trễ / Về sớm, Báo cáo chấm công) gọi riêng endpoint nhẹ này
    /// để hiện băng thông báo, không phải tải lại cả báo cáo.
    /// </summary>
    [HttpGet("no-shift-employees")]
    [RequireAnyModulePermission(ModulePermissionAction.View, "AttendanceReport", "AttendanceSummary", "AttendanceByShift", "Attendance")]
    public async Task<ActionResult<AppResponse<NoShiftStatusDto>>> GetNoShiftEmployees(
        [FromQuery] DateTime? startDate = null,
        [FromQuery] DateTime? endDate = null,
        [FromQuery] string? department = null,
        [FromQuery] string? employeeCodes = null,
        [FromQuery] Guid? branchId = null,
        [FromQuery] bool includeChildBranches = true,
        [FromQuery] Guid? departmentId = null)
    {
        try
        {
            var storeId = RequiredStoreId;
            var todayVn = VnTimeHelper.NowVn().Date;
            var start = (startDate ?? todayVn.AddMonths(-1)).Date;
            var end = (endDate ?? todayVn).Date;
            if (end < start)
                return BadRequest(AppResponse<NoShiftStatusDto>.Fail("Ngày bắt đầu phải trước ngày kết thúc"));
            var employeesQuery = await FilterEmployeesQueryAsync(
                dbContext.Employees.Where(e => e.StoreId == storeId && e.Deleted == null),
                storeId, department, branchId, includeChildBranches, employeeCodes, departmentId: departmentId);
            var employees = (await employeesQuery.ToListAsync())
                .Where(e => EmployedInPeriod(e, start, end))
                .ToList();
            var resolver = await ShiftAssignmentResolver.LoadAsync(
                dbContext, storeId, employees.Select(e => e.Id).ToList());
            var dto = new NoShiftStatusDto { TotalEmployees = employees.Count };
            NoShiftNotice.From(resolver, employees.Select(NoShiftKey)).ApplyTo(dto);
            return Ok(AppResponse<NoShiftStatusDto>.Success(dto));
        }
        catch (Exception ex)
        {
            logger.LogError(ex, "Error loading no-shift employees");
            return StatusCode(500, AppResponse<NoShiftStatusDto>.Fail("Error loading no-shift employees"));
        }
    }

    #endregion

    #region Department Summary Report

    /// <summary>
    /// Get department summary report
    /// </summary>
    [HttpGet("department-summary")]
    [RequireAnyModulePermission(ModulePermissionAction.View, "AttendanceReport", "AttendanceSummary", "AttendanceByShift", "Attendance")]
    public async Task<ActionResult<AppResponse<DepartmentSummaryReportDto>>> GetDepartmentSummaryReport(
        [FromQuery] int? year = null,
        [FromQuery] int? month = null,
        [FromQuery] string? department = null,
        [FromQuery] Guid? departmentId = null,
        [FromQuery] Guid? branchId = null,
        [FromQuery] bool includeChildBranches = true)
    {
        try
        {
            var nowVn = VnTimeHelper.NowVn();
            var targetYear = year ?? nowVn.Year;
            var targetMonth = month ?? nowVn.Month;
            if (targetMonth is < 1 or > 12 || targetYear is < 2000 or > 2100)
                return BadRequest(AppResponse<DepartmentSummaryReportDto>.Fail("Tháng / năm không hợp lệ"));
            var storeId = RequiredStoreId;

            var startDate = new DateTime(targetYear, targetMonth, 1);
            var endDate = startDate.AddMonths(1).AddDays(-1);

            var employeesQuery = dbContext.Employees
                .Where(e => e.StoreId == storeId && e.Deleted == null);
            employeesQuery = await FilterEmployeesQueryAsync(
                employeesQuery, storeId, department, branchId, includeChildBranches, employeeCodes: null,
                departmentId: departmentId);
            var employees = await employeesQuery.ToListAsync();

            var pinToEmployeeId = await BuildPinToEmployeeIdMapAsync(employees);
            var allPins = pinToEmployeeId.Keys.ToList();

            // Đi muộn theo ca gán trong thiết lập lương (trước đây ngưỡng cố định 08:30 → ca chiều / ca đêm bị tính muộn,
            // NV chưa gán ca cũng bị tính) — cùng cách tính với /late-early.
            var deptEmpIds = employees.Select(e => e.Id).ToList();
            var shiftResolver = await ShiftAssignmentResolver.LoadAsync(dbContext, storeId, deptEmpIds);

            // Tháng ngày công theo mốc cắt ngày của từng NV (giống báo cáo tháng).
            var cut = await WorkDayCut.LoadAsync(dbContext, storeId, shiftResolver, deptEmpIds);
            var loadTo = endDate.AddDays(1).Add(cut.Max);

            var attendances = await dbContext.AttendanceLogs
                .Where(a => a.Device != null && a.Device.StoreId == storeId 
                    && a.AttendanceTime >= startDate 
                    && a.AttendanceTime < loadTo
                    && allPins.Contains(a.PIN))
                .Select(a => new { a.PIN, a.AttendanceTime, a.AttendanceState })
                .ToListAsync();

            // Build attendance lookup by PIN for O(1) access
            var attendanceByPin = attendances.ToLookup(a => a.PIN);

            // Ngày lễ, lịch xếp ca, ngày nghỉ tuần của từng NV — cùng quy tắc với báo cáo tháng.
            // «Số ngày làm việc» cấp cửa hàng theo kiểu nghỉ tuần phổ biến nhất của các NV trong báo cáo.
            var workDays = await WorkDayCalendar.LoadAsync(
                dbContext, storeId, employees.Select(DayPerson), startDate, endDate, shifts: shiftResolver);
            // Cùng nhóm NV như báo cáo tháng: còn làm ít nhất một ngày trong tháng hoặc có chấm công.
            var monthEmpIds = employees
                .Where(e => PinsForEmployee(pinToEmployeeId, e.Id).Any(pin => attendanceByPin[pin].Any())
                    || Enumerable.Range(0, (endDate - startDate).Days + 1).Any(i =>
                        AttendanceReportRules.IsEmployedOn(e.JoinDate, e.ResignationDate, e.WorkStatus, startDate.AddDays(i))))
                .Select(e => e.Id);
            var workingDays = ReportHelpers.CountWorkingDays(startDate, endDate,
                workDays.Holidays.DatesIn(startDate, endDate), workDays.WeeklyOff.MostCommon(monthEmpIds));

            // Group employees by department
            var departments = employees
                .GroupBy(e => e.Department ?? "Chưa phân bổ")
                .ToList();

            var reportItems = new List<DepartmentSummaryItemDto>();

            foreach (var dept in departments)
            {
                var deptEmployees = dept.ToList();
                var totalWorkedMinutes = 0;
                var lateCount = 0;
                var attendedDays = 0;
                // Ngày công chuẩn = ngày làm việc trong thời gian NV còn làm (vào giữa tháng / nghỉ việc giữa tháng).
                var expectedAttendance = 0;

                foreach (var emp in deptEmployees)
                {
                    var empAtts = PinsForEmployee(pinToEmployeeId, emp.Id)
                        .SelectMany(pin => attendanceByPin[pin])
                        .ToList();
                    var groupedByDate = empAtts.GroupBy(a => cut.WorkDate(emp.Id, a.AttendanceTime)).ToList();
                    var punchedDays = groupedByDate.Select(g => g.Key).ToHashSet();
                    // Tháng đang chạy: chỉ xét tới hôm nay (đã tới giờ vào ca). Đơn duyệt «vẫn tính công» = một ngày công
                    // (giống báo cáo tháng).
                    for (var d = startDate; d <= endDate && d <= workDays.Today; d = d.AddDays(1))
                        if (workDays.IsWorkingDay(emp.Id, d) && workDays.CountsSoFar(emp.Id, d, punchedDays.Contains(d))
                            && AttendanceReportRules.IsEmployedOn(emp.JoinDate, emp.ResignationDate, emp.WorkStatus, d))
                        {
                            expectedAttendance++;
                            if (!punchedDays.Contains(d) && workDays.OnLeaveCountedAsWork(emp.Id, d)) attendedDays++;
                        }

                    foreach (var dayGroup in groupedByDate)
                    {
                        // Chỉ tính ngày làm việc của NV (không ngày nghỉ tuần / ngày lễ) → rate không vượt 100%.
                        if (dayGroup.Key < startDate || dayGroup.Key > endDate) continue;
                        if (!workDays.IsWorkingDay(emp.Id, dayGroup.Key)) continue;

                        attendedDays++;
                        var ordered = dayGroup.OrderBy(a => a.AttendanceTime).ToList();
                        var checkIn = ordered.FirstOrDefault(a => a.AttendanceState == AttendanceStates.CheckIn) ?? ordered[0];
                        var checkOut = ordered.LastOrDefault(a => a.AttendanceState == AttendanceStates.CheckOut)
                            ?? (ordered.Count > 1 ? ordered[^1] : null);

                        if (shiftResolver.DayLateEarly(emp.Id, ordered.Select(a => (a.AttendanceTime, a.AttendanceState))).IsLate)
                        {
                            lateCount++;
                        }

                        if (checkOut != null)
                        {
                            totalWorkedMinutes += ReportsExportHelpers.WorkedMinutesVn(
                                checkIn.AttendanceTime, checkOut.AttendanceTime);
                        }
                    }
                }
                var attendanceRate = expectedAttendance > 0
                    ? Math.Round(Math.Min(100.0, (double)attendedDays / expectedAttendance * 100), 2)
                    : 0;

                reportItems.Add(new DepartmentSummaryItemDto
                {
                    DepartmentId = Guid.Empty, // No DepartmentId since it's a string field
                    DepartmentName = dept.Key,
                    EmployeeCount = deptEmployees.Count,
                    TotalAttendance = attendedDays,
                    TotalLateCount = lateCount,
                    TotalWorkedHours = Math.Round(totalWorkedMinutes / 60.0, 2),
                    AverageWorkedHoursPerDay = attendedDays > 0 
                        ? Math.Round(totalWorkedMinutes / 60.0 / attendedDays, 2) 
                        : 0,
                    AttendanceRate = attendanceRate
                });
            }

            var report = new DepartmentSummaryReportDto
            {
                Year = targetYear,
                Month = targetMonth,
                WorkingDays = workingDays,
                TotalDepartments = departments.Count,
                TotalEmployees = employees.Count,
                Items = reportItems.OrderByDescending(i => i.AttendanceRate).ToList()
            };

            return Ok(AppResponse<DepartmentSummaryReportDto>.Success(report));
        }
        catch (Exception ex)
        {
            logger.LogError(ex, "Error generating department summary report");
            return StatusCode(500, AppResponse<DepartmentSummaryReportDto>.Fail("Error generating report"));
        }
    }

    #endregion

    #region Overtime Report

    /// <summary>
    /// Báo cáo tăng ca — phút OT theo logic ca (Flutter), hệ số từ Benefit/store.
    /// </summary>
    [HttpGet("overtime")]
    [RequireAnyModulePermission(ModulePermissionAction.View, "AttendanceReport", "AttendanceSummary", "AttendanceByShift", "Attendance")]
    public async Task<ActionResult<AppResponse<OvertimeReportDto>>> GetOvertimeReport(
        [FromQuery] DateTime? startDate = null,
        [FromQuery] DateTime? endDate = null,
        [FromQuery] string? department = null,
        [FromQuery] Guid? branchId = null,
        [FromQuery] bool includeChildBranches = true,
        [FromQuery] int? minOvertimeMinutes = 0,
        [FromQuery] Guid? departmentId = null)
    {
        try
        {
            var storeId = RequiredStoreId;
            var todayVn = VnTimeHelper.NowVn().Date;
            var start = (startDate ?? todayVn.AddMonths(-1)).Date;
            var end = (endDate ?? todayVn).Date;
            if (end < start)
                return BadRequest(AppResponse<OvertimeReportDto>.Fail("Ngày bắt đầu phải trước ngày kết thúc"));
            var minOvertime = minOvertimeMinutes ?? 0;

            var employeesQuery = dbContext.Employees
                .Where(e => e.StoreId == storeId && e.Deleted == null);

            employeesQuery = await FilterEmployeesQueryAsync(
                employeesQuery, storeId, department, branchId, includeChildBranches, employeeCodes: null,
                departmentId: departmentId);

            var employees = await employeesQuery.ToListAsync();
            var empIds = employees.Select(e => e.Id).ToHashSet();

            var pinToEmployeeId = await BuildPinToEmployeeIdMapAsync(employees);
            var employeePins = pinToEmployeeId.Keys.ToList();

            // Ngày công theo mốc cắt ngày của từng NV (ca đêm ngày cuối kỳ không bị cắt mất giờ ra).
            var cut = await WorkDayCut.LoadAsync(dbContext, storeId,
                await ShiftAssignmentResolver.LoadAsync(dbContext, storeId, empIds), empIds);
            var loadTo = end.AddDays(1).Add(cut.Max);
            var attendances = await dbContext.AttendanceLogs
                .Where(a => a.Device != null && a.Device.StoreId == storeId
                    && a.AttendanceTime >= start
                    && a.AttendanceTime < loadTo
                    && employeePins.Contains(a.PIN))
                .Select(a => new { a.PIN, a.AttendanceTime, a.AttendanceState })
                .ToListAsync();
            var attendanceByPin = attendances.ToLookup(a => a.PIN);

            var (storeStdHours, _, storeOtRates) = await ResolveStoreWorkDayDefaultsAsync(storeId);

            var endExclusive = end.AddDays(1);
            var benefits = await dbContext.EmployeeBenefits
                .AsNoTracking()
                .Include(eb => eb.Benefit)
                .Where(eb => empIds.Contains(eb.EmployeeId)
                    && eb.EffectiveDate < endExclusive
                    && (eb.EndDate == null || eb.EndDate >= start))
                .OrderByDescending(eb => eb.EffectiveDate)
                .ToListAsync();
            var benefitByEmp = benefits
                .GroupBy(eb => eb.EmployeeId)
                .ToDictionary(g => g.Key, g => g.First().Benefit);

            var shiftTemplates = await dbContext.ShiftTemplates
                .AsNoTracking()
                .Where(s => s.StoreId == storeId && s.IsActive)
                .ToListAsync();
            static string NormShift(string s) =>
                System.Text.RegularExpressions.Regex.Replace(
                    (s ?? string.Empty).Trim().ToLowerInvariant(), @"\s+", " ");
            var shiftByName = shiftTemplates
                .Where(s => !string.IsNullOrWhiteSpace(s.Name))
                .GroupBy(s => NormShift(s.Name))
                .ToDictionary(g => g.Key, g => g.First());

            // Ngày lễ (gồm lễ lặp lại hằng năm, lễ riêng của NV) và ngày «Nghỉ» trên lịch → hệ số tăng ca đúng nhóm ngày.
            var workDays = await WorkDayCalendar.LoadAsync(dbContext, storeId, employees.Select(DayPerson), start, end);

            ShiftMatchHelper.Candidate ToCandidate(ShiftTemplate s) => new(
                s.Id, s.StartTime, s.EndTime,
                s.LateGraceMinutes, s.EarlyLeaveGraceMinutes,
                // OT: nới cửa sổ đi muộn khi khớp ca — tránh Ca hành chính (maxLate=15)
                // bị loại → gán nhầm Ca sáng 4h và tính cả buổi chiều thành OT.
                Math.Max(s.MaximumAllowedLateMinutes > 0 ? s.MaximumAllowedLateMinutes : 30, 180),
                s.EarlyCheckInMinutes > 0 ? s.EarlyCheckInMinutes : 30,
                s.MaximumAllowedEarlyLeaveMinutes > 0 ? s.MaximumAllowedEarlyLeaveMinutes : 120,
                s.ShiftType, s.Name,
                s.OvertimeMinutesThreshold > 0 ? s.OvertimeMinutesThreshold : 30,
                s.EarlyOvertimeMinutesThreshold > 0 ? s.EarlyOvertimeMinutesThreshold : 30);

            var reportItems = new List<OvertimeItemDto>();
            var totalOvertimeMinutes = 0;
            decimal totalEstimatedPay = 0;

            foreach (var employee in employees)
            {
                benefitByEmp.TryGetValue(employee.Id, out var benefit);
                if (OvertimeCalcHelper.IsNoShiftTimingMode(benefit?.AttendanceMode))
                    continue;

                var candidates = new List<ShiftMatchHelper.Candidate>();
                var shiftsField = ParseDescFieldStatic(benefit?.Description, "shifts");
                if (!string.IsNullOrWhiteSpace(shiftsField))
                {
                    foreach (var raw in shiftsField.Split(',', StringSplitOptions.TrimEntries | StringSplitOptions.RemoveEmptyEntries))
                    {
                        if (shiftByName.TryGetValue(NormShift(raw), out var st))
                            candidates.Add(ToCandidate(st));
                    }
                }
                if (candidates.Count == 0)
                {
                    // Không fallback toàn bộ mẫu ca (Ca sáng 4h + Tang ca) — gây OT ảo
                    // khi NV chưa gán ca trên hồ sơ lương / lịch. Chỉ ca hành chính.
                    candidates = shiftTemplates
                        .Where(s => !OvertimeCalcHelper.IsOvertimeShiftType(s.ShiftType))
                        .Select(ToCandidate)
                        .ToList();
                }

                // Ngày nghỉ để tính tăng ca: đúng cách bảng lương trên app — thứ nghỉ ghi trong thiết lập lương (để trống
                // thì KHÔNG mặc định Chủ nhật) hoặc ngày «Nghỉ» trên lịch xếp ca.
                var weeklyOff = WeeklyOffRules.HasFloatingOffDays(benefit?.PaidLeaveType)
                    ? []
                    : (benefit?.WeeklyOffDays ?? "")
                        .Split(',', StringSplitOptions.TrimEntries | StringSplitOptions.RemoveEmptyEntries)
                        .ToHashSet(StringComparer.OrdinalIgnoreCase);

                var punches = PinsForEmployee(pinToEmployeeId, employee.Id)
                    .SelectMany(pin => attendanceByPin[pin])
                    .Select(a =>
                    {
                        var vn = VnTimeHelper.AttendanceWallClock(a.AttendanceTime);
                        return new OvertimeCalcHelper.Punch(
                            vn,
                            a.AttendanceState == AttendanceStates.CheckIn,
                            a.AttendanceState == AttendanceStates.CheckOut);
                    })
                    .ToList();

                var ot = OvertimeCalcHelper.ComputeEmployeeOvertime(
                    punches,
                    candidates,
                    benefit?.AttendanceMode,
                    d => workDays.IsScheduledOff(employee.Id, d) || weeklyOff.Contains(d.DayOfWeek.ToString()),
                    d => workDays.IsHoliday(employee.Id, d),
                    start,
                    end,
                    t => cut.WorkDate(employee.Id, t));

                if (ot.TotalMinutes < minOvertime || ot.TotalMinutes <= 0)
                    continue;

                var rates = OvertimeCalcHelper.OtRates.Resolve(
                    benefit?.OTRateWeekday, benefit?.OTRateWeekend, benefit?.OTRateHoliday,
                    storeOtRates.Weekday, storeOtRates.Weekend, storeOtRates.Holiday);

                var hoursPerDay = benefit?.StandardHoursPerDay is > 0 and <= 24
                    ? benefit.StandardHoursPerDay.Value
                    : storeStdHours;
                var hourlyRate = ResolveHourlyRateForOt(benefit, hoursPerDay);
                var hourlyOtType = benefit?.HourlyOvertimeType ?? 1;
                var fixedOt = benefit?.HourlyOvertimeFixedRate ?? 0;
                var estimatedPay = OvertimeCalcHelper.EstimatePay(
                    ot, rates, hourlyRate, hourlyOtType, fixedOt);

                var details = ot.Days.Select(d => new OvertimeDayDetailDto
                {
                    Date = d.Date,
                    CheckInTime = d.FirstIn ?? d.Date,
                    CheckOutTime = d.LastOut ?? d.Date,
                    WorkedMinutes = d.WorkedMinutes,
                    OvertimeMinutes = d.OvertimeMinutes,
                    Bucket = d.Bucket.ToString().ToLowerInvariant(),
                    Source = d.Source
                }).ToList();

                reportItems.Add(new OvertimeItemDto
                {
                    EmployeeId = employee.Id,
                    EmployeeCode = employee.EmployeeCode,
                    EmployeeName = $"{employee.LastName} {employee.FirstName}".Trim(),
                    DepartmentName = employee.Department ?? "Chưa có phòng ban",
                    TotalOvertimeMinutes = ot.TotalMinutes,
                    TotalOvertimeHours = ot.TotalHours,
                    OvertimeDays = ot.OvertimeDays,
                    WeekdayOvertimeHours = ot.WeekdayHours,
                    WeekendOvertimeHours = ot.WeekendHours,
                    HolidayOvertimeHours = ot.HolidayHours,
                    OtRateWeekday = rates.Weekday,
                    OtRateWeekend = rates.Weekend,
                    OtRateHoliday = rates.Holiday,
                    EstimatedOvertimePay = estimatedPay,
                    Details = details
                });

                totalOvertimeMinutes += ot.TotalMinutes;
                totalEstimatedPay += estimatedPay;
            }

            var report = new OvertimeReportDto
            {
                StartDate = start,
                EndDate = end,
                TotalEmployees = employees.Count,
                EmployeesWithOvertime = reportItems.Count,
                TotalOvertimeMinutes = totalOvertimeMinutes,
                TotalOvertimeHours = Math.Round(totalOvertimeMinutes / 60.0, 2),
                TotalEstimatedOvertimePay = totalEstimatedPay,
                Items = reportItems.OrderByDescending(i => i.TotalOvertimeMinutes).ToList()
            };

            return Ok(AppResponse<OvertimeReportDto>.Success(report));
        }
        catch (Exception ex)
        {
            logger.LogError(ex, "Error generating overtime report");
            return StatusCode(500, AppResponse<OvertimeReportDto>.Fail("Error generating report"));
        }
    }

    private static decimal ResolveHourlyRateForOt(Benefit? benefit, int hoursPerDay)
    {
        if (benefit == null || hoursPerDay <= 0) return 0;
        var rate = benefit.Rate;
        var rateType = benefit.RateType.ToString(); // Monthly / Daily / Hourly / ...
        // Domain may use enum — compare case-insensitive
        if (rateType.Contains("Hour", StringComparison.OrdinalIgnoreCase))
            return rate;
        if (rateType.Contains("Day", StringComparison.OrdinalIgnoreCase))
            return hoursPerDay > 0 ? rate / hoursPerDay : 0;
        // Monthly / default
        var days = benefit.FixedStandardWorkDays is > 0 ? benefit.FixedStandardWorkDays.Value : 26;
        return days > 0 && hoursPerDay > 0 ? rate / days / hoursPerDay : 0;
    }

    #endregion

    #region Leave Summary Report

    /// <summary>
    /// Get leave summary report
    /// </summary>
    [HttpGet("leave-summary")]
    [RequireModulePermission("LeaveReport", ModulePermissionAction.View)]
    public async Task<ActionResult<AppResponse<LeaveSummaryReportDto>>> GetLeaveSummaryReport(
        [FromQuery] DateTime? startDate = null,
        [FromQuery] DateTime? endDate = null,
        [FromQuery] string? department = null,
        [FromQuery] Guid? branchId = null,
        [FromQuery] bool includeChildBranches = true,
        [FromQuery] Guid? departmentId = null)
    {
        try
        {
            var storeId = RequiredStoreId;
            // Theo NGÀY (client gửi kèm giờ hiện tại) — tránh lệch / cắt mất ngày cuối.
            var todayVn = VnTimeHelper.NowVn().Date;
            var start = (startDate ?? new DateTime(todayVn.Year, 1, 1)).Date;
            var end = (endDate ?? todayVn).Date;
            if (end < start)
                return BadRequest(AppResponse<LeaveSummaryReportDto>.Fail("Ngày bắt đầu phải trước ngày kết thúc"));
            var endExclusive = end.AddDays(1);

            var employeesQuery = dbContext.Employees
                .Where(e => e.StoreId == storeId && e.Deleted == null);

            employeesQuery = await FilterEmployeesQueryAsync(
                employeesQuery, storeId, department, branchId, includeChildBranches, employeeCodes: null,
                departmentId: departmentId);

            var employees = await employeesQuery.ToListAsync();

            // Đơn theo Employee.Id — đơn tạo hộ NV không có tài khoản vẫn thuộc NV đó (xem LeaveOwner).
            var employeeByUser = employees
                .Where(e => e.ApplicationUserId.HasValue)
                .GroupBy(e => e.ApplicationUserId!.Value)
                .ToDictionary(g => g.Key, g => g.First().Id);

            var leaves = await dbContext.Leaves
                .Where(l => l.StoreId == storeId
                    && l.StartDate < endExclusive
                    && l.EndDate >= start)
                .Where(LeaveOwner.In(employees.Select(e => e.Id).ToList(), employeeByUser.Keys.ToList()))
                .ToListAsync();

            var leavesByEmployee = leaves.ToLookup(l =>
                LeaveOwner.EmployeeIdOf(l.EmployeeId, l.EmployeeUserId, employeeByUser) ?? Guid.Empty);

            var reportItems = new List<LeaveSummaryItemDto>();
            var totalLeaveRequests = 0;
            var totalLeaveDays = 0.0;
            var approvedCount = 0;
            var rejectedCount = 0;
            var pendingCount = 0;

            foreach (var employee in employees)
            {
                var empLeaves = leavesByEmployee[employee.Id].ToList();
                
                if (empLeaves.Count == 0) continue;

                var approved = empLeaves.Where(l => l.Status == LeaveStatus.Approved).ToList();
                var rejected = empLeaves.Where(l => l.Status == LeaveStatus.Rejected).ToList();
                var pending = empLeaves.Where(l => l.Status == LeaveStatus.Pending).ToList();
                var activeLeaves = empLeaves
                    .Where(l => l.Status != LeaveStatus.Rejected && l.Status != LeaveStatus.Cancelled)
                    .ToList();

                // Chỉ phần nằm trong kỳ; nghỉ nửa ca = 0,5 ngày (khớp màn báo cáo / phép năm).
                var usedDays = 0.0;
                foreach (var leave in approved)
                {
                    var leaveStart = leave.StartDate.Date < start ? start : leave.StartDate.Date;
                    var leaveEnd = leave.EndDate.Date > end ? end : leave.EndDate.Date;
                    var days = (leaveEnd - leaveStart).Days + 1;
                    if (days <= 0) continue;
                    usedDays += leave.IsHalfShift ? days * 0.5 : days;
                }

                totalLeaveRequests += activeLeaves.Count;
                totalLeaveDays += usedDays;
                approvedCount += approved.Count;
                rejectedCount += rejected.Count;
                pendingCount += pending.Count;

                // Determine most common leave type
                var leaveType = approved.Any()
                    ? approved.GroupBy(l => l.Type.ToString())
                        .OrderByDescending(g => g.Count())
                        .First().Key
                    : empLeaves.First().Type.ToString();

                reportItems.Add(new LeaveSummaryItemDto
                {
                    EmployeeId = employee.Id,
                    EmployeeCode = employee.EmployeeCode,
                    EmployeeName = $"{employee.LastName} {employee.FirstName}".Trim(),
                    DepartmentName = employee.Department ?? "Chưa có phòng ban",
                    LeaveType = leaveType,
                    TotalRequests = activeLeaves.Count,
                    TotalDays = usedDays,
                    UsedDays = usedDays,
                    // Phép năm còn lại thật (chính sách cửa hàng, thâm niên) — điền sau vòng lặp.
                    RemainingDays = 0,
                    ApprovedCount = approved.Count,
                    RejectedCount = rejected.Count,
                    PendingCount = pending.Count
                });
            }

            if (HttpContext?.RequestServices.GetService(typeof(IAnnualLeaveBalanceService)) is IAnnualLeaveBalanceService balances)
            {
                foreach (var item in reportItems)
                {
                    var bal = await balances.GetBalanceAsync(item.EmployeeId, HttpContext.RequestAborted);
                    item.RemainingDays = bal is { Eligible: true } ? (double)bal.RemainingDays : 0;
                }
            }

            var report = new LeaveSummaryReportDto
            {
                StartDate = start,
                EndDate = end,
                TotalEmployees = employees.Count,
                EmployeesWithLeave = reportItems.Count,
                TotalLeaveRequests = totalLeaveRequests,
                TotalLeaveDays = totalLeaveDays,
                ApprovedCount = approvedCount,
                RejectedCount = rejectedCount,
                PendingCount = pendingCount,
                Items = reportItems.OrderByDescending(i => i.TotalDays).ToList()
            };

            return Ok(AppResponse<LeaveSummaryReportDto>.Success(report));
        }
        catch (Exception ex)
        {
            logger.LogError(ex, "Error generating leave summary report");
            return StatusCode(500, AppResponse<LeaveSummaryReportDto>.Fail("Error generating report"));
        }
    }

    #endregion

    #region Export Endpoints

    /// <summary>
    /// Export daily attendance report to CSV
    /// </summary>
    [HttpGet("export/daily")]
    [RequireAnyModulePermission(ModulePermissionAction.Export, "AttendanceReport", "AttendanceSummary", "AttendanceByShift", "Attendance")]
    public async Task<IActionResult> ExportDailyReport(
        [FromQuery] DateTime? date = null,
        [FromQuery] string format = "csv",
        [FromQuery] string? department = null,
        [FromQuery] string? employeeCodes = null,
        [FromQuery] Guid? branchId = null,
        [FromQuery] bool includeChildBranches = true,
        [FromQuery] Guid? departmentId = null)
    {
        var reportResult = await GetDailyAttendanceReport(
            date, department, null, employeeCodes, branchId, includeChildBranches, departmentId);
        if (reportResult.Result is not OkObjectResult okResult 
            || okResult.Value is not AppResponse<DailyAttendanceReportDto> response 
            || response.Data == null)
        {
            return BadRequest("Failed to generate report");
        }

        var report = response.Data;

        if (format.ToLower() == "json")
        {
            return Ok(report);
        }

        var csv = new StringBuilder();
        csv.AppendLine("STT,Mã NV,Họ tên,Phòng ban,Giờ vào,Giờ ra,Đi muộn (phút),Về sớm (phút),Thời gian làm (phút),Trạng thái,Ghi chú");
        
        var stt = 1;
        foreach (var item in report.Items)
        {
            csv.AppendLine(string.Join(",",
                stt++.ToString(),
                ReportsExportHelpers.CsvEscape(item.EmployeeCode),
                ReportsExportHelpers.CsvEscape(item.EmployeeName),
                ReportsExportHelpers.CsvEscape(item.DepartmentName),
                ReportsExportHelpers.CsvEscape(ReportsExportHelpers.FormatVnTime(item.CheckInTime)),
                ReportsExportHelpers.CsvEscape(ReportsExportHelpers.FormatVnTime(item.CheckOutTime)),
                item.LateMinutes.ToString(),
                item.EarlyLeaveMinutes.ToString(),
                item.WorkedMinutes.ToString(),
                ReportsExportHelpers.CsvEscape(item.Status),
                ReportsExportHelpers.CsvEscape(item.Note ?? "")));
        }

        var bytes = Encoding.UTF8.GetPreamble().Concat(Encoding.UTF8.GetBytes(csv.ToString())).ToArray();
        return File(bytes, "text/csv; charset=utf-8", $"bao_cao_cham_cong_{report.Date:yyyyMMdd}.csv");
    }

    /// <summary>
    /// Export monthly attendance report to CSV
    /// </summary>
    [HttpGet("export/monthly")]
    [RequireAnyModulePermission(ModulePermissionAction.Export, "AttendanceReport", "AttendanceSummary", "AttendanceByShift", "Attendance")]
    public async Task<IActionResult> ExportMonthlyReport(
        [FromQuery] int? year = null,
        [FromQuery] int? month = null,
        [FromQuery] string format = "csv",
        [FromQuery] string? department = null,
        [FromQuery] string? employeeCodes = null,
        [FromQuery] Guid? branchId = null,
        [FromQuery] bool includeChildBranches = true,
        [FromQuery] Guid? departmentId = null)
    {
        var reportResult = await GetMonthlyAttendanceReport(
            year, month, department, employeeCodes, branchId, includeChildBranches, departmentId);
        if (reportResult.Result is not OkObjectResult okResult 
            || okResult.Value is not AppResponse<MonthlyAttendanceReportDto> response 
            || response.Data == null)
        {
            return BadRequest("Failed to generate report");
        }

        var report = response.Data;

        if (format.ToLower() == "json")
        {
            return Ok(report);
        }

        var csv = new StringBuilder();
        csv.AppendLine("STT,Mã NV,Họ tên,Phòng ban,Ngày làm,Ngày muộn,Ngày nghỉ,Ngày vắng,Số giờ làm,Tỷ lệ CC (%),Ghi chú");
        
        var stt = 1;
        foreach (var item in report.Items)
        {
            csv.AppendLine(string.Join(",",
                stt++.ToString(),
                ReportsExportHelpers.CsvEscape(item.EmployeeCode),
                ReportsExportHelpers.CsvEscape(item.EmployeeName),
                ReportsExportHelpers.CsvEscape(item.DepartmentName),
                item.TotalDaysWorked.ToString(),
                item.TotalLateDays.ToString(),
                item.TotalLeaveDays.ToString(),
                item.TotalAbsentDays.ToString(),
                item.TotalWorkedHours.ToString(),
                item.AttendanceRate.ToString(),
                ReportsExportHelpers.CsvEscape(item.Note ?? "")));
        }

        var bytes = Encoding.UTF8.GetPreamble().Concat(Encoding.UTF8.GetBytes(csv.ToString())).ToArray();
        return File(bytes, "text/csv; charset=utf-8", $"bao_cao_thang_{report.Year}_{report.Month:D2}.csv");
    }

    /// <summary>
    /// Export late/early report to CSV
    /// </summary>
    [HttpGet("export/late-early")]
    [RequireAnyModulePermission(ModulePermissionAction.Export, "AttendanceReport", "AttendanceSummary", "AttendanceByShift", "Attendance")]
    public async Task<IActionResult> ExportLateEarlyReport(
        [FromQuery] DateTime? startDate = null,
        [FromQuery] DateTime? endDate = null,
        [FromQuery] string format = "csv",
        [FromQuery] string? department = null,
        [FromQuery] string? employeeCodes = null,
        [FromQuery] Guid? branchId = null,
        [FromQuery] bool includeChildBranches = true,
        [FromQuery] Guid? departmentId = null)
    {
        var reportResult = await GetLateEarlyReport(
            startDate, endDate, department, employeeCodes, branchId, includeChildBranches, departmentId);
        if (reportResult.Result is not OkObjectResult okResult 
            || okResult.Value is not AppResponse<LateEarlyReportDto> response 
            || response.Data == null)
        {
            return BadRequest("Failed to generate report");
        }

        var report = response.Data;

        if (format.ToLower() == "json")
        {
            return Ok(report);
        }

        var csv = new StringBuilder();
        csv.AppendLine("STT,Mã NV,Họ tên,Phòng ban,Số lần muộn,Tổng phút muộn,Số lần về sớm,Tổng phút về sớm");
        
        var stt = 1;
        foreach (var item in report.Items)
        {
            csv.AppendLine($"{stt++},\"{item.EmployeeCode}\",\"{item.EmployeeName}\",\"{item.DepartmentName}\",{item.LateCount},{item.TotalLateMinutes},{item.EarlyLeaveCount},{item.TotalEarlyMinutes}");
        }

        var bytes = Encoding.UTF8.GetPreamble().Concat(Encoding.UTF8.GetBytes(csv.ToString())).ToArray();
        return File(bytes, "text/csv; charset=utf-8", $"bao_cao_di_muon_{report.StartDate:yyyyMMdd}_{report.EndDate:yyyyMMdd}.csv");
    }

    #endregion

    #region Excel Export Endpoints

    /// <summary>
    /// Export daily attendance report to Excel
    /// </summary>
    [HttpGet("export/excel/daily")]
    [RequireAnyModulePermission(ModulePermissionAction.Export, "AttendanceReport", "AttendanceSummary", "AttendanceByShift", "Attendance")]
    public async Task<IActionResult> ExportDailyReportExcel(
        [FromQuery] DateTime? date = null,
        [FromQuery] string? department = null,
        [FromQuery] string? employeeCodes = null,
        [FromQuery] Guid? branchId = null,
        [FromQuery] bool includeChildBranches = true,
        [FromQuery] Guid? departmentId = null)
    {
        try
        {
            var reportResult = await GetDailyAttendanceReport(
                date, department, null, employeeCodes, branchId, includeChildBranches, departmentId);
            if (reportResult.Result is not OkObjectResult okResult 
                || okResult.Value is not AppResponse<DailyAttendanceReportDto> response 
                || response.Data == null)
            {
                return BadRequest("Failed to generate report");
            }

            var report = response.Data;

            using var workbook = new XLWorkbook();
            var worksheet = workbook.Worksheets.Add("Báo cáo chấm công");

            var headers = new[] { "STT", "Mã NV", "Họ tên", "Phòng ban", "Giờ vào", "Giờ ra", "Muộn (phút)", "Về sớm (phút)", "Làm (phút)", "Trạng thái", "Ghi chú" };
            var filterLabel = await BuildAttendanceExportFilterAsync(department, employeeCodes, branchId, departmentId);
            var summary = new List<string>
            {
                $"Tổng số NV: {report.TotalEmployees} | Có mặt: {report.Present} | Đi muộn: {report.Late} | Về sớm: {report.EarlyLeave} | Vắng: {report.Absent}"
            };
            if (NoShiftNotice.Of(report).Message() is { } noShiftNote) summary.Add($"Lưu ý: {noShiftNote}");
            var (headerRow, dataStartRow) = WriteAttendanceExcelMeta(
                worksheet, "BÁO CÁO CHẤM CÔNG NGÀY", headers.Length,
                $"Ngày {report.Date:dd/MM/yyyy}", filterLabel, summary, report.Items.Count);
            ReportExcelLayout.ApplyHeaderRow(worksheet, headerRow, headers);

            var row = dataStartRow;
            var stt = 1;
            foreach (var item in report.Items)
            {
                worksheet.Cell(row, 1).Value = stt++;
                worksheet.Cell(row, 2).Value = item.EmployeeCode;
                worksheet.Cell(row, 3).Value = item.EmployeeName;
                worksheet.Cell(row, 4).Value = item.DepartmentName;
                worksheet.Cell(row, 5).Value = ReportsExportHelpers.FormatVnTime(item.CheckInTime);
                worksheet.Cell(row, 6).Value = ReportsExportHelpers.FormatVnTime(item.CheckOutTime);
                worksheet.Cell(row, 7).Value = item.LateMinutes;
                worksheet.Cell(row, 8).Value = item.EarlyLeaveMinutes;
                worksheet.Cell(row, 9).Value = item.WorkedMinutes;
                worksheet.Cell(row, 10).Value = item.Status;
                worksheet.Cell(row, 11).Value = item.Note ?? "";

                ReportsExportHelpers.ApplyDailyStatusFill(worksheet.Cell(row, 10), item.Status);
                row++;
            }
            if (report.Items.Count > 0)
                WriteTotalRow(worksheet, row, headers.Length, $"TỔNG CỘNG ({report.Items.Count} NV)", new Dictionary<int, double>
                {
                    [7] = report.Items.Sum(i => i.LateMinutes),
                    [8] = report.Items.Sum(i => i.EarlyLeaveMinutes),
                    [9] = report.Items.Sum(i => i.WorkedMinutes),
                });

            ReportExcelLayout.FinishSheet(worksheet, headerRow);

            using var stream = new MemoryStream();
            workbook.SaveAs(stream);
            var content = stream.ToArray();

            return File(content, 
                "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet", 
                $"bao_cao_cham_cong_{report.Date:yyyyMMdd}.xlsx");
        }
        catch (Exception ex)
        {
            logger.LogError(ex, "Error exporting daily report to Excel");
            return BadRequest(UserErrorText.For(ex, "Máy chủ chưa xuất được Excel. Thử lại sau ít phút."));
        }
    }

    /// <summary>
    /// Export monthly attendance report to Excel
    /// </summary>
    [HttpGet("export/excel/monthly")]
    [RequireAnyModulePermission(ModulePermissionAction.Export, "AttendanceReport", "AttendanceSummary", "AttendanceByShift", "Attendance")]
    public async Task<IActionResult> ExportMonthlyReportExcel(
        [FromQuery] int? year = null,
        [FromQuery] int? month = null,
        [FromQuery] string? department = null,
        [FromQuery] string? employeeCodes = null,
        [FromQuery] Guid? branchId = null,
        [FromQuery] bool includeChildBranches = true,
        [FromQuery] Guid? departmentId = null)
    {
        try
        {
            var reportResult = await GetMonthlyAttendanceReport(
                year, month, department, employeeCodes, branchId, includeChildBranches, departmentId);
            if (reportResult.Result is not OkObjectResult okResult 
                || okResult.Value is not AppResponse<MonthlyAttendanceReportDto> response 
                || response.Data == null)
            {
                return BadRequest("Failed to generate report");
            }

            var report = response.Data;

            using var workbook = new XLWorkbook();
            var worksheet = workbook.Worksheets.Add("Báo cáo tháng");

            var headers = new[] { "STT", "Mã NV", "Họ tên", "Phòng ban", "Ngày làm", "Ngày muộn", "Ngày nghỉ", "Ngày vắng", "Giờ làm", "Tỷ lệ (%)", "Ghi chú" };
            var filterLabel = await BuildAttendanceExportFilterAsync(department, employeeCodes, branchId, departmentId);
            var summary = new List<string>
            {
                $"Số ngày làm việc: {report.WorkingDays} | Tổng NV: {report.TotalEmployees}"
            };
            if (report.NoSalaryProfile > 0)
                summary.Add($"Cảnh báo: {report.NoSalaryProfile} nhân viên chưa thiết lập hồ sơ lương — xem cột Ghi chú.");
            if (NoShiftNotice.Of(report).Message() is { } noShiftNote) summary.Add($"Lưu ý: {noShiftNote}");
            var (headerRow, dataStartRow) = WriteAttendanceExcelMeta(
                worksheet, "BÁO CÁO CHẤM CÔNG THÁNG", headers.Length,
                $"Tháng {report.Month}/{report.Year}", filterLabel, summary, report.Items.Count);
            ReportExcelLayout.ApplyHeaderRow(worksheet, headerRow, headers);

            var row = dataStartRow;
            var stt = 1;
            foreach (var item in report.Items)
            {
                worksheet.Cell(row, 1).Value = stt++;
                worksheet.Cell(row, 2).Value = item.EmployeeCode;
                worksheet.Cell(row, 3).Value = item.EmployeeName;
                worksheet.Cell(row, 4).Value = item.DepartmentName;
                worksheet.Cell(row, 5).Value = item.TotalDaysWorked;
                worksheet.Cell(row, 6).Value = item.TotalLateDays;
                worksheet.Cell(row, 7).Value = item.TotalLeaveDays;
                worksheet.Cell(row, 8).Value = item.TotalAbsentDays;
                worksheet.Cell(row, 9).Value = Math.Round(item.TotalWorkedHours, 1);
                worksheet.Cell(row, 10).Value = Math.Round(item.AttendanceRate, 1);
                worksheet.Cell(row, 11).Value = item.Note ?? "";

                if (!item.HasSalaryProfile)
                {
                    worksheet.Range(row, 1, row, headers.Length).Style
                        .Fill.SetBackgroundColor(XLColor.LightYellow);
                }

                // Color for attendance rate
                var rateCell = worksheet.Cell(row, 10);
                if (item.AttendanceRate >= 95)
                    rateCell.Style.Fill.SetBackgroundColor(XLColor.LightGreen);
                else if (item.AttendanceRate >= 80)
                    rateCell.Style.Fill.SetBackgroundColor(XLColor.LightYellow);
                else
                    rateCell.Style.Fill.SetBackgroundColor(XLColor.LightPink);

                row++;
            }
            if (report.Items.Count > 0)
                WriteTotalRow(worksheet, row, headers.Length, $"TỔNG CỘNG ({report.Items.Count} NV)", new Dictionary<int, double>
                {
                    [5] = report.Items.Sum(i => i.TotalDaysWorked),
                    [6] = report.Items.Sum(i => i.TotalLateDays),
                    [7] = report.Items.Sum(i => i.TotalLeaveDays),
                    [8] = report.Items.Sum(i => i.TotalAbsentDays),
                    [9] = Math.Round(report.Items.Sum(i => i.TotalWorkedHours), 2),
                });

            ReportExcelLayout.FinishSheet(worksheet, headerRow);

            using var stream = new MemoryStream();
            workbook.SaveAs(stream);
            var content = stream.ToArray();

            return File(content, 
                "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet", 
                $"bao_cao_thang_{report.Year}_{report.Month:D2}.xlsx");
        }
        catch (Exception ex)
        {
            logger.LogError(ex, "Error exporting monthly report to Excel");
            return BadRequest(UserErrorText.For(ex, "Máy chủ chưa xuất được Excel. Thử lại sau ít phút."));
        }
    }

    /// <summary>
    /// Export employee attendance report to Excel
    /// </summary>
    [HttpGet("export/excel/employee/{employeeId}")]
    [RequireAnyModulePermission(ModulePermissionAction.Export, "AttendanceReport", "AttendanceSummary", "AttendanceByShift", "Attendance")]
    public async Task<IActionResult> ExportEmployeeReportExcel(
        Guid employeeId,
        [FromQuery] DateTime? startDate = null,
        [FromQuery] DateTime? endDate = null)
    {
        try
        {
            var reportResult = await GetEmployeeAttendanceReport(employeeId, startDate, endDate);
            if (reportResult.Result is not OkObjectResult okResult 
                || okResult.Value is not AppResponse<EmployeeAttendanceReportDto> response 
                || response.Data == null)
            {
                return BadRequest("Failed to generate report");
            }

            var report = response.Data;

            using var workbook = new XLWorkbook();
            var worksheet = workbook.Worksheets.Add("Báo cáo cá nhân");

            var headers = new[] { "Ngày", "Thứ", "Giờ vào", "Giờ ra", "Giờ làm (phút)", "Muộn", "Về sớm", "Trạng thái" };
            var summary = new[]
            {
                $"Mã NV: {report.EmployeeCode} | Họ tên: {report.EmployeeName} | Phòng ban: {report.DepartmentName} | Chức vụ: {report.Position}",
                $"Ngày có mặt: {report.TotalPresentDays} | Đi muộn: {report.TotalLateDays} | Về sớm: {report.TotalEarlyLeaveDays} | Nghỉ phép: {report.TotalLeaveDays} | Vắng: {report.TotalAbsentDays}",
                $"Tổng giờ làm: {report.TotalWorkedHours:F1}h | Tỷ lệ chấm công: {report.AttendanceRate:F1}%"
            };
            var (headerRow, dataStartRow) = WriteAttendanceExcelMeta(
                worksheet, "BÁO CÁO CHẤM CÔNG CÁ NHÂN", headers.Length,
                $"{report.StartDate:dd/MM/yyyy} – {report.EndDate:dd/MM/yyyy}", null, summary, report.DailyRecords.Count);
            ReportExcelLayout.ApplyHeaderRow(worksheet, headerRow, headers);

            var row = dataStartRow;
            foreach (var item in report.DailyRecords)
            {
                worksheet.Cell(row, 1).Value = item.Date.ToString("dd/MM");
                worksheet.Cell(row, 2).Value = item.DayOfWeek;
                worksheet.Cell(row, 3).Value = ReportsExportHelpers.FormatVnTime(item.CheckInTime);
                worksheet.Cell(row, 4).Value = ReportsExportHelpers.FormatVnTime(item.CheckOutTime);
                worksheet.Cell(row, 5).Value = item.WorkedMinutes;
                worksheet.Cell(row, 6).Value = item.IsLate ? "✓" : "";
                worksheet.Cell(row, 7).Value = item.IsEarlyLeave ? "✓" : "";
                worksheet.Cell(row, 8).Value = item.Status;

                // Color coding
                if (item.IsHoliday || item.IsWeeklyOff)
                {
                    worksheet.Range(row, 1, row, 8).Style.Fill.SetBackgroundColor(XLColor.LightGray);
                }
                else if (item.Status == ReportLabels.Absent)
                {
                    worksheet.Range(row, 1, row, 8).Style.Fill.SetBackgroundColor(XLColor.LightPink);
                }
                else if (item.IsOnLeave)
                {
                    worksheet.Range(row, 1, row, 8).Style.Fill.SetBackgroundColor(XLColor.LightYellow);
                }
                else
                {
                    ReportsExportHelpers.ApplyDailyStatusFill(worksheet.Cell(row, 8), item.Status);
                }

                row++;
            }

            ReportExcelLayout.FinishSheet(worksheet, headerRow);

            using var stream = new MemoryStream();
            workbook.SaveAs(stream);
            var content = stream.ToArray();

            return File(content, 
                "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet", 
                $"bao_cao_{report.EmployeeCode}_{report.StartDate:yyyyMMdd}_{report.EndDate:yyyyMMdd}.xlsx");
        }
        catch (Exception ex)
        {
            logger.LogError(ex, "Error exporting employee report to Excel");
            return BadRequest(UserErrorText.For(ex, "Máy chủ chưa xuất được Excel. Thử lại sau ít phút."));
        }
    }

    /// <summary>
    /// Export late/early report to Excel
    /// </summary>
    [HttpGet("export/excel/late-early")]
    [RequireAnyModulePermission(ModulePermissionAction.Export, "AttendanceReport", "AttendanceSummary", "AttendanceByShift", "Attendance")]
    public async Task<IActionResult> ExportLateEarlyReportExcel(
        [FromQuery] DateTime? startDate = null,
        [FromQuery] DateTime? endDate = null,
        [FromQuery] string? department = null,
        [FromQuery] string? employeeCodes = null,
        [FromQuery] Guid? branchId = null,
        [FromQuery] bool includeChildBranches = true,
        [FromQuery] Guid? departmentId = null)
    {
        try
        {
            var reportResult = await GetLateEarlyReport(
                startDate, endDate, department, employeeCodes, branchId, includeChildBranches, departmentId);
            if (reportResult.Result is not OkObjectResult okResult 
                || okResult.Value is not AppResponse<LateEarlyReportDto> response 
                || response.Data == null)
            {
                return BadRequest("Failed to generate report");
            }

            var report = response.Data;

            using var workbook = new XLWorkbook();
            var worksheet = workbook.Worksheets.Add("Báo cáo đi muộn về sớm");

            var headers = new[] { "STT", "Mã NV", "Họ tên", "Phòng ban", "Lần muộn", "Phút muộn", "Lần về sớm", "Phút về sớm" };
            var filterLabel = await BuildAttendanceExportFilterAsync(department, employeeCodes, branchId, departmentId);
            var summary = new List<string>
            {
                $"Tổng NV: {report.TotalEmployees} | Vi phạm: {report.EmployeesWithIssues} | Lần muộn: {report.TotalLateCount} ({report.TotalLateMinutes} phút) | Về sớm: {report.TotalEarlyLeaveCount} ({report.TotalEarlyMinutes} phút)"
            };
            if (NoShiftNotice.Of(report).Message() is { } noShiftNote) summary.Add($"Lưu ý: {noShiftNote}");
            var (headerRow, dataStartRow) = WriteAttendanceExcelMeta(
                worksheet, "BÁO CÁO ĐI MUỘN - VỀ SỚM", headers.Length,
                $"{report.StartDate:dd/MM/yyyy} – {report.EndDate:dd/MM/yyyy}", filterLabel, summary, report.Items.Count);
            ReportExcelLayout.ApplyHeaderRow(worksheet, headerRow, headers);

            var row = dataStartRow;
            var stt = 1;
            foreach (var item in report.Items)
            {
                worksheet.Cell(row, 1).Value = stt++;
                worksheet.Cell(row, 2).Value = item.EmployeeCode;
                worksheet.Cell(row, 3).Value = item.EmployeeName;
                worksheet.Cell(row, 4).Value = item.DepartmentName;
                worksheet.Cell(row, 5).Value = item.LateCount;
                worksheet.Cell(row, 6).Value = item.TotalLateMinutes;
                worksheet.Cell(row, 7).Value = item.EarlyLeaveCount;
                worksheet.Cell(row, 8).Value = item.TotalEarlyMinutes;

                // Highlight high violations
                if (item.LateCount >= 5 || item.EarlyLeaveCount >= 5)
                {
                    worksheet.Range(row, 1, row, 8).Style.Fill.SetBackgroundColor(XLColor.LightPink);
                }

                row++;
            }
            if (report.Items.Count > 0)
                WriteTotalRow(worksheet, row, headers.Length, $"TỔNG CỘNG ({report.Items.Count} NV)", new Dictionary<int, double>
                {
                    [5] = report.TotalLateCount,
                    [6] = report.TotalLateMinutes,
                    [7] = report.TotalEarlyLeaveCount,
                    [8] = report.TotalEarlyMinutes,
                });

            // Auto-fit columns
            ReportExcelLayout.FinishSheet(worksheet, headerRow);

            using var stream = new MemoryStream();
            workbook.SaveAs(stream);
            var content = stream.ToArray();

            return File(content, 
                "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet", 
                $"bao_cao_di_muon_{report.StartDate:yyyyMMdd}_{report.EndDate:yyyyMMdd}.xlsx");
        }
        catch (Exception ex)
        {
            logger.LogError(ex, "Error exporting late/early report to Excel");
            return BadRequest(UserErrorText.For(ex, "Máy chủ chưa xuất được Excel. Thử lại sau ít phút."));
        }
    }

    /// <summary>
    /// Export department summary report to Excel
    /// </summary>
    [HttpGet("export/excel/department")]
    [RequireAnyModulePermission(ModulePermissionAction.Export, "AttendanceReport", "AttendanceSummary", "AttendanceByShift", "Attendance")]
    public async Task<IActionResult> ExportDepartmentSummaryExcel(
        [FromQuery] int? year = null,
        [FromQuery] int? month = null,
        [FromQuery] string? department = null,
        [FromQuery] Guid? departmentId = null,
        [FromQuery] Guid? branchId = null,
        [FromQuery] bool includeChildBranches = true)
    {
        try
        {
            var reportResult = await GetDepartmentSummaryReport(
                year, month, department, departmentId, branchId, includeChildBranches);
            if (reportResult.Result is not OkObjectResult okResult 
                || okResult.Value is not AppResponse<DepartmentSummaryReportDto> response 
                || response.Data == null)
            {
                return BadRequest("Failed to generate report");
            }

            var report = response.Data;

            using var workbook = new XLWorkbook();
            var worksheet = workbook.Worksheets.Add("Báo cáo theo phòng ban");

            var headers = new[] { "STT", "Phòng ban", "Số NV", "Tổng chấm công", "Số lần muộn", "Tổng giờ làm", "Tỷ lệ CC (%)" };
            var filterLabel = await BuildAttendanceExportFilterAsync(department, null, branchId, departmentId);
            var (headerRow, dataStartRow) = WriteAttendanceExcelMeta(
                worksheet, "BÁO CÁO TỔNG HỢP THEO PHÒNG BAN", headers.Length,
                $"Tháng {report.Month}/{report.Year}", filterLabel,
                [$"Số ngày làm việc: {report.WorkingDays} | Tổng NV: {report.TotalEmployees}"], report.Items.Count);
            ReportExcelLayout.ApplyHeaderRow(worksheet, headerRow, headers);

            var row = dataStartRow;
            var stt = 1;
            foreach (var item in report.Items)
            {
                worksheet.Cell(row, 1).Value = stt++;
                worksheet.Cell(row, 2).Value = item.DepartmentName;
                worksheet.Cell(row, 3).Value = item.EmployeeCount;
                worksheet.Cell(row, 4).Value = item.TotalAttendance;
                worksheet.Cell(row, 5).Value = item.TotalLateCount;
                worksheet.Cell(row, 6).Value = Math.Round(item.TotalWorkedHours, 1);
                worksheet.Cell(row, 7).Value = Math.Round(item.AttendanceRate, 1);

                row++;
            }
            if (report.Items.Count > 0)
                WriteTotalRow(worksheet, row, headers.Length, "TỔNG CỘNG", new Dictionary<int, double>
                {
                    [3] = report.Items.Sum(i => i.EmployeeCount),
                    [4] = report.Items.Sum(i => i.TotalAttendance),
                    [5] = report.Items.Sum(i => i.TotalLateCount),
                    [6] = Math.Round(report.Items.Sum(i => i.TotalWorkedHours), 2),
                });

            // Auto-fit columns
            ReportExcelLayout.FinishSheet(worksheet, headerRow);

            using var stream = new MemoryStream();
            workbook.SaveAs(stream);
            var content = stream.ToArray();

            return File(content, 
                "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet", 
                $"bao_cao_phong_ban_{report.Year}_{report.Month:D2}.xlsx");
        }
        catch (Exception ex)
        {
            logger.LogError(ex, "Error exporting department summary to Excel");
            return BadRequest(UserErrorText.For(ex, "Máy chủ chưa xuất được Excel. Thử lại sau ít phút."));
        }
    }

    /// <summary>
    /// Export overtime report to Excel
    /// </summary>
    [HttpGet("export/excel/overtime")]
    [RequireAnyModulePermission(ModulePermissionAction.Export, "AttendanceReport", "AttendanceSummary", "AttendanceByShift", "Attendance")]
    public async Task<IActionResult> ExportOvertimeReportExcel(
        [FromQuery] DateTime? startDate = null,
        [FromQuery] DateTime? endDate = null,
        [FromQuery] string? department = null,
        [FromQuery] Guid? departmentId = null,
        [FromQuery] Guid? branchId = null,
        [FromQuery] bool includeChildBranches = true,
        [FromQuery] int? minOvertimeMinutes = 0)
    {
        try
        {
            var reportResult = await GetOvertimeReport(
                startDate, endDate, department, branchId, includeChildBranches, minOvertimeMinutes, departmentId);
            if (reportResult.Result is not OkObjectResult okResult 
                || okResult.Value is not AppResponse<OvertimeReportDto> response 
                || response.Data == null)
            {
                return BadRequest("Failed to generate report");
            }

            var report = response.Data;

            using var workbook = new XLWorkbook();
            var worksheet = workbook.Worksheets.Add("Báo cáo tăng ca");

            var headers = new[] { "STT", "Mã NV", "Họ tên", "Phòng ban", "Số ngày tăng ca", "Tổng phút tăng ca", "Tổng giờ tăng ca" };
            var summary = new[]
            {
                $"Tổng NV: {report.TotalEmployees} | NV tăng ca: {report.EmployeesWithOvertime} | Tổng giờ: {report.TotalOvertimeHours:F1}h"
            };
            var filterLabel = await BuildAttendanceExportFilterAsync(department, null, branchId, departmentId,
                minOvertimeMinutes is > 0 ? $"Tối thiểu: {minOvertimeMinutes} phút" : null);
            var (headerRow, dataStartRow) = WriteAttendanceExcelMeta(
                worksheet, "BÁO CÁO TĂNG CA", headers.Length,
                $"{report.StartDate:dd/MM/yyyy} – {report.EndDate:dd/MM/yyyy}", filterLabel, summary, report.Items.Count);
            ReportExcelLayout.ApplyHeaderRow(worksheet, headerRow, headers);

            var row = dataStartRow;
            var stt = 1;
            foreach (var item in report.Items)
            {
                worksheet.Cell(row, 1).Value = stt++;
                worksheet.Cell(row, 2).Value = item.EmployeeCode;
                worksheet.Cell(row, 3).Value = item.EmployeeName;
                worksheet.Cell(row, 4).Value = item.DepartmentName;
                worksheet.Cell(row, 5).Value = item.OvertimeDays;
                worksheet.Cell(row, 6).Value = item.TotalOvertimeMinutes;
                worksheet.Cell(row, 7).Value = Math.Round(item.TotalOvertimeHours, 1);

                if (item.TotalOvertimeHours >= 20)
                {
                    worksheet.Range(row, 1, row, 7).Style.Fill.SetBackgroundColor(XLColor.LightPink);
                }
                row++;
            }
            if (report.Items.Count > 0)
                WriteTotalRow(worksheet, row, headers.Length, $"TỔNG CỘNG ({report.Items.Count} NV)", new Dictionary<int, double>
                {
                    [5] = report.Items.Sum(i => i.OvertimeDays),
                    [6] = report.TotalOvertimeMinutes,
                    [7] = Math.Round(report.TotalOvertimeMinutes / 60.0, 2),
                });

            ReportExcelLayout.FinishSheet(worksheet, headerRow);

            using var stream = new MemoryStream();
            workbook.SaveAs(stream);
            var content = stream.ToArray();

            return File(content, 
                "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet", 
                $"bao_cao_tang_ca_{report.StartDate:yyyyMMdd}_{report.EndDate:yyyyMMdd}.xlsx");
        }
        catch (Exception ex)
        {
            logger.LogError(ex, "Error exporting overtime report to Excel");
            return BadRequest(UserErrorText.For(ex, "Máy chủ chưa xuất được Excel. Thử lại sau ít phút."));
        }
    }

    /// <summary>
    /// Export leave summary report to Excel
    /// </summary>
    [HttpGet("export/excel/leave-summary")]
    [RequireModulePermission("LeaveReport", ModulePermissionAction.Export)]
    public async Task<IActionResult> ExportLeaveSummaryReportExcel(
        [FromQuery] DateTime? startDate = null,
        [FromQuery] DateTime? endDate = null,
        [FromQuery] string? department = null,
        [FromQuery] Guid? departmentId = null,
        [FromQuery] Guid? branchId = null,
        [FromQuery] bool includeChildBranches = true)
    {
        try
        {
            var reportResult = await GetLeaveSummaryReport(
                startDate, endDate, department, branchId, includeChildBranches, departmentId);
            if (reportResult.Result is not OkObjectResult okResult 
                || okResult.Value is not AppResponse<LeaveSummaryReportDto> response 
                || response.Data == null)
            {
                return BadRequest("Failed to generate report");
            }

            var report = response.Data;

            using var workbook = new XLWorkbook();
            var worksheet = workbook.Worksheets.Add("Báo cáo nghỉ phép");

            var headers = new[] { "STT", "Mã NV", "Họ tên", "Phòng ban", "Loại nghỉ", "Tổng đơn", "Ngày nghỉ", "Đã dùng", "Còn lại" };
            var summary = new[]
            {
                $"Tổng NV: {report.TotalEmployees} | NV nghỉ: {report.EmployeesWithLeave} | Tổng đơn: {report.TotalLeaveRequests} | Đã duyệt: {report.ApprovedCount} | Từ chối: {report.RejectedCount}"
            };
            var filterLabel = await BuildAttendanceExportFilterAsync(department, null, branchId, departmentId);
            var (headerRow, dataStartRow) = WriteAttendanceExcelMeta(
                worksheet, "BÁO CÁO NGHỈ PHÉP", headers.Length,
                $"{report.StartDate:dd/MM/yyyy} – {report.EndDate:dd/MM/yyyy}", filterLabel, summary, report.Items.Count);
            ReportExcelLayout.ApplyHeaderRow(worksheet, headerRow, headers);

            var row = dataStartRow;
            var stt = 1;
            foreach (var item in report.Items)
            {
                worksheet.Cell(row, 1).Value = stt++;
                worksheet.Cell(row, 2).Value = item.EmployeeCode;
                worksheet.Cell(row, 3).Value = item.EmployeeName;
                worksheet.Cell(row, 4).Value = item.DepartmentName;
                worksheet.Cell(row, 5).Value = item.LeaveType;
                worksheet.Cell(row, 6).Value = item.TotalRequests;
                worksheet.Cell(row, 7).Value = item.TotalDays;
                worksheet.Cell(row, 8).Value = item.UsedDays;
                worksheet.Cell(row, 9).Value = item.RemainingDays;

                if (item.RemainingDays <= 0)
                {
                    worksheet.Range(row, 1, row, 9).Style.Fill.SetBackgroundColor(XLColor.LightPink);
                }
                row++;
            }
            if (report.Items.Count > 0)
                WriteTotalRow(worksheet, row, headers.Length, $"TỔNG CỘNG ({report.Items.Count} NV)", new Dictionary<int, double>
                {
                    [6] = report.Items.Sum(i => i.TotalRequests),
                    [7] = report.Items.Sum(i => i.TotalDays),
                    [8] = report.Items.Sum(i => i.UsedDays),
                });

            ReportExcelLayout.FinishSheet(worksheet, headerRow);

            using var stream = new MemoryStream();
            workbook.SaveAs(stream);
            var content = stream.ToArray();

            return File(content, 
                "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet", 
                $"bao_cao_nghi_phep_{report.StartDate:yyyyMMdd}_{report.EndDate:yyyyMMdd}.xlsx");
        }
        catch (Exception ex)
        {
            logger.LogError(ex, "Error exporting leave summary to Excel");
            return BadRequest(UserErrorText.For(ex, "Máy chủ chưa xuất được Excel. Thử lại sau ít phút."));
        }
    }

    #endregion

    #region Helper Methods

    /// <summary>
    /// Nhãn «Bộ lọc» trong file Excel — tên phòng ban / chi nhánh thay cho GUID (app gửi departmentId / branchId).
    /// </summary>
    private async Task<string?> BuildAttendanceExportFilterAsync(
        string? department, string? employeeCodes, Guid? branchId, Guid? departmentId = null, string? extra = null)
    {
        var parts = new List<string>();
        Guid? deptId = departmentId is { } d && d != Guid.Empty ? d
            : Guid.TryParse(department?.Trim(), out var g) && g != Guid.Empty ? g : null;
        if (deptId.HasValue)
        {
            var name = await dbContext.Departments.AsNoTracking()
                .Where(x => x.Id == deptId.Value).Select(x => x.Name).FirstOrDefaultAsync();
            parts.Add($"Phòng ban: {name ?? deptId.ToString()}");
        }
        else if (!string.IsNullOrWhiteSpace(department)) parts.Add($"Phòng ban: {department}");
        if (branchId.HasValue)
        {
            var name = await dbContext.Branches.AsNoTracking()
                .Where(x => x.Id == branchId.Value).Select(x => x.Name).FirstOrDefaultAsync();
            parts.Add($"Chi nhánh: {name ?? branchId.ToString()}");
        }
        if (!string.IsNullOrWhiteSpace(employeeCodes)) parts.Add($"Mã NV: {employeeCodes}");
        if (!string.IsNullOrWhiteSpace(extra)) parts.Add(extra);
        return parts.Count == 0 ? null : string.Join(" | ", parts);
    }

    /// <summary>Dòng TỔNG CỘNG cuối bảng (chữ ở cột <paramref name="labelColumn"/>, số ở các cột cho trước).</summary>
    private static void WriteTotalRow(IXLWorksheet ws, int row, int columnCount, string label,
        IReadOnlyDictionary<int, double> values, int labelColumn = 2)
    {
        ws.Cell(row, labelColumn).Value = label;
        foreach (var (col, v) in values) ws.Cell(row, col).Value = v;
        var range = ws.Range(row, 1, row, columnCount);
        range.Style.Font.Bold = true;
        range.Style.Fill.SetBackgroundColor(XLColor.FromHtml("#EEF2FF"));
    }

    private (int headerRow, int dataStartRow) WriteAttendanceExcelMeta(
        IXLWorksheet ws,
        string title,
        int columnCount,
        string? periodLabel = null,
        string? filterLabel = null,
        IReadOnlyList<string>? summaryLines = null,
        int? dataRowCount = null)
    {
        var meta = ReportExcelMeta.FromUser(User, title, periodLabel, filterLabel, summaryLines, dataRowCount);
        return ReportExcelLayout.ApplyMeta(ws, meta, columnCount);
    }

    private static string GetDayOfWeekVN(DayOfWeek day) => day switch
    {
        DayOfWeek.Monday => "Thứ 2",
        DayOfWeek.Tuesday => "Thứ 3",
        DayOfWeek.Wednesday => "Thứ 4",
        DayOfWeek.Thursday => "Thứ 5",
        DayOfWeek.Friday => "Thứ 6",
        DayOfWeek.Saturday => "Thứ 7",
        DayOfWeek.Sunday => "CN",
        _ => day.ToString()
    };

    #endregion
}

#region DTOs

// Daily Attendance Report DTOs
public class DailyAttendanceReportDto : INoShiftInfo
{
    public DateTime Date { get; set; }
    public int TotalEmployees { get; set; }
    public int Present { get; set; }
    public int OnTime { get; set; }
    public int Late { get; set; }
    public int EarlyLeave { get; set; }
    public int Absent { get; set; }
    public int OnLeave { get; set; }
    /// <summary>Phải đi làm nhưng chưa tới giờ vào ca — không nằm trong <see cref="Absent"/>.</summary>
    public int NotYetDue { get; set; }
    public int NoSalaryProfile { get; set; }
    public double AttendanceRate { get; set; }
    /// <summary>Cửa hàng đã tạo mẫu ca chưa / NV chưa gán ca trong thiết lập lương (không tính trễ / sớm).</summary>
    public bool StoreHasShifts { get; set; } = true;
    public int NoShiftEmployeeCount { get; set; }
    public List<NoShiftEmployeeDto> NoShiftEmployees { get; set; } = new();
    public List<DailyAttendanceItemDto> Items { get; set; } = new();
}

public class DailyAttendanceItemDto
{
    public Guid EmployeeId { get; set; }
    public string EmployeeCode { get; set; } = string.Empty;
    public string EmployeeName { get; set; } = string.Empty;
    public string DepartmentName { get; set; } = string.Empty;
    public DateTime? CheckInTime { get; set; }
    public DateTime? CheckOutTime { get; set; }
    public int LateMinutes { get; set; }
    public int EarlyLeaveMinutes { get; set; }
    public int WorkedMinutes { get; set; }
    public string Status { get; set; } = string.Empty;
    public string? Note { get; set; }
}

// Monthly Attendance Report DTOs
public class MonthlyAttendanceReportDto : INoShiftInfo
{
    public int Year { get; set; }
    public int Month { get; set; }
    public int WorkingDays { get; set; }
    public int TotalEmployees { get; set; }
    public int NoSalaryProfile { get; set; }
    /// <summary>Cửa hàng đã tạo mẫu ca chưa / NV chưa gán ca trong thiết lập lương (không tính trễ / sớm).</summary>
    public bool StoreHasShifts { get; set; } = true;
    public int NoShiftEmployeeCount { get; set; }
    public List<NoShiftEmployeeDto> NoShiftEmployees { get; set; } = new();
    public List<MonthlyAttendanceItemDto> Items { get; set; } = new();
}

public class MonthlyAttendanceItemDto
{
    public Guid EmployeeId { get; set; }
    public string EmployeeCode { get; set; } = string.Empty;
    public string EmployeeName { get; set; } = string.Empty;
    public string DepartmentName { get; set; } = string.Empty;
    public bool HasSalaryProfile { get; set; } = true;
    public string? Note { get; set; }
    public int TotalDaysWorked { get; set; }
    public int TotalLateDays { get; set; }
    public int TotalLeaveDays { get; set; }
    public int TotalAbsentDays { get; set; }
    public double TotalWorkedHours { get; set; }
    public double AttendanceRate { get; set; }
}

// Employee Attendance Report DTOs
public class EmployeeAttendanceReportDto
{
    public Guid EmployeeId { get; set; }
    public string EmployeeCode { get; set; } = string.Empty;
    public string EmployeeName { get; set; } = string.Empty;
    public string DepartmentName { get; set; } = string.Empty;
    public string Position { get; set; } = string.Empty;
    public DateTime StartDate { get; set; }
    public DateTime EndDate { get; set; }
    public int TotalWorkingDays { get; set; }
    public int TotalPresentDays { get; set; }
    public int TotalAbsentDays { get; set; }
    public int TotalLeaveDays { get; set; }
    public int TotalLateDays { get; set; }
    public int TotalEarlyLeaveDays { get; set; }
    public double TotalWorkedHours { get; set; }
    public double AttendanceRate { get; set; }
    public List<EmployeeAttendanceDayDto> DailyRecords { get; set; } = new();
}

public class EmployeeAttendanceDayDto
{
    public DateTime Date { get; set; }
    public string DayOfWeek { get; set; } = string.Empty;
    public DateTime? CheckInTime { get; set; }
    public DateTime? CheckOutTime { get; set; }
    public int WorkedMinutes { get; set; }
    public bool IsLate { get; set; }
    public bool IsEarlyLeave { get; set; }
    public bool IsHoliday { get; set; }
    public bool IsOnLeave { get; set; }
    /// <summary>Ngày nghỉ tuần theo thiết lập lương của NV (chưa có thiết lập lương → Chủ nhật).</summary>
    public bool IsWeeklyOff { get; set; }
    public string Status { get; set; } = string.Empty;
}

// Late/Early Report DTOs
public class LateEarlyReportDto : INoShiftInfo
{
    public DateTime StartDate { get; set; }
    public DateTime EndDate { get; set; }
    public int TotalEmployees { get; set; }
    public int EmployeesWithIssues { get; set; }
    public int TotalLateCount { get; set; }
    public int TotalLateMinutes { get; set; }
    public int TotalEarlyLeaveCount { get; set; }
    public int TotalEarlyMinutes { get; set; }
    /// <summary>Cửa hàng đã tạo mẫu ca chưa / NV chưa gán ca trong thiết lập lương (không tính trễ / sớm).</summary>
    public bool StoreHasShifts { get; set; } = true;
    public int NoShiftEmployeeCount { get; set; }
    public List<NoShiftEmployeeDto> NoShiftEmployees { get; set; } = new();
    public List<LateEarlyItemDto> Items { get; set; } = new();
}

public class LateEarlyItemDto
{
    public Guid EmployeeId { get; set; }
    public string EmployeeCode { get; set; } = string.Empty;
    public string EmployeeName { get; set; } = string.Empty;
    public string DepartmentName { get; set; } = string.Empty;
    public int LateCount { get; set; }
    public int TotalLateMinutes { get; set; }
    public int EarlyLeaveCount { get; set; }
    public int TotalEarlyMinutes { get; set; }
}

public class NoShiftStatusDto : INoShiftInfo
{
    public int TotalEmployees { get; set; }
    public bool StoreHasShifts { get; set; } = true;
    public int NoShiftEmployeeCount { get; set; }
    public List<NoShiftEmployeeDto> NoShiftEmployees { get; set; } = new();
}

// Department Summary Report DTOs
public class DepartmentSummaryReportDto
{
    public int Year { get; set; }
    public int Month { get; set; }
    public int WorkingDays { get; set; }
    public int TotalDepartments { get; set; }
    public int TotalEmployees { get; set; }
    public List<DepartmentSummaryItemDto> Items { get; set; } = new();
}

public class DepartmentSummaryItemDto
{
    public Guid DepartmentId { get; set; }
    public string DepartmentName { get; set; } = string.Empty;
    public int EmployeeCount { get; set; }
    public int TotalAttendance { get; set; }
    public int TotalLateCount { get; set; }
    public double TotalWorkedHours { get; set; }
    public double AverageWorkedHoursPerDay { get; set; }
    public double AttendanceRate { get; set; }
}

// Overtime Report DTOs
public class OvertimeReportDto
{
    public DateTime StartDate { get; set; }
    public DateTime EndDate { get; set; }
    public int TotalEmployees { get; set; }
    public int EmployeesWithOvertime { get; set; }
    public int TotalOvertimeMinutes { get; set; }
    public double TotalOvertimeHours { get; set; }
    public decimal TotalEstimatedOvertimePay { get; set; }
    public List<OvertimeItemDto> Items { get; set; } = new();
}

public class OvertimeItemDto
{
    public Guid EmployeeId { get; set; }
    public string EmployeeCode { get; set; } = string.Empty;
    public string EmployeeName { get; set; } = string.Empty;
    public string DepartmentName { get; set; } = string.Empty;
    public int TotalOvertimeMinutes { get; set; }
    public double TotalOvertimeHours { get; set; }
    public int OvertimeDays { get; set; }
    public double WeekdayOvertimeHours { get; set; }
    public double WeekendOvertimeHours { get; set; }
    public double HolidayOvertimeHours { get; set; }
    public decimal OtRateWeekday { get; set; }
    public decimal OtRateWeekend { get; set; }
    public decimal OtRateHoliday { get; set; }
    public decimal EstimatedOvertimePay { get; set; }
    public List<OvertimeDayDetailDto> Details { get; set; } = new();
}

public class OvertimeDayDetailDto
{
    public DateTime Date { get; set; }
    public DateTime CheckInTime { get; set; }
    public DateTime CheckOutTime { get; set; }
    public int WorkedMinutes { get; set; }
    public int OvertimeMinutes { get; set; }
    public string? Bucket { get; set; }
    public string? Source { get; set; }
}

public class LeaveSummaryReportDto
{
    public DateTime StartDate { get; set; }
    public DateTime EndDate { get; set; }
    public int TotalEmployees { get; set; }
    public int EmployeesWithLeave { get; set; }
    public int TotalLeaveRequests { get; set; }
    public double TotalLeaveDays { get; set; }
    public int ApprovedCount { get; set; }
    public int RejectedCount { get; set; }
    public int PendingCount { get; set; }
    public List<LeaveSummaryItemDto> Items { get; set; } = new();
}

public class LeaveSummaryItemDto
{
    public Guid EmployeeId { get; set; }
    public string EmployeeCode { get; set; } = string.Empty;
    public string EmployeeName { get; set; } = string.Empty;
    public string DepartmentName { get; set; } = string.Empty;
    public string LeaveType { get; set; } = string.Empty;
    public int TotalRequests { get; set; }
    public double TotalDays { get; set; }
    public double UsedDays { get; set; }
    public double RemainingDays { get; set; }
    public int ApprovedCount { get; set; }
    public int RejectedCount { get; set; }
    public int PendingCount { get; set; }
}

#endregion

