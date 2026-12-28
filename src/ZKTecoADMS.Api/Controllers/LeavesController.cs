using Microsoft.EntityFrameworkCore;
using Microsoft.AspNetCore.Authorization;
using ZKTecoADMS.Api.Authorization;
using ZKTecoADMS.Api.Controllers.Base;
using ZKTecoADMS.Api.Services;
using ZKTecoADMS.Application.Commands.Leaves.CreateLeave;
using ZKTecoADMS.Application.Commands.Leaves.UpdateLeave;
using ZKTecoADMS.Application.Commands.Leaves.CancelLeave;
using ZKTecoADMS.Application.Commands.Leaves.ApproveLeave;
using ZKTecoADMS.Application.Commands.Leaves.RejectLeave;
using ZKTecoADMS.Application.Commands.Leaves.ForceDeleteLeave;
using ZKTecoADMS.Application.Commands.Leaves.UndoLeaveApproval;
using ZKTecoADMS.Application.Queries.Leaves.GetMyLeaves;
using ZKTecoADMS.Application.Queries.Leaves.GetPendingLeaves;
using ZKTecoADMS.Application.Queries.Leaves.GetAllLeaves;
using ZKTecoADMS.Application.Queries.Leaves.GetAnnualLeaveBalance;
using ZKTecoADMS.Application.Constants;
using ZKTecoADMS.Application.DTOs.Leaves;
using ZKTecoADMS.Application.Interfaces;
using ZKTecoADMS.Application.Models;
using ZKTecoADMS.Domain.Enums;

namespace ZKTecoADMS.Api.Controllers;

[ApiController]
[Route("api/[controller]")]
public class LeavesController(IMediator mediator, IDataScopeService dataScopeService, ZKTecoADMS.Infrastructure.ZKTecoDbContext dbContext) : AuthenticatedControllerBase
{
    // Employee endpoints - can manage their own leaves
    [HttpGet("my-leaves")]
    [Authorize(Policy = PolicyNames.AtLeastEmployee)]
    [RequireAnyModulePermission(ModulePermissionAction.View, "Leave", "LeaveReport")]
    public async Task<ActionResult<AppResponse<List<LeaveDto>>>> GetMyLeaves()
    {
        var query = new GetMyLeavesQuery(RequiredStoreId, CurrentUserId, IsManager);
        var result = await mediator.Send(query);
        return Ok(result);
    }

    /// <summary>Quỹ phép năm còn lại (từ hồ sơ lương đang hiệu lực).</summary>
    [HttpGet("annual-balance/{employeeId:guid}")]
    [Authorize(Policy = PolicyNames.AtLeastEmployee)]
    [RequireModulePermission("Leave", ModulePermissionAction.View)]
    public async Task<ActionResult<AppResponse<AnnualLeaveBalanceDto>>> GetAnnualLeaveBalance(Guid employeeId)
    {
        // Dưới cấp Trưởng phòng chỉ xem phép năm của chính mình.
        if (ZKTecoADMS.Application.Authorization.AccountRolePolicy.RankOf(CurrentUserRole)
                < ZKTecoADMS.Application.Authorization.AccountRolePolicy.RankOf(nameof(ZKTecoADMS.Domain.Enums.Roles.DepartmentHead))
            && EmployeeId != employeeId)
            return StatusCode(StatusCodes.Status403Forbidden, AppResponse<AnnualLeaveBalanceDto>.Fail("Chỉ xem được phép năm của bạn."));
        if (employeeId != EmployeeId && await ScopedEmployeeIdsAsync() is { } scope && !scope.Contains(employeeId))
            return StatusCode(StatusCodes.Status403Forbidden, AppResponse<AnnualLeaveBalanceDto>.Fail("Nhân viên này không thuộc phạm vi bạn quản lý"));
        var result = await mediator.Send(new GetAnnualLeaveBalanceQuery(employeeId));
        if (result is { IsSuccess: true, Data: { } balance })
        {
            var db = HttpContext.RequestServices.GetRequiredService<ZKTecoADMS.Infrastructure.ZKTecoDbContext>();
            var shifts = await Reports.ShiftAssignmentResolver.LoadAsync(db, RequiredStoreId, [employeeId], HttpContext.RequestAborted);
            balance.SalaryShiftIds = shifts.AssignedFor(employeeId)
                .Where(s => !Reports.ShiftAssignmentResolver.IsOvertimeShiftType(s.ShiftType)).Select(s => s.Id).ToList();
        }
        return result.IsSuccess ? Ok(result) : BadRequest(result);
    }

