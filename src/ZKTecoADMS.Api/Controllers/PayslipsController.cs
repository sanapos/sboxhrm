using Microsoft.AspNetCore.Authorization;
using Microsoft.AspNetCore.Mvc;
using MediatR;
using ZKTecoADMS.Api.Authorization;
using ZKTecoADMS.Api.Controllers.Base;
using ZKTecoADMS.Application.Queries.Payslips.GetEmployeePayslips;
using ZKTecoADMS.Application.Queries.Payslips.GetPayslipAttendanceSnapshot;
using ZKTecoADMS.Application.Queries.Payslips.GetPayslipById;
using ZKTecoADMS.Application.Queries.Payslips.GetStorePayslips;
using ZKTecoADMS.Application.Commands.Payslips.FinalizePayroll;
using ZKTecoADMS.Application.Constants;
using ZKTecoADMS.Application.DTOs.Payslips;
using ZKTecoADMS.Application.Models;
using ZKTecoADMS.Application.Interfaces;
using ZKTecoADMS.Api.Services;
using ZKTecoADMS.Domain.Enums;
using ZKTecoADMS.Infrastructure;

namespace ZKTecoADMS.Api.Controllers;

[ApiController]
[Route("api/[controller]")]
public class PayslipsController(IMediator mediator) : AuthenticatedControllerBase
{
    private async Task<bool> CanSeePayslipOfAsync(Guid? employeeUserId)
    {
        var allowed = await PayslipVisibleUserIdsAsync();
        return allowed == null || (employeeUserId.HasValue && allowed.Contains(employeeUserId.Value));
    }

    /// <summary>
    /// Get all payslips for a specific employee by user ID
    /// </summary>
    [HttpGet("employee/{employeeUserId}")]
    [RequireModulePermission("Payslip", ModulePermissionAction.View)]
    public async Task<ActionResult<AppResponse<List<PayslipDto>>>> GetEmployeePayslips(Guid employeeUserId)
    {
        if (!await CanSeePayslipOfAsync(employeeUserId))
            return Forbid();

        var query = new GetEmployeePayslipsQuery(RequiredStoreId, employeeUserId, IsManager || SeesWholeStore);
        var result = await mediator.Send(query);
        return Ok(result);
    }

    /// <summary>
    /// Get my payslips (for the current logged-in user)
    /// </summary>
    [HttpGet("my-payslips")]
    [RequireModulePermission("Payslip", ModulePermissionAction.View)]
    public async Task<ActionResult<AppResponse<List<PayslipDto>>>> GetMyPayslips()
    {
        var query = new GetEmployeePayslipsQuery(RequiredStoreId, CurrentUserId, IsManager);
        var result = await mediator.Send(query);
        return Ok(result);
    }

    /// <summary>
    /// Search payslips in the current store with optional filters.
    /// Manager/Admin only.
    /// </summary>
    [HttpGet("store")]
    [Authorize(Policy = PolicyNames.ManagerOrAccountant)]
    [RequireModulePermission("Payslip", ModulePermissionAction.View)]
    public async Task<ActionResult<AppResponse<List<PayslipDto>>>> GetStorePayslips(
        [FromQuery] int? year,
        [FromQuery] int? month,
        [FromQuery] Guid? employeeUserId,
        [FromQuery] string? department,
        [FromQuery] DateTime? periodStartFrom,
        [FromQuery] DateTime? periodEndTo)
    {
        var allowed = await PayslipVisibleUserIdsAsync();
        if (allowed != null && employeeUserId.HasValue && !allowed.Contains(employeeUserId.Value))
            return Forbid();
        var query = new GetStorePayslipsQuery(
            RequiredStoreId, year, month, employeeUserId, department, periodStartFrom, periodEndTo);
        var result = await mediator.Send(query);
        // Quản lý / Trưởng phòng: chỉ phiếu của mình và cấp dưới (trước đây trả cả cửa hàng).
        if (allowed != null && result.Data != null)
            result.Data = result.Data.Where(p => p.EmployeeUserId is Guid u && allowed.Contains(u)).ToList();
        return Ok(result);
    }

