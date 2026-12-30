using Microsoft.AspNetCore.Identity;
using ZKTecoADMS.Application.DTOs.WorkSchedules;
using ZKTecoADMS.Application.Helpers;
using ZKTecoADMS.Application.Interfaces;
using ZKTecoADMS.Application.Notifications;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Domain.Enums;
using Microsoft.Extensions.Logging;

namespace ZKTecoADMS.Application.Commands.WorkSchedules;

// Create Work Schedule Command
public record CreateWorkScheduleCommand(
    Guid StoreId,
    Guid EmployeeUserId,
    Guid? ShiftId,
    DateTime Date,
    TimeSpan? StartTime,
    TimeSpan? EndTime,
    bool IsDayOff,
    string? Note) : ICommand<AppResponse<WorkScheduleDto>>;

public class CreateWorkScheduleHandler(
    IRepository<WorkSchedule> workScheduleRepository,
    IRepository<Employee> employeeRepository,
    IRepository<ShiftTemplate> shiftRepository,
    ISystemNotificationService notificationService,
    IAttendanceService attendanceService,
    IRepository<ShiftStaffingQuota> staffingQuotaRepository,
    IRepository<Leave> leaveRepository,
    ILogger<CreateWorkScheduleHandler> logger
) : ICommandHandler<CreateWorkScheduleCommand, AppResponse<WorkScheduleDto>>
{
    public async Task<AppResponse<WorkScheduleDto>> Handle(CreateWorkScheduleCommand request, CancellationToken cancellationToken)
    {
        try
        {
            var employee = await employeeRepository.GetSingleAsync(
                filter: e => (e.ApplicationUserId == request.EmployeeUserId || e.Id == request.EmployeeUserId) && e.StoreId == request.StoreId,
                cancellationToken: cancellationToken);
            if (employee == null)
            {
                return AppResponse<WorkScheduleDto>.Error("Không tìm thấy nhân viên");
            }

            if (request.ShiftId.HasValue)
            {
                var shift = await shiftRepository.GetSingleAsync(
                    filter: s => s.Id == request.ShiftId.Value && s.StoreId == request.StoreId,
                    cancellationToken: cancellationToken);
                if (shift == null)
                {
                    return AppResponse<WorkScheduleDto>.Error("Không tìm thấy ca làm việc — hãy tải lại danh sách ca");
                }
            }

            if (!request.IsDayOff && await ScheduleEligibility.ErrorAsync(
                    leaveRepository, request.StoreId, employee, request.Date, request.ShiftId, cancellationToken) is { } notEligible)
                return AppResponse<WorkScheduleDto>.Error(notEligible);

            var existingSchedules = await workScheduleRepository.GetAllAsync(
                ws => ws.EmployeeUserId == employee.Id && ws.Date.Date == request.Date.Date && ws.StoreId == request.StoreId,
                cancellationToken: cancellationToken);

            var createError = WorkScheduleDuplicateHelper.Validate(
                existingSchedules.Where(e => e.Date.Date == request.Date.Date), request.ShiftId, request.IsDayOff);
            if (createError != null)
                return AppResponse<WorkScheduleDto>.Error(createError);

            if (!request.IsDayOff && request.ShiftId.HasValue)
            {
                var crossError = await NeighbourDayCheck.ErrorAsync(workScheduleRepository, shiftRepository, request.StoreId,
                    employee.Id, request.Date, request.ShiftId.Value, null, cancellationToken);
                if (crossError != null)
                    return AppResponse<WorkScheduleDto>.Error(crossError);
                // Định mức tối đa của ca: trước chỉ xét khi duyệt phiếu đăng ký, quản lý xếp tay vượt không báo.
                var quotaError = await ScheduleStaffingQuotaHelper.GetQuotaExceededMessageAsync(
                    staffingQuotaRepository, workScheduleRepository, null!, null!,
                    new ScheduleRegistration { EmployeeUserId = employee.Id, Employee = employee, Date = request.Date.Date,
                        ShiftId = request.ShiftId, StoreId = request.StoreId },
                    request.StoreId, cancellationToken);
                if (quotaError != null)
                    return AppResponse<WorkScheduleDto>.Error(quotaError + " Tăng định mức ca nếu cần xếp thêm.");
            }

            // Thêm ca thứ hai trong ngày: không được chồng giờ ca đã xếp.
            if (!request.IsDayOff && request.ShiftId.HasValue && existingSchedules.Any(e => !e.IsDayOff && e.ShiftId != null))
            {
                var templates = (await shiftRepository.GetAllAsync(t => t.StoreId == request.StoreId, cancellationToken: cancellationToken))
                    .ToDictionary(t => t.Id);
                if (templates.TryGetValue(request.ShiftId.Value, out var newShift))
                {
                    var overlap = WorkScheduleDuplicateHelper.OverlapError(
                        existingSchedules.Where(e => !e.IsDayOff).Select(e => e.ShiftId), newShift, templates);
                    if (overlap != null)
                        return AppResponse<WorkScheduleDto>.Error(overlap);
                }
            }

            var workSchedule = new WorkSchedule
            {
                StoreId = request.StoreId,
                EmployeeUserId = employee.Id,
                ShiftId = request.ShiftId,
                Date = request.Date.Date,
                StartTime = request.StartTime,
                EndTime = request.EndTime,
                IsDayOff = request.IsDayOff,
                Note = request.Note
            };

            var created = await workScheduleRepository.AddAsync(workSchedule, cancellationToken);
            await SchedulePenaltyRecalc.RunAsync(attendanceService, request.StoreId,
                [(employee.Id, workSchedule.Date)], cancellationToken);
            var result = await workScheduleRepository.GetSingleAsync(
                filter: w => w.Id == created.Id && w.StoreId == request.StoreId,
                includeProperties: [nameof(WorkSchedule.Employee), nameof(WorkSchedule.Shift)], 
                cancellationToken: cancellationToken);
            
            try
            {
                // «Lịch mới ngày 12/11» / «Ca Sáng 07:00–11:00»
                var day = ScheduleNotifyText.Day(request.Date);
                var slot = ScheduleNotifyText.Slot(result?.Shift, request.StartTime, request.EndTime, request.IsDayOff);
                if (employee.ApplicationUserId.HasValue)
                {
                    await notificationService.CreateAndSendAsync(
                        employee.ApplicationUserId.Value, NotificationType.Info,
                        $"Lịch mới ngày {day}",
                        slot,
                        relatedUrl: ScheduleNotifyText.Link(request.Date), relatedEntityId: created.Id, relatedEntityType: "WorkSchedule",
                        categoryCode: "shift", storeId: request.StoreId);
                }
                else
                {
                    await notificationService.NotifyEmployeesWithoutAccountAsync(request.StoreId, [employee.Id],
                        "Lịch làm việc mới", $"Ngày {day}: {slot}", "attendance");
                }
            }
            catch { /* Notification failure should not affect main operation */ }

            return AppResponse<WorkScheduleDto>.Success(result!.Adapt<WorkScheduleDto>());
        }
        catch (Exception ex)
        {
            logger.LogError(ex, "CreateWorkSchedule failed for {EmployeeUserId}, store {StoreId}", request.EmployeeUserId, request.StoreId);
            return AppResponse<WorkScheduleDto>.Error(UserErrorText.For(ex, "Máy chủ chưa xếp xong ca này. Tải lại lịch, chưa thấy ca thì xếp lại."));
        }
    }
}

// Bulk Create Work Schedules Command
public record BulkCreateWorkSchedulesCommand(
    Guid StoreId,
    List<Guid> EmployeeUserIds,
    Guid? ShiftId,
    DateTime StartDate,
    DateTime EndDate,
    List<DayOfWeek> WorkDays) : ICommand<AppResponse<List<WorkScheduleDto>>>;

