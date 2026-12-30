using ZKTecoADMS.Infrastructure.Helpers;
using ClosedXML.Excel;
using Microsoft.AspNetCore.Authorization;
using Microsoft.AspNetCore.Mvc;
using Microsoft.EntityFrameworkCore;
using ZKTecoADMS.Api.Authorization;
using ZKTecoADMS.Application.Constants;
using ZKTecoADMS.Api.Controllers.Base;
using ZKTecoADMS.Application.Models;
using ZKTecoADMS.Domain.Enums;
using ZKTecoADMS.Infrastructure;
using ZKTecoADMS.Application.Helpers;

namespace ZKTecoADMS.Api.Controllers.Reports;

/// <summary>
/// Cluster 1 — Chấm công chuyên sâu: compliance %, vắng không phép, no-show,
/// bất thường, công tác (field check-in) & mobile/WiFi attendance.
/// Tất cả endpoint hỗ trợ filter store/department/date và export Excel qua ?format=excel.
/// </summary>
[ApiController]
[Route("api/reports/attendance-analytics")]
[Authorize]
public class AttendanceAnalyticsController(
    ZKTecoDbContext db,
    ILogger<AttendanceAnalyticsController> logger
) : AuthenticatedControllerBase
{
    // ═════════════════════════════════════════════════════════════════════
    // 1. COMPLIANCE — Tỷ lệ chuyên cần theo nhân viên/tháng
    // GET /api/reports/attendance-analytics/compliance?year=&month=&department=&employeeCode=&format=
    // ═════════════════════════════════════════════════════════════════════
    /// <summary>
    /// PIN máy chấm công → mã nhân viên. Thường PIN = mã NV, nhưng PIN có thể khác (trùng mã, sửa tay, máy có sẵn người dùng)
    /// → trước đây NV đó bị coi là không chấm công trong chuyên cần / vắng / bất thường. Mã NV luôn tự ánh xạ chính nó.
    /// </summary>
    async Task<Dictionary<string, string>> PinToEmployeeCodeAsync(
        IEnumerable<(Guid Id, string Code)> employees, CancellationToken ct)
    {
        var list = employees.Where(e => !string.IsNullOrWhiteSpace(e.Code)).ToList();
        var codeById = list.GroupBy(e => e.Id).ToDictionary(g => g.Key, g => g.First().Code);
        var ids = codeById.Keys.ToList();
        var map = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
        foreach (var e in list) map.TryAdd(e.Code, e.Code);
        var deviceUsers = await db.DeviceUsers.AsNoTracking()
            .Where(du => du.EmployeeId.HasValue && ids.Contains(du.EmployeeId.Value) && du.Deleted == null)
            .Select(du => new { du.Pin, EmployeeId = du.EmployeeId!.Value })
            .ToListAsync(ct);
        foreach (var du in deviceUsers)
            if (!string.IsNullOrWhiteSpace(du.Pin) && codeById.TryGetValue(du.EmployeeId, out var code))
                map.TryAdd(du.Pin.Trim(), code);
        return map;
    }

    /// <summary>Mã NV → Employee.Id (mã trùng nhau thì lấy người đầu).</summary>
    static Dictionary<string, Guid> IdByCode(IEnumerable<(Guid Id, string Code)> employees) =>
        employees.Where(e => !string.IsNullOrEmpty(e.Code))
            .GroupBy(e => e.Code, StringComparer.OrdinalIgnoreCase)
            .ToDictionary(g => g.Key, g => g.First().Id, StringComparer.OrdinalIgnoreCase);

    [HttpGet("compliance")]
    [RequireAnyModulePermission(ModulePermissionAction.View, "AttendanceReport", "AttendanceSummary", "AttendanceByShift", "Attendance")]
    public async Task<IActionResult> GetCompliance(
        [FromQuery] int? year = null,
        [FromQuery] int? month = null,
        [FromQuery] string? department = null,
        [FromQuery] string? employeeCode = null,
        [FromQuery] string? format = null,
        CancellationToken ct = default)
    {
        try
        {
            var now = ReportHelpers.NowVn();
            var y = year ?? now.Year;
            var m = month ?? now.Month;
            var (startLocal, endLocal, utcStart, utcEnd) = ReportHelpers.AttendanceMonthRange(y, m);
            var storeId = RequiredStoreId;
            var empQ = db.Employees.Where(e => e.StoreId == storeId && e.Deleted == null);
            // Nhân viên thường chỉ xem chuyên cần của chính mình (giống /api/Reports/attendance/*).
            if (!IsManager && !IsAccountant) empQ = empQ.Where(e => e.ApplicationUserId == CurrentUserId);
            if (await ScopedEmployeeIdsAsync() is { } dept) empQ = empQ.Where(e => dept.Contains(e.Id));
            if (!string.IsNullOrWhiteSpace(department))
                empQ = empQ.Where(e => e.Department != null && e.Department.Contains(department));
            if (!string.IsNullOrWhiteSpace(employeeCode))
                empQ = empQ.Where(e => e.EmployeeCode.Contains(employeeCode));

            var employees = await empQ
                .Select(e => new { e.Id, e.EmployeeCode, e.FirstName, e.LastName, e.Department, e.ApplicationUserId, e.JoinDate, e.ResignationDate, e.WorkStatus })
                .ToListAsync(ct);

            var pinToCode = await PinToEmployeeCodeAsync(employees.Select(e => (e.Id, e.EmployeeCode)), ct);
            var pins = pinToCode.Keys.ToList();
            var employeeIds = employees.Select(e => e.Id).ToList();

            // Ngày công theo mốc cắt ngày của từng NV: ca qua đêm ra 06:05 sáng sau vẫn thuộc ngày vào ca.
            var shiftResolver = await ShiftAssignmentResolver.LoadAsync(db, storeId, employeeIds, ct);
            var cut = await WorkDayCut.LoadAsync(db, storeId, shiftResolver, employeeIds, ct);
            var idByCode = IdByCode(employees.Select(e => (e.Id, e.EmployeeCode)));
            DateTime WorkDay(string code, DateTime punch) => cut.WorkDate(idByCode.GetValueOrDefault(code), punch);
            bool InPeriod(DateTime d) => d >= startLocal && d <= endLocal;

            var rawAtt = (await db.AttendanceLogs
                .Where(a => a.Device != null && a.Device.StoreId == storeId
                    && a.AttendanceTime >= utcStart && a.AttendanceTime < utcEnd + cut.Max
                    && pins.Contains(a.PIN))
                .Select(a => new { a.PIN, a.AttendanceTime, a.AttendanceState })
                .ToListAsync(ct))
                .Select(a => new { PIN = pinToCode.GetValueOrDefault(a.PIN, a.PIN), a.AttendanceTime, a.AttendanceState })
                .Where(a => InPeriod(WorkDay(a.PIN, a.AttendanceTime)))
                .ToList();

            var attByPin = rawAtt
                .Select(a => new { a.PIN, VnDate = WorkDay(a.PIN, a.AttendanceTime), a.AttendanceState })
                .ToLookup(a => a.PIN);

            // Mobile punches as fallback (face/GPS check-ins)
            var empCodeSet = pins.ToHashSet();
            var mobileAtt = await db.MobileAttendanceRecords
                .Where(m => m.StoreId == storeId && m.PunchTime >= utcStart && m.PunchTime < utcEnd + cut.Max)
                .Select(m => new { m.OdooEmployeeId, m.PunchTime })
                .ToListAsync(ct);
            var mobileByCode = mobileAtt
                .Where(m => empCodeSet.Contains(m.OdooEmployeeId))
                .Select(m => new { m.OdooEmployeeId, VnDate = WorkDay(m.OdooEmployeeId, m.PunchTime) })
                .ToLookup(m => m.OdooEmployeeId);

            // Ngày lễ, lịch xếp ca, ngày nghỉ tuần, nghỉ phép của từng NV — cùng quy tắc với báo cáo ngày / tháng.
            // «Ngày công chuẩn» cấp cửa hàng theo kiểu nghỉ tuần phổ biến nhất của các NV trong báo cáo.
            var workDays = await WorkDayCalendar.LoadAsync(db, storeId,
                employees.Select(e => new WorkDayCalendar.Person(e.Id, e.EmployeeCode, e.ApplicationUserId)), startLocal, endLocal, ct,
                shiftResolver);
            var standardDays = ReportHelpers.CountWorkingDays(startLocal, endLocal,
                workDays.Holidays.DatesIn(startLocal, endLocal), workDays.WeeklyOff.MostCommon(employeeIds));

            // Lượt chấm theo (mã NV, ngày công) — tính ngày đi muộn theo ca gán (giống /api/Reports/late-early).
            // Trước đây duyệt cả từ điển cho từng NV (chậm với cửa hàng đông NV) và chỉ xét giờ vào đầu tiên.
            var punchesByCodeDay = rawAtt
                .GroupBy(a => (a.PIN, Date: WorkDay(a.PIN, a.AttendanceTime)))
                .ToLookup(g => g.Key.PIN);

            var items = new List<ComplianceItemDto>();
            foreach (var e in employees)
            {
                var presentDates = attByPin[e.EmployeeCode].Select(a => a.VnDate)
                    .Concat(mobileByCode[e.EmployeeCode].Select(m => m.VnDate))
                    .Distinct().ToHashSet();

                // Personal standard days adjusted for joinDate/resignationDate (pro-rated)
                var personalStart = e.JoinDate.HasValue && e.JoinDate.Value.Date > startLocal ? e.JoinDate.Value.Date : startLocal;
                var personalEnd = e.ResignationDate.HasValue && e.ResignationDate.Value.Date < endLocal ? e.ResignationDate.Value.Date : endLocal;
                // «Nghỉ việc» mà chưa nhập ngày nghỉ: không còn ngày công chuẩn.
                if (e.WorkStatus == EmployeeWorkStatus.Resigned && !e.ResignationDate.HasValue) personalEnd = personalStart.AddDays(-1);
                bool IsStdDay(DateTime d) => d >= personalStart && d <= personalEnd && workDays.IsWorkingDay(e.Id, d);
                // Tháng đang chạy: vắng và tỷ lệ chỉ xét tới hôm nay (ngày chưa tới, ca chưa tới giờ không phải là vắng).
                int personalStd = 0, stdSoFar = 0;
                for (var d = personalStart; d <= personalEnd; d = d.AddDays(1))
                {
                    if (!IsStdDay(d)) continue;
                    personalStd++;
                    if (!workDays.CountsSoFar(e.Id, d, presentDates.Contains(d))) continue;
                    stdSoFar++;
                    // Đơn duyệt «vẫn tính công»: không chấm công vẫn là một ngày công (giống báo cáo tháng).
                    if (workDays.OnLeaveCountedAsWork(e.Id, d)) presentDates.Add(d);
                }

                // Đi muộn theo ca gán trong thiết lập lương (cùng cách tính với /api/Reports/late-early).
                var lateDays = punchesByCodeDay[e.EmployeeCode]
                    .Where(g => g.Key.Date >= personalStart && g.Key.Date <= personalEnd)
                    .Count(g => shiftResolver.DayLateEarly(e.Id, g.Select(a => (a.AttendanceTime, a.AttendanceState))).IsLate);

                // Nghỉ phép: chỉ ngày công chuẩn của NV; nghỉ nửa ca = 0,5 ngày; ngày phép mà vẫn chấm công không trừ 2 lần.
                var leaveDaysExact = workDays.LeavesOf(e.Id).Where(l => !l.CountAsWork).Sum(l =>
                    AttendanceReportRules.LeaveDaysInRange(l.Start, l.End, l.IsHalfShift, startLocal, endLocal, IsStdDay));
                var leaveDays = (int)Math.Round(leaveDaysExact, MidpointRounding.AwayFromZero);

                // Có mặt chỉ tính ngày công chuẩn → tỷ lệ không vượt 100% (đi làm thứ 7 / CN / ngày lễ không cộng).
                var presentCount = presentDates.Count(IsStdDay);
                var absentDays = 0;
                for (var d = personalStart; d <= personalEnd && d <= workDays.Today; d = d.AddDays(1))
                    if (IsStdDay(d) && workDays.IsDue(e.Id, d) && !presentDates.Contains(d) && !workDays.OnFullLeave(e.Id, d)) absentDays++;
                var rate = stdSoFar > 0 ? Math.Round(Math.Min(100.0, (double)presentCount / stdSoFar * 100), 2) : 0;

                items.Add(new ComplianceItemDto
                {
                    EmployeeId = e.Id,
                    EmployeeCode = e.EmployeeCode,
                    EmployeeName = ReportHelpers.FullName(e.LastName, e.FirstName),
                    Department = e.Department ?? "Chưa có phòng ban",
                    StandardDays = personalStd,
                    PresentDays = presentCount,
                    LateDays = lateDays,
                    LeaveDays = leaveDays,
                    AbsentDays = absentDays,
                    ComplianceRate = rate
                });
            }

            var report = new ComplianceReportDto
            {
                Year = y,
                Month = m,
                StandardDays = standardDays,
                TotalEmployees = items.Count,
                AvgComplianceRate = items.Count > 0 ? Math.Round(items.Average(i => i.ComplianceRate), 2) : 0,
                Items = items.OrderBy(i => i.Department).ThenBy(i => i.EmployeeCode).ToList()
            };

            if (string.Equals(format, "excel", StringComparison.OrdinalIgnoreCase))
                return ExportComplianceExcel(report);

            return Ok(AppResponse<ComplianceReportDto>.Success(report));
        }
        catch (Exception ex)
        {
            logger.LogError(ex, "Compliance report failed");
            return StatusCode(500, AppResponse<ComplianceReportDto>.Fail(UserErrorText.For(ex, "Máy chủ chưa lập được báo cáo này. Thử lại sau ít phút, hoặc chọn khoảng ngày ngắn hơn.")));
        }
    }

    private IActionResult ExportComplianceExcel(ComplianceReportDto r)
    {
        var headers = new[] { "STT", "Mã NV", "Họ tên", "Phòng ban", "Ngày công chuẩn", "Ngày làm", "Đi muộn", "Nghỉ phép", "Vắng", "Tỷ lệ %" };
        return ReportHelpers.ExcelFile(
            $"Compliance {r.Month:D2}-{r.Year}",
            headers,
            (ws, dataStartRow) => { int row = dataStartRow;
                int idx = 1;
                foreach (var i in r.Items)
                {
                    ws.Cell(row, 1).Value = idx++;
                    ws.Cell(row, 2).Value = i.EmployeeCode;
                    ws.Cell(row, 3).Value = i.EmployeeName;
                    ws.Cell(row, 4).Value = i.Department;
                    ws.Cell(row, 5).Value = i.StandardDays;
                    ws.Cell(row, 6).Value = i.PresentDays;
                    ws.Cell(row, 7).Value = i.LateDays;
                    ws.Cell(row, 8).Value = i.LeaveDays;
                    ws.Cell(row, 9).Value = i.AbsentDays;
                    ReportHelpers.PercentCell(ws.Cell(row, 10), i.ComplianceRate);
                    row++;
                }
            },
            $"attendance-compliance-{r.Year}-{r.Month:D2}.xlsx", user: User);
    }

    // ═════════════════════════════════════════════════════════════════════
    // 2. ABSENCE — Danh sách vắng không phép (ngày-theo-ngày)
    // GET /api/reports/attendance-analytics/absence?from=&to=&department=
    // ═════════════════════════════════════════════════════════════════════
    [HttpGet("absence")]
    [RequireAnyModulePermission(ModulePermissionAction.View, "AttendanceReport", "AttendanceSummary", "AttendanceByShift", "Attendance")]
    public async Task<IActionResult> GetAbsence(
        [FromQuery] DateTime? from = null,
        [FromQuery] DateTime? to = null,
        [FromQuery] string? department = null,
        [FromQuery] string? format = null,
        CancellationToken ct = default)
    {
        try
        {
            var (fromLocal, toLocal, utcStart, utcEnd) = ReportHelpers.AttendanceVnRange(from, to);
            var storeId = RequiredStoreId;
            var empQ = db.Employees.Where(e => e.StoreId == storeId && e.Deleted == null
                && e.WorkStatus == EmployeeWorkStatus.Active);
            // Nhân viên thường chỉ xem chuyên cần của chính mình (giống /api/Reports/attendance/*).
            if (!IsManager && !IsAccountant) empQ = empQ.Where(e => e.ApplicationUserId == CurrentUserId);
            if (await ScopedEmployeeIdsAsync() is { } dept) empQ = empQ.Where(e => dept.Contains(e.Id));
            if (!string.IsNullOrWhiteSpace(department))
                empQ = empQ.Where(e => e.Department != null && e.Department.Contains(department));

            var employees = await empQ
                .Select(e => new { e.Id, e.EmployeeCode, e.FirstName, e.LastName, e.Department, e.ApplicationUserId, e.JoinDate, e.ResignationDate })
                .ToListAsync(ct);

            var pinToCode = await PinToEmployeeCodeAsync(employees.Select(e => (e.Id, e.EmployeeCode)), ct);
            var pins = pinToCode.Keys.ToList();
            var employeeIds = employees.Select(e => e.Id).ToList();

            // Ngày công theo mốc cắt ngày của từng NV: ca qua đêm ra 06:05 sáng sau vẫn thuộc ngày vào ca.
            var shiftResolver = await ShiftAssignmentResolver.LoadAsync(db, storeId, employeeIds, ct);
            var cut = await WorkDayCut.LoadAsync(db, storeId, shiftResolver, employeeIds, ct);
            var idByCode = IdByCode(employees.Select(e => (e.Id, e.EmployeeCode)));
            DateTime WorkDay(string code, DateTime punch) => cut.WorkDate(idByCode.GetValueOrDefault(code), punch);

            var attDates = (await db.AttendanceLogs
                .Where(a => a.Device != null && a.Device.StoreId == storeId
                    && a.AttendanceTime >= utcStart && a.AttendanceTime < utcEnd + cut.Max
                    && pins.Contains(a.PIN))
                .Select(a => new { a.PIN, a.AttendanceTime })
                .ToListAsync(ct))
                .Select(a => new { PIN = pinToCode.GetValueOrDefault(a.PIN, a.PIN), a.AttendanceTime })
                .ToList();
            var attByPinDate = attDates.Select(a => new { a.PIN, Dt = WorkDay(a.PIN, a.AttendanceTime) })
                .Distinct().ToHashSet();

            var mobileDates = await db.MobileAttendanceRecords
                .Where(m => m.StoreId == storeId
                    && m.PunchTime >= utcStart && m.PunchTime < utcEnd + cut.Max
                    && pins.Contains(m.OdooEmployeeId))
                .Select(m => new { m.OdooEmployeeId, m.PunchTime })
                .ToListAsync(ct);
            var mobileByPinDate = mobileDates.Select(m => new { PIN = m.OdooEmployeeId, Dt = WorkDay(m.OdooEmployeeId, m.PunchTime) })
                .Distinct().ToHashSet();

            // Ngày lễ, lịch xếp ca, ngày nghỉ tuần, nghỉ phép của từng NV — cùng quy tắc với báo cáo ngày / tháng.
            var workDays = await WorkDayCalendar.LoadAsync(db, storeId,
                employees.Select(e => new WorkDayCalendar.Person(e.Id, e.EmployeeCode, e.ApplicationUserId)), fromLocal, toLocal, ct,
                shiftResolver);

            var items = new List<AbsenceItemDto>();
            foreach (var e in employees)
            {
                var personalStart = e.JoinDate.HasValue && e.JoinDate.Value.Date > fromLocal ? e.JoinDate.Value.Date : fromLocal;
                // NV có ngày nghỉ việc (vẫn ở trạng thái đang làm) — không liệt kê vắng sau ngày nghỉ.
                var personalEnd = e.ResignationDate.HasValue && e.ResignationDate.Value.Date < toLocal ? e.ResignationDate.Value.Date : toLocal;
                // Ngày chưa tới không phải là vắng.
                if (personalEnd > workDays.Today) personalEnd = workDays.Today;

                for (var d = personalStart; d <= personalEnd; d = d.AddDays(1))
                {
                    if (!workDays.IsWorkingDay(e.Id, d) || workDays.OnFullLeave(e.Id, d)) continue;
                    if (!workDays.IsDue(e.Id, d)) continue; // hôm nay, ca chưa tới giờ vào
                    if (attByPinDate.Contains(new { PIN = e.EmployeeCode, Dt = d })) continue;
                    if (mobileByPinDate.Contains(new { PIN = e.EmployeeCode, Dt = d })) continue;

                    items.Add(new AbsenceItemDto
                    {
                        EmployeeId = e.Id,
                        EmployeeCode = e.EmployeeCode,
                        EmployeeName = ReportHelpers.FullName(e.LastName, e.FirstName),
                        Department = e.Department ?? "Chưa có phòng ban",
                        AbsenceDate = d,
                        DayOfWeek = GetDowVn(d.DayOfWeek)
                    });
                }
            }

            var report = new AbsenceReportDto
            {
                From = fromLocal,
                To = toLocal,
                TotalAbsenceRecords = items.Count,
                AffectedEmployees = items.Select(i => i.EmployeeId).Distinct().Count(),
                Items = items.OrderBy(i => i.AbsenceDate).ThenBy(i => i.EmployeeCode).ToList()
            };

            if (string.Equals(format, "excel", StringComparison.OrdinalIgnoreCase))
            {
                return ReportHelpers.ExcelFile(
                    "Vắng không phép",
                    new[] { "STT", "Ngày", "Thứ", "Mã NV", "Họ tên", "Phòng ban" },
                    (ws, dataStartRow) => { int row = dataStartRow; int idx = 1;
                        foreach (var i in report.Items)
                        {
                            ws.Cell(row, 1).Value = idx++;
                            ReportHelpers.DateCell(ws.Cell(row, 2), i.AbsenceDate);
                            ws.Cell(row, 3).Value = i.DayOfWeek;
                            ws.Cell(row, 4).Value = i.EmployeeCode;
                            ws.Cell(row, 5).Value = i.EmployeeName;
                            ws.Cell(row, 6).Value = i.Department;
                            row++;
                        }
                    },
                    $"attendance-absence-{fromLocal:yyyyMMdd}-{toLocal:yyyyMMdd}.xlsx", user: User);
            }

            return Ok(AppResponse<AbsenceReportDto>.Success(report));
        }
        catch (Exception ex)
        {
            logger.LogError(ex, "Absence report failed");
            return StatusCode(500, AppResponse<AbsenceReportDto>.Fail(UserErrorText.For(ex, "Máy chủ chưa lập được báo cáo này. Thử lại sau ít phút, hoặc chọn khoảng ngày ngắn hơn.")));
        }
    }

    // ═════════════════════════════════════════════════════════════════════
    // 3. NO-SHOW — Có WorkSchedule nhưng không có log chấm công
    // GET /api/reports/attendance-analytics/no-show?from=&to=&department=
    // ═════════════════════════════════════════════════════════════════════
    [HttpGet("no-show")]
    [RequireAnyModulePermission(ModulePermissionAction.View, "AttendanceReport", "AttendanceSummary", "AttendanceByShift", "Attendance")]
    public async Task<IActionResult> GetNoShow(
        [FromQuery] DateTime? from = null,
        [FromQuery] DateTime? to = null,
        [FromQuery] string? department = null,
        [FromQuery] string? format = null,
        CancellationToken ct = default)
    {
        try
        {
            var (fromLocal, toLocal, utcStart, utcEnd) = ReportHelpers.AttendanceVnRange(from, to);
            var storeId = RequiredStoreId;
            var empQ = db.Employees.Where(e => e.StoreId == storeId && e.Deleted == null);
            // Nhân viên thường chỉ xem chuyên cần của chính mình (giống /api/Reports/attendance/*).
            if (!IsManager && !IsAccountant) empQ = empQ.Where(e => e.ApplicationUserId == CurrentUserId);
            if (await ScopedEmployeeIdsAsync() is { } dept) empQ = empQ.Where(e => dept.Contains(e.Id));
            if (!string.IsNullOrWhiteSpace(department))
                empQ = empQ.Where(e => e.Department != null && e.Department.Contains(department));

            var employees = await empQ
                .Select(e => new { e.Id, e.EmployeeCode, e.FirstName, e.LastName, e.Department, e.ApplicationUserId, e.JoinDate, e.ResignationDate, e.WorkStatus })
                .ToListAsync(ct);
            var empIds = employees.Select(e => e.Id).ToList();
            var empCodeByEmpId = employees.ToDictionary(e => e.Id, e => e.EmployeeCode);

            // Ngày công theo mốc cắt ngày của từng NV: ca qua đêm ra 06:05 sáng sau vẫn thuộc ngày vào ca.
            var shiftResolver = await ShiftAssignmentResolver.LoadAsync(db, storeId, empIds, ct);
            var cut = await WorkDayCut.LoadAsync(db, storeId, shiftResolver, empIds, ct);

            var schedules = await db.WorkSchedules
                .Where(ws => ws.StoreId == storeId && ws.Deleted == null
                    && ws.Date >= fromLocal && ws.Date <= toLocal && !ws.IsDayOff
                    && empIds.Contains(ws.EmployeeUserId))
                .Select(ws => new
                {
                    ws.EmployeeUserId, ws.Date,
                    Start = ws.StartTime ?? (ws.Shift != null ? ws.Shift.StartTime : (TimeSpan?)null),
                })
                .ToListAsync(ct);

            var pins = employees.Select(e => e.EmployeeCode).ToList();

            // Mã chấm công trên máy (DeviceUser.Pin) có thể khác mã NV → quy về Employee.Id qua người dùng máy.
            var pinToEmp = (await db.DeviceUsers
                .Where(du => du.Device.StoreId == storeId && du.EmployeeId != null && empIds.Contains(du.EmployeeId!.Value))
                .Select(du => new { du.Pin, EmployeeId = du.EmployeeId!.Value })
                .ToListAsync(ct))
                .GroupBy(x => x.Pin)
                .ToDictionary(g => g.Key, g => g.First().EmployeeId);
            foreach (var e in employees)
                pinToEmp.TryAdd(e.EmployeeCode, e.Id);
            var devicePins = pinToEmp.Keys.ToList();

            var attDates = (await db.AttendanceLogs
                .Where(a => a.Device != null && a.Device.StoreId == storeId
                    && a.AttendanceTime >= utcStart && a.AttendanceTime < utcEnd + cut.Max
                    && (devicePins.Contains(a.PIN)
                        || (a.Employee != null && a.Employee.EmployeeId != null && empIds.Contains(a.Employee.EmployeeId!.Value))))
                .Select(a => new { a.PIN, DeviceEmpId = a.Employee != null ? a.Employee.EmployeeId : null, a.AttendanceTime })
                .ToListAsync(ct))
                .Select(a => (EmpId: a.DeviceEmpId ?? pinToEmp.GetValueOrDefault(a.PIN), a.AttendanceTime))
                .Where(a => a.EmpId != Guid.Empty)
                .Select(a => (a.EmpId, Date: cut.WorkDate(a.EmpId, a.AttendanceTime)))
                .Distinct().ToHashSet();

            var mobileDates = (await db.MobileAttendanceRecords
                .Where(m => m.StoreId == storeId && m.PunchTime >= utcStart && m.PunchTime < utcEnd + cut.Max
                    && pins.Contains(m.OdooEmployeeId))
                .Select(m => new { m.OdooEmployeeId, m.PunchTime }).ToListAsync(ct))
                .Select(m => (Pin: m.OdooEmployeeId,
                    Date: cut.WorkDate(pinToEmp.GetValueOrDefault(m.OdooEmployeeId), m.PunchTime)))
                .Distinct().ToHashSet();

            var leaves = await WorkDayCalendar.LoadLeavesAsync(db, storeId,
                employees.Select(e => new WorkDayCalendar.Person(e.Id, e.EmployeeCode, e.ApplicationUserId)).ToList(),
                fromLocal, toLocal, ct);
            var nowVn = ReportHelpers.NowVn();

            var items = new List<NoShowItemDto>();
            var empById = employees.ToDictionary(e => e.Id);
            // Ngày 2 ca → 1 dòng (báo cáo theo ngày).
            foreach (var s in schedules.OrderBy(s => s.Start ?? TimeSpan.Zero).DistinctBy(s => (s.EmployeeUserId, s.Date.Date)))
            {
                if (!empCodeByEmpId.TryGetValue(s.EmployeeUserId, out var code)) continue;
                var emp = empById[s.EmployeeUserId];
                // Lịch còn sót sau ngày nghỉ việc / trước ngày vào làm không tính «không đến».
                if (!AttendanceReportRules.IsEmployedOn(emp.JoinDate, emp.ResignationDate, emp.WorkStatus, s.Date)) continue;
                var date = s.Date.Date;
                // Ca chưa tới giờ vào thì chưa thể nói «có lịch mà không đến».
                if (date.Add(s.Start ?? TimeSpan.Zero) > nowVn) continue;

                if (attDates.Contains((emp.Id, date))) continue;
                if (mobileDates.Contains((code, date))) continue;
                if (leaves[emp.Id].Any(l => l.Covers(date))) continue;

                items.Add(new NoShowItemDto
                {
                    EmployeeId = emp.Id,
                    EmployeeCode = code,
                    EmployeeName = ReportHelpers.FullName(emp.LastName, emp.FirstName),
                    Department = emp.Department ?? "Chưa có phòng ban",
                    ScheduledDate = date,
                    DayOfWeek = GetDowVn(date.DayOfWeek)
                });
            }

            var report = new NoShowReportDto
            {
                From = fromLocal,
                To = toLocal,
                TotalNoShows = items.Count,
                Items = items.OrderBy(i => i.ScheduledDate).ThenBy(i => i.EmployeeCode).ToList()
            };

            if (string.Equals(format, "excel", StringComparison.OrdinalIgnoreCase))
            {
                return ReportHelpers.ExcelFile("No-show",
                    new[] { "STT", "Ngày xếp lịch", "Thứ", "Mã NV", "Họ tên", "Phòng ban" },
                    (ws, dataStartRow) => { int row = dataStartRow; int idx = 1;
                        foreach (var i in report.Items)
                        {
                            ws.Cell(row, 1).Value = idx++;
                            ReportHelpers.DateCell(ws.Cell(row, 2), i.ScheduledDate);
                            ws.Cell(row, 3).Value = i.DayOfWeek;
                            ws.Cell(row, 4).Value = i.EmployeeCode;
                            ws.Cell(row, 5).Value = i.EmployeeName;
                            ws.Cell(row, 6).Value = i.Department;
                            row++;
                        }
                    },
                    $"attendance-noshow-{fromLocal:yyyyMMdd}-{toLocal:yyyyMMdd}.xlsx", user: User);
            }

            return Ok(AppResponse<NoShowReportDto>.Success(report));
        }
        catch (Exception ex)
        {
            logger.LogError(ex, "No-show report failed");
            return StatusCode(500, AppResponse<NoShowReportDto>.Fail(UserErrorText.For(ex, "Máy chủ chưa lập được báo cáo này. Thử lại sau ít phút, hoặc chọn khoảng ngày ngắn hơn.")));
        }
    }

    // ═════════════════════════════════════════════════════════════════════
    // 4. ANOMALIES — Ra vào bất thường (quá sớm/quá muộn/nhiều lần)
    // GET /api/reports/attendance-analytics/anomalies?from=&to=&department=&minPunchesPerDay=&earlyMinutes=&lateMinutes=
    // ═════════════════════════════════════════════════════════════════════
    [HttpGet("anomalies")]
    [RequireAnyModulePermission(ModulePermissionAction.View, "AttendanceReport", "AttendanceSummary", "AttendanceByShift", "Attendance")]
    public async Task<IActionResult> GetAnomalies(
        [FromQuery] DateTime? from = null,
        [FromQuery] DateTime? to = null,
        [FromQuery] string? department = null,
        [FromQuery] int maxPunchesPerDay = 4,
        [FromQuery] int earlyArrivalMinutes = 60,
        [FromQuery] int lateDepartureMinutes = 60,
        [FromQuery] string? format = null,
        CancellationToken ct = default)
    {
        try
        {
            var (fromLocal, toLocal, utcStart, utcEnd) = ReportHelpers.AttendanceVnRange(from, to);
            var storeId = RequiredStoreId;
            var empQ = db.Employees.Where(e => e.StoreId == storeId && e.Deleted == null);
            // Nhân viên thường chỉ xem chuyên cần của chính mình (giống /api/Reports/attendance/*).
            if (!IsManager && !IsAccountant) empQ = empQ.Where(e => e.ApplicationUserId == CurrentUserId);
            if (await ScopedEmployeeIdsAsync() is { } dept) empQ = empQ.Where(e => dept.Contains(e.Id));
            if (!string.IsNullOrWhiteSpace(department))
                empQ = empQ.Where(e => e.Department != null && e.Department.Contains(department));

            var employees = await empQ
                .Select(e => new { e.Id, e.EmployeeCode, e.FirstName, e.LastName, e.Department })
                .ToListAsync(ct);
            var pinToCode = await PinToEmployeeCodeAsync(employees.Select(e => (e.Id, e.EmployeeCode)), ct);
            var pins = pinToCode.Keys.ToList();
            var employeeIds = employees.Select(e => e.Id).ToList();

            // Ngày công theo mốc cắt ngày của từng NV: ca qua đêm ra 06:05 sáng sau vẫn thuộc ngày vào ca.
            var shiftResolver = await ShiftAssignmentResolver.LoadAsync(db, storeId, employeeIds, ct);
            var cut = await WorkDayCut.LoadAsync(db, storeId, shiftResolver, employeeIds, ct);
            var idByCode = IdByCode(employees.Select(e => (e.Id, e.EmployeeCode)));

            var raw = (await db.AttendanceLogs
                .Where(a => a.Device != null && a.Device.StoreId == storeId
                    && a.AttendanceTime >= utcStart && a.AttendanceTime < utcEnd + cut.Max
                    && pins.Contains(a.PIN))
                .Select(a => new { a.PIN, a.AttendanceTime, a.AttendanceState })
                .ToListAsync(ct))
                .Select(a => new { PIN = pinToCode.GetValueOrDefault(a.PIN, a.PIN), a.AttendanceTime, a.AttendanceState })
                .ToList();

            var vnPunches = raw.Select(a => new { a.PIN, Vn = ReportHelpers.AttendanceToVn(a.AttendanceTime), a.AttendanceState }).ToList();
            var byEmpDay = vnPunches
                .GroupBy(p => new { p.PIN, Date = cut.WorkDate(idByCode.GetValueOrDefault(p.PIN), p.Vn) })
                .Where(g => g.Key.Date >= fromLocal && g.Key.Date <= toLocal);

            var items = new List<AnomalyItemDto>();
            // Giờ chuẩn = giờ của ca khớp nhất (ca chiều / ca đêm không bị coi là «đến sớm / về muộn bất thường»).
            // Cửa hàng chưa tạo ca → 08:30–18:00 như trước.
            var standardStart = new TimeSpan(8, 30, 0);
            var standardEnd = new TimeSpan(18, 0, 0);

            var empByCode = employees
                .Where(e => !string.IsNullOrEmpty(e.EmployeeCode))
                .GroupBy(e => e.EmployeeCode, StringComparer.OrdinalIgnoreCase)
                .ToDictionary(g => g.Key, g => g.First(), StringComparer.OrdinalIgnoreCase);
            foreach (var g in byEmpDay)
            {
                if (!empByCode.TryGetValue(g.Key.PIN, out var emp)) continue;
                var list = g.OrderBy(p => p.Vn).ToList();
                var first = list.First().Vn;
                var last = list.Last().Vn;
                var issues = new List<string>();

                if (list.Count > maxPunchesPerDay)
                    issues.Add($"Chấm công {list.Count} lần (quá {maxPunchesPerDay})");

                var shift = shiftResolver.BestShift(emp.Id, first.TimeOfDay, list.Count > 1 ? last.TimeOfDay : null);
                if (shiftResolver.HasShifts && shift == null)
                    issues.Add("Giờ chấm không khớp ca nào được gán");
                else
                {
                    var sStart = shift?.StartTime ?? standardStart;
                    var sEnd = shift?.EndTime ?? standardEnd;
                    var startDt = g.Key.Date + sStart;
                    var endDt = g.Key.Date + sEnd;
                    if (sEnd <= sStart) endDt = endDt.AddDays(1); // ca qua đêm
                    var earlyMin = (int)(startDt - first).TotalMinutes;
                    if (earlyMin >= earlyArrivalMinutes)
                        issues.Add($"Đến sớm bất thường {earlyMin} phút{(shift != null ? $" (ca {shift.Name})" : "")}");
                    var lateOutMin = (int)(last - endDt).TotalMinutes;
                    if (list.Count > 1 && lateOutMin >= lateDepartureMinutes)
                        issues.Add($"Ra về muộn bất thường {lateOutMin} phút{(shift != null ? $" (ca {shift.Name})" : "")}");
                }

                if (issues.Count == 0) continue;

                items.Add(new AnomalyItemDto
                {
                    EmployeeId = emp.Id,
                    EmployeeCode = emp.EmployeeCode,
                    EmployeeName = ReportHelpers.FullName(emp.LastName, emp.FirstName),
                    Department = emp.Department ?? "Chưa có phòng ban",
                    Date = g.Key.Date,
                    FirstPunch = first,
                    LastPunch = last,
                    PunchCount = list.Count,
                    Issues = string.Join("; ", issues)
                });
            }

            var report = new AnomalyReportDto
            {
                From = fromLocal,
                To = toLocal,
                Total = items.Count,
                Items = items.OrderBy(i => i.Date).ThenBy(i => i.EmployeeCode).ToList()
            };

            if (string.Equals(format, "excel", StringComparison.OrdinalIgnoreCase))
            {
                return ReportHelpers.ExcelFile("Anomalies",
                    new[] { "STT", "Ngày", "Mã NV", "Họ tên", "Phòng ban", "Vào đầu", "Ra cuối", "Số lần", "Bất thường" },
                    (ws, dataStartRow) => { int row = dataStartRow; int idx = 1;
                        foreach (var i in report.Items)
                        {
                            ws.Cell(row, 1).Value = idx++;
                            ReportHelpers.DateCell(ws.Cell(row, 2), i.Date);
                            ws.Cell(row, 3).Value = i.EmployeeCode;
                            ws.Cell(row, 4).Value = i.EmployeeName;
                            ws.Cell(row, 5).Value = i.Department;
                            ws.Cell(row, 6).Value = i.FirstPunch.ToString("HH:mm");
                            ws.Cell(row, 7).Value = i.LastPunch.ToString("HH:mm");
                            ws.Cell(row, 8).Value = i.PunchCount;
                            ws.Cell(row, 9).Value = i.Issues;
                            row++;
                        }
                    },
                    $"attendance-anomalies-{fromLocal:yyyyMMdd}-{toLocal:yyyyMMdd}.xlsx", user: User);
            }

            return Ok(AppResponse<AnomalyReportDto>.Success(report));
        }
        catch (Exception ex)
        {
            logger.LogError(ex, "Anomaly report failed");
            return StatusCode(500, AppResponse<AnomalyReportDto>.Fail(UserErrorText.For(ex, "Máy chủ chưa lập được báo cáo này. Thử lại sau ít phút, hoặc chọn khoảng ngày ngắn hơn.")));
        }
    }

    /// <summary>Mã người dùng + mã hồ sơ nhân viên của tài khoản đang đăng nhập (dạng chuỗi như VisitReport / chấm mobile).</summary>
    private async Task<List<string>> OwnAttendanceKeysAsync(Guid storeId, CancellationToken ct)
    {
        var me = CurrentUserId;
        var keys = (await db.Employees.AsNoTracking()
                .Where(e => e.StoreId == storeId && e.ApplicationUserId == me)
                .Select(e => e.Id).ToListAsync(ct))
            .Select(id => id.ToString()).ToList();
        keys.Add(me.ToString());
        return keys;
    }

    // ═════════════════════════════════════════════════════════════════════
    // 5. FIELD SUMMARY — Tổng hợp VisitReport (công tác / check-in điểm bán)
    // GET /api/reports/attendance-analytics/field-summary?from=&to=&employeeCode=
    // ═════════════════════════════════════════════════════════════════════
    [HttpGet("field-summary")]
    [RequireAnyModulePermission(ModulePermissionAction.View, "AttendanceReport", "AttendanceSummary", "AttendanceByShift", "Attendance")]
    public async Task<IActionResult> GetFieldSummary(
        [FromQuery] DateTime? from = null,
        [FromQuery] DateTime? to = null,
        [FromQuery] string? employeeCode = null,
        [FromQuery] string? format = null,
        CancellationToken ct = default)
    {
        try
        {
            var (fromLocal, toLocal, _, _) = ReportHelpers.AttendanceVnRange(from, to);
            var storeId = RequiredStoreId;

            var q = db.VisitReports
                .Where(v => v.StoreId == storeId && v.VisitDate >= fromLocal && v.VisitDate <= toLocal);
            if (!string.IsNullOrWhiteSpace(employeeCode))
                q = q.Where(v => v.EmployeeId == employeeCode);
            // Nhân viên thường chỉ xem của mình (như các báo cáo khác trong file) — trước đây thấy cả cửa hàng.
            if (!IsManager && !IsAccountant)
            {
                var ownKeys = await OwnAttendanceKeysAsync(storeId, ct);
                q = q.Where(v => ownKeys.Contains(v.EmployeeId));
            }
            if (await ScopedEmployeeKeysAsync() is { } deptKeys) q = q.Where(v => deptKeys.Contains(v.EmployeeId));

            var raw = await q
                .Select(v => new { v.EmployeeId, v.EmployeeName, v.LocationName, v.VisitDate, v.CheckInTime, v.CheckOutTime, v.TimeSpentMinutes })
                .ToListAsync(ct);

            var items = raw
                .GroupBy(v => new { v.EmployeeId, v.EmployeeName })
                .Select(g => new FieldSummaryItemDto
                {
                    EmployeeCode = g.Key.EmployeeId,
                    EmployeeName = g.Key.EmployeeName,
                    TotalVisits = g.Count(),
                    DistinctLocations = g.Select(x => x.LocationName).Distinct().Count(),
                    TotalMinutes = g.Sum(x => x.TimeSpentMinutes ?? 0),
                    FirstVisit = g.Min(x => x.VisitDate),
                    LastVisit = g.Max(x => x.VisitDate)
                })
                .OrderByDescending(i => i.TotalVisits)
                .ToList();

            var report = new FieldSummaryReportDto
            {
                From = fromLocal, To = toLocal,
                TotalVisits = raw.Count,
                TotalEmployees = items.Count,
                Items = items
            };

            if (string.Equals(format, "excel", StringComparison.OrdinalIgnoreCase))
            {
                return ReportHelpers.ExcelFile("Field summary",
                    new[] { "STT", "Mã NV", "Họ tên", "Số lần thăm", "Điểm khác nhau", "Tổng phút", "Lần đầu", "Lần cuối" },
                    (ws, dataStartRow) => { int row = dataStartRow; int idx = 1;
                        foreach (var i in items)
                        {
                            ws.Cell(row, 1).Value = idx++;
                            ws.Cell(row, 2).Value = i.EmployeeCode;
                            ws.Cell(row, 3).Value = i.EmployeeName;
                            ws.Cell(row, 4).Value = i.TotalVisits;
                            ws.Cell(row, 5).Value = i.DistinctLocations;
                            ws.Cell(row, 6).Value = i.TotalMinutes;
                            ReportHelpers.DateCell(ws.Cell(row, 7), i.FirstVisit);
                            ReportHelpers.DateCell(ws.Cell(row, 8), i.LastVisit);
                            row++;
                        }
                    },
                    $"field-summary-{fromLocal:yyyyMMdd}-{toLocal:yyyyMMdd}.xlsx", user: User);
            }

            return Ok(AppResponse<FieldSummaryReportDto>.Success(report));
        }
        catch (Exception ex)
        {
            logger.LogError(ex, "Field summary failed");
            return StatusCode(500, AppResponse<FieldSummaryReportDto>.Fail(UserErrorText.For(ex, "Máy chủ chưa lập được báo cáo này. Thử lại sau ít phút, hoặc chọn khoảng ngày ngắn hơn.")));
        }
    }

    // ═════════════════════════════════════════════════════════════════════
    // 6. MOBILE USAGE — Thống kê mức dùng Mobile/WiFi attendance
    // GET /api/reports/attendance-analytics/mobile-usage?from=&to=
    // ═════════════════════════════════════════════════════════════════════
    [HttpGet("mobile-usage")]
    [RequireAnyModulePermission(ModulePermissionAction.View, "AttendanceReport", "AttendanceSummary", "AttendanceByShift", "Attendance")]
    public async Task<IActionResult> GetMobileUsage(
        [FromQuery] DateTime? from = null,
        [FromQuery] DateTime? to = null,
        [FromQuery] string? format = null,
        CancellationToken ct = default)
    {
        try
        {
            var (fromLocal, toLocal, utcStart, utcEnd) = ReportHelpers.AttendanceVnRange(from, to);
            var storeId = RequiredStoreId;

            var mq = db.MobileAttendanceRecords
                .Where(m => m.StoreId == storeId && m.PunchTime >= utcStart && m.PunchTime < utcEnd);
            if (!IsManager && !IsAccountant)
            {
                var ownKeys = await OwnAttendanceKeysAsync(storeId, ct);
                mq = mq.Where(m => ownKeys.Contains(m.OdooEmployeeId));
            }
            if (await ScopedEmployeeKeysAsync() is { } deptKeys) mq = mq.Where(m => deptKeys.Contains(m.OdooEmployeeId));
            var raw = await mq
                .Select(m => new { m.OdooEmployeeId, m.EmployeeName, m.PunchType, m.PunchTime, m.VerifyMethod, m.Status, m.DeviceId, m.WifiSsid })
                .ToListAsync(ct);

            var items = raw
                .GroupBy(r => new { r.OdooEmployeeId, r.EmployeeName })
                .Select(g => new MobileUsageItemDto
                {
                    EmployeeCode = g.Key.OdooEmployeeId,
                    EmployeeName = g.Key.EmployeeName,
                    TotalPunches = g.Count(),
                    CheckIns = g.Count(x => x.PunchType == 0),
                    CheckOuts = g.Count(x => x.PunchType == 1),
                    FaceGpsCount = g.Count(x => x.VerifyMethod == "face_gps" || x.VerifyMethod == "face"),
                    WifiCount = g.Count(x => !string.IsNullOrEmpty(x.WifiSsid)),
                    PendingCount = g.Count(x => x.Status == "pending"),
                    RejectedCount = g.Count(x => x.Status == "rejected"),
                    DevicesUsed = g.Select(x => x.DeviceId).Where(d => !string.IsNullOrEmpty(d)).Distinct().Count()
                })
                .OrderByDescending(i => i.TotalPunches)
                .ToList();

            var report = new MobileUsageReportDto
            {
                From = fromLocal, To = toLocal,
                TotalPunches = raw.Count,
                TotalEmployees = items.Count,
                Items = items
            };

            if (string.Equals(format, "excel", StringComparison.OrdinalIgnoreCase))
            {
                return ReportHelpers.ExcelFile("Mobile usage",
                    new[] { "STT", "Mã NV", "Họ tên", "Tổng lần", "Check-in", "Check-out", "Face/GPS", "WiFi", "Chờ duyệt", "Từ chối", "Số thiết bị" },
                    (ws, dataStartRow) => { int row = dataStartRow; int idx = 1;
                        foreach (var i in items)
                        {
                            ws.Cell(row, 1).Value = idx++;
                            ws.Cell(row, 2).Value = i.EmployeeCode;
                            ws.Cell(row, 3).Value = i.EmployeeName;
                            ws.Cell(row, 4).Value = i.TotalPunches;
                            ws.Cell(row, 5).Value = i.CheckIns;
                            ws.Cell(row, 6).Value = i.CheckOuts;
                            ws.Cell(row, 7).Value = i.FaceGpsCount;
                            ws.Cell(row, 8).Value = i.WifiCount;
                            ws.Cell(row, 9).Value = i.PendingCount;
                            ws.Cell(row, 10).Value = i.RejectedCount;
                            ws.Cell(row, 11).Value = i.DevicesUsed;
                            row++;
                        }
                    },
                    $"mobile-usage-{fromLocal:yyyyMMdd}-{toLocal:yyyyMMdd}.xlsx", user: User);
            }

            return Ok(AppResponse<MobileUsageReportDto>.Success(report));
        }
        catch (Exception ex)
        {
            logger.LogError(ex, "Mobile usage report failed");
            return StatusCode(500, AppResponse<MobileUsageReportDto>.Fail(UserErrorText.For(ex, "Máy chủ chưa lập được báo cáo này. Thử lại sau ít phút, hoặc chọn khoảng ngày ngắn hơn.")));
        }
    }

    // ── Helpers ────────────────────────────────────────────────────────────
    private static string GetDowVn(DayOfWeek d) => d switch
    {
        DayOfWeek.Monday => "Thứ 2",
        DayOfWeek.Tuesday => "Thứ 3",
        DayOfWeek.Wednesday => "Thứ 4",
        DayOfWeek.Thursday => "Thứ 5",
        DayOfWeek.Friday => "Thứ 6",
        DayOfWeek.Saturday => "Thứ 7",
        _ => "CN"
    };
}

