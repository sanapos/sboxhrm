using Microsoft.AspNetCore.Authorization;
using Microsoft.EntityFrameworkCore;
using ZKTecoADMS.Api.Authorization;
using ZKTecoADMS.Api.Controllers.Base;
using ZKTecoADMS.Api.Services;
using ZKTecoADMS.Application.Commands.AttendanceCorrections;
using ZKTecoADMS.Application.Queries.AttendanceCorrections;
using ZKTecoADMS.Application.Constants;
using ZKTecoADMS.Application.DTOs.AttendanceCorrections;
using ZKTecoADMS.Application.DTOs.Commons;
using ZKTecoADMS.Application.Models;
using ZKTecoADMS.Domain.Enums;
using ZKTecoADMS.Infrastructure;

namespace ZKTecoADMS.Api.Controllers;

[ApiController]
[Route("api/[controller]")]
public class AttendanceCorrectionsController(IMediator mediator, ZKTecoDbContext db) : AuthenticatedControllerBase
{
    [HttpGet]
    [Authorize(Policy = PolicyNames.AtLeastManager)]
    [RequireAnyModulePermission(ModulePermissionAction.View, "AttendanceApproval", "AttendanceCorrection")]
    public async Task<ActionResult<AppResponse<PagedResult<AttendanceCorrectionRequestDto>>>> GetAttendanceCorrections(
        [FromQuery] int page = 1,
        [FromQuery] int pageSize = 10,
        [FromQuery] Guid? employeeUserId = null,
        [FromQuery] CorrectionStatus? status = null,
        [FromQuery] DateTime? fromDate = null,
        [FromQuery] DateTime? toDate = null,
        [FromQuery] bool filterByWorkDate = false,
        [FromQuery] Guid? pendingForApproverId = null,
        [FromQuery] CorrectionAction? action = null)
    {
        var query = new GetAttendanceCorrectionsQuery(
            RequiredStoreId, page, pageSize, employeeUserId, status, fromDate, toDate,
            filterByWorkDate, pendingForApproverId, action,
            // Quản lý chỉ thấy phiếu của người mình quản lý (cùng phạm vi với nút duyệt).
            await ApprovalVisibleEmployeeIdsAsync(), await ApprovalVisibleUserIdsAsync(), CurrentUserId);
        var result = await mediator.Send(query);
        return Ok(result);
    }

    [HttpGet("my")]
    [Authorize(Policy = PolicyNames.AtLeastEmployee)]
    [RequireModulePermission("AttendanceCorrection", ModulePermissionAction.View)]
    public async Task<ActionResult<AppResponse<PagedResult<AttendanceCorrectionRequestDto>>>> GetMyAttendanceCorrections(
        [FromQuery] int page = 1,
        [FromQuery] int pageSize = 10,
        [FromQuery] CorrectionStatus? status = null)
    {
        var query = new GetMyAttendanceCorrectionsQuery(RequiredStoreId, CurrentUserId, page, pageSize, status);
        var result = await mediator.Send(query);
        return Ok(result);
    }

    [HttpGet("{id}")]
    [Authorize(Policy = PolicyNames.AtLeastEmployee)]
    [RequireModulePermission("AttendanceCorrection", ModulePermissionAction.View)]
    public async Task<ActionResult<AppResponse<AttendanceCorrectionRequestDto>>> GetAttendanceCorrectionById(Guid id)
    {
        var query = new GetAttendanceCorrectionByIdQuery(RequiredStoreId, id);
        var result = await mediator.Send(query);
        // Nhân viên chỉ xem đơn của mình.
        if (!IsManager && !IsAccountant && result.Data is { } d && d.EmployeeUserId != CurrentUserId)
            return NotFound(AppResponse<AttendanceCorrectionRequestDto>.Fail("Không tìm thấy đơn sửa công"));
        if (result.Data is { } other && other.EmployeeUserId != CurrentUserId && await OutOfScopeAsync(id))
            return NotFound(AppResponse<AttendanceCorrectionRequestDto>.Fail("Không tìm thấy đơn sửa công"));
        return Ok(result);
    }