public class BulkCreateWorkSchedulesHandler(
    IRepository<WorkSchedule> workScheduleRepository,
    IRepository<Employee> employeeRepository,
    IRepository<ShiftTemplate> shiftRepository,
    ISystemNotificationService notificationService,
    IAttendanceService attendanceService,
    IRepository<ShiftStaffingQuota> staffingQuotaRepository,
    IRepository<Leave> leaveRepository,
    ILogger<BulkCreateWorkSchedulesHandler> logger
) : ICommandHandler<BulkCreateWorkSchedulesCommand, AppResponse<List<WorkScheduleDto>>>
{
    public async Task<AppResponse<List<WorkScheduleDto>>> Handle(BulkCreateWorkSchedulesCommand request, CancellationToken cancellationToken)
    {
        try
        {
            ShiftTemplate? shift = null;
            if (request.ShiftId.HasValue)
            {
                shift = await shiftRepository.GetSingleAsync(
                    filter: s => s.Id == request.ShiftId.Value && s.StoreId == request.StoreId,
                    cancellationToken: cancellationToken);
                if (shift == null)
                {
                    return AppResponse<List<WorkScheduleDto>>.Error("Không tìm thấy ca làm việc — hãy tải lại danh sách ca");
                }
            }

            var schedulesToCreate = new List<WorkSchedule>();
            // Ca đã có trong ngày mà trùng giờ ca đang xếp → bỏ qua ngày đó (một người nhiều ca được, không chồng giờ).
            var storeTemplates = shift == null
                ? new Dictionary<Guid, ShiftTemplate>()
                : (await shiftRepository.GetAllAsync(t => t.StoreId == request.StoreId, cancellationToken: cancellationToken))
                    .ToDictionary(t => t.Id);

            // Định mức tối đa của ca: ngày đã đủ người thì bỏ qua (như ngày trùng giờ), đếm cả người vừa xếp trong lần này.
            var quotas = shift == null ? new List<ShiftStaffingQuota>()
                : (await staffingQuotaRepository.GetAllAsync(q => q.StoreId == request.StoreId && q.ShiftTemplateId == shift.Id,
                    cancellationToken: cancellationToken)).ToList();
            var shiftRowsByDay = new Dictionary<DateTime, List<WorkSchedule>>();
            var addedByDay = new Dictionary<DateTime, List<Employee>>();
            async Task<bool> QuotaFullAsync(Employee emp, DateTime date)
            {
                if (quotas.Count == 0 || shift == null) return false;
                var quota = quotas.FirstOrDefault(q => !string.IsNullOrWhiteSpace(q.Department)
                                                       && string.Equals(q.Department, emp.Department, StringComparison.OrdinalIgnoreCase))
                            ?? quotas.FirstOrDefault(q => string.IsNullOrWhiteSpace(q.Department));
                if (quota == null) return false;
                var (_, max) = StaffingQuotaResolver.ResolveLimitsForDate(quota, date);
                if (max <= 0) return false;
                if (!shiftRowsByDay.TryGetValue(date, out var rows))
                {
                    rows = (await workScheduleRepository.GetAllAsync(
                        ws => ws.StoreId == request.StoreId && ws.Date >= date && ws.Date < date.AddDays(1)
                              && ws.ShiftId == shift.Id && !ws.IsDayOff,
                        includeProperties: ["Employee"], cancellationToken: cancellationToken)).ToList();
                    shiftRowsByDay[date] = rows;
                }
                bool InScope(Employee? e) => string.IsNullOrWhiteSpace(quota.Department)
                    || (e != null && string.Equals(e.Department, quota.Department, StringComparison.OrdinalIgnoreCase));
                var count = rows.Count(r => InScope(r.Employee))
                            + (addedByDay.TryGetValue(date, out var added) ? added.Count(InScope) : 0);
                return count + 1 > max;
            }

            // Ngày bị bỏ qua phải nói rõ lý do: trước đây trả «thành công» như đã xếp đủ, quản lý không biết ngày nào thiếu.
            var skipped = new List<(Employee Employee, DateTime Date, string Reason)>();
            var approvedLeaves = shift == null
                ? new List<Leave>()
                : await ScheduleEligibility.ApprovedLeavesAsync(
                    leaveRepository, request.StoreId, request.StartDate, request.EndDate, cancellationToken);

            foreach (var userId in request.EmployeeUserIds.Distinct())
            {
                var employee = await employeeRepository.GetSingleAsync(
                    filter: e => (e.ApplicationUserId == userId || e.Id == userId) && e.StoreId == request.StoreId,
                    cancellationToken: cancellationToken);
                if (employee == null) continue;

                // Batch check existing schedules for this employee in the date range
                // Lấy thêm 1 ngày hai đầu để xét ca qua đêm của ngày kề.
                var existingSchedules = await workScheduleRepository.GetAllAsync(
                    ws => ws.EmployeeUserId == employee.Id 
                          && ws.Date >= request.StartDate.Date.AddDays(-1)
                          && ws.Date < request.EndDate.Date.AddDays(2)
                          && ws.StoreId == request.StoreId,
                    cancellationToken: cancellationToken);
                var existingKeys = existingSchedules
                    .Select(ws => (ws.Date.Date, ws.ShiftId))
                    .ToHashSet();
                // Ngày đã đánh dấu nghỉ trên lịch → không xếp thêm ca (tránh vừa nghỉ vừa có ca).
                var dayOffDates = existingSchedules
                    .Where(ws => ws.IsDayOff)
                    .Select(ws => ws.Date.Date)
                    .ToHashSet();

                for (var date = request.StartDate.Date; date <= request.EndDate.Date; date = date.AddDays(1))
                {
                    if (!request.WorkDays.Contains(date.DayOfWeek)) continue;
                    // Đã có đúng ca này: không phải thiếu, không cần báo.
                    if (existingKeys.Contains((date, request.ShiftId))) continue;
                    var reason =
                        ScheduleEligibility.HasLeft(employee, date) ? "đã nghỉ việc"
                        : shift != null && ScheduleEligibility.OnLeave(approvedLeaves, employee, date, shift.Id) ? "nghỉ phép đã duyệt"
                        : dayOffDates.Contains(date) ? "đang là ngày nghỉ"
                        : shift != null && WorkScheduleDuplicateHelper.OverlapError(
                            existingSchedules.Where(ws => ws.Date.Date == date && !ws.IsDayOff).Select(ws => ws.ShiftId),
                            shift, storeTemplates) != null ? "trùng giờ ca khác"
                        : shift != null && WorkScheduleDuplicateHelper.NeighbourDayOverlapError(
                            existingSchedules, date, shift, storeTemplates) != null ? "trùng giờ ca ngày kề"
                        : await QuotaFullAsync(employee, date) ? "ca đã đủ người"
                        : null;
                    if (reason != null)
                    {
                        skipped.Add((employee, date, reason));
                        continue;
                    }
                    if (!addedByDay.TryGetValue(date, out var addedList)) addedByDay[date] = addedList = new List<Employee>();
                    addedList.Add(employee);

                    schedulesToCreate.Add(new WorkSchedule
                    {
                        StoreId = request.StoreId,
                        EmployeeUserId = employee.Id,
                        ShiftId = request.ShiftId,
                        Date = date,
                        IsDayOff = false
                    });
                }
            }

            // Batch insert all schedules in one DB roundtrip
            if (schedulesToCreate.Count > 0)
            {
                await workScheduleRepository.AddRangeAsync(schedulesToCreate, cancellationToken);
                await SchedulePenaltyRecalc.RunAsync(attendanceService, request.StoreId,
                    schedulesToCreate.Select(ws => (ws.EmployeeUserId, ws.Date)), cancellationToken);
            }

            // Reload all created schedules with includes
            var createdIds = schedulesToCreate.Select(s => s.Id).ToList();
            var results = await workScheduleRepository.GetAllAsync(
                filter: ws => createdIds.Contains(ws.Id) && ws.StoreId == request.StoreId,
                includeProperties: [nameof(WorkSchedule.Employee), nameof(WorkSchedule.Shift)],
                cancellationToken: cancellationToken);
            
            try
            {
                // Chỉ báo người thật sự có ca mới (trước đây ngày nào cũng đã có lịch vẫn nhận «Lịch làm việc mới»).
                var scheduledEmployeeIds = schedulesToCreate.Select(s => s.EmployeeUserId).ToHashSet();
                var affectedEmployeeIds = request.EmployeeUserIds.Distinct();
                var targetUserIds = new List<Guid>();
                var noAccountIds = new List<Guid>();
                foreach (var empId in affectedEmployeeIds)
                {
                    var emp = await employeeRepository.GetSingleAsync(
                        filter: e => (e.Id == empId || e.ApplicationUserId == empId) && e.StoreId == request.StoreId,
                        cancellationToken: cancellationToken);
                    if (emp == null || !scheduledEmployeeIds.Contains(emp.Id)) continue;
                    if (emp.ApplicationUserId.HasValue)
                        targetUserIds.Add(emp.ApplicationUserId.Value);
                    else
                        noAccountIds.Add(emp.Id);
                }

                if (schedulesToCreate.Count > 0)
                {
                    // «Lịch mới 10/11–16/11» / «Ca Sáng 07:00–11:00 · Chạm để xem lịch»
                    var (firstDay, lastDay) = (schedulesToCreate.Min(s => s.Date), schedulesToCreate.Max(s => s.Date));
                    var range = ScheduleNotifyText.Range(firstDay, lastDay);
                    var shiftText = shift != null ? ScheduleNotifyText.Slot(shift) : null;
                    var body = shiftText != null ? $"{shiftText} · Chạm để xem lịch" : "Chạm để xem lịch";

                    if (noAccountIds.Count > 0)
                    {
                        await notificationService.NotifyEmployeesWithoutAccountAsync(request.StoreId, noAccountIds,
                            "Lịch làm việc mới",
                            shiftText != null ? $"{range}: {shiftText}" : $"Bạn có lịch làm việc {range}",
                            "attendance");
                    }
                    if (targetUserIds.Count > 0)
                    {
                        await notificationService.CreateAndSendToUsersAsync(
                            targetUserIds.Distinct().ToList(), NotificationType.Info,
                            $"Lịch mới {range}",
                            body,
                            relatedUrl: ScheduleNotifyText.Link(firstDay, lastDay), relatedEntityType: "WorkSchedule",
                            categoryCode: "shift", storeId: request.StoreId);
                    }
                }
            }
            catch { /* Notification failure should not affect main operation */ }

            var response = AppResponse<List<WorkScheduleDto>>.Success(results.Adapt<List<WorkScheduleDto>>());
            if (skipped.Count > 0) response.Warnings = SkippedText(skipped);
            return response;
        }
        catch (Exception ex)
        {
            logger.LogError(ex, "BulkCreateWorkSchedules failed for store {StoreId}", request.StoreId);
            return AppResponse<List<WorkScheduleDto>>.Error(UserErrorText.For(ex, "Máy chủ chưa xếp xong lịch. Tải lại lịch xem còn thiếu ca nào rồi xếp tiếp."));
        }
    }

    /// <summary>«Nguyễn Văn An: 29/12, 30/12 — ca đã đủ người» — gộp theo người + lý do.</summary>
    internal static List<string> SkippedText(IEnumerable<(Employee Employee, DateTime Date, string Reason)> skipped) =>
        skipped.GroupBy(x => (x.Employee.Id, x.Reason)).Select(g =>
        {
            var days = g.Select(x => x.Date).OrderBy(d => d).ToList();
            var text = string.Join(", ", days.Take(5).Select(d => d.ToString("dd/MM")));
            if (days.Count > 5) text += $" và {days.Count - 5} ngày khác";
            return $"{ScheduleEligibility.Name(g.First().Employee)}: {text} — {g.Key.Reason}";
        }).ToList();
}

// Update Work Schedule Command
public record UpdateWorkScheduleCommand(
    Guid StoreId,
    Guid Id,
    Guid? ShiftId,
    TimeSpan? StartTime,
    TimeSpan? EndTime,
    bool IsDayOff,
    string? Note) : ICommand<AppResponse<WorkScheduleDto>>;

public class UpdateWorkScheduleHandler(
    IRepository<WorkSchedule> workScheduleRepository,
    IRepository<ShiftTemplate> shiftRepository,
    ISystemNotificationService notificationService,
    IAttendanceService attendanceService,
    IRepository<ShiftStaffingQuota> staffingQuotaRepository,
    IRepository<Leave> leaveRepository,
    ILogger<UpdateWorkScheduleHandler> logger
) : ICommandHandler<UpdateWorkScheduleCommand, AppResponse<WorkScheduleDto>>
{
    public async Task<AppResponse<WorkScheduleDto>> Handle(UpdateWorkScheduleCommand request, CancellationToken cancellationToken)
    {
        try
        {
            var workSchedule = await workScheduleRepository.GetSingleAsync(
                filter: w => w.Id == request.Id && w.StoreId == request.StoreId,
                includeProperties: [nameof(WorkSchedule.Employee), nameof(WorkSchedule.Shift)], 
                cancellationToken: cancellationToken);
            if (workSchedule == null)
            {
                return AppResponse<WorkScheduleDto>.Error("Không tìm thấy lịch này — hãy tải lại bảng xếp ca");
            }

            var sameDay = await workScheduleRepository.GetAllAsync(
                w => w.EmployeeUserId == workSchedule.EmployeeUserId && w.StoreId == request.StoreId
                     && w.Date >= workSchedule.Date.Date && w.Date < workSchedule.Date.Date.AddDays(1)
                     && w.Id != workSchedule.Id,
                cancellationToken: cancellationToken);
            var updateError = WorkScheduleDuplicateHelper.Validate(sameDay, request.ShiftId, request.IsDayOff);
            if (updateError != null)
                return AppResponse<WorkScheduleDto>.Error(updateError);

            // Ca mẫu phải của cửa hàng này (id ca cửa hàng khác trước đây vẫn được lưu).
            if (!request.IsDayOff && request.ShiftId.HasValue && request.ShiftId != workSchedule.ShiftId
                && await shiftRepository.GetSingleAsync(t => t.Id == request.ShiftId.Value && t.StoreId == request.StoreId,
                    cancellationToken: cancellationToken) == null)
                return AppResponse<WorkScheduleDto>.Error("Ca làm việc không hợp lệ — hãy tải lại danh sách ca");

            if (!request.IsDayOff && request.ShiftId.HasValue
                && (request.ShiftId != workSchedule.ShiftId || workSchedule.IsDayOff))
            {
                if (workSchedule.Employee is { } scheduled)
                {
                    if (await ScheduleEligibility.ErrorAsync(leaveRepository, request.StoreId, scheduled,
                            workSchedule.Date, request.ShiftId, cancellationToken) is { } notEligible)
                        return AppResponse<WorkScheduleDto>.Error(notEligible);
                    // Định mức tối đa: xếp mới thì chặn mà đổi ca / đổi ngày nghỉ thành ca thì vượt được.
                    var quotaError = await ScheduleStaffingQuotaHelper.GetQuotaExceededMessageAsync(
                        staffingQuotaRepository, workScheduleRepository, null!, null!,
                        new ScheduleRegistration { EmployeeUserId = scheduled.Id, Employee = scheduled,
                            Date = workSchedule.Date.Date, ShiftId = request.ShiftId, StoreId = request.StoreId },
                        request.StoreId, cancellationToken);
                    if (quotaError != null)
                        return AppResponse<WorkScheduleDto>.Error(quotaError + " Tăng định mức ca nếu cần xếp thêm.");
                }
                var crossError = await NeighbourDayCheck.ErrorAsync(workScheduleRepository, shiftRepository, request.StoreId,
                    workSchedule.EmployeeUserId, workSchedule.Date, request.ShiftId.Value, null, cancellationToken);
                if (crossError != null)
                    return AppResponse<WorkScheduleDto>.Error(crossError);
            }

            // Đổi ca khi ngày đó còn ca khác: ca mới không được chồng giờ các ca còn lại.
            if (!request.IsDayOff && request.ShiftId.HasValue && sameDay.Any(w => !w.IsDayOff && w.ShiftId != null))
            {
                var templates = (await shiftRepository.GetAllAsync(t => t.StoreId == request.StoreId, cancellationToken: cancellationToken))
                    .ToDictionary(t => t.Id);
                if (templates.TryGetValue(request.ShiftId.Value, out var target))
                {
                    var overlap = WorkScheduleDuplicateHelper.OverlapError(
                        sameDay.Where(w => !w.IsDayOff).Select(w => w.ShiftId), target, templates);
                    if (overlap != null)
                        return AppResponse<WorkScheduleDto>.Error(overlap);
                }
            }

            // Ca cũ (trước khi sửa) — để báo «Ca Sáng → Ca Chiều».
            var oldSlot = ScheduleNotifyText.Slot(
                workSchedule.Shift, workSchedule.StartTime, workSchedule.EndTime, workSchedule.IsDayOff);

            workSchedule.ShiftId = request.ShiftId;
            workSchedule.StartTime = request.StartTime;
            workSchedule.EndTime = request.EndTime;
            workSchedule.IsDayOff = request.IsDayOff;
            workSchedule.Note = request.Note;

            // Update() gắn cả đồ thị: điều hướng Shift (ca cũ) thắng khóa ngoại → ShiftId bị đặt lại ca cũ («đổi Ca Sáng →
            // Ca Chiều» báo thành công mà lịch vẫn Ca Sáng), và ghi đè dòng nhân viên / ca mẫu bằng số cũ. Bỏ điều hướng
            // trước khi lưu, gắn lại sau để báo tin.
            var oldShift = workSchedule.Shift;
            var employee = workSchedule.Employee;
            workSchedule.Shift = null;
            workSchedule.Employee = null;
            await workScheduleRepository.UpdateAsync(workSchedule, cancellationToken);
            workSchedule.Employee = employee;
            await SchedulePenaltyRecalc.RunAsync(attendanceService, request.StoreId,
                [(workSchedule.EmployeeUserId, workSchedule.Date)], cancellationToken);

            try
            {
                // «Lịch 12/11 đã đổi» / «Ca Sáng 07:00–11:00 → Ca Chiều 13:00–21:00»
                ShiftTemplate? newShift = null;
                if (!request.IsDayOff && request.ShiftId.HasValue)
                {
                    newShift = request.ShiftId == oldShift?.Id
                        ? oldShift
                        : await shiftRepository.GetSingleAsync(
                            s => s.Id == request.ShiftId.Value, cancellationToken: cancellationToken);
                }
                var newSlot = ScheduleNotifyText.Slot(newShift, request.StartTime, request.EndTime, request.IsDayOff);
                var note = request.Note?.Trim();
                var body = !string.Equals(oldSlot, newSlot, StringComparison.Ordinal)
                    ? $"{oldSlot} → {newSlot}"
                    : string.IsNullOrEmpty(note) ? newSlot : $"{newSlot} · Ghi chú: {note}";
                var day = ScheduleNotifyText.Day(workSchedule.Date);

                if (workSchedule.Employee?.ApplicationUserId.HasValue == true)
                {
                    await notificationService.CreateAndSendAsync(
                        workSchedule.Employee.ApplicationUserId.Value, NotificationType.Info,
                        $"Lịch {day} đã đổi",
                        body,
                        relatedUrl: ScheduleNotifyText.Link(workSchedule.Date), relatedEntityId: workSchedule.Id, relatedEntityType: "WorkSchedule",
                        categoryCode: "shift", storeId: request.StoreId);
                }
                else if (workSchedule.Employee != null)
                {
                    await notificationService.NotifyEmployeesWithoutAccountAsync(request.StoreId, [workSchedule.Employee.Id],
                        "Cập nhật lịch làm việc", $"Ngày {day}: {body}", "attendance");
                }
            }
            catch { /* Notification failure should not affect main operation */ }
            
            return AppResponse<WorkScheduleDto>.Success(workSchedule.Adapt<WorkScheduleDto>());
        }
        catch (Exception ex)
        {
            logger.LogError(ex, "UpdateWorkSchedule failed for {Id}, store {StoreId}", request.Id, request.StoreId);
            return AppResponse<WorkScheduleDto>.Error(UserErrorText.For(ex, "Máy chủ chưa lưu xong ca này. Tải lại lịch xem đã đúng chưa rồi sửa lại."));
        }
    }
}