    /// <summary>
    /// Chốt lương (app bản cũ gửi kèm số đã tính). Máy chủ TÍNH LẠI bằng chương trình tính lương và
    /// chỉ dùng danh sách nhân viên + kỳ từ app — số tiền app gửi không còn được tin (mỗi phiên bản app
    /// có thể tính khác nhau, và ai gọi được API đều ghi được số tùy ý). Bản mới dùng POST api/payroll/finalize.
    /// </summary>
    [HttpPost("finalize")]
    [Authorize(Policy = PolicyNames.ManagerOrAccountant)]
    // Chốt lương = ghi phiếu lương → quyền «Duyệt» bảng lương (trước đây «Xuất»: ai xuất Excel được cũng chốt được).
    [RequireModulePermission("Payroll", ModulePermissionAction.Approve)]
    public async Task<ActionResult<AppResponse<FinalizePayrollResultDto>>> FinalizePayroll(
        [FromBody] FinalizePayrollRequest request,
        [FromServices] ZKTecoADMS.Api.Services.PayrollEngineRunner engine,
        [FromServices] ILogger<PayslipsController> logger,
        CancellationToken ct)
    {
        var ids = request.Items.Where(i => i.EmployeeId.HasValue).Select(i => i.EmployeeId!.Value.ToString()).Distinct().ToList();
        // Trước đây máy chủ thiếu chương trình tính lương, hoặc mọi dòng chỉ có employeeUserId → bỏ qua tính lại và ghi
        // NGUYÊN số tiền app gửi (gửi tay netSalary 50 triệu là có phiếu lương đã duyệt 50 triệu).
        if (request.Items.Count > 0 && (!engine.IsAvailable || request.Items.Any(i => !i.EmployeeId.HasValue)))
            return BadRequest(AppResponse<FinalizePayrollResultDto>.Error(
                !engine.IsAvailable
                    ? "Máy chủ chưa sẵn sàng tính lương — thử lại sau"
                    : "Có nhân viên chưa có hồ sơ — cập nhật app rồi chốt lương lại"));
        if (ids.Count > 0)
        {
            try
            {
                var input = ZKTecoADMS.Api.Services.PayrollEngineRunner.InputFor(
                    HttpContext, IsEmployee, request.PeriodStart, request.PeriodEnd) with { EmployeeIds = ids };
                var (server, _) = await engine.ComputeFinalizeAsync(input, ct);
                server.OverwriteExisting = request.OverwriteExisting;
                request = server;
            }
            catch (ZKTecoADMS.Api.Services.PayrollEngineException ex)
            {
                // Không ghi số app gửi lên khi máy chủ tính lỗi (số tùy ý / sai phiên bản) — báo để thử lại.
                logger.LogWarning("Finalize rejected, engine error: {Err}", ex.Message);
                return BadRequest(AppResponse<FinalizePayrollResultDto>.Error(ex.Message));
            }
        }
        if (await DenyPayrollItemsAsync(request) is { } denied)
            return StatusCode(StatusCodes.Status403Forbidden, AppResponse<FinalizePayrollResultDto>.Error(denied));
        var command = new FinalizePayrollCommand(RequiredStoreId, CurrentUserId, request);
        var result = await mediator.Send(command);
        if (!result.IsSuccess)
            return BadRequest(result);
        return Ok(result);
    }

    /// <summary>
    /// Get a specific payslip by ID
    /// </summary>
    [HttpGet("{id}")]
    [RequireModulePermission("Payslip", ModulePermissionAction.View)]
    public async Task<ActionResult<AppResponse<PayslipDto>>> GetPayslipById(Guid id)
    {
        var query = new GetPayslipByIdQuery(RequiredStoreId, id);
        var result = await mediator.Send(query);

        if (!result.IsSuccess)
            return NotFound(result);

        if (!await CanSeePayslipOfAsync(result.Data?.EmployeeUserId))
            return Forbid();

        return Ok(result);
    }