    [HttpPost]
    [Authorize(Policy = PolicyNames.AtLeastEmployee)]
    [RequireModulePermission("Leave", ModulePermissionAction.Create)]
    public async Task<ActionResult<AppResponse<LeaveDto>>> CreateLeave([FromBody] CreateLeaveRequest request)
    {
        // Đơn của ai: có EmployeeId thì theo nhân viên đó (người không có tài khoản không gửi được EmployeeUserId).
        if (!IsManager && !IsAccountant
            && ((request.EmployeeUserId.HasValue && request.EmployeeUserId != CurrentUserId) || request.EmployeeId.HasValue))
        {
            // Nhân viên chỉ xin nghỉ cho chính mình — không tự đứng tên «quản lý» đơn của đồng nghiệp.
            request.EmployeeUserId = null;
            request.EmployeeId = null;
        }
        // Quản lý tạo đơn hộ (có thể «duyệt luôn»): người được tạo phải thuộc phạm vi quản lý — trước đây tạo được đơn
        // đã duyệt cho nhân viên chi nhánh / phòng khác và tự đứng tên người duyệt.
        if (request.EmployeeUserId is Guid targetUser && targetUser != CurrentUserId
            && await ApprovalVisibleUserIdsAsync() is { } visUsers && !visUsers.Contains(targetUser))
            return StatusCode(StatusCodes.Status403Forbidden,
                AppResponse<LeaveDto>.Fail("Nhân viên này không thuộc phạm vi bạn quản lý"));
        if (request.EmployeeId is Guid targetEmp
            && await ApprovalVisibleEmployeeIdsAsync() is { } visEmps && !visEmps.Contains(targetEmp))
            return StatusCode(StatusCodes.Status403Forbidden,
                AppResponse<LeaveDto>.Fail("Nhân viên này không thuộc phạm vi bạn quản lý"));
        var employeeUserId = request.EmployeeUserId ?? CurrentUserId;
        var ownRequest = request.EmployeeId is Guid forEmp ? forEmp == EmployeeId : employeeUserId == CurrentUserId;
        var managerId = request.EmployeeUserId.HasValue || !ownRequest ? CurrentUserId : (ManagerId ?? CurrentUserId);

        var managerCanSetFlags = IsManager;
        // Quản lý không tự duyệt đơn của chính mình qua «duyệt luôn» (chủ / giám đốc thì được).
        // Tạo hộ nhân viên không có tài khoản thì KHÔNG phải đơn của mình (trước đây cũng bị bỏ «duyệt luôn»).
        if (ownRequest && !IsAdmin) request.AutoApprove = false;
        var command = new CreateLeaveCommand(
            RequiredStoreId,
            employeeUserId,
            managerId,
            request.ShiftId,
            request.ShiftIds,
            request.StartDate,
            request.EndDate,
            request.Type,
            request.IsHalfShift,
            request.Reason,
            request.ReplacementEmployeeId,
            request.EmployeeId,
            AutoApprove: managerCanSetFlags && request.AutoApprove,
            CountAsWork: managerCanSetFlags && request.CountAsWork,
            SickLeaveMode: request.SickLeaveMode,
            BhxhDocumentNote: request.BhxhDocumentNote);
        
        // Bấm gửi / lưu 2 lần → hai đơn trùng ngày; đơn duyệt luôn thì trừ phép 2 lần.
        var result = await SerializedAsync("leave", () => mediator.Send(command));
        return Ok(result);
    }