    /// <summary>Phiếu của nhân viên ngoài phạm vi quản lý (phiếu của chính mình không tính).</summary>
    private async Task<bool> OutOfScopeAsync(Guid id) =>
        await DenyApprovalAsync(ApprovalScopeGuard.Kind.AttendanceCorrection, id) == ApprovalScopeGuard.OutOfScopeMessage;

    /// <summary>
    /// Phiếu này là của nhân viên nào, người gọi có được tạo không. Trước đây API nhận mã nhân viên bất kỳ từ client:
    /// nhân viên thường gửi được phiếu (người có quyền duyệt thì áp dụng luôn) cho người khác bộ phận.
    /// </summary>
    private async Task<(string? Error, string? EmployeeCode, bool Own)> CorrectionTargetAsync(CreateAttendanceCorrectionDto request)
    {
        var storeId = RequiredStoreId;
        var me = CurrentUserId;
        var ct = HttpContext.RequestAborted;
        var staff = db.Employees.AsNoTracking().Where(e => e.StoreId == storeId && e.Deleted == null);
        var self = await staff.Where(e => e.ApplicationUserId == me).Select(e => new { e.Id, e.EmployeeCode }).FirstOrDefaultAsync(ct);

        var keys = new[] { request.EmployeeCode, request.Pin }
            .Where(k => !string.IsNullOrWhiteSpace(k)).Select(k => k!.Trim()).Distinct().ToList();
        var found = await staff.Where(e => e.EmployeeCode != null && keys.Contains(e.EmployeeCode))
            .Select(e => new { e.Id, e.EmployeeCode }).ToListAsync(ct);
        found = found.OrderBy(e => keys.IndexOf(e.EmployeeCode!)).ToList();
        if (found.Count == 0 && keys.Count > 0)
            found = await db.DeviceUsers.AsNoTracking()
                .Where(du => keys.Contains(du.Pin) && du.EmployeeId != null && du.Device.StoreId == storeId)
                .Join(staff, du => du.EmployeeId, e => e.Id, (du, e) => new { e.Id, e.EmployeeCode }).Distinct().ToListAsync(ct);
        if (found.Count == 0 && request.EmployeeUserId is Guid uid && (keys.Count == 0 || uid != me))
            found = await staff.Where(e => e.ApplicationUserId == uid).Select(e => new { e.Id, e.EmployeeCode }).ToListAsync(ct);
        if (found.Count == 0 && keys.Count == 0 && self != null) found.Add(self);

        // Số PIN trùng nhau giữa hai máy: của mình thì nhận là mình.
        var target = found.FirstOrDefault(e => self != null && e.Id == self.Id) ?? found.FirstOrDefault();
        if (target != null && found[0].EmployeeCode is { } first && keys.FirstOrDefault() == first) target = found[0];

        if (target == null)
        {
            // Người dùng máy chưa gắn hồ sơ: chỉ người xem cả cửa hàng sửa được.
            if (SeesWholeStore || (!IsManager && keys.Count == 0)) return (null, request.EmployeeCode, keys.Count == 0);
            return ("Không tìm thấy nhân viên trong phạm vi của bạn", null, false);
        }
        var own = self != null && target.Id == self.Id;
        if (!own && !SeesWholeStore)
        {
            if (!IsManager) return ("Bạn chỉ gửi được yêu cầu sửa công của chính mình", null, false);
            if (await ApprovalVisibleEmployeeIdsAsync() is { } seen && !seen.Contains(target.Id))
                return (ApprovalScopeGuard.OutOfScopeMessage, null, false);
        }
        // Lượt chấm cần sửa / xóa phải là của đúng nhân viên này (không lấy mã lượt của người khác ghép vào).
        if (request.AttendanceId is Guid logId && request.Action != CorrectionAction.Add && !SeesWholeStore)
        {
            var log = await db.AttendanceLogs.AsNoTracking().Where(a => a.Id == logId && a.Device.StoreId == storeId)
                .Select(a => new { a.PIN, Owner = a.Employee != null ? a.Employee.EmployeeId : null }).FirstOrDefaultAsync(ct);
            if (log != null && log.Owner != target.Id && (log.Owner != null || log.PIN != target.EmployeeCode))
                return ("Lượt chấm này không phải của nhân viên đã chọn", null, false);
        }
        return (null, string.IsNullOrWhiteSpace(target.EmployeeCode) ? request.EmployeeCode : target.EmployeeCode, own);
    }