    /// <summary>
    /// Bản chấm công đính kèm phiếu lương (snapshot độc lập khi chốt lương).
    /// </summary>
    [HttpGet("{id}/attendance-snapshot")]
    [RequireModulePermission("Payslip", ModulePermissionAction.View)]
    public async Task<ActionResult<AppResponse<PayslipAttendanceSnapshotDto>>> GetPayslipAttendanceSnapshot(Guid id)
    {
        var payslipResult = await mediator.Send(new GetPayslipByIdQuery(RequiredStoreId, id));
        if (!payslipResult.IsSuccess || payslipResult.Data == null)
            return NotFound(payslipResult);

        if (!await CanSeePayslipOfAsync(payslipResult.Data.EmployeeUserId))
            return Forbid();

        var query = new GetPayslipAttendanceSnapshotQuery(RequiredStoreId, id);
        var result = await mediator.Send(query);
        if (!result.IsSuccess)
            return NotFound(result);
        return Ok(result);
    }

    public record PayslipFeedbackRequest(string? Reason);

    /// <summary>Nhân viên xác nhận phiếu lương của mình đã đúng.</summary>
    [HttpPost("{id:guid}/confirm")]
    [RequireModulePermission("Payslip", ModulePermissionAction.View)]
    public async Task<ActionResult<AppResponse<object>>> ConfirmMyPayslip(
        Guid id, [FromServices] ZKTecoDbContext db, CancellationToken ct)
    {
        var r = await PayslipFeedbackHelper.ApplyAsync(db, RequiredStoreId, CurrentUserId, id, false, null, ct);
        return r.Ok
            ? Ok(AppResponse<object>.Success(FeedbackView(r.Payslip!)))
            : BadRequest(AppResponse<object>.Fail(r.Error!));
    }

    /// <summary>
    /// Nhân viên khiếu nại phiếu lương của mình (nội dung ≥ 5 ký tự) → báo người được xem Bảng lương.
    /// Theo mẫu khiếu nại thưởng phạt <c>api/hr-finance/me/dispute</c>.
    /// </summary>
    [HttpPost("{id:guid}/dispute")]
    [RequireModulePermission("Payslip", ModulePermissionAction.View)]
    public async Task<ActionResult<AppResponse<object>>> DisputeMyPayslip(
        Guid id, [FromBody] PayslipFeedbackRequest? body,
        [FromServices] ZKTecoDbContext db,
        [FromServices] ISystemNotificationService notifications,
        [FromServices] IModulePermissionService perms,
        [FromServices] ILogger<PayslipsController> logger,
        CancellationToken ct)
    {
        var storeId = RequiredStoreId;
        var r = await PayslipFeedbackHelper.ApplyAsync(db, storeId, CurrentUserId, id, true, body?.Reason, ct);
        if (!r.Ok) return BadRequest(AppResponse<object>.Fail(r.Error!));
        var p = r.Payslip!;
        try
        {
            var to = await PayslipFeedbackHelper.RecipientsAsync(db, perms, storeId, p, CurrentUserId, ct);
            if (to.Count > 0)
            {
                var who = r.EmployeeName.Length > 0 ? r.EmployeeName : "Nhân viên";
                var reason = p.EmployeeFeedbackNote ?? "";
                if (reason.Length > 80) reason = reason[..80].TrimEnd() + "…";
                await notifications.CreateAndSendToUsersAsync(to, NotificationType.Warning,
                    $"{who} khiếu nại phiếu lương T{p.Month:00}/{p.Year}",
                    $"Lý do: {reason}",
                    relatedEntityId: p.Id, relatedEntityType: "Payslip",
                    fromUserId: CurrentUserId, categoryCode: "payroll", storeId: storeId);
            }
        }
        catch (Exception ex) { logger.LogWarning(ex, "Payslip: notify dispute failed"); }
        return Ok(AppResponse<object>.Success(FeedbackView(p)));
    }

    static object FeedbackView(ZKTecoADMS.Domain.Entities.Payslip p) => new
    {
        id = p.Id,
        employeeFeedbackStatus = p.EmployeeFeedbackStatus,
        employeeFeedback = p.EmployeeFeedbackStatus switch
        {
            PayslipFeedbackHelper.Confirmed => "confirmed",
            PayslipFeedbackHelper.Disputed => "disputed",
            _ => "none",
        },
        employeeFeedbackNote = p.EmployeeFeedbackNote,
        employeeFeedbackAt = p.EmployeeFeedbackAt,
    };
}