// Delete Work Schedule Command
public record DeleteWorkScheduleCommand(Guid StoreId, Guid Id) : ICommand<AppResponse<bool>>;

public class DeleteWorkScheduleHandler(
    IRepository<WorkSchedule> workScheduleRepository,
    IRepository<ShiftTemplate> shiftRepository,
    ISystemNotificationService notificationService,
    IAttendanceService attendanceService,
    ILogger<DeleteWorkScheduleHandler> logger
) : ICommandHandler<DeleteWorkScheduleCommand, AppResponse<bool>>
{
    public async Task<AppResponse<bool>> Handle(DeleteWorkScheduleCommand request, CancellationToken cancellationToken)
    {
        try
        {
            var workSchedule = await workScheduleRepository.GetSingleAsync(
                filter: w => w.Id == request.Id && w.StoreId == request.StoreId,
                includeProperties: [nameof(WorkSchedule.Employee)],
                cancellationToken: cancellationToken);
            if (workSchedule == null)
            {
                return AppResponse<bool>.Error("Không tìm thấy lịch này — hãy tải lại bảng xếp ca");
            }

            var scheduleDate = workSchedule.Date;
            var notifyUserId = workSchedule.Employee?.ApplicationUserId;
            var removedShiftId = workSchedule.ShiftId;
            var removedStart = workSchedule.StartTime;
            var removedEnd = workSchedule.EndTime;
            var removedDayOff = workSchedule.IsDayOff;

            await workScheduleRepository.DeleteAsync(workSchedule, cancellationToken);
            await SchedulePenaltyRecalc.RunAsync(attendanceService, request.StoreId,
                [(workSchedule.EmployeeUserId, scheduleDate)], cancellationToken);

            // Notify employee about schedule removal
            try
            {
                if (!notifyUserId.HasValue) return AppResponse<bool>.Success(true);

                // «Lịch 12/11 đã bị xóa» / «Ca Sáng 07:00–11:00 · Bạn không còn ca này»
                var removedShift = !removedDayOff && removedShiftId.HasValue
                    ? await shiftRepository.GetSingleAsync(
                        s => s.Id == removedShiftId.Value, cancellationToken: cancellationToken)
                    : null;
                var removedText = removedDayOff
                    ? "Ngày nghỉ đã gỡ khỏi lịch"
                    : $"{ScheduleNotifyText.Slot(removedShift, removedStart, removedEnd)} · Bạn không còn ca này";

                await notificationService.CreateAndSendAsync(
                    targetUserId: notifyUserId.Value,
                    type: NotificationType.Warning,
                    title: $"Lịch {ScheduleNotifyText.Day(scheduleDate)} đã bị xóa",
                    message: removedText,
                    relatedUrl: ScheduleNotifyText.Link(scheduleDate),
                    relatedEntityType: "WorkSchedule",
                    categoryCode: "shift",
                    storeId: request.StoreId);
            }
            catch { /* Don't fail delete if notification fails */ }
            
            return AppResponse<bool>.Success(true);
        }
        catch (Exception ex)
        {
            logger.LogError(ex, "DeleteWorkSchedule failed for {Id}, store {StoreId}", request.Id, request.StoreId);
            return AppResponse<bool>.Error(UserErrorText.For(ex, "Máy chủ chưa gỡ xong ca này. Tải lại lịch rồi gỡ lại nếu vẫn còn."));
        }
    }
}

// Create Schedule Registration Command
public record CreateScheduleRegistrationCommand(
    Guid StoreId,
    Guid EmployeeUserId,
    DateTime Date,
    Guid? ShiftId,
    bool IsDayOff,
    string? Note,
    Guid? ReplaceShiftId = null) : ICommand<AppResponse<ScheduleRegistrationDto>>;