    [HttpDelete("{id}")]
    [Authorize(Policy = PolicyNames.AtLeastEmployee)]
    // Hủy (không xóa): handler chỉ cho chủ đơn / quản lý và chỉ đơn đang chờ → ai tạo được đơn thì hủy được đơn của mình;
    // quản lý chỉ có quyền Xóa (không có Tạo) vẫn hủy được đơn của nhân viên như trước.
    [RequireAnyActionOnModule("Leave", ModulePermissionAction.Create, ModulePermissionAction.Delete)]
    public async Task<ActionResult<AppResponse<bool>>> CancelLeave(Guid id)
    {
        if (await DenyLeaveEditAsync(id, blockOwnProcessed: false) is { } denied)
            return Ok(AppResponse<bool>.Error(denied));
        var command = new CancelLeaveCommand(RequiredStoreId, id, CurrentUserId, IsManager);
        var result = await SerializedAsync("leave", () => mediator.Send(command));
        return Ok(result);
    }

    [HttpDelete("{id}/force")]
    [Authorize(Policy = PolicyNames.AtLeastEmployee)]
    [RequireModulePermission("Leave", ModulePermissionAction.Delete)]
    public async Task<ActionResult<AppResponse<bool>>> ForceDeleteLeave(Guid id)
    {
        if (await DenyLeaveEditAsync(id, blockOwnProcessed: true) is { } denied)
            return Ok(AppResponse<bool>.Error(denied));
        var command = new ForceDeleteLeaveCommand(RequiredStoreId, id, CurrentUserId, IsManager);
        var result = await SerializedAsync("leave", () => mediator.Send(command));
        return Ok(result);
    }

    [HttpPut("{id}")]
    [Authorize(Policy = PolicyNames.AtLeastEmployee)]
    [RequireModulePermission("Leave", ModulePermissionAction.Edit)]
    public async Task<ActionResult<AppResponse<LeaveDto>>> UpdateLeave(Guid id, [FromBody] UpdateLeaveRequest request)
    {
        // Đổi trạng thái qua «Sửa» phải qua cùng kiểm tra như nút Duyệt (không tự duyệt, đúng phạm vi quản lý);
        // không được thì giữ nguyên trạng thái, vẫn cho sửa nội dung.
        var status = request.Status;
        if (status.HasValue && IsManager && await DenyApprovalAsync(ApprovalScopeGuard.Kind.Leave, id) is not null)
            status = null;
        if (await DenyLeaveEditAsync(id, blockOwnProcessed: true) is { } blocked)
            return Ok(AppResponse<LeaveDto>.Error(blocked));
        // Nhân viên không chuyển đơn sang người khác; quản lý chỉ chuyển trong phạm vi mình.
        if (!IsManager) request.EmployeeId = null;
        else if (request.EmployeeId is Guid toEmp && await ApprovalVisibleEmployeeIdsAsync() is { } vis && !vis.Contains(toEmp))
            return Ok(AppResponse<LeaveDto>.Error(ApprovalScopeGuard.OutOfScopeMessage));
        var command = new UpdateLeaveCommand(
            RequiredStoreId,
            id,
            CurrentUserId,
            IsManager,
            request.ShiftId,
            request.ShiftIds,
            request.StartDate,
            request.EndDate,
            request.Type,
            request.IsHalfShift,
            request.Reason,
            // Trạng thái đổi ở dưới, qua đúng lệnh Duyệt / Từ chối / Hoàn duyệt.
            Status: null,
            request.ReplacementEmployeeId,
            request.EmployeeId,
            CountAsWork: IsManager ? request.CountAsWork : null,
            SickLeaveMode: request.SickLeaveMode,
            BhxhDocumentNote: request.BhxhDocumentNote);
        
        // Bấm gửi / lưu 2 lần → hai đơn trùng ngày; đơn duyệt luôn thì trừ phép 2 lần.
        var result = await SerializedAsync("leave", () => mediator.Send(command));
        if (IsManager && result.IsSuccess && status is { } wanted && result.Data is { } saved && saved.Status != wanted)
        {
            // Trước đây ghi thẳng trạng thái: đơn 2 cấp duyệt thành «Đã duyệt» ngay khi cấp 2 còn chờ.
            if (await ChangeLeaveStatusAsync(id, saved.Status, wanted, request.CountAsWork) is { } error)
                return Ok(AppResponse<LeaveDto>.Error($"Đã lưu nội dung đơn, chưa đổi được trạng thái: {error}"));
            saved.Status = await dbContext.Leaves.AsNoTracking().Where(l => l.Id == id).Select(l => l.Status).FirstAsync();
        }
        return Ok(result);
    }

