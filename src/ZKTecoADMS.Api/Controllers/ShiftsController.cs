using Microsoft.AspNetCore.Authorization;
using Microsoft.EntityFrameworkCore;
using ZKTecoADMS.Api.Authorization;
using ZKTecoADMS.Api.Controllers.Base;
using ZKTecoADMS.Application.Commands.Shifts.CreateShift;
using ZKTecoADMS.Application.Commands.Shifts.DeleteShift;
using ZKTecoADMS.Application.Commands.Shifts.ApproveShift;
using ZKTecoADMS.Application.Commands.Shifts.RejectShift;
using ZKTecoADMS.Application.Commands.Shifts.UpdateShift;
using ZKTecoADMS.Application.Queries.Shifts.GetShiftsByEmployee;
using ZKTecoADMS.Application.Queries.Shifts.GetPendingShifts;
using ZKTecoADMS.Application.Queries.Shifts.GetShiftsByManager;
using ZKTecoADMS.Application.Constants;
using ZKTecoADMS.Application.DTOs.Shifts;
using ZKTecoADMS.Application.Interfaces;
using ZKTecoADMS.Application.Models;
using ZKTecoADMS.Domain.Enums;

namespace ZKTecoADMS.Api.Controllers;

[ApiController]
[Route("api/[controller]")]
public class ShiftsController(
    IMediator mediator,
    IDataScopeService dataScopeService,
    ZKTecoADMS.Infrastructure.ZKTecoDbContext dbContext) : AuthenticatedControllerBase
{
    private const string OutOfScopeMessage = ZKTecoADMS.Api.Services.ApprovalScopeGuard.OutOfScopeMessage;

    /// <summary>
    /// Ca của nhân viên (ApplicationUserId) có thuộc phạm vi người gọi (chốt 14/12/2026): Admin / Giám đốc / Kế toán — cả
    /// cửa hàng; QL / Trưởng phòng — mình + cấp dưới; còn lại — chỉ của mình.
    /// </summary>
    private async Task<bool> UserInScopeAsync(Guid employeeUserId) =>
        await ApprovalVisibleUserIdsAsync() is not { } vis || vis.Contains(employeeUserId);

    /// <summary>Ca theo id có thuộc phạm vi không (không tìm thấy → true, để handler báo «không tìm thấy» như cũ).</summary>
    private async Task<bool> ShiftInScopeAsync(Guid shiftId)
    {
        var storeId = RequiredStoreId;
        var owner = await dbContext.Shifts.AsNoTracking()
            .Where(s => s.Id == shiftId && s.StoreId == storeId)
            .Select(s => (Guid?)s.EmployeeUserId)
            .FirstOrDefaultAsync();
        return owner is not Guid u || await UserInScopeAsync(u);
    }

    [HttpGet("my-shifts")]
    [Authorize(Policy = PolicyNames.AtLeastEmployee)]
    [RequireModulePermission("Shift", ModulePermissionAction.View)]
    public async Task<ActionResult<AppResponse<List<ShiftDto>>>> GetMyShifts([FromQuery]ShiftStatus? status, [FromQuery]Guid? employeeUserId, [FromQuery]PaginationRequest request)
    {
        // Xem ca người khác: chỉ khi thuộc phạm vi quản lý.
        if (employeeUserId is Guid other && other != CurrentUserId && !await UserInScopeAsync(other))
            return StatusCode(StatusCodes.Status403Forbidden, AppResponse<List<ShiftDto>>.Fail(OutOfScopeMessage));
        var query = new GetShiftsByEmployeeQuery(RequiredStoreId, request, employeeUserId ?? CurrentUserId, status);
        var result = await mediator.Send(query);
        return Ok(result);
    }

    [HttpPost]
    [Authorize(Policy = PolicyNames.HourlyEmployeeOnly)]
    [RequireModulePermission("Shift", ModulePermissionAction.Create)]
    public async Task<ActionResult<AppResponse<ShiftDto>>> CreateShift([FromBody] CreateShiftRequest request)
    {
        // Tạo ca cho người khác: chỉ nhân viên thuộc phạm vi quản lý.
        if (request.EmployeeUserId is Guid target && target != CurrentUserId && !await UserInScopeAsync(target))
            return StatusCode(StatusCodes.Status403Forbidden, AppResponse<ShiftDto>.Fail(OutOfScopeMessage));
        var command = new CreateShiftCommand(
            RequiredStoreId,
            request.EmployeeUserId ?? CurrentUserId,
            request.WorkingDays,
            request.MaximumAllowedLateMinutes,
            request.MaximumAllowedEarlyLeaveMinutes,
            request.BreakTimeMinutes,
            request.Description,
            IsManager
        );
        
        var result = await mediator.Send(command);
        return Ok(result);
    }

    [HttpDelete("{id}")]
    [Authorize(Policy = PolicyNames.AtLeastEmployee)]
    [RequireModulePermission("Shift", ModulePermissionAction.Delete)]
    public async Task<ActionResult<AppResponse<bool>>> DeleteShift(Guid id)
    {
        if (!await ShiftInScopeAsync(id))
            return StatusCode(StatusCodes.Status403Forbidden, AppResponse<bool>.Fail(OutOfScopeMessage));
        var command = new DeleteShiftCommand(RequiredStoreId, id);
        var result = await mediator.Send(command);
        return Ok(result);
    }

    // Manager endpoints - can view and approve/reject shifts
    [HttpGet("pending")]
    [Authorize(Policy = PolicyNames.AtLeastManager)]
    [RequireModulePermission("Shift", ModulePermissionAction.View)]
    public async Task<ActionResult<AppResponse<PagedResult<ShiftDto>>>> GetPendingShifts([FromQuery]PaginationRequest request)
    {
        List<Guid>? subordinateUserIds = null;
        if (!IsAdmin)
            subordinateUserIds = await dataScopeService.GetSubordinateUserIdsAsync(CurrentUserId, RequiredStoreId);
        var query = new GetPendingShiftsQuery(RequiredStoreId, CurrentUserId, request, subordinateUserIds);
        var result = await mediator.Send(query);
        return Ok(result);
    }

    [HttpGet("managed")]
    [Authorize(Policy = PolicyNames.AtLeastManager)]
    [RequireModulePermission("Shift", ModulePermissionAction.View)]
    public async Task<ActionResult<AppResponse<PagedResult<ShiftDto>>>> GetManagedShifts([FromQuery] PaginationRequest request)
    {
        List<Guid>? subordinateUserIds = null;
        if (!IsAdmin)
            subordinateUserIds = await dataScopeService.GetSubordinateUserIdsAsync(CurrentUserId, RequiredStoreId);
        var query = new GetShiftsByManagerQuery(RequiredStoreId, CurrentUserId, request, subordinateUserIds);
        var result = await mediator.Send(query);
        return Ok(result);
    }

    [HttpPost("{id}/approve")]
    [Authorize(Policy = PolicyNames.AtLeastManager)]
    [RequireModulePermission("Shift", ModulePermissionAction.Approve)]
    public async Task<ActionResult<AppResponse<ShiftDto>>> ApproveShift(Guid id)
    {
        if (!await ShiftInScopeAsync(id))
            return StatusCode(StatusCodes.Status403Forbidden, AppResponse<ShiftDto>.Fail(OutOfScopeMessage));
        var command = new ApproveShiftCommand(RequiredStoreId, id, CurrentUserId);
        var result = await mediator.Send(command);
        return Ok(result);
    }

    [HttpPost("{id}/reject")]
    [Authorize(Policy = PolicyNames.AtLeastManager)]
    [RequireModulePermission("Shift", ModulePermissionAction.Approve)]
    public async Task<ActionResult<AppResponse<ShiftDto>>> RejectShift(Guid id, [FromBody] RejectShiftRequest request)
    {
        if (!await ShiftInScopeAsync(id))
            return StatusCode(StatusCodes.Status403Forbidden, AppResponse<ShiftDto>.Fail(OutOfScopeMessage));
        var command = new RejectShiftCommand(RequiredStoreId, id, CurrentUserId, request.RejectionReason);
        var result = await mediator.Send(command);
        return Ok(result);
    }

    [HttpPut("{id}/times")]
    [Authorize(Policy = PolicyNames.AtLeastManager)]
    [RequireModulePermission("Shift", ModulePermissionAction.Edit)]
    public async Task<ActionResult<AppResponse<ShiftDto>>> UpdateShiftTimes(Guid id, [FromBody] UpdateShiftTimesRequest request)
    {
        if (!await ShiftInScopeAsync(id))
            return StatusCode(StatusCodes.Status403Forbidden, AppResponse<ShiftDto>.Fail(OutOfScopeMessage));
        var command = new UpdateShiftCommand(RequiredStoreId, id, CurrentUserId, request.CheckInTime, request.CheckOutTime);
        var result = await mediator.Send(command);
        return Ok(result);
    }
}