public class CreateScheduleRegistrationHandler(
    IRepository<ScheduleRegistration> registrationRepository,
    IRepository<ScheduleApprovalRecord> scheduleApprovalRecordRepository,
    IRepository<AppSettings> appSettingsRepository,
    IRepository<Employee> employeeRepository,
    INotificationTargetResolver targetResolver,
    ISystemNotificationService notificationService,
    IRepository<WorkSchedule> workScheduleRepository,
    IRepository<ShiftTemplate> shiftRepository,
    IRepository<Leave> leaveRepository,
    ILogger<CreateScheduleRegistrationHandler> logger
) : ICommandHandler<CreateScheduleRegistrationCommand, AppResponse<ScheduleRegistrationDto>>
{
    public async Task<AppResponse<ScheduleRegistrationDto>> Handle(CreateScheduleRegistrationCommand request, CancellationToken cancellationToken)
    {
        try
        {
            // Look up by ApplicationUserId first (frontend sends ApplicationUser.Id), fallback to Employee.Id
            var employee = await employeeRepository.GetSingleAsync(
                filter: e => (e.ApplicationUserId == request.EmployeeUserId || e.Id == request.EmployeeUserId) && e.StoreId == request.StoreId,
                cancellationToken: cancellationToken);
            if (employee == null)
            {
                return AppResponse<ScheduleRegistrationDto>.Error("Không tìm thấy nhân viên");
            }

            if (request.Date.Date < DateTime.UtcNow.AddHours(7).Date)
                return AppResponse<ScheduleRegistrationDto>.Error("Không thể đăng ký lịch cho ngày đã qua");

            if (!request.IsDayOff && request.ShiftId.HasValue && await ScheduleEligibility.ErrorAsync(
                    leaveRepository, request.StoreId, employee, request.Date, request.ShiftId, cancellationToken) is { } notEligible)
                return AppResponse<ScheduleRegistrationDto>.Error(notEligible);

            var duplicateReg = await registrationRepository.GetSingleAsync(
                filter: r => r.EmployeeUserId == employee.Id
                             && r.Date.Date == request.Date.Date
                             && r.StoreId == request.StoreId
                             && r.ShiftId == request.ShiftId
                             && r.IsDayOff == request.IsDayOff
                             && r.ReplaceShiftId == (request.IsDayOff ? null : request.ReplaceShiftId)
                             && r.Status != ScheduleRegistrationStatus.Rejected,
                cancellationToken: cancellationToken);
            if (duplicateReg != null)
            {
                // Câu báo phải nói rõ NGÀY nào và phiếu cũ đang ở trạng thái gì — trước đây cụt ở «cho ngày».
                var dayText = request.Date.ToString("dd/MM/yyyy");
                var stateText = duplicateReg.Status == ScheduleRegistrationStatus.Approved ? "đã duyệt" : "đang chờ duyệt";
                return AppResponse<ScheduleRegistrationDto>.Error(
                    request.IsDayOff
                        ? $"Ngày {dayText} đã có đăng ký nghỉ ({stateText})"
                        : request.ShiftId == null
                            ? $"Ngày {dayText} đã có đăng ký bỏ ca này ({stateText})"
                            : $"Ngày {dayText} đã có đăng ký ca này ({stateText})");
            }

            // Một người làm được nhiều ca / ngày: đăng ký thêm ca (ReplaceShiftId null), đổi một ca đang xếp
            // sang ca khác (ReplaceShiftId = ca bỏ) hoặc xin bỏ ca (ReplaceShiftId, không có ShiftId).
            // Ca mới không được trùng / chồng giờ các ca còn giữ.
            var replaceId = request.IsDayOff ? null : request.ReplaceShiftId;
            var isDrop = replaceId.HasValue && !request.ShiftId.HasValue;
            ShiftTemplate? replaceShift = null;
            if (!request.IsDayOff && !request.ShiftId.HasValue && !replaceId.HasValue)
                return AppResponse<ScheduleRegistrationDto>.Error("Hãy chọn ca muốn đăng ký");
            if (replaceId.HasValue && replaceId == request.ShiftId)
                return AppResponse<ScheduleRegistrationDto>.Error("Đổi ca: hãy chọn một ca khác ca đang làm");
            if (!request.IsDayOff && (request.ShiftId.HasValue || isDrop))
            {
                var dayStart = request.Date.Date;
                var dayEnd = dayStart.AddDays(1);
                var daySchedules = await workScheduleRepository.GetAllAsync(
                    ws => ws.EmployeeUserId == employee.Id && ws.StoreId == request.StoreId
                          && ws.Date >= dayStart && ws.Date < dayEnd && !ws.IsDayOff && ws.ShiftId != null,
                    cancellationToken: cancellationToken);
                if (request.ShiftId.HasValue && daySchedules.Any(ws => ws.ShiftId == request.ShiftId))
                    return AppResponse<ScheduleRegistrationDto>.Error("Bạn đã có ca này trong ngày");
                if (replaceId.HasValue && !daySchedules.Any(ws => ws.ShiftId == replaceId))
                    return AppResponse<ScheduleRegistrationDto>.Error("Ca muốn đổi không còn trên lịch ngày này — hãy tải lại lịch");
                var templates = (await shiftRepository.GetAllAsync(t => t.StoreId == request.StoreId, cancellationToken: cancellationToken))
                    .ToDictionary(t => t.Id);
                if (replaceId.HasValue) templates.TryGetValue(replaceId.Value, out replaceShift);
                // Ca mẫu phải của cửa hàng này — id ca cửa hàng khác trước đây vẫn được lưu rồi chép vào lịch khi duyệt.
                if (request.ShiftId.HasValue && !templates.ContainsKey(request.ShiftId.Value))
                    return AppResponse<ScheduleRegistrationDto>.Error("Ca làm việc không hợp lệ — hãy tải lại danh sách ca");
                if (request.ShiftId.HasValue && templates.TryGetValue(request.ShiftId.Value, out var wanted))
                {
                    var crossError = await NeighbourDayCheck.ErrorAsync(workScheduleRepository, shiftRepository, request.StoreId,
                        employee.Id, request.Date, request.ShiftId.Value, templates, cancellationToken);
                    if (crossError != null)
                        return AppResponse<ScheduleRegistrationDto>.Error(crossError);
                    var overlap = WorkScheduleDuplicateHelper.OverlapError(
                        daySchedules.Where(ws => ws.ShiftId != replaceId).Select(ws => ws.ShiftId), wanted, templates);
                    if (overlap != null)
                        return AppResponse<ScheduleRegistrationDto>.Error(overlap);
                }
            }

            var approvalLevels = await ScheduleApprovalChainHelper.GetApprovalLevelsAsync(
                appSettingsRepository, request.StoreId, cancellationToken);

            var registration = new ScheduleRegistration
            {
                StoreId = request.StoreId,
                EmployeeUserId = employee.Id,
                Date = request.Date.Date,
                ShiftId = request.ShiftId,
                ReplaceShiftId = replaceId,
                IsDayOff = request.IsDayOff,
                Note = request.Note,
                Status = ScheduleRegistrationStatus.Pending,
                TotalApprovalLevels = approvalLevels,
                CurrentApprovalStep = 0
            };

            var created = await registrationRepository.AddAsync(registration, cancellationToken);

            // Các cấp duyệt: quản lý trực tiếp còn hoạt động → trưởng phòng → quản lý chi nhánh → chủ.
            var route = await targetResolver.RouteAsync(new RequestRouteQuery(
                request.StoreId, employee.Id, employee.ApplicationUserId, approvalLevels, ["ScheduleApproval", "WorkSchedule"]),
                cancellationToken);
            foreach (var step in route.Steps)
            {
                await scheduleApprovalRecordRepository.AddAsync(new ScheduleApprovalRecord
                {
                    ScheduleRegistrationId = created.Id,
                    StoreId = request.StoreId,
                    StepOrder = step.Order,
                    StepName = step.Name,
                    AssignedUserId = step.AssignedUserId,
                    AssignedUserName = step.AssignedUserName,
                    Status = ApprovalStatus.Pending,
                }, cancellationToken);
            }

            var result = await registrationRepository.GetSingleAsync(
                filter: r => r.Id == created.Id && r.StoreId == request.StoreId,
                includeProperties: [
                    nameof(ScheduleRegistration.Employee),
                    nameof(ScheduleRegistration.Shift),
                    nameof(ScheduleRegistration.ApprovalRecords)
                ],
                cancellationToken: cancellationToken);

            try
            {
                var employeeName = $"{employee.LastName} {employee.FirstName}".Trim();
                if (string.IsNullOrWhiteSpace(employeeName))
                    employeeName = "Nhân viên";

                var firstApprover = route.Approvers;
                if (firstApprover.Count > 0)
                {
                    // «Cần duyệt đăng ký lịch» / «Nguyễn Văn An · 12/11 · Ca Sáng 07:00–11:00 · Cấp 1/2»
                    var slot = request.IsDayOff ? "Xin nghỉ" : ScheduleNotifyText.Slot(result?.Shift);
                    if (isDrop) slot = $"Xin bỏ {ScheduleNotifyText.ShiftName(replaceShift) ?? "ca"}";
                    else if (replaceShift != null) slot = $"Đổi {ScheduleNotifyText.ShiftName(replaceShift)} → {slot}";
                    await notificationService.CreateAndSendToUsersAsync(
                        firstApprover, NotificationType.ApprovalRequired,
                        "Cần duyệt đăng ký lịch",
                        $"{employeeName} · {ScheduleNotifyText.Day(request.Date)} · {slot}" +
                        (approvalLevels > 1 ? $" · Cấp 1/{approvalLevels}" : ""),
                        relatedEntityId: created.Id, relatedEntityType: "ScheduleRegistration",
                        fromUserId: employee.ApplicationUserId, categoryCode: "shift",
                        storeId: request.StoreId);
                }
            }
            catch { /* Notification failure should not affect main operation */ }

            return AppResponse<ScheduleRegistrationDto>.Success(result!.Adapt<ScheduleRegistrationDto>());
        }
        catch (Exception ex)
        {
            logger.LogError(ex, "CreateScheduleRegistration failed for {EmployeeUserId}, store {StoreId}", request.EmployeeUserId, request.StoreId);
            return AppResponse<ScheduleRegistrationDto>.Error(UserErrorText.For(ex, "Máy chủ chưa gửi xong đăng ký lịch. Tải lại danh sách, chưa thấy đăng ký thì gửi lại."));
        }
    }
}

// Delete Schedule Registration Command (only pending registrations)
public record DeleteScheduleRegistrationCommand(
    Guid StoreId,
    Guid RegistrationId,
    Guid? CallerUserId = null,
    bool CallerIsManager = true) : ICommand<AppResponse<bool>>;

public class DeleteScheduleRegistrationHandler(
    IRepository<ScheduleRegistration> registrationRepository,
    IRepository<ScheduleApprovalRecord> scheduleApprovalRecordRepository,
    IRepository<WorkSchedule> workScheduleRepository,
    IRepository<Employee> employeeRepository,
    ISystemNotificationService notificationService,
    IAttendanceService attendanceService,
    ILogger<DeleteScheduleRegistrationHandler> logger
) : ICommandHandler<DeleteScheduleRegistrationCommand, AppResponse<bool>>
{
    public async Task<AppResponse<bool>> Handle(DeleteScheduleRegistrationCommand request, CancellationToken cancellationToken)
    {
        try
        {
            var registration = await registrationRepository.GetSingleAsync(
                filter: r => r.Id == request.RegistrationId && r.StoreId == request.StoreId,
                cancellationToken: cancellationToken);

            if (registration == null)
            {
                return AppResponse<bool>.Error("Không tìm thấy đăng ký");
            }

            var registrationDate = registration.Date;
            var registrationWasApproved = registration.Status == ScheduleRegistrationStatus.Approved;
            var registrationIsDayOff = registration.IsDayOff;
            var employee = await employeeRepository.GetSingleAsync(
                filter: e => e.Id == registration.EmployeeUserId && e.StoreId == request.StoreId,
                cancellationToken: cancellationToken);

            // Nhân viên chỉ được xóa phiếu chờ duyệt của chính mình; xóa phiếu đã xử lý là việc của quản lý.
            if (!request.CallerIsManager)
            {
                if (employee?.ApplicationUserId == null || employee.ApplicationUserId != request.CallerUserId)
                    return AppResponse<bool>.Error("Bạn chỉ được xóa đăng ký của chính mình");
                if (registration.Status != ScheduleRegistrationStatus.Pending)
                    return AppResponse<bool>.Error("Đăng ký đã được xử lý, không thể xóa");
            }

            // Đã duyệt → gỡ lịch do phiếu tạo (không đụng lịch quản lý đã xếp sẵn).
            if (registration.Status == ScheduleRegistrationStatus.Approved)
            {
                await RegistrationScheduleCleanup.RemoveAppliedScheduleAsync(
                    registration, request.StoreId, workScheduleRepository, cancellationToken);
                // Lịch đổi sau khi nhân viên đã chấm → tính lại đi trễ / về sớm như sửa lịch trực tiếp.
                await SchedulePenaltyRecalc.RunAsync(attendanceService, request.StoreId,
                    [(registration.EmployeeUserId, registration.Date)], cancellationToken);
            }

            var approvalRecords = await scheduleApprovalRecordRepository.GetAllAsync(
                r => r.ScheduleRegistrationId == registration.Id,
                cancellationToken: cancellationToken);
            foreach (var ar in approvalRecords)
                await scheduleApprovalRecordRepository.DeleteAsync(ar, cancellationToken);

            await registrationRepository.DeleteAsync(registration, cancellationToken);

            // Notify employee about registration deletion
            try
            {
                // Nhân viên tự xóa phiếu của mình thì không cần báo lại cho chính họ.
                if (employee?.ApplicationUserId.HasValue == true
                    && employee.ApplicationUserId != request.CallerUserId)
                {
                    // «Đăng ký lịch 12/11 đã bị xóa» / «Lê Thị Hoa: Ca đã xếp từ đăng ký này cũng được gỡ khỏi lịch»
                    var detail = registrationWasApproved
                        ? registrationIsDayOff
                            ? "Ngày nghỉ đã duyệt cũng được gỡ khỏi lịch"
                            : "Ca đã xếp từ đăng ký này cũng được gỡ khỏi lịch"
                        : "Bạn có thể đăng ký lại nếu cần";
                    await notificationService.CreateAndSendAsync(
                        targetUserId: employee.ApplicationUserId.Value,
                        type: NotificationType.Warning,
                        title: $"Đăng ký lịch {ScheduleNotifyText.Day(registrationDate)} đã bị xóa",
                        message: detail,
                        relatedUrl: ScheduleNotifyText.Link(registrationDate),
                        relatedEntityType: "WorkSchedule",
                        fromUserId: request.CallerUserId,
                        categoryCode: "shift",
                        storeId: request.StoreId);
                }
            }
            catch { /* Don't fail delete if notification fails */ }

            return AppResponse<bool>.Success(true);
        }
        catch (Exception ex)
        {
            logger.LogError(ex, "DeleteScheduleRegistration failed for {RegistrationId}, store {StoreId}", request.RegistrationId, request.StoreId);
            return AppResponse<bool>.Error(UserErrorText.For(ex, "Máy chủ chưa xóa xong đăng ký lịch. Tải lại danh sách rồi xóa lại nếu vẫn còn."));
        }
    }
}

// Approve Schedule Registration Command
public record ApproveScheduleRegistrationCommand(
    Guid StoreId,
    Guid RequestId,
    Guid ApprovedById,
    bool IsApproved,
    string? RejectionReason) : ICommand<AppResponse<ScheduleRegistrationDto>>;

