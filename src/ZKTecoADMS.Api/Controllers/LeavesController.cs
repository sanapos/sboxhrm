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
        var result = await mediator.Send(new GetAnnualLeaveBalanceQuery(employeeId));
        return result.IsSuccess ? Ok(result) : BadRequest(result);
    }

    [HttpPost]
    [Authorize(Policy = PolicyNames.AtLeastEmployee)]
    [RequireModulePermission("Leave", ModulePermissionAction.Create)]
    public async Task<ActionResult<AppResponse<LeaveDto>>> CreateLeave([FromBody] CreateLeaveRequest request)
    {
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
        var managerId = request.EmployeeUserId.HasValue ? CurrentUserId : (ManagerId ?? CurrentUserId);
        var employeeUserId = request.EmployeeUserId ?? CurrentUserId;

        var managerCanSetFlags = IsManager;
        // Quản lý không tự duyệt đơn của chính mình qua «duyệt luôn» (chủ / giám đốc thì được).
        if (employeeUserId == CurrentUserId && !IsAdmin) request.AutoApprove = false;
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
        
        var result = await mediator.Send(command);
        return Ok(result);
    }

    [HttpDelete("{id}")]
    [Authorize(Policy = PolicyNames.AtLeastEmployee)]
    // Hủy (không xóa): handler chỉ cho chủ đơn / quản lý và chỉ đơn đang chờ → ai tạo được đơn thì hủy được đơn của mình;
    // quản lý chỉ có quyền Xóa (không có Tạo) vẫn hủy được đơn của nhân viên như trước.
    [RequireAnyActionOnModule("Leave", ModulePermissionAction.Create, ModulePermissionAction.Delete)]
    public async Task<ActionResult<AppResponse<bool>>> CancelLeave(Guid id)
    {
        var command = new CancelLeaveCommand(RequiredStoreId, id, CurrentUserId, IsManager);
        var result = await mediator.Send(command);
        return Ok(result);
    }

    [HttpDelete("{id}/force")]
    [Authorize(Policy = PolicyNames.AtLeastEmployee)]
    [RequireModulePermission("Leave", ModulePermissionAction.Delete)]
    public async Task<ActionResult<AppResponse<bool>>> ForceDeleteLeave(Guid id)
    {
        var command = new ForceDeleteLeaveCommand(RequiredStoreId, id, CurrentUserId, IsManager);
        var result = await mediator.Send(command);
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
        // Quản lý sửa nội dung đơn: trước đây sửa được mọi đơn ở mọi trạng thái — kể cả kéo đơn nghỉ có lương ĐÃ DUYỆT
        // của chính mình từ 1 lên 5 ngày (vẫn «đã duyệt»), hay đơn của chi nhánh không được giao.
        if (IsManager && !ZKTecoADMS.Application.Authorization.ModulePermissionDefaults.IsSuperRole(CurrentUserRole))
        {
            var lv = await dbContext.Leaves.AsNoTracking()
                .Where(l => l.Id == id && l.StoreId == RequiredStoreId)
                .Select(l => new { l.EmployeeId, l.EmployeeUserId, l.Status })
                .FirstOrDefaultAsync();
            if (lv != null)
            {
                var own = lv.EmployeeId.HasValue ? lv.EmployeeId == EmployeeId : lv.EmployeeUserId == CurrentUserId;
                if (own && lv.Status != LeaveStatus.Pending)
                    return Ok(AppResponse<LeaveDto>.Error("Đơn của chính bạn đã xử lý — nhờ quản lý khác sửa"));
                if (!own && await DenyApprovalAsync(ApprovalScopeGuard.Kind.Leave, id) == ApprovalScopeGuard.OutOfScopeMessage)
                    return Ok(AppResponse<LeaveDto>.Error(ApprovalScopeGuard.OutOfScopeMessage));
            }
        }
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
            status,
            request.ReplacementEmployeeId,
            request.EmployeeId,
            CountAsWork: IsManager ? request.CountAsWork : null,
            SickLeaveMode: request.SickLeaveMode,
            BhxhDocumentNote: request.BhxhDocumentNote);
        
        var result = await mediator.Send(command);
        return Ok(result);
    }

    // Manager endpoints - can view and approve/reject leaves
    [HttpGet("pending")]
    [Authorize(Policy = PolicyNames.AtLeastEmployee)]
    [RequireModulePermission("Leave", ModulePermissionAction.View)]
    public async Task<ActionResult<AppResponse<List<LeaveDto>>>> GetPendingLeaves([FromQuery] PaginationRequest request)
    {
        // Cùng phạm vi duyệt (ApprovalScopeGuard): cấp dưới; chưa khai cấp dưới → cả cửa hàng trong chi nhánh được giao.
        // Đơn của chính mình không hiện để duyệt (không tự duyệt được) — trừ khi được giao đích danh.
        List<Guid>? subordinateUserIds = null;
        if (IsManager && !IsAdmin && await ApprovalVisibleUserIdsAsync() is { } vis)
            subordinateUserIds = vis.Where(u => u != CurrentUserId).ToList();
        var query = new GetPendingLeavesQuery(RequiredStoreId, CurrentUserId, IsManager, request, subordinateUserIds);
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
        List<Guid>? subordinateUserIds = null;
        if (IsManager && !IsAdmin)
            subordinateUserIds = (await ApprovalVisibleUserIdsAsync())?.ToList();
        // Kế toán xem đơn nghỉ cả cửa hàng (tính lương ngày nghỉ có lương).
        var query = new GetAllLeavesQuery(RequiredStoreId, CurrentUserId, IsManager || IsAccountant, request, subordinateUserIds, fromDate, toDate, status);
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
        var result = await mediator.Send(command);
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
        var result = await mediator.Send(command);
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
        var result = await mediator.Send(command);
        return Ok(result);
    }
}
