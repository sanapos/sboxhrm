using ZKTecoADMS.Domain.Enums;
using ZKTecoADMS.Application.Authorization;
using Microsoft.AspNetCore.Authorization;
using ZKTecoADMS.Api.Authorization;
using ZKTecoADMS.Api.Controllers.Base;
using ZKTecoADMS.Application.Constants;
using ZKTecoADMS.Application.Models;
using Mapster;
using ZKTecoADMS.Application.Commands.Benefits.AssignEmployee;
using ZKTecoADMS.Application.Commands.Benefits.Create;
using ZKTecoADMS.Application.Commands.Benefits.Delete;
using ZKTecoADMS.Application.Commands.Benefits.Update;
using ZKTecoADMS.Application.DTOs.Benefits;
using ZKTecoADMS.Application.Queries.Benefits.GetBenefitById;
using ZKTecoADMS.Application.Queries.Benefits.GetBenefits;
using ZKTecoADMS.Application.Queries.Benefits.GetEmployeeBenefit;
using ZKTecoADMS.Application.Queries.Benefits.GetEmployeeBenefits;

namespace ZKTecoADMS.Api.Controllers;

[ApiController]
[Route("api/[controller]")]
public partial class BenefitsController(IMediator mediator) : AuthenticatedControllerBase
{
    /// <summary>
    /// Get all salary profiles
    /// </summary>
    [HttpGet]
    [Authorize(Policy = PolicyNames.ManagerOrAccountant)]
    [RequireAnyModulePermission(ModulePermissionAction.View, "Benefit", "BonusPenalty")]
    public async Task<ActionResult<AppResponse<List<BenefitDto>>>> GetAllProfiles([FromQuery] int? salaryRateType = null)
    {
        var query = new GetBenefitsQuery(RequiredStoreId, salaryRateType);
        var result = await mediator.Send(query);
        if (result.Data is { } list && await HiddenProfileIdsAsync() is { Count: > 0 } hidden)
            result.Data = list.Where(b => !hidden.Contains(b.Id)).ToList();
        await KeepVisibleEmployeesAsync(result.Data ?? []);
        return Ok(result);
    }

    /// <summary>
    /// Get salary profile by ID
    /// </summary>
    [HttpGet("{id}")]
    [Authorize(Policy = PolicyNames.ManagerOrAccountant)]
    [RequireAnyModulePermission(ModulePermissionAction.View, "Benefit", "BonusPenalty")]
    public async Task<ActionResult<AppResponse<BenefitDto>>> GetProfileById(Guid id)
    {
        if ((await HiddenProfileIdsAsync()).Contains(id))
            return NotFound(AppResponse<BenefitDto>.Fail(ZKTecoADMS.Api.Services.ApprovalScopeGuard.OutOfScopeMessage));
        var query = new GetBenefitByIdQuery(RequiredStoreId, id);
        var result = await mediator.Send(query);
        if (result.Data != null) await KeepVisibleEmployeesAsync([result.Data]);
        return result.IsSuccess ? Ok(result) : NotFound(result);
    }

    /// <summary>
    /// Mẫu lương chỉ gán cho nhân viên ngoài phòng — trưởng phòng không xem (thường đặt tên theo người: «Lương Nguyễn Văn A»).
    /// </summary>
    private async Task<HashSet<Guid>> HiddenProfileIdsAsync()
    {
        if (await DepartmentHeadEmployeeIdsAsync() is not { } dept) return [];
        var db = HttpContext.RequestServices.GetRequiredService<ZKTecoADMS.Infrastructure.ZKTecoDbContext>();
        var storeId = RequiredStoreId;
        return [.. await Microsoft.EntityFrameworkCore.EntityFrameworkQueryableExtensions.ToListAsync(
            db.Benefits.Where(b => b.StoreId == storeId && b.EmployeeBenefits.Any() && !b.EmployeeBenefits.Any(x => dept.Contains(x.EmployeeId)))
                .Select(b => b.Id))];
    }

    /// <summary>
    /// Mẫu lương kèm hồ sơ người đang dùng mẫu (SĐT, CCCD, số tài khoản): chỉ giữ người trong phạm vi, cùng luật với
    /// <see cref="GetEmployeeBenefits"/>. Trước đây Quản lý / Trưởng phòng nhận hồ sơ đủ của cả cửa hàng qua danh sách mẫu.
    /// </summary>
    private async Task KeepVisibleEmployeesAsync(List<BenefitDto> profiles)
    {
        if (await VisibleEmployeeIdsAsync() is not { } visible) return;
        foreach (var p in profiles)
            p.Employees = p.Employees?.Where(e => visible.Contains(e.Id)).ToList()!;
    }

    /// <summary>
    /// Create a new salary profile
    /// </summary>
    [HttpPost]
    [Authorize(Policy = PolicyNames.ManagerOrAccountant)]
    [RequireAnyModulePermission(ModulePermissionAction.Create, "SalarySettings", "Benefit")]
    public async Task<ActionResult<AppResponse<BenefitDto>>> CreateProfile([FromBody] CreateBenefitRequest request)
    {
        var command = request.Adapt<CreateBenefitCommand>();
        command.StoreId = RequiredStoreId;
        
        var result = await mediator.Send(command);
        return result.IsSuccess ? Ok(result) : BadRequest(result);
    }