public class ApproveScheduleRegistrationHandler(
    IRepository<ScheduleRegistration> registrationRepository,
    IRepository<ScheduleApprovalRecord> scheduleApprovalRecordRepository,
    IRepository<WorkSchedule> workScheduleRepository,
    IRepository<ShiftStaffingQuota> staffingQuotaRepository,
    IRepository<Employee> employeeRepository,
    UserManager<ApplicationUser> userManager,
    ISystemNotificationService notificationService,
    INotificationTargetResolver targetResolver,
    IRepository<ShiftTemplate> shiftRepository,
    IAttendanceService attendanceService,
    IRepository<Leave> leaveRepository,
    ILogger<ApproveScheduleRegistrationHandler> logger
) : ICommandHandler<ApproveScheduleRegistrationCommand, AppResponse<ScheduleRegistrationDto>>
{
    /// <summary>Tên ca bị thay của phiếu đổi ca đang duyệt (để báo «Đổi Ca Sáng → Ca Chiều …»).</summary>
    private string? _replaceName;

    public async Task<AppResponse<ScheduleRegistrationDto>> Handle(ApproveScheduleRegistrationCommand request, CancellationToken cancellationToken)
    {
        try
        {
            var registration = await registrationRepository.GetSingleAsync(
                filter: r => r.Id == request.RequestId && r.StoreId == request.StoreId,
                includeProperties: [
                    nameof(ScheduleRegistration.Employee),
                    nameof(ScheduleRegistration.Shift),
                    nameof(ScheduleRegistration.ApprovedBy)
                ],
                cancellationToken: cancellationToken);

            if (registration == null)
                return AppResponse<ScheduleRegistrationDto>.Error("Không tìm thấy đăng ký");
            // Update() gắn cả đồ thị: người duyệt cũ (phiếu đã hoàn duyệt rồi duyệt lại) thắng ApprovedById mới.
            registration.ApprovedBy = null;

            if (registration.Status != ScheduleRegistrationStatus.Pending)
                return AppResponse<ScheduleRegistrationDto>.Error("Đăng ký này đã được xử lý");

            if (registration.ReplaceShiftId is Guid replacedId)
                _replaceName = ScheduleNotifyText.ShiftName(await shiftRepository.GetSingleAsync(
                    t => t.Id == replacedId, cancellationToken: cancellationToken));

            var allRecords = (await scheduleApprovalRecordRepository.GetAllAsync(
                r => r.ScheduleRegistrationId == request.RequestId,
                cancellationToken: cancellationToken))
                .OrderBy(r => r.StepOrder).ToList();

            var currentRecord = allRecords.FirstOrDefault(r => r.Status == ApprovalStatus.Pending);

            if (allRecords.Count == 0)
            {
                currentRecord = new ScheduleApprovalRecord
                {
                    ScheduleRegistrationId = request.RequestId,
                    StepOrder = 1,
                    StepName = "Phê duyệt",
                    AssignedUserId = request.ApprovedById,
                    Status = ApprovalStatus.Pending,
                    StoreId = request.StoreId
                };
                await scheduleApprovalRecordRepository.AddAsync(currentRecord, cancellationToken);
                allRecords.Add(currentRecord);
                registration.TotalApprovalLevels = Math.Max(1, registration.TotalApprovalLevels);
            }

            var approver = await userManager.FindByIdAsync(request.ApprovedById.ToString());
            var canApproveAsStoreManager = IsStoreScheduleApproverRole(approver?.Role);

            // Không tự duyệt phiếu của chính mình (Admin/SuperAdmin là ngoại lệ vì có thể không có cấp trên).
            var isOwnRequest = registration.Employee?.ApplicationUserId == request.ApprovedById;
            var isTopAdmin = approver?.Role != null
                && (approver.Role.Equals(nameof(Roles.Admin), StringComparison.OrdinalIgnoreCase)
                    || approver.Role.Equals(nameof(Roles.SuperAdmin), StringComparison.OrdinalIgnoreCase));
            if (isOwnRequest && !isTopAdmin)
                return AppResponse<ScheduleRegistrationDto>.Error("Bạn không thể tự duyệt đăng ký lịch của chính mình");

            // Bản ghi mồ côi: mọi bước đã Approved nhưng phiếu vẫn Pending (Apply lịch lần trước bị lỗi).
            if (currentRecord == null
                && request.IsApproved
                && allRecords.Count > 0
                && allRecords.All(r => r.Status == ApprovalStatus.Approved))
            {
                if (!canApproveAsStoreManager)
                    return AppResponse<ScheduleRegistrationDto>.Error("Bạn không có quyền hoàn tất yêu cầu này");

                var quotaErrorOrphan = await ScheduleStaffingQuotaHelper.GetQuotaExceededMessageAsync(
                    staffingQuotaRepository, workScheduleRepository, registrationRepository,
                    employeeRepository, registration, request.StoreId, cancellationToken);
                if (quotaErrorOrphan != null)
                    return AppResponse<ScheduleRegistrationDto>.Error(quotaErrorOrphan);

                await ApplyApprovedScheduleAsync(registration, request.StoreId, workScheduleRepository, shiftRepository, cancellationToken);
                await SchedulePenaltyRecalc.RunAsync(attendanceService, request.StoreId,
                    [(registration.EmployeeUserId, registration.Date)], cancellationToken);
                registration.Status = ScheduleRegistrationStatus.Approved;
                registration.ApprovedById = request.ApprovedById;
                registration.ApprovedDate = DateTime.UtcNow;
                registration.RejectionReason = null;
                registration.CurrentApprovalStep = allRecords.Max(r => r.StepOrder);
                await registrationRepository.UpdateAsync(registration, cancellationToken);
                return await ReloadRegistrationDtoAsync(
                    registrationRepository, registration.Id, request.StoreId, cancellationToken);
            }

            if (currentRecord == null)
                return AppResponse<ScheduleRegistrationDto>.Error("Không còn bước duyệt nào cần xử lý");

            // Màn Duyệt lịch: QL/GĐ được duyệt hàng đợi cửa hàng, không chỉ người được gán chuỗi.
            // AssignedUserId null (không có QL trực tiếp / Admin) → bất kỳ QL cửa hàng cũng duyệt được.
            var isAssigned = !currentRecord.AssignedUserId.HasValue
                             || currentRecord.AssignedUserId == request.ApprovedById;
            if (!canApproveAsStoreManager && !isAssigned)
                return AppResponse<ScheduleRegistrationDto>.Error("Bạn không có quyền duyệt bước này");
            // Duyệt nhiều cấp: một quản lý bấm duyệt 2 lần là xong cả 2 cấp. Cấp sau phải là người khác (trừ Admin).
            if (request.IsApproved && approver?.Role is not ("Admin" or "SuperAdmin")
                && allRecords.Any(r => r.Status == ApprovalStatus.Approved && r.ActualUserId == request.ApprovedById))
                return AppResponse<ScheduleRegistrationDto>.Error("Bạn đã duyệt một cấp của phiếu này — cấp tiếp theo cần người khác duyệt");

            if (!request.IsApproved)
            {
                currentRecord.ActualUserId = request.ApprovedById;
                currentRecord.ActualUserName = approver?.FullName ?? approver?.Email;
                currentRecord.Status = ApprovalStatus.Rejected;
                currentRecord.Note = request.RejectionReason;
                currentRecord.ActionDate = DateTime.UtcNow;
                await scheduleApprovalRecordRepository.UpdateAsync(currentRecord, cancellationToken);

                registration.Status = ScheduleRegistrationStatus.Rejected;
                registration.ApprovedById = request.ApprovedById;
                registration.ApprovedDate = DateTime.UtcNow;
                registration.RejectionReason = request.RejectionReason;
                registration.CurrentApprovalStep = currentRecord.StepOrder;
                await registrationRepository.UpdateAsync(registration, cancellationToken);

                try
                {
                    if (registration.Employee?.ApplicationUserId.HasValue == true)
                    {
                        // «Đăng ký lịch 12/11 bị từ chối» / «Ca Sáng 07:00–11:00 · Lý do: Đủ người · Cấp 1/2»
                        var parts = new List<string> { RegistrationSlot(registration) };
                        if (!string.IsNullOrWhiteSpace(request.RejectionReason))
                            parts.Add($"Lý do: {request.RejectionReason.Trim()}");
                        if (registration.TotalApprovalLevels > 1)
                            parts.Add($"Cấp {currentRecord.StepOrder}/{registration.TotalApprovalLevels}");
                        await notificationService.CreateAndSendAsync(
                            registration.Employee.ApplicationUserId.Value, NotificationType.Warning,
                            $"Đăng ký lịch {ScheduleNotifyText.Day(registration.Date)} bị từ chối",
                            string.Join(" · ", parts),
                            relatedUrl: ScheduleNotifyText.Link(registration.Date), relatedEntityId: registration.Id, relatedEntityType: "ScheduleRegistration",
                            fromUserId: request.ApprovedById, categoryCode: "shift", storeId: request.StoreId);
                    }
                }
                catch { }

                return AppResponse<ScheduleRegistrationDto>.Success(registration.Adapt<ScheduleRegistrationDto>());
            }

            var nextPending = allRecords.FirstOrDefault(r =>
                r.StepOrder > currentRecord.StepOrder && r.Status == ApprovalStatus.Pending);
            if (nextPending == null)
            {
                // Từ lúc đăng ký tới lúc duyệt: nhân viên có thể đã nghỉ việc hoặc được duyệt nghỉ phép ngày đó.
                if (!registration.IsDayOff && registration.ShiftId.HasValue && registration.Employee is { } applicant
                    && await ScheduleEligibility.ErrorAsync(leaveRepository, request.StoreId, applicant,
                        registration.Date, registration.ShiftId, cancellationToken) is { } notEligible)
                    return AppResponse<ScheduleRegistrationDto>.Error(notEligible);

                var quotaError = await ScheduleStaffingQuotaHelper.GetQuotaExceededMessageAsync(
                    staffingQuotaRepository, workScheduleRepository, registrationRepository,
                    employeeRepository, registration, request.StoreId, cancellationToken);
                if (quotaError != null)
                    return AppResponse<ScheduleRegistrationDto>.Error(quotaError);

                // Ghi lịch trước khi đánh dấu bước duyệt — nếu Apply lỗi, phiếu vẫn Pending để duyệt lại.
                await ApplyApprovedScheduleAsync(registration, request.StoreId, workScheduleRepository, shiftRepository, cancellationToken);
                // Duyệt sau khi nhân viên đã chấm công hôm nay → tính lại phạt theo lịch mới.
                await SchedulePenaltyRecalc.RunAsync(attendanceService, request.StoreId,
                    [(registration.EmployeeUserId, registration.Date)], cancellationToken);
            }

            currentRecord.ActualUserId = request.ApprovedById;
            currentRecord.ActualUserName = approver?.FullName ?? approver?.Email;
            currentRecord.Status = ApprovalStatus.Approved;
            currentRecord.Note = "Đã phê duyệt";
            currentRecord.ActionDate = DateTime.UtcNow;
            await scheduleApprovalRecordRepository.UpdateAsync(currentRecord, cancellationToken);

            registration.CurrentApprovalStep = currentRecord.StepOrder;

            if (nextPending == null)
            {
                registration.Status = ScheduleRegistrationStatus.Approved;
                registration.ApprovedById = request.ApprovedById;
                registration.ApprovedDate = DateTime.UtcNow;
                registration.RejectionReason = null;

                await registrationRepository.UpdateAsync(registration, cancellationToken);

                try
                {
                    if (registration.Employee?.ApplicationUserId.HasValue == true)
                    {
                        // «Đăng ký lịch 12/11 đã duyệt» / «Lê Thị Hoa: Ca Sáng 07:00–11:00 · Đã vào lịch»
                        await notificationService.CreateAndSendAsync(
                            registration.Employee.ApplicationUserId.Value, NotificationType.Success,
                            $"Đăng ký lịch {ScheduleNotifyText.Day(registration.Date)} đã duyệt",
                            registration.TotalApprovalLevels > 1
                                ? $"{RegistrationSlot(registration)} · Đã vào lịch (duyệt đủ {registration.TotalApprovalLevels} cấp)"
                                : $"{RegistrationSlot(registration)} · Đã vào lịch",
                            relatedUrl: ScheduleNotifyText.Link(registration.Date), relatedEntityId: registration.Id, relatedEntityType: "ScheduleRegistration",
                            fromUserId: request.ApprovedById, categoryCode: "shift", storeId: request.StoreId);
                    }
                }
                catch { }
            }
            else
            {
                await registrationRepository.UpdateAsync(registration, cancellationToken);

                try
                {
                    var nextApprovers = await targetResolver.NextApproversAsync(nextPending.AssignedUserId,
                        new RequestRouteQuery(request.StoreId, registration.EmployeeUserId, registration.Employee?.ApplicationUserId,
                            ApproveModules: ["ScheduleApproval", "WorkSchedule"]), cancellationToken);
                    if (nextApprovers.Count > 0)
                    {
                        // Người gửi = NV xin (không phải người duyệt trước — formatter đưa tên người gửi lên đầu).
                        // «Cần duyệt đăng ký lịch» / «Nguyễn Văn An · 12/11 · Ca Sáng 07:00–11:00 · Cấp 2/2 · Lê Thị Hoa đã duyệt cấp 1»
                        var approverName = NotificationPushFormatter.FormatUserDisplayName(approver);
                        var body = $"{ScheduleNotifyText.EmployeeName(registration.Employee)} · {ScheduleNotifyText.Day(registration.Date)} · " +
                                   $"{RegistrationSlot(registration)} · Cấp {nextPending.StepOrder}/{registration.TotalApprovalLevels}";
                        if (!string.IsNullOrWhiteSpace(approverName))
                            body += $" · {approverName} đã duyệt cấp {currentRecord.StepOrder}";
                        await notificationService.CreateAndSendToUsersAsync(
                            nextApprovers, NotificationType.ApprovalRequired,
                            "Cần duyệt đăng ký lịch",
                            body,
                            relatedEntityId: registration.Id, relatedEntityType: "ScheduleRegistration",
                            fromUserId: registration.Employee?.ApplicationUserId, categoryCode: "shift", storeId: request.StoreId);
                    }

                    if (registration.Employee?.ApplicationUserId.HasValue == true)
                    {
                        // «Đăng ký lịch 12/11: xong cấp 1/2» / «Lê Thị Hoa: Ca Sáng 07:00–11:00 · Chờ duyệt cấp 2»
                        await notificationService.CreateAndSendAsync(
                            registration.Employee.ApplicationUserId.Value, NotificationType.Info,
                            $"Đăng ký lịch {ScheduleNotifyText.Day(registration.Date)}: xong cấp {currentRecord.StepOrder}/{registration.TotalApprovalLevels}",
                            $"{RegistrationSlot(registration)} · Chờ duyệt cấp {nextPending.StepOrder}",
                            relatedUrl: ScheduleNotifyText.Link(registration.Date), relatedEntityId: registration.Id, relatedEntityType: "ScheduleRegistration",
                            fromUserId: request.ApprovedById, categoryCode: "shift", storeId: request.StoreId);
                    }
                }
                catch { }
            }

            return await ReloadRegistrationDtoAsync(
                registrationRepository, registration.Id, request.StoreId, cancellationToken);
        }
        catch (Exception ex)
        {
            logger.LogError(ex, "ApproveScheduleRegistration failed for {RequestId}, store {StoreId}", request.RequestId, request.StoreId);
            return AppResponse<ScheduleRegistrationDto>.Error(UserErrorText.For(ex, "Máy chủ chưa ghi xong lần duyệt này. Tải lại danh sách xem trạng thái rồi duyệt lại nếu cần."));
        }
    }

    /// <summary>«Ca Sáng 07:00–11:00» / «Ngày nghỉ» cho thông báo duyệt đăng ký lịch.</summary>
    private string RegistrationSlot(ScheduleRegistration registration) =>
        registration.IsDayOff ? "Ngày nghỉ"
        : registration.ShiftId == null && registration.ReplaceShiftId != null ? $"Bỏ {_replaceName ?? "ca"}"
        : _replaceName != null ? $"Đổi {_replaceName} → {ScheduleNotifyText.Slot(registration.Shift)}"
        : ScheduleNotifyText.Slot(registration.Shift);

    /// <summary>Cùng tập vai trò policy AtLeastManager — màn Duyệt lịch là hàng đợi cửa hàng.</summary>
    private static bool IsStoreScheduleApproverRole(string? role)
    {
        if (string.IsNullOrWhiteSpace(role))
            return false;
        return role.Equals(nameof(Roles.Admin), StringComparison.OrdinalIgnoreCase)
            || role.Equals(nameof(Roles.SuperAdmin), StringComparison.OrdinalIgnoreCase)
            || role.Equals(nameof(Roles.Director), StringComparison.OrdinalIgnoreCase)
            || role.Equals(nameof(Roles.Manager), StringComparison.OrdinalIgnoreCase)
            || role.Equals(nameof(Roles.DepartmentHead), StringComparison.OrdinalIgnoreCase)
            || role.Equals(nameof(Roles.Agent), StringComparison.OrdinalIgnoreCase);
    }

    private static async Task<AppResponse<ScheduleRegistrationDto>> ReloadRegistrationDtoAsync(
        IRepository<ScheduleRegistration> registrationRepository,
        Guid registrationId,
        Guid storeId,
        CancellationToken cancellationToken)
    {
        var refreshed = await registrationRepository.GetSingleAsync(
            filter: r => r.Id == registrationId && r.StoreId == storeId,
            includeProperties: [
                nameof(ScheduleRegistration.Employee),
                nameof(ScheduleRegistration.Shift),
                nameof(ScheduleRegistration.ApprovalRecords)
            ],
            cancellationToken: cancellationToken);

        return AppResponse<ScheduleRegistrationDto>.Success(refreshed!.Adapt<ScheduleRegistrationDto>());
    }

    internal static async Task ApplyApprovedScheduleAsync(
        ScheduleRegistration registration,
        Guid storeId,
        IRepository<WorkSchedule> workScheduleRepository,
        IRepository<ShiftTemplate> shiftRepository,
        CancellationToken cancellationToken)
    {
        var dayStart = registration.Date.Date;
        var dayEnd = dayStart.AddDays(1);
        var daySchedules = await workScheduleRepository.GetAllAsync(
            ws => ws.EmployeeUserId == registration.EmployeeUserId
                  && ws.Date >= dayStart && ws.Date < dayEnd
                  && ws.StoreId == storeId,
            cancellationToken: cancellationToken);

        if (registration.IsDayOff && daySchedules.Any(ws => !ws.IsDayOff && ws.ShiftId != null))
            throw new InvalidOperationException(
                "Nhân viên đã được xếp ca trong ngày này — hãy gỡ ca trên lịch trước khi duyệt đăng ký nghỉ");
        if (!registration.IsDayOff && daySchedules.Any(ws => ws.IsDayOff))
            throw new InvalidOperationException(
                "Nhân viên đang được đánh dấu nghỉ trong ngày này — hãy gỡ ngày nghỉ trước khi duyệt đăng ký ca");

        // Phiếu đổi ca: dòng lịch của ca bị thay (null nếu quản lý đã gỡ ca đó → duyệt như đăng ký thêm ca).
        var replaced = registration.ReplaceShiftId is Guid rid && !registration.IsDayOff
            ? daySchedules.FirstOrDefault(ws => !ws.IsDayOff && ws.ShiftId == rid)
            : null;

        // Ca mới không được chồng giờ các ca còn giữ trong ngày (trừ ca bị thay).
        if (!registration.IsDayOff && registration.ShiftId is Guid newId
            && daySchedules.Any(ws => !ws.IsDayOff && ws.ShiftId != null && ws != replaced && ws.ShiftId != newId))
        {
            var templates = (await shiftRepository.GetAllAsync(t => t.StoreId == storeId, cancellationToken: cancellationToken))
                .ToDictionary(t => t.Id);
            if (templates.TryGetValue(newId, out var newShift))
            {
                var overlap = WorkScheduleDuplicateHelper.OverlapError(
                    daySchedules.Where(ws => !ws.IsDayOff && ws != replaced).Select(ws => ws.ShiftId), newShift, templates);
                if (overlap != null)
                    throw new InvalidOperationException(overlap);
            }
        }

        // Xin bỏ ca: gỡ dòng lịch ca đó (đã gỡ sẵn thì thôi); hoàn duyệt / xóa phiếu xếp lại ca.
        if (!registration.IsDayOff && registration.ShiftId == null && registration.ReplaceShiftId != null)
        {
            if (replaced != null)
                await workScheduleRepository.DeleteAsync(replaced, cancellationToken);
            registration.AppliedWorkScheduleId = replaced?.Id;
            registration.AppliedCreatedNewSchedule = false;
            return;
        }

        // Đổi ca: dòng lịch ca cũ chuyển thành ca mới (không cộng thêm ca); hoàn duyệt / xóa phiếu trả lại ca cũ.
        if (replaced != null)
        {
            if (daySchedules.Any(ws => !ws.IsDayOff && ws.ShiftId == registration.ShiftId))
                throw new InvalidOperationException(
                    "Nhân viên đã có ca mới trong ngày — chỉ cần gỡ ca cũ trên lịch, không cần duyệt đổi ca");
            // Giờ riêng của ca cũ (07:30–11:00) không theo sang ca mới — trước đây «Ca Chiều 07:30–11:00».
            if (replaced.ShiftId != registration.ShiftId) { replaced.StartTime = null; replaced.EndTime = null; }
            replaced.ShiftId = registration.ShiftId;
            replaced.Shift = null;
            replaced.Note = registration.Note ?? replaced.Note;
            await workScheduleRepository.UpdateAsync(replaced, cancellationToken);
            registration.AppliedWorkScheduleId = replaced.Id;
            registration.AppliedCreatedNewSchedule = false;
            return;
        }

        var existingSchedule = daySchedules.FirstOrDefault(ws =>
            WorkScheduleDuplicateHelper.ConflictsWith(
                ws, registration.EmployeeUserId, registration.Date, registration.ShiftId, registration.IsDayOff));

        if (existingSchedule != null)
        {
            if (existingSchedule.ShiftId != registration.ShiftId || registration.IsDayOff)
            {
                existingSchedule.StartTime = null;
                existingSchedule.EndTime = null;
            }
            existingSchedule.ShiftId = registration.ShiftId;
            existingSchedule.Shift = null;
            existingSchedule.IsDayOff = registration.IsDayOff;
            existingSchedule.Note = registration.Note;
            await workScheduleRepository.UpdateAsync(existingSchedule, cancellationToken);
            registration.AppliedWorkScheduleId = existingSchedule.Id;
            registration.AppliedCreatedNewSchedule = false;
        }
        else
        {
            var workSchedule = new WorkSchedule
            {
                StoreId = storeId,
                EmployeeUserId = registration.EmployeeUserId,
                ShiftId = registration.ShiftId,
                Date = registration.Date,
                IsDayOff = registration.IsDayOff,
                Note = registration.Note
            };
            var created = await workScheduleRepository.AddAsync(workSchedule, cancellationToken);
            registration.AppliedWorkScheduleId = created.Id;
            registration.AppliedCreatedNewSchedule = true;
        }
    }
}