    async Task<string?> ChangeLeaveStatusAsync(Guid id, LeaveStatus from, LeaveStatus to, bool? countAsWork)
    {
        // Hoàn duyệt rồi duyệt lại là một thao tác: bước sau hỏng thì trả đơn về trạng thái cũ.
        var done = await SerializedAsync("leave", async () =>
        {
            if (from is LeaveStatus.Approved or LeaveStatus.Rejected)
            {
                var undo = await mediator.Send(new UndoLeaveApprovalCommand(RequiredStoreId, id, CurrentUserId));
                if (!undo.IsSuccess) return undo;
            }
            return to switch
            {
                LeaveStatus.Approved => await mediator.Send(new ApproveLeaveCommand(RequiredStoreId, id, CurrentUserId, countAsWork)),
                LeaveStatus.Rejected => await mediator.Send(new RejectLeaveCommand(RequiredStoreId, id, CurrentUserId, string.Empty)),
                LeaveStatus.Cancelled => await mediator.Send(new CancelLeaveCommand(RequiredStoreId, id, CurrentUserId, IsManager)),
                _ => AppResponse<bool>.Success(true),
            };
        });
        return done.IsSuccess ? null : string.IsNullOrEmpty(done.Message) ? "Không đổi được trạng thái" : done.Message;
    }

    /// <summary>
    /// Quản lý sửa / hủy / xóa đơn: chỉ đơn trong phạm vi mình; đơn của chính mình đã xử lý thì nhờ người khác (kéo đơn
    /// có lương đã duyệt từ 1 lên 5 ngày, hoặc nghỉ xong xóa đơn để lấy lại phép). Null = được.
    /// </summary>
    async Task<string?> DenyLeaveEditAsync(Guid id, bool blockOwnProcessed)
    {
        if (!IsManager || ZKTecoADMS.Application.Authorization.ModulePermissionDefaults.IsSuperRole(CurrentUserRole)) return null;
        var lv = await dbContext.Leaves.AsNoTracking()
            .Where(l => l.Id == id && l.StoreId == RequiredStoreId)
            .Select(l => new { l.EmployeeId, l.EmployeeUserId, l.Status })
            .FirstOrDefaultAsync();
        if (lv == null) return null;
        var own = lv.EmployeeId.HasValue ? lv.EmployeeId == EmployeeId : lv.EmployeeUserId == CurrentUserId;
        if (own)
            return blockOwnProcessed && lv.Status == LeaveStatus.Approved ? "Đơn của chính bạn đã duyệt — nhờ quản lý khác xử lý" : null;
        return await DenyApprovalAsync(ApprovalScopeGuard.Kind.Leave, id) == ApprovalScopeGuard.OutOfScopeMessage
            ? ApprovalScopeGuard.OutOfScopeMessage : null;
    }

    // Manager endpoints - can view and approve/reject leaves
    [HttpGet("pending")]
    [Authorize(Policy = PolicyNames.AtLeastEmployee)]
    [RequireModulePermission("Leave", ModulePermissionAction.View)]
    public async Task<ActionResult<AppResponse<List<LeaveDto>>>> GetPendingLeaves([FromQuery] PaginationRequest request)
    {
        // Cùng phạm vi duyệt (ApprovalScopeGuard): cấp dưới; chưa khai cấp dưới → cả cửa hàng trong chi nhánh được giao.
        // Đơn của chính mình không hiện để duyệt (không tự duyệt được) — trừ khi được giao đích danh.
        List<Guid>? subordinateUserIds = null, subordinateEmployeeIds = null;
        if (IsManager && !IsAdmin && await ApprovalVisibleUserIdsAsync() is { } vis)
        {
            subordinateUserIds = vis.Where(u => u != CurrentUserId).ToList();
            subordinateEmployeeIds = (await ApprovalVisibleEmployeeIdsAsync() ?? []).Where(e => e != EmployeeId).ToList();
        }
        var query = new GetPendingLeavesQuery(RequiredStoreId, CurrentUserId, IsManager, request, subordinateUserIds, subordinateEmployeeIds);
        var result = await mediator.Send(query);
        return Ok(result);
    }