// ═════════════════════════════════════════════════════════════════════════
// DTOs (Cluster 1)
// ═════════════════════════════════════════════════════════════════════════

public class ComplianceReportDto
{
    public int Year { get; set; }
    public int Month { get; set; }
    public int StandardDays { get; set; }
    public int TotalEmployees { get; set; }
    public double AvgComplianceRate { get; set; }
    public List<ComplianceItemDto> Items { get; set; } = new();
}
public class ComplianceItemDto
{
    public Guid EmployeeId { get; set; }
    public string EmployeeCode { get; set; } = string.Empty;
    public string EmployeeName { get; set; } = string.Empty;
    public string Department { get; set; } = string.Empty;
    public int StandardDays { get; set; }
    public int PresentDays { get; set; }
    public int LateDays { get; set; }
    public int LeaveDays { get; set; }
    public int AbsentDays { get; set; }
    public double ComplianceRate { get; set; }
}

public class AbsenceReportDto
{
    public DateTime From { get; set; }
    public DateTime To { get; set; }
    public int TotalAbsenceRecords { get; set; }
    public int AffectedEmployees { get; set; }
    public List<AbsenceItemDto> Items { get; set; } = new();
}
public class AbsenceItemDto
{
    public Guid EmployeeId { get; set; }
    public string EmployeeCode { get; set; } = string.Empty;
    public string EmployeeName { get; set; } = string.Empty;
    public string Department { get; set; } = string.Empty;
    public DateTime AbsenceDate { get; set; }
    public string DayOfWeek { get; set; } = string.Empty;
}