// Undo Schedule Registration Approval Command
public record UndoScheduleRegistrationApprovalCommand(
    Guid StoreId,
    Guid RegistrationId) : ICommand<AppResponse<bool>>;

public class UndoScheduleRegistrationApprovalHandler(
    IRepository<ScheduleRegistration> registrationRepository,
    IRepository<ScheduleApprovalRecord> scheduleApprovalRecordRepository,
    IRepository<WorkSchedule> workScheduleRepository,
    IRepository<Employee> employeeRepository,
    ISystemNotificationService notificationService,
    IAttendanceService attendanceService,
    ILogger<UndoScheduleRegistrationApprovalHandler> logger
) : ICommandHandler<UndoScheduleRegistrationApprovalCommand, AppResponse<bool>>
{
    public async Task<AppResponse<bool>> Handle(UndoScheduleRegistrationApprovalCommand request, CancellationToken cancellationToken)
    {
        try
        {
            var registration = await registrationRepository.GetSingleAsync(
                filter: r => r.Id == request.RegistrationId && r.StoreId == request.StoreId,
                cancellationToken: cancellationToken);

            if (registration == null)
            {
                return AppResponse<bool>.Error("Không tìm thấy đăng ký");
            }

            if (registration.Status == ScheduleRegistrationStatus.Pending)
            {
                return AppResponse<bool>.Error("Đăng ký đang ở trạng thái chờ duyệt");
            }

            var wasApproved = registration.Status == ScheduleRegistrationStatus.Approved;
            // Gỡ lịch trước khi xóa dấu vết dòng lịch đã ghi.
            if (wasApproved)
            {
                await RegistrationScheduleCleanup.RemoveAppliedScheduleAsync(
                    registration, request.StoreId, workScheduleRepository, cancellationToken);
                await SchedulePenaltyRecalc.RunAsync(attendanceService, request.StoreId,
                    [(registration.EmployeeUserId, registration.Date)], cancellationToken);
            }
            registration.AppliedWorkScheduleId = null;
            registration.AppliedCreatedNewSchedule = false;

            registration.Status = ScheduleRegistrationStatus.Pending;
            registration.ApprovedById = null;
            registration.ApprovedDate = null;
            registration.RejectionReason = null;
            registration.CurrentApprovalStep = 0;
            registration.UpdatedAt = DateTime.UtcNow;
            await registrationRepository.UpdateAsync(registration, cancellationToken);

            var approvalRecords = (await scheduleApprovalRecordRepository.GetAllAsync(
                r => r.ScheduleRegistrationId == registration.Id,
                cancellationToken: cancellationToken))
                .OrderBy(r => r.StepOrder).ToList();
            foreach (var ar in approvalRecords)
            {
                ar.Status = ApprovalStatus.Pending;
                ar.ActualUserId = null;
                ar.ActualUserName = null;
                ar.Note = null;
                ar.ActionDate = null;
                await scheduleApprovalRecordRepository.UpdateAsync(ar, cancellationToken);
            }

            try
            {
                var employee = await employeeRepository.GetSingleAsync(
                    filter: e => e.Id == registration.EmployeeUserId,
                    cancellationToken: cancellationToken);
                if (employee?.ApplicationUserId.HasValue == true)
                {
                    await notificationService.CreateAndSendAsync(
                        employee.ApplicationUserId.Value, NotificationType.Warning,
                        $"Đăng ký lịch {ScheduleNotifyText.Day(registration.Date)} quay lại chờ duyệt",
                        wasApproved
                            ? "Ca đã xếp từ đăng ký này được gỡ khỏi lịch, chờ duyệt lại"
                            : "Kết quả duyệt trước đã hủy, chờ duyệt lại",
                        relatedUrl: ScheduleNotifyText.Link(registration.Date), relatedEntityId: registration.Id, relatedEntityType: "ScheduleRegistration",
                        categoryCode: "shift", storeId: request.StoreId);
                }
            }
            catch { /* Notification failure should not affect main operation */ }

            return AppResponse<bool>.Success(true);
        }
        catch (Exception ex)
        {
            logger.LogError(ex, "UndoScheduleRegistrationApproval failed for {RegistrationId}, store {StoreId}", request.RegistrationId, request.StoreId);
            return AppResponse<bool>.Error(UserErrorText.For(ex, "Máy chủ chưa hoàn duyệt xong. Tải lại danh sách xem trạng thái rồi thử lại."));
        }
    }
}