    [HttpGet]
    [Authorize(Policy = PolicyNames.AtLeastEmployee)]
    [RequireAnyModulePermission(ModulePermissionAction.View, "Leave", "LeaveReport")]
    public async Task<ActionResult<AppResponse<PagedResult<LeaveDto>>>> GetAllLeaves(
        [FromQuery] PaginationRequest request,
        [FromQuery] DateTime? fromDate = null,
        [FromQuery] DateTime? toDate = null,
        [FromQuery] LeaveStatus? status = null)
    {
        List<Guid>? subordinateUserIds = null, subordinateEmployeeIds = null;
        if (IsManager && !IsAdmin)
        {
            subordinateUserIds = (await ApprovalVisibleUserIdsAsync())?.ToList();
            subordinateEmployeeIds = (await ApprovalVisibleEmployeeIdsAsync())?.ToList();
        }
        // Kế toán xem đơn nghỉ cả cửa hàng (tính lương ngày nghỉ có lương).
        var query = new GetAllLeavesQuery(RequiredStoreId, CurrentUserId, IsManager || IsAccountant, request, subordinateUserIds, fromDate, toDate, status, subordinateEmployeeIds);
        var result = await mediator.Send(query);
        return Ok(result);
    }

    [HttpPost("{id}/approve")]
    [Authorize(Policy = PolicyNames.AtLeastManager)]
    [RequireModulePermission("Leave", ModulePermissionAction.Approve)]
    public async Task<ActionResult<AppResponse<bool>>> ApproveLeave(Guid id, [FromBody] ApproveLeaveRequest? request = null)
    {
        if (await DenyApprovalAsync(ApprovalScopeGuard.Kind.Leave, id) is { } denied)
            return Ok(AppResponse<bool>.Error(denied));
        var command = new ApproveLeaveCommand(
            RequiredStoreId,
            id,
            CurrentUserId,
            IsManager ? request?.CountAsWork : null);
        // Khóa theo cửa hàng: bấm duyệt 2 lần → trừ phép năm 2 lần; hai đơn phép năm duyệt cùng lúc → cùng dùng một số dư.
        var result = await SerializedAsync("leave", () => mediator.Send(command));
        return Ok(result);
    }

    [HttpPost("{id}/reject")]
    [Authorize(Policy = PolicyNames.AtLeastManager)]
    [RequireModulePermission("Leave", ModulePermissionAction.Approve)]
    public async Task<ActionResult<AppResponse<bool>>> RejectLeave(Guid id, [FromBody] RejectLeaveRequest request)
    {
        if (await DenyApprovalAsync(ApprovalScopeGuard.Kind.Leave, id) is { } denied)
            return Ok(AppResponse<bool>.Error(denied));
        var command = new RejectLeaveCommand(RequiredStoreId, id, CurrentUserId, request.RejectionReason);
        var result = await SerializedAsync("leave", () => mediator.Send(command));
        return Ok(result);
    }

    [HttpPost("{id}/undo-approve")]
    [Authorize(Policy = PolicyNames.AtLeastManager)]
    [RequireModulePermission("Leave", ModulePermissionAction.Approve)]
    public async Task<ActionResult<AppResponse<bool>>> UndoLeaveApproval(Guid id)
    {
        if (await DenyApprovalAsync(ApprovalScopeGuard.Kind.Leave, id) is { } denied)
            return Ok(AppResponse<bool>.Error(denied));
        var command = new UndoLeaveApprovalCommand(RequiredStoreId, id, CurrentUserId);
        var result = await SerializedAsync("leave", () => mediator.Send(command));
        return Ok(result);
    }
}