    [HttpPost]
    [Authorize(Policy = PolicyNames.AtLeastEmployee)]
    [RequireModulePermission("AttendanceCorrection", ModulePermissionAction.Create)]
    public async Task<ActionResult<AppResponse<AttendanceCorrectionRequestDto>>> CreateAttendanceCorrection([FromBody] CreateAttendanceCorrectionDto request)
    {
        var (error, employeeCode, own) = await CorrectionTargetAsync(request);
        if (error != null) return Ok(AppResponse<AttendanceCorrectionRequestDto>.Error(error));
        var command = new CreateAttendanceCorrectionCommand(
            RequiredStoreId,
            CurrentUserId,
            request.EmployeeUserId,
            request.EmployeeName,
            employeeCode,
            request.Pin,
            request.AttendanceId,
            request.Action,
            request.OldDate,
            request.OldTime,
            request.NewDate,
            request.NewTime,
            request.NewPunchType,
            request.Reason,
            AllowAutoApprove: !own || IsAdmin);
        
        var result = await SerializedAsync("attendance-correction", () => mediator.Send(command));
        return Ok(result);
    }

    [HttpPost("{id}/approve")]
    [Authorize(Policy = PolicyNames.AtLeastManager)]
    [RequireAnyModulePermission(ModulePermissionAction.Approve, "AttendanceApproval", "AttendanceCorrection")]
    public async Task<ActionResult<AppResponse<AttendanceCorrectionRequestDto>>> ApproveAttendanceCorrection(
        Guid id, 
        [FromBody] ApproveAttendanceCorrectionDto request)
    {
        if (await DenyApprovalAsync(ApprovalScopeGuard.Kind.AttendanceCorrection, id) is { } denied)
            return Ok(AppResponse<AttendanceCorrectionRequestDto>.Error(denied));
        var command = new ApproveAttendanceCorrectionCommand(
            RequiredStoreId,
            id,
            CurrentUserId,
            request.IsApproved,
            request.ApproverNote);
        
        var result = await SerializedAsync("attendance-correction", () => mediator.Send(command));
        return Ok(result);
    }

    [HttpDelete("{id}")]
    [Authorize(Policy = PolicyNames.AtLeastEmployee)]
    [RequireModulePermission("AttendanceCorrection", ModulePermissionAction.Delete)]
    public async Task<ActionResult<AppResponse<bool>>> DeleteAttendanceCorrection(Guid id)
    {
        if (!IsManager)
        {
            // Nhân viên (kể cả được cấp quyền Xóa) chỉ xóa đơn của chính mình.
            var own = await mediator.Send(new GetAttendanceCorrectionByIdQuery(RequiredStoreId, id));
            if (own.Data is { } d && d.EmployeeUserId != CurrentUserId)
                return Ok(AppResponse<bool>.Error("Chỉ xóa được đơn sửa công của chính mình"));
        }
        else if (await OutOfScopeAsync(id))
            return Ok(AppResponse<bool>.Error(ApprovalScopeGuard.OutOfScopeMessage));
        var command = new DeleteAttendanceCorrectionCommand(RequiredStoreId, id);
        var result = await SerializedAsync("attendance-correction", () => mediator.Send(command));
        return Ok(result);
    }

    [HttpPost("{id}/undo-approve")]
    [Authorize(Policy = PolicyNames.AtLeastManager)]
    [RequireAnyModulePermission(ModulePermissionAction.Approve, "AttendanceApproval", "AttendanceCorrection")]
    public async Task<ActionResult<AppResponse<AttendanceCorrectionRequestDto>>> UndoApproveAttendanceCorrection(Guid id)
    {
        if (await DenyApprovalAsync(ApprovalScopeGuard.Kind.AttendanceCorrection, id) is { } denied)
            return Ok(AppResponse<AttendanceCorrectionRequestDto>.Error(denied));
        var command = new UndoApproveAttendanceCorrectionCommand(RequiredStoreId, id, CurrentUserId);
        var result = await SerializedAsync("attendance-correction", () => mediator.Send(command));
        return Ok(result);
    }
}