// ══════════════════════════════════════════════
// Send Schedule Reminder to employees who haven't registered
// ══════════════════════════════════════════════
public record SendScheduleReminderCommand(
    Guid StoreId, Guid FromUserId,
    DateTime FromDate, DateTime ToDate,
    string? Department,
    // Nhân viên người gửi quản lý (null = cả cửa hàng).
    IReadOnlyCollection<Guid>? VisibleEmployeeIds = null) : ICommand<AppResponse<int>>;

public class SendScheduleReminderHandler(
    IRepository<Employee> employeeRepository,
    IRepository<ScheduleRegistration> registrationRepository,
    IRepository<WorkSchedule> workScheduleRepository,
    ISystemNotificationService notificationService,
    ILogger<SendScheduleReminderHandler> logger
) : ICommandHandler<SendScheduleReminderCommand, AppResponse<int>>
{
    public async Task<AppResponse<int>> Handle(SendScheduleReminderCommand request, CancellationToken cancellationToken)
    {
        try
        {
            var employees = await employeeRepository.GetAllAsync(
                e => e.StoreId == request.StoreId && e.ApplicationUserId.HasValue
                     && (request.Department == null || e.Department == request.Department),
                cancellationToken: cancellationToken);

            var registeredEmployeeIds = new HashSet<Guid>();
            var registrations = await registrationRepository.GetAllAsync(
                // Phiếu bị từ chối = vẫn chưa có lịch, phải nhắc lại.
                r => r.StoreId == request.StoreId && r.Status != ScheduleRegistrationStatus.Rejected
                     && r.Date >= request.FromDate.Date && r.Date <= request.ToDate.Date,
                cancellationToken: cancellationToken);
            foreach (var r in registrations) registeredEmployeeIds.Add(r.EmployeeUserId);

            var schedules = await workScheduleRepository.GetAllAsync(
                s => s.StoreId == request.StoreId
                     && s.Date >= request.FromDate.Date && s.Date <= request.ToDate.Date,
                cancellationToken: cancellationToken);
            foreach (var s in schedules) registeredEmployeeIds.Add(s.EmployeeUserId);

            var unregistered = employees.Where(e =>
                (request.VisibleEmployeeIds == null || request.VisibleEmployeeIds.Contains(e.Id))
                && !ScheduleEligibility.HasLeft(e, request.FromDate)
                && !registeredEmployeeIds.Contains(e.ApplicationUserId!.Value)
                && !registeredEmployeeIds.Contains(e.Id)).ToList();

            if (unregistered.Count == 0)
                return AppResponse<int>.Success(0);

            var userIds = unregistered
                .Where(e => e.ApplicationUserId.HasValue)
                .Select(e => e.ApplicationUserId!.Value).ToList();

            await notificationService.CreateAndSendToUsersAsync(
                userIds, NotificationType.Warning,
                $"Nhắc đăng ký lịch {ScheduleNotifyText.Range(request.FromDate, request.ToDate)}",
                "Bạn chưa đăng ký lịch làm việc · Chạm để đăng ký",
                relatedUrl: ScheduleNotifyText.Link(request.FromDate, request.ToDate), relatedEntityType: "WorkSchedule",
                categoryCode: "shift", storeId: request.StoreId,
                fromUserId: request.FromUserId);

            return AppResponse<int>.Success(unregistered.Count);
        }
        catch (Exception ex)
        {
            logger.LogError(ex, "SendScheduleReminder failed for store {StoreId}", request.StoreId);
            return AppResponse<int>.Error(UserErrorText.For(ex, "Máy chủ chưa gửi được lời nhắc đăng ký lịch. Thử lại sau ít phút."));
        }
    }
}

// ══════════════════════════════════════════════
// Request Shift Coverage - notify employees to register for a specific shift
// ══════════════════════════════════════════════
public record RequestShiftCoverageCommand(
    Guid StoreId, Guid FromUserId,
    Guid ShiftTemplateId, DateTime Date,
    string? Department, string? Message,
    IReadOnlyCollection<Guid>? VisibleEmployeeIds = null) : ICommand<AppResponse<int>>;

public class RequestShiftCoverageHandler(
    IRepository<Employee> employeeRepository,
    IRepository<ShiftTemplate> shiftRepository,
    IRepository<WorkSchedule> workScheduleRepository,
    ISystemNotificationService notificationService,
    IRepository<Leave> leaveRepository,
    ILogger<RequestShiftCoverageHandler> logger
) : ICommandHandler<RequestShiftCoverageCommand, AppResponse<int>>
{
    public async Task<AppResponse<int>> Handle(RequestShiftCoverageCommand request, CancellationToken cancellationToken)
    {
        try
        {
            var shift = await shiftRepository.GetSingleAsync(
                s => s.Id == request.ShiftTemplateId && s.StoreId == request.StoreId,
                cancellationToken: cancellationToken);
            if (shift == null) return AppResponse<int>.Error("Không tìm thấy ca làm việc — hãy tải lại danh sách ca");

            // Chỉ hỏi người nhận được ca: chưa có ca này, không trùng giờ ca khác, không nghỉ phép / ngày nghỉ, còn làm việc.
            var dayRows = (await workScheduleRepository.GetAllAsync(
                s => s.StoreId == request.StoreId && s.Date.Date == request.Date.Date,
                cancellationToken: cancellationToken)).ToLookup(s => s.EmployeeUserId);
            var templates = (await shiftRepository.GetAllAsync(
                t => t.StoreId == request.StoreId, cancellationToken: cancellationToken)).ToDictionary(t => t.Id);
            var leaves = await ScheduleEligibility.ApprovedLeavesAsync(
                leaveRepository, request.StoreId, request.Date, request.Date, cancellationToken);

            var employees = await employeeRepository.GetAllAsync(
                e => e.StoreId == request.StoreId && e.ApplicationUserId.HasValue
                     && (request.Department == null || e.Department == request.Department),
                cancellationToken: cancellationToken);

            var unscheduled = employees.Where(e =>
                e.ApplicationUserId != request.FromUserId
                && (request.VisibleEmployeeIds == null || request.VisibleEmployeeIds.Contains(e.Id))
                && !ScheduleEligibility.HasLeft(e, request.Date)
                && !ScheduleEligibility.OnLeave(leaves, e, request.Date, shift.Id)
                && !dayRows[e.Id].Any(s => s.IsDayOff || s.ShiftId == shift.Id)
                && WorkScheduleDuplicateHelper.OverlapError(dayRows[e.Id].Select(s => s.ShiftId), shift, templates) == null)
                .ToList();

            if (unscheduled.Count == 0)
                return AppResponse<int>.Success(0);

            var userIds = unscheduled.Where(e => e.ApplicationUserId.HasValue)
                .Select(e => e.ApplicationUserId!.Value).ToList();

            // «Cần thêm người Ca Sáng 12/11» / «07:00–11:00 · Chạm để đăng ký» (hoặc lời nhắn của quản lý).
            var hours = ScheduleNotifyText.Hours(shift.StartTime, shift.EndTime);
            var msg = !string.IsNullOrWhiteSpace(request.Message)
                ? (hours != null ? $"{hours} · {request.Message.Trim()}" : request.Message.Trim())
                : (hours != null ? $"{hours} · Chạm để đăng ký" : "Chạm để đăng ký");

            await notificationService.CreateAndSendToUsersAsync(
                userIds, NotificationType.Info,
                $"Cần thêm người {ScheduleNotifyText.ShiftOnDay(shift, request.Date)}",
                msg,
                relatedUrl: ScheduleNotifyText.Link(request.Date), relatedEntityType: "WorkSchedule",
                categoryCode: "shift", storeId: request.StoreId,
                fromUserId: request.FromUserId);

            return AppResponse<int>.Success(unscheduled.Count);
        }
        catch (Exception ex)
        {
            logger.LogError(ex, "RequestShiftCoverage failed for store {StoreId}", request.StoreId);
            return AppResponse<int>.Error(UserErrorText.For(ex, "Máy chủ chưa gửi được lời mời nhận ca này. Thử lại sau ít phút."));
        }
    }
}

// ══════════════════════════════════════════════
// CRUD for Shift Staffing Quotas
// ══════════════════════════════════════════════
public record GetShiftStaffingQuotasQuery(Guid StoreId) : IQuery<AppResponse<List<ShiftStaffingQuotaDto>>>;

