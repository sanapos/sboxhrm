using Microsoft.AspNetCore.Authorization;
using Microsoft.EntityFrameworkCore;
using ZKTecoADMS.Api.Authorization;
using ZKTecoADMS.Api.Controllers.Base;
using ZKTecoADMS.Application.Commands.WorkSchedules;
using ZKTecoADMS.Application.Helpers;
using ZKTecoADMS.Application.Queries.WorkSchedules;
using ZKTecoADMS.Application.Constants;
using ZKTecoADMS.Application.DTOs.WorkSchedules;
using ZKTecoADMS.Application.DTOs.Commons;
using ZKTecoADMS.Application.Models;
using ZKTecoADMS.Domain.Enums;

namespace ZKTecoADMS.Api.Controllers;

[ApiController]
[Route("api/[controller]")]
public class WorkSchedulesController(
    IMediator mediator,
    ZKTecoADMS.Infrastructure.ZKTecoDbContext dbContext) : AuthenticatedControllerBase
{
    private const string OutOfScopeMessage = ZKTecoADMS.Api.Services.ApprovalScopeGuard.OutOfScopeMessage;

    /// <summary>
    /// Ghi lịch / phiếu lịch lần lượt trong cửa hàng (kiểm trùng, kiểm số người tối đa rồi mới ghi — 2 yêu cầu cùng lúc
    /// đều qua kiểm). Ghi lịch ít, khóa ngắn. Lỗi thì không giữ phần đã ghi dở.
    /// </summary>
    private async Task<TResult> SendScheduleSerializedAsync<TResult>(ZKTecoADMS.Application.CQRS.ICommand<TResult> command)
        where TResult : class
    {
        await using var tx = dbContext.Database.ProviderName == "Npgsql.EntityFrameworkCore.PostgreSQL"
                             && dbContext.Database.CurrentTransaction == null
            ? await dbContext.Database.BeginTransactionAsync()
            : null;
        if (tx != null)
            await dbContext.Database.ExecuteSqlRawAsync("SELECT pg_advisory_xact_lock(hashtext({0}))", "schedule:" + RequiredStoreId);
        var result = await mediator.Send(command);
        if (tx != null)
        {
            var success = result.GetType().GetProperty("IsSuccess")?.GetValue(result) as bool? ?? false;
            if (success) await tx.CommitAsync();
            else await tx.RollbackAsync();
        }
        return result;
    }

    /// <summary>
    /// Các nhân viên (Employee.Id hoặc ApplicationUserId — handler nhận cả hai) có thuộc phạm vi người gọi (chốt 14/12/2026):
    /// Admin / Giám đốc / Kế toán — cả cửa hàng; QL / Trưởng phòng — mình + cấp dưới; còn lại — chỉ của mình.
    /// </summary>
    private async Task<bool> EmployeesInScopeAsync(IEnumerable<Guid> ids)
    {
        if (await ApprovalVisibleEmployeeIdsAsync() is not { } visEmps) return true;
        var visUsers = await ApprovalVisibleUserIdsAsync() ?? new HashSet<Guid>();
        return ids.All(x => visEmps.Contains(x) || visUsers.Contains(x));
    }

    /// <summary>Lịch theo id có thuộc phạm vi không (không tìm thấy → true, để handler báo «không tìm thấy» như cũ).</summary>
    private async Task<bool> ScheduleInScopeAsync(Guid scheduleId)
    {
        var storeId = RequiredStoreId;
        var owner = await dbContext.WorkSchedules.AsNoTracking()
            .Where(w => w.Id == scheduleId && w.StoreId == storeId)
            .Select(w => (Guid?)w.EmployeeUserId)
            .FirstOrDefaultAsync();
        return owner is not Guid empId || await EmployeesInScopeAsync(new[] { empId });
    }

    /// <summary>
    /// Đăng ký lịch theo id có thuộc phạm vi duyệt không (không tìm thấy → true, để handler báo như cũ).
    /// Đăng ký của chính mình → true (handler tự chặn tự duyệt nếu có).
    /// </summary>
    private async Task<bool> RegistrationInScopeAsync(Guid registrationId)
    {
        var storeId = RequiredStoreId;
        var owner = await dbContext.ScheduleRegistrations.AsNoTracking()
            .Where(r => r.Id == registrationId && r.StoreId == storeId)
            .Select(r => (Guid?)r.EmployeeUserId)
            .FirstOrDefaultAsync();
        return owner is not Guid empId || await EmployeesInScopeAsync(new[] { empId });
    }

    [HttpGet]
    // Kế toán đọc lịch cả cửa hàng để tính lương (ngày nghỉ theo lịch, ca được xếp).
    [Authorize(Policy = PolicyNames.ManagerOrAccountant)]
    [RequireAnyModulePermission(ModulePermissionAction.View, "ScheduleApproval", "WorkSchedule")]
    public async Task<ActionResult<AppResponse<PagedResult<WorkScheduleDto>>>> GetWorkSchedules(
        [FromQuery] int page = 1,
        [FromQuery] int pageSize = 200,
        [FromQuery] Guid? employeeUserId = null,
        [FromQuery] DateTime? fromDate = null,
        [FromQuery] DateTime? toDate = null,
        [FromQuery] Guid? shiftId = null,
        [FromQuery] bool? isDayOff = null)
    {
        // QL / Trưởng phòng: lịch của mình + cấp dưới; Admin / Kế toán: cả cửa hàng (null).
        var visEmps = await ApprovalVisibleEmployeeIdsAsync();
        var query = new GetWorkSchedulesQuery(RequiredStoreId, page, pageSize, employeeUserId, fromDate, toDate, shiftId, isDayOff,
            visEmps);
        var result = await mediator.Send(query);
        return Ok(result);
    }

    [HttpGet("my")]
    [Authorize(Policy = PolicyNames.AtLeastEmployee)]
    [RequireModulePermission("WorkSchedule", ModulePermissionAction.View)]
    public async Task<ActionResult<AppResponse<PagedResult<WorkScheduleDto>>>> GetMyWorkSchedules(
        [FromQuery] int page = 1,
        [FromQuery] int pageSize = 10,
        [FromQuery] DateTime? fromDate = null,
        [FromQuery] DateTime? toDate = null)
    {
        var query = new GetMyWorkSchedulesQuery(RequiredStoreId, CurrentUserId, page, pageSize, fromDate, toDate);
        var result = await mediator.Send(query);
        return Ok(result);
    }

    [HttpGet("{id}")]
    [Authorize(Policy = PolicyNames.AtLeastEmployee)]
    [RequireModulePermission("WorkSchedule", ModulePermissionAction.View)]
    public async Task<ActionResult<AppResponse<WorkScheduleDto>>> GetWorkScheduleById(Guid id)
    {
        var query = new GetWorkScheduleByIdQuery(RequiredStoreId, id);
        var result = await mediator.Send(query);
        // Nhân viên chỉ xem lịch của mình; QL / Trưởng phòng: mình + cấp dưới.
        if (result.Data is { } dto && !await EmployeesInScopeAsync(new[] { dto.EmployeeUserId }))
            return StatusCode(StatusCodes.Status403Forbidden, AppResponse<WorkScheduleDto>.Fail(OutOfScopeMessage));
        return Ok(result);
    }

    [HttpPost]
    [Authorize(Policy = PolicyNames.AtLeastManager)]
    [RequireModulePermission("WorkSchedule", ModulePermissionAction.Create)]
    public async Task<ActionResult<AppResponse<WorkScheduleDto>>> CreateWorkSchedule([FromBody] CreateWorkScheduleDto request)
    {
        if (!await EmployeesInScopeAsync(new[] { request.EmployeeUserId }))
            return StatusCode(StatusCodes.Status403Forbidden, AppResponse<WorkScheduleDto>.Fail(OutOfScopeMessage));
        var command = new CreateWorkScheduleCommand(
            RequiredStoreId,
            request.EmployeeUserId,
            request.ShiftId,
            request.Date,
            request.StartTime,
            request.EndTime,
            request.IsDayOff,
            request.Note);
        
        var result = await SendScheduleSerializedAsync(command); // bấm 2 lần → 2 ngày nghỉ / 2 dòng giống nhau
        return Ok(result);
    }

    [HttpPost("bulk")]
    [Authorize(Policy = PolicyNames.AtLeastManager)]
    [RequireModulePermission("WorkSchedule", ModulePermissionAction.Create)]
    public async Task<ActionResult<AppResponse<List<WorkScheduleDto>>>> BulkCreateWorkSchedules([FromBody] BulkCreateWorkScheduleDto request)
    {
        // Xếp lịch hàng loạt: mọi nhân viên trong danh sách phải thuộc phạm vi quản lý.
        if (!await EmployeesInScopeAsync(request.EmployeeUserIds ?? new List<Guid>()))
            return StatusCode(StatusCodes.Status403Forbidden, AppResponse<List<WorkScheduleDto>>.Fail(OutOfScopeMessage));
        var command = new BulkCreateWorkSchedulesCommand(
            RequiredStoreId,
            request.EmployeeUserIds,
            request.ShiftId,
            request.StartDate,
            request.EndDate,
            request.WorkDays);

        return Ok(await SendScheduleSerializedAsync(command));
    }

    [HttpPut("{id}")]
    [Authorize(Policy = PolicyNames.AtLeastManager)]
    [RequireModulePermission("WorkSchedule", ModulePermissionAction.Edit)]
    public async Task<ActionResult<AppResponse<WorkScheduleDto>>> UpdateWorkSchedule(Guid id, [FromBody] UpdateWorkScheduleDto request)
    {
        if (!await ScheduleInScopeAsync(id))
            return StatusCode(StatusCodes.Status403Forbidden, AppResponse<WorkScheduleDto>.Fail(OutOfScopeMessage));
        var command = new UpdateWorkScheduleCommand(
            RequiredStoreId,
            id,
            request.ShiftId,
            request.StartTime,
            request.EndTime,
            request.IsDayOff,
            request.Note);
        
        var result = await mediator.Send(command);
        return Ok(result);
    }

    [HttpDelete("{id}")]
    [Authorize(Policy = PolicyNames.AtLeastManager)]
    [RequireModulePermission("WorkSchedule", ModulePermissionAction.Delete)]
    public async Task<ActionResult<AppResponse<bool>>> DeleteWorkSchedule(Guid id)
    {
        if (!await ScheduleInScopeAsync(id))
            return StatusCode(StatusCodes.Status403Forbidden, AppResponse<bool>.Fail(OutOfScopeMessage));
        var command = new DeleteWorkScheduleCommand(RequiredStoreId, id);
        var result = await mediator.Send(command);
        return Ok(result);
    }

    // Schedule Registrations
    [HttpGet("registrations/my")]
    [Authorize(Policy = PolicyNames.AtLeastEmployee)]
    [RequireModulePermission("WorkSchedule", ModulePermissionAction.View)]
    public async Task<ActionResult<AppResponse<PagedResult<ScheduleRegistrationDto>>>> GetMyScheduleRegistrations(
        [FromQuery] int page = 1,
        [FromQuery] int pageSize = 50,
        [FromQuery] DateTime? fromDate = null,
        [FromQuery] DateTime? toDate = null)
    {
        var query = new GetMyScheduleRegistrationsQuery(RequiredStoreId, CurrentUserId, page, pageSize, fromDate, toDate);
        var result = await mediator.Send(query);
        return Ok(result);
    }

    [HttpGet("registrations")]
    [Authorize(Policy = PolicyNames.AtLeastManager)]
    [RequireAnyModulePermission(ModulePermissionAction.View, "ScheduleApproval", "WorkSchedule")]
    public async Task<ActionResult<AppResponse<PagedResult<ScheduleRegistrationDto>>>> GetScheduleRegistrations(
        [FromQuery] int page = 1,
        [FromQuery] int pageSize = 200,
        [FromQuery] Guid? employeeUserId = null,
        [FromQuery] ScheduleRegistrationStatus? status = null,
        [FromQuery] DateTime? fromDate = null,
        [FromQuery] DateTime? toDate = null,
        [FromQuery] Guid? pendingForApproverId = null)
    {
        // QL / Trưởng phòng: đăng ký của người trong phạm vi duyệt (mình + cấp dưới / chi nhánh được giao).
        var query = new GetScheduleRegistrationsQuery(
            RequiredStoreId, page, pageSize, employeeUserId, status, fromDate, toDate, pendingForApproverId,
            await ApprovalVisibleEmployeeIdsAsync());
        var result = await mediator.Send(query);
        return Ok(result);
    }

    [HttpPost("registrations")]
    [Authorize(Policy = PolicyNames.AtLeastEmployee)]
    [RequireModulePermission("WorkSchedule", ModulePermissionAction.Create)]
    public async Task<ActionResult<AppResponse<ScheduleRegistrationDto>>> CreateScheduleRegistration([FromBody] CreateScheduleRegistrationDto request)
    {
        // Use EmployeeUserId from request if provided (admin submitting on behalf of employee), otherwise use current user
        var employeeUserId = IsManager && request.EmployeeUserId != Guid.Empty ? request.EmployeeUserId : CurrentUserId;
        if (employeeUserId != CurrentUserId && !await EmployeesInScopeAsync(new[] { employeeUserId }))
            return StatusCode(StatusCodes.Status403Forbidden, AppResponse<ScheduleRegistrationDto>.Fail(OutOfScopeMessage));
        var command = new CreateScheduleRegistrationCommand(
            RequiredStoreId,
            employeeUserId,
            request.Date,
            request.ShiftId,
            request.IsDayOff,
            request.Note,
            request.ReplaceShiftId);

        // Bấm gửi 2 lần: cả hai qua kiểm «đã có phiếu chờ» rồi cùng ghi → 2 phiếu giống nhau.
        return Ok(await SendScheduleSerializedAsync(command));
    }

    [HttpPost("registrations/{id}/approve")]
    [Authorize(Policy = PolicyNames.AtLeastManager)]
    [RequireAnyModulePermission(ModulePermissionAction.Approve, "ScheduleApproval", "WorkSchedule")]
    public async Task<ActionResult<AppResponse<ScheduleRegistrationDto>>> ApproveScheduleRegistration(
        Guid id, 
        [FromBody] ApproveScheduleRegistrationDto request)
    {
        if (!await RegistrationInScopeAsync(id))
            return StatusCode(StatusCodes.Status403Forbidden, AppResponse<ScheduleRegistrationDto>.Fail(OutOfScopeMessage));
        var command = new ApproveScheduleRegistrationCommand(
            RequiredStoreId,
            id,
            CurrentUserId,
            request.IsApproved,
            request.RejectionReason);

        // Bấm duyệt 2 lần / 2 quản lý cùng lúc: cả hai cùng thấy «chờ duyệt» → lần sau ghi đè dấu «lịch do phiếu tạo»,
        // hoàn duyệt về sau để sót ca trên lịch; 2 phiếu cùng lấy chỗ cuối của ca → vượt số người tối đa.
        return Ok(await SendScheduleSerializedAsync(command));
    }

    [HttpDelete("registrations/{id}")]
    [Authorize(Policy = PolicyNames.AtLeastEmployee)]
    // Như huỷ đơn nghỉ: ai tạo được đăng ký thì huỷ được đăng ký chờ duyệt của mình (handler chặn phiếu
    // của người khác / đã xử lý với nhân viên). Trước chỉ quyền Xoá → nút «Huỷ» của nhân viên báo 403.
    [RequireAnyActionOnModule("WorkSchedule", ModulePermissionAction.Create, ModulePermissionAction.Delete)]
    public async Task<ActionResult<AppResponse<bool>>> DeleteScheduleRegistration(Guid id)
    {
        if (IsManager && !await RegistrationInScopeAsync(id))
            return StatusCode(StatusCodes.Status403Forbidden, AppResponse<bool>.Fail(OutOfScopeMessage));
        var command = new DeleteScheduleRegistrationCommand(RequiredStoreId, id, CurrentUserId, IsManager);
        var result = await mediator.Send(command);
        return Ok(result);
    }

    [HttpPost("registrations/{id}/undo-approval")]
    [Authorize(Policy = PolicyNames.AtLeastManager)]
    [RequireAnyModulePermission(ModulePermissionAction.Approve, "ScheduleApproval", "WorkSchedule")]
    public async Task<ActionResult<AppResponse<bool>>> UndoScheduleRegistrationApproval(Guid id)
    {
        if (!await RegistrationInScopeAsync(id))
            return StatusCode(StatusCodes.Status403Forbidden, AppResponse<bool>.Fail(OutOfScopeMessage));
        var command = new UndoScheduleRegistrationApprovalCommand(RequiredStoreId, id);
        var result = await mediator.Send(command);
        return Ok(result);
    }

    // ── Notifications ──
    [HttpPost("send-reminder")]
    [Authorize(Policy = PolicyNames.AtLeastManager)]
    [RequireModulePermission("WorkSchedule", ModulePermissionAction.Edit)]
    public async Task<ActionResult<AppResponse<int>>> SendScheduleReminder([FromBody] SendScheduleReminderDto request)
    {
        var command = new SendScheduleReminderCommand(
            RequiredStoreId, CurrentUserId,
            request.FromDate, request.ToDate, request.Department);
        var result = await mediator.Send(command);
        return Ok(result);
    }

    [HttpPost("request-coverage")]
    [Authorize(Policy = PolicyNames.AtLeastManager)]
    [RequireModulePermission("WorkSchedule", ModulePermissionAction.Edit)]
    public async Task<ActionResult<AppResponse<int>>> RequestShiftCoverage([FromBody] RequestShiftCoverageDto request)
    {
        var command = new RequestShiftCoverageCommand(
            RequiredStoreId, CurrentUserId,
            request.ShiftTemplateId, request.Date,
            request.Department, request.Message);
        var result = await mediator.Send(command);
        return Ok(result);
    }

    // ── Staffing Quotas ──
    [HttpGet("staffing-quotas")]
    [Authorize(Policy = PolicyNames.AtLeastManager)]
    [RequireAnyModulePermission(ModulePermissionAction.View, "ScheduleApproval", "WorkSchedule")]
    public async Task<ActionResult<AppResponse<List<ShiftStaffingQuotaDto>>>> GetStaffingQuotas()
    {
        var query = new GetShiftStaffingQuotasQuery(RequiredStoreId);
        var result = await mediator.Send(query);
        return Ok(result);
    }

    [HttpPost("staffing-quotas")]
    [Authorize(Policy = PolicyNames.AtLeastManager)]
    [RequireModulePermission("WorkSchedule", ModulePermissionAction.Edit)]
    public async Task<ActionResult<AppResponse<ShiftStaffingQuotaDto>>> UpsertStaffingQuota([FromBody] UpsertShiftStaffingQuotaDto request)
    {
        var daily = request.DailyQuotas?
            .Select(d => new StaffingDailyQuotaDto
            {
                DayOfWeek = d.DayOfWeek,
                MinEmployees = d.MinEmployees,
                MaxEmployees = d.MaxEmployees,
            })
            .ToList();
        var command = new UpsertShiftStaffingQuotaCommand(
            RequiredStoreId, request.ShiftTemplateId, request.Department,
            request.MinEmployees, request.MaxEmployees, request.WarningThreshold, daily);
        var result = await mediator.Send(command);
        return Ok(result);
    }

    [HttpDelete("staffing-quotas/{id}")]
    [Authorize(Policy = PolicyNames.AtLeastManager)]
    [RequireModulePermission("WorkSchedule", ModulePermissionAction.Delete)]
    public async Task<ActionResult<AppResponse<bool>>> DeleteStaffingQuota(Guid id)
    {
        var command = new DeleteShiftStaffingQuotaCommand(RequiredStoreId, id);
        var result = await mediator.Send(command);
        return Ok(result);
    }
}