    /// <summary>
    /// Update an existing salary profile
    /// </summary>
    [HttpPut("{id}")]
    [Authorize(Policy = PolicyNames.ManagerOrAccountant)]
    [RequireAnyModulePermission(ModulePermissionAction.Edit, "SalarySettings", "Benefit")]
    public async Task<ActionResult<AppResponse<BenefitDto>>> UpdateProfile(Guid id, [FromBody] UpdateSalaryProfileRequest request)
    {
        var command = request.Adapt<UpdateBenefitCommand>();
        command.StoreId = RequiredStoreId;
        command.Id = id;
        command.ChangedBy = CurrentUserEmail;
                
        var result = await mediator.Send(command);
        return result.IsSuccess ? Ok(result) : BadRequest(result);
    }

    /// <summary>
    /// Delete a salary profile
    /// </summary>
    [HttpDelete("{id}")]
    [Authorize(Policy = PolicyNames.ManagerOrAccountant)]
    [RequireAnyModulePermission(ModulePermissionAction.Delete, "SalarySettings", "Benefit")]
    public async Task<ActionResult<AppResponse<bool>>> DeleteProfile(Guid id)
    {
        var command = new DeleteBenefitCommand(RequiredStoreId, id);
        var result = await mediator.Send(command);
        return result.IsSuccess ? Ok(result) : BadRequest(result);
    }

    /// <summary>
    /// Assign a salary profile to an employee
    /// </summary>
    [HttpPost("assign")]
    [Authorize(Policy = PolicyNames.ManagerOrAccountant)]
    [RequireAnyModulePermission(ModulePermissionAction.Create, "SalarySettings", "Benefit")]
    public async Task<ActionResult<AppResponse<EmployeeBenefitDto>>> AssignEmployee([FromBody] AssignSalaryProfileRequest request)
    {
        // Quản lý chỉ gán lương cho mình + cấp dưới (cùng phạm vi xem lương) — trước đây gán được cho cả cửa hàng.
        if (await VisibleEmployeeIdsAsync() is { } visible && !visible.Contains(request.EmployeeId))
            return StatusCode(StatusCodes.Status403Forbidden,
                AppResponse<EmployeeBenefitDto>.Fail("Nhân viên này không thuộc phạm vi bạn quản lý"));
        var command = request.Adapt<AssignBenefitCommand>() with { ChangedBy = CurrentUserEmail };
        var result = await mediator.Send(command);

        return result.IsSuccess ? Ok(result) : BadRequest(result);
    }

    /// <summary>
    /// Get active salary profile for an employee
    /// </summary>
    [HttpGet("employees/{employeeId}")]
    [Authorize(Policy = PolicyNames.AtLeastEmployee)]
    [RequireAnyModulePermission(ModulePermissionAction.View, "Benefit", "BonusPenalty", "Payroll")]
    public async Task<ActionResult<AppResponse<EmployeeBenefitDto>>> GetEmployeeBenefit(Guid employeeId)
    {
        // Dưới cấp Trưởng phòng (Nhân viên, Thu ngân, Phục vụ…) chỉ xem lương của chính mình.
        if (AccountRolePolicy.RankOf(CurrentUserRole) < AccountRolePolicy.RankOf(nameof(Roles.DepartmentHead)))
        {
            if (!EmployeeId.HasValue || EmployeeId.Value != employeeId)
                return Forbid();
        }
        // Trưởng phòng / Quản lý: chỉ mình + cấp dưới (trước đây xem lương bất kỳ ai, kể cả chủ cửa hàng).
        var visible = await VisibleEmployeeIdsAsync();
        if (visible != null && !visible.Contains(employeeId))
            return Forbid();

        var query = new GetEmployeeBenefitQuery(employeeId);
        var result = await mediator.Send(query);
        return Ok(result);
    }

    /// <summary>
    /// Hồ sơ lương của user đang đăng nhập — không yêu cầu quyền Benefit (NV xem lương của mình).
    /// </summary>
    [HttpGet("me")]
    [Authorize(Policy = PolicyNames.AtLeastEmployee)]
    public async Task<ActionResult<AppResponse<EmployeeBenefitDto>>> GetMyEmployeeBenefit()
    {
        if (!EmployeeId.HasValue)
            return Ok(AppResponse<EmployeeBenefitDto>.Error("Tài khoản chưa liên kết với nhân viên"));

        var query = new GetEmployeeBenefitQuery(EmployeeId.Value);
        var result = await mediator.Send(query);
        return Ok(result);
    }

    /// <summary>
    /// Get active salary profile for an employee
    /// </summary>
    [HttpGet("employees")]
    [Authorize(Policy = PolicyNames.ManagerOrAccountant)]
    [RequireAnyModulePermission(ModulePermissionAction.View, "Benefit", "BonusPenalty", "Payroll")]
    public async Task<ActionResult<AppResponse<IEnumerable<EmployeeBenefitDto>>>> GetEmployeeBenefits()
    {
        var query = new GetEmployeeBenefitsQuery
        {
            ManagerId = CurrentUserId,
            StoreId = CurrentStoreId,
            AllowedEmployeeIds = await VisibleEmployeeIdsAsync(),
        };

        var result = await mediator.Send(query);
        return Ok(result);
    }
}