public class GetShiftStaffingQuotasHandler(
    IRepository<ShiftStaffingQuota> quotaRepository,
    IRepository<ShiftTemplate> shiftRepository,
    ILogger<GetShiftStaffingQuotasHandler> logger
) : IQueryHandler<GetShiftStaffingQuotasQuery, AppResponse<List<ShiftStaffingQuotaDto>>>
{
    public async Task<AppResponse<List<ShiftStaffingQuotaDto>>> Handle(GetShiftStaffingQuotasQuery request, CancellationToken cancellationToken)
    {
        try
        {
            var quotas = await quotaRepository.GetAllAsync(
                q => q.StoreId == request.StoreId,
                cancellationToken: cancellationToken);
            var shifts = await shiftRepository.GetAllAsync(
                s => s.StoreId == request.StoreId,
                cancellationToken: cancellationToken);
            var shiftDict = shifts.ToDictionary(s => s.Id, s => s.Name);

            var result = quotas.Select(q => new ShiftStaffingQuotaDto
            {
                Id = q.Id,
                ShiftTemplateId = q.ShiftTemplateId,
                ShiftName = shiftDict.GetValueOrDefault(q.ShiftTemplateId, ""),
                Department = q.Department,
                MinEmployees = q.MinEmployees,
                MaxEmployees = q.MaxEmployees,
                WarningThreshold = q.WarningThreshold,
                DailyQuotas = StaffingQuotaResolver.ParseDailyQuotas(q.DailyQuotasJson)
                    .Select(d => new ShiftStaffingDailyQuotaDto
                    {
                        DayOfWeek = d.DayOfWeek,
                        MinEmployees = d.MinEmployees,
                        MaxEmployees = d.MaxEmployees,
                    }).ToList(),
            }).ToList();

            return AppResponse<List<ShiftStaffingQuotaDto>>.Success(result);
        }
        catch (Exception ex)
        {
            logger.LogError(ex, "GetShiftStaffingQuotas failed for store {StoreId}", request.StoreId);
            return AppResponse<List<ShiftStaffingQuotaDto>>.Error(UserErrorText.For(ex, "Máy chủ chưa tải được định mức ca. Thử lại sau ít phút."));
        }
    }
}

public record UpsertShiftStaffingQuotaCommand(
    Guid StoreId, Guid ShiftTemplateId, string? Department,
    int MinEmployees, int MaxEmployees, int WarningThreshold,
    List<StaffingDailyQuotaDto>? DailyQuotas
) : ICommand<AppResponse<ShiftStaffingQuotaDto>>;

public class UpsertShiftStaffingQuotaHandler(
    IRepository<ShiftStaffingQuota> quotaRepository,
    IRepository<ShiftTemplate> shiftRepository,
    ILogger<UpsertShiftStaffingQuotaHandler> logger
) : ICommandHandler<UpsertShiftStaffingQuotaCommand, AppResponse<ShiftStaffingQuotaDto>>
{
    public async Task<AppResponse<ShiftStaffingQuotaDto>> Handle(UpsertShiftStaffingQuotaCommand request, CancellationToken cancellationToken)
    {
        try
        {
            var shift = await shiftRepository.GetSingleAsync(
                s => s.Id == request.ShiftTemplateId && s.StoreId == request.StoreId,
                cancellationToken: cancellationToken);
            if (shift == null) return AppResponse<ShiftStaffingQuotaDto>.Error("Không tìm thấy ca làm việc — hãy tải lại danh sách ca");

            var existing = await quotaRepository.GetSingleAsync(
                q => q.StoreId == request.StoreId && q.ShiftTemplateId == request.ShiftTemplateId
                     && ((q.Department == null && request.Department == null) || q.Department == request.Department),
                cancellationToken: cancellationToken);

            var dailyJson = StaffingQuotaResolver.SerializeDailyQuotas(request.DailyQuotas);

            if (existing != null)
            {
                existing.MinEmployees = request.MinEmployees;
                existing.MaxEmployees = request.MaxEmployees;
                existing.WarningThreshold = request.WarningThreshold;
                existing.DailyQuotasJson = dailyJson;
                existing.UpdatedAt = DateTime.Now;
                await quotaRepository.UpdateAsync(existing, cancellationToken);

                return AppResponse<ShiftStaffingQuotaDto>.Success(MapQuotaDto(existing, shift.Name));
            }

            var quota = new ShiftStaffingQuota
            {
                StoreId = request.StoreId,
                ShiftTemplateId = request.ShiftTemplateId,
                Department = request.Department,
                MinEmployees = request.MinEmployees,
                MaxEmployees = request.MaxEmployees,
                WarningThreshold = request.WarningThreshold,
                DailyQuotasJson = dailyJson,
            };
            var created = await quotaRepository.AddAsync(quota, cancellationToken);

            return AppResponse<ShiftStaffingQuotaDto>.Success(MapQuotaDto(created, shift.Name));
        }
        catch (Exception ex)
        {
            logger.LogError(ex, "UpsertShiftStaffingQuota failed for store {StoreId}", request.StoreId);
            return AppResponse<ShiftStaffingQuotaDto>.Error(UserErrorText.For(ex, "Máy chủ chưa lưu được định mức ca. Thử lại sau ít phút."));
        }
    }

    private static ShiftStaffingQuotaDto MapQuotaDto(ShiftStaffingQuota q, string shiftName) =>
        new()
        {
            Id = q.Id,
            ShiftTemplateId = q.ShiftTemplateId,
            ShiftName = shiftName,
            Department = q.Department,
            MinEmployees = q.MinEmployees,
            MaxEmployees = q.MaxEmployees,
            WarningThreshold = q.WarningThreshold,
            DailyQuotas = StaffingQuotaResolver.ParseDailyQuotas(q.DailyQuotasJson)
                .Select(d => new ShiftStaffingDailyQuotaDto
                {
                    DayOfWeek = d.DayOfWeek,
                    MinEmployees = d.MinEmployees,
                    MaxEmployees = d.MaxEmployees,
                }).ToList(),
        };
}

public record DeleteShiftStaffingQuotaCommand(Guid StoreId, Guid Id) : ICommand<AppResponse<bool>>;

public class DeleteShiftStaffingQuotaHandler(
    IRepository<ShiftStaffingQuota> quotaRepository,
    ILogger<DeleteShiftStaffingQuotaHandler> logger
) : ICommandHandler<DeleteShiftStaffingQuotaCommand, AppResponse<bool>>
{
    public async Task<AppResponse<bool>> Handle(DeleteShiftStaffingQuotaCommand request, CancellationToken cancellationToken)
    {
        try
        {
            var quota = await quotaRepository.GetSingleAsync(
                q => q.Id == request.Id && q.StoreId == request.StoreId,
                cancellationToken: cancellationToken);
            if (quota == null) return AppResponse<bool>.Error("Không tìm thấy định mức");

            await quotaRepository.DeleteAsync(quota, cancellationToken);
            return AppResponse<bool>.Success(true);
        }
        catch (Exception ex)
        {
            logger.LogError(ex, "DeleteShiftStaffingQuota failed for {Id}, store {StoreId}", request.Id, request.StoreId);
            return AppResponse<bool>.Error(UserErrorText.For(ex, "Máy chủ chưa xóa được định mức ca. Thử lại sau ít phút."));
        }
    }
}

/// <summary>
/// Chữ dùng chung cho thông báo ca / lịch / đổi ca: «12/11», «10/11–16/11», «Ca Sáng 07:00–11:00».
/// Ngày lịch (WorkSchedule.Date, ScheduleRegistration.Date, ShiftSwapRequest.*Date) là ngày tường VN — in thẳng.
/// </summary>
internal static class ScheduleNotifyText
{
    public static string Day(DateTime date) =>
        date.ToString("dd/MM", System.Globalization.CultureInfo.InvariantCulture);

    public static string Range(DateTime from, DateTime to) =>
        from.Date == to.Date ? Day(from) : $"{Day(from)}–{Day(to)}";

    /// <summary>
    /// Liên kết kèm tin gửi CHÍNH nhân viên: app mở lịch đúng tuần có ngày này (trước đây luôn mở tuần hiện tại, ca của
    /// tuần sau đọc thành «Chưa có ca»). Tin nhiều ngày: hôm nay nếu nằm trong khoảng, không thì ngày gần hôm nay nhất.
    /// Tin cho người duyệt không gắn: họ cần màn «Cần duyệt», không phải lịch của mình.
    /// </summary>
    public static string Link(DateTime from, DateTime? to = null, string screen = "workschedule")
    {
        var (first, last, today) = (from.Date, (to ?? from).Date, VnTimeHelper.NowVn().Date);
        var day = today < first ? first : today > last ? last : today;
        return $"/{screen}?date=" + day.ToString("yyyy-MM-dd", System.Globalization.CultureInfo.InvariantCulture);
    }

    /// <summary>«Ca Sáng»; tên đã có chữ «Ca» thì giữ nguyên (tránh «Ca Ca đêm»). Không có tên → null.</summary>
    public static string? ShiftName(ShiftTemplate? shift)
    {
        var name = shift?.Name?.Trim();
        if (string.IsNullOrEmpty(name)) return null;
        return name.StartsWith("Ca ", StringComparison.OrdinalIgnoreCase)
            || name.Equals("Ca", StringComparison.OrdinalIgnoreCase)
            ? name
            : $"Ca {name}";
    }

    public static string? Hours(TimeSpan? start, TimeSpan? end) =>
        start.HasValue && end.HasValue ? $@"{start.Value:hh\:mm}–{end.Value:hh\:mm}" : null;

    /// <summary>«Ca Sáng 07:00–11:00» / «Ngày nghỉ»; giờ ghi đè trên lịch ưu tiên hơn giờ mẫu ca.</summary>
    public static string Slot(ShiftTemplate? shift, TimeSpan? start = null, TimeSpan? end = null, bool isDayOff = false)
    {
        if (isDayOff) return "Ngày nghỉ";
        var parts = new List<string>();
        var name = ShiftName(shift);
        if (name != null) parts.Add(name);
        var hours = Hours(start ?? shift?.StartTime, end ?? shift?.EndTime);
        if (hours != null) parts.Add(hours);
        return parts.Count > 0 ? string.Join(' ', parts) : "Ca làm việc";
    }

    /// <summary>«Ca Sáng 12/11» — dùng khi cần ghép ca với ngày (đổi ca).</summary>
    public static string ShiftOnDay(ShiftTemplate? shift, DateTime date)
    {
        var name = ShiftName(shift) ?? Hours(shift?.StartTime, shift?.EndTime);
        return string.IsNullOrEmpty(name) ? $"ca {Day(date)}" : $"{name} {Day(date)}";
    }

    public static string EmployeeName(Employee? employee, string fallback = "Nhân viên")
    {
        var name = $"{employee?.LastName} {employee?.FirstName}".Trim();
        return string.IsNullOrWhiteSpace(name) ? fallback : name;
    }
}

/// <summary>Kiểm ca mới với ca qua đêm của ngày trước / ngày sau (cùng nhân viên).</summary>
internal static class NeighbourDayCheck
{
    public static async Task<string?> ErrorAsync(
        IRepository<WorkSchedule> workScheduleRepository, IRepository<ShiftTemplate> shiftRepository, Guid storeId,
        Guid employeeId, DateTime date, Guid shiftId, IReadOnlyDictionary<Guid, ShiftTemplate>? templates,
        CancellationToken cancellationToken)
    {
        var day = date.Date;
        var prev = day.AddDays(-1);
        var next = day.AddDays(1);
        var neighbours = await workScheduleRepository.GetAllAsync(
            ws => ws.EmployeeUserId == employeeId && ws.StoreId == storeId && !ws.IsDayOff && ws.ShiftId != null
                  && ((ws.Date >= prev && ws.Date < day) || (ws.Date >= next && ws.Date < next.AddDays(1))),
            cancellationToken: cancellationToken);
        if (!neighbours.Any()) return null;
        templates ??= (await shiftRepository.GetAllAsync(t => t.StoreId == storeId, cancellationToken: cancellationToken))
            .ToDictionary(t => t.Id);
        return templates.TryGetValue(shiftId, out var shift)
            ? WorkScheduleDuplicateHelper.NeighbourDayOverlapError(neighbours, day, shift, templates)
            : null;
    }
}