public class NoShowReportDto
{
    public DateTime From { get; set; }
    public DateTime To { get; set; }
    public int TotalNoShows { get; set; }
    public List<NoShowItemDto> Items { get; set; } = new();
}
public class NoShowItemDto
{
    public Guid EmployeeId { get; set; }
    public string EmployeeCode { get; set; } = string.Empty;
    public string EmployeeName { get; set; } = string.Empty;
    public string Department { get; set; } = string.Empty;
    public DateTime ScheduledDate { get; set; }
    public string DayOfWeek { get; set; } = string.Empty;
}

public class AnomalyReportDto
{
    public DateTime From { get; set; }
    public DateTime To { get; set; }
    public int Total { get; set; }
    public List<AnomalyItemDto> Items { get; set; } = new();
}
public class AnomalyItemDto
{
    public Guid EmployeeId { get; set; }
    public string EmployeeCode { get; set; } = string.Empty;
    public string EmployeeName { get; set; } = string.Empty;
    public string Department { get; set; } = string.Empty;
    public DateTime Date { get; set; }
    public DateTime FirstPunch { get; set; }
    public DateTime LastPunch { get; set; }
    public int PunchCount { get; set; }
    public string Issues { get; set; } = string.Empty;
}

public class FieldSummaryReportDto
{
    public DateTime From { get; set; }
    public DateTime To { get; set; }
    public int TotalVisits { get; set; }
    public int TotalEmployees { get; set; }
    public List<FieldSummaryItemDto> Items { get; set; } = new();
}
public class FieldSummaryItemDto
{
    public string EmployeeCode { get; set; } = string.Empty;
    public string EmployeeName { get; set; } = string.Empty;
    public int TotalVisits { get; set; }
    public int DistinctLocations { get; set; }
    public int TotalMinutes { get; set; }
    public DateTime FirstVisit { get; set; }
    public DateTime LastVisit { get; set; }
}

public class MobileUsageReportDto
{
    public DateTime From { get; set; }
    public DateTime To { get; set; }
    public int TotalPunches { get; set; }
    public int TotalEmployees { get; set; }
    public List<MobileUsageItemDto> Items { get; set; } = new();
}
public class MobileUsageItemDto
{
    public string EmployeeCode { get; set; } = string.Empty;
    public string EmployeeName { get; set; } = string.Empty;
    public int TotalPunches { get; set; }
    public int CheckIns { get; set; }
    public int CheckOuts { get; set; }
    public int FaceGpsCount { get; set; }
    public int WifiCount { get; set; }
    public int PendingCount { get; set; }
    public int RejectedCount { get; set; }
    public int DevicesUsed { get; set; }
}

