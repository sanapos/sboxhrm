using Microsoft.AspNetCore.Authorization;
using Microsoft.EntityFrameworkCore;
using ZKTecoADMS.Api.Authorization;
using ZKTecoADMS.Api.Controllers.Base;
using ZKTecoADMS.Api.Services;
using ZKTecoADMS.Application.Commands.AdvanceRequests;
using ZKTecoADMS.Application.Queries.AdvanceRequests;
using ZKTecoADMS.Application.Constants;
using ZKTecoADMS.Application.DTOs.AdvanceRequests;
using ZKTecoADMS.Application.DTOs.Commons;
using ZKTecoADMS.Application.Interfaces;
using ZKTecoADMS.Application.Models;
using ZKTecoADMS.Domain.Enums;
using ZKTecoADMS.Infrastructure;
using ZKTecoADMS.Infrastructure.Services;

namespace ZKTecoADMS.Api.Controllers;

[ApiController]
[Route("api/[controller]")]
public class AdvanceRequestsController(
    IMediator mediator,
    ZKTecoDbContext context,
    IModulePermissionService modulePermissionService,
    ISystemNotificationService notificationService) : AuthenticatedControllerBase
{
    [HttpGet]
    [Authorize(Policy = PolicyNames.AtLeastEmployee)]
    [RequireAnyModulePermission(ModulePermissionAction.View, "AdvanceRequests", "AdvanceReport")]
    public async Task<ActionResult<AppResponse<PagedResult<AdvanceRequestDto>>>> GetAdvanceRequests(
        [FromQuery] int page = 1,
        [FromQuery] int pageSize = 10,
        [FromQuery] Guid? employeeUserId = null,
        [FromQuery] AdvanceRequestStatus? status = null,
        [FromQuery] DateTime? fromDate = null,
        [FromQuery] DateTime? toDate = null)
    {
        if (IsEmployee && !IsManager)
            employeeUserId = CurrentUserId;

        // QL / Trưởng phòng: phiếu của mình + cấp dưới; Admin / Kế toán: cả cửa hàng (null).
        var visUsers = await ApprovalVisibleUserIdsAsync();
        var visEmps = visUsers == null ? null : await ApprovalVisibleEmployeeIdsAsync();
        var query = new GetAdvanceRequestsQuery(RequiredStoreId, page, pageSize, employeeUserId, status, fromDate, toDate,
            visUsers, visEmps);
        var result = await mediator.Send(query);
        return Ok(result);
    }

    [HttpGet("my")]
    [Authorize(Policy = PolicyNames.AtLeastEmployee)]
    [RequireAnyModulePermission(ModulePermissionAction.View, "AdvanceRequests", "AdvanceReport")]
    public async Task<ActionResult<AppResponse<PagedResult<AdvanceRequestDto>>>> GetMyAdvanceRequests(
        [FromQuery] int page = 1,
        [FromQuery] int pageSize = 10,
        [FromQuery] AdvanceRequestStatus? status = null)
    {
        var query = new GetMyAdvanceRequestsQuery(RequiredStoreId, CurrentUserId, page, pageSize, status);
        var result = await mediator.Send(query);
        return Ok(result);
    }

    [HttpGet("{id}")]
    [Authorize(Policy = PolicyNames.AtLeastEmployee)]
    [RequireModulePermission("AdvanceRequests", ModulePermissionAction.View)]
    public async Task<ActionResult<AppResponse<AdvanceRequestDto>>> GetAdvanceRequestById(Guid id)
    {
        var query = new GetAdvanceRequestByIdQuery(RequiredStoreId, id);
        var result = await mediator.Send(query);
        // Nhân viên chỉ xem phiếu của mình (số tiền ứng là riêng tư); QL / Trưởng phòng: mình + cấp dưới.
        if (result.Data is { } dto && !await InAdvanceScopeAsync(dto.EmployeeUserId, dto.EmployeeId))
            return NotFound(AppResponse<AdvanceRequestDto>.Fail("Không tìm thấy phiếu ứng lương"));
        return Ok(result);
    }

    /// <summary>
    /// Quản lý / kế toán lập, xem phiếu cho người khác; còn lại chỉ của chính mình. Phạm vi cụ thể xem
    /// <see cref="InAdvanceScopeAsync"/> (QL / Trưởng phòng chỉ mình + cấp dưới, chốt 14/12/2026).
    /// </summary>
    private bool SeesAllAdvances => IsManager || IsAccountant;

    /// <summary>
    /// Phiếu ứng (theo user / hồ sơ nhân viên) có thuộc phạm vi người gọi không: Admin / Giám đốc / Kế toán — cả cửa hàng;
    /// QL / Trưởng phòng — mình + cấp dưới; còn lại — chỉ của mình.
    /// </summary>
    private async Task<bool> InAdvanceScopeAsync(Guid? employeeUserId, Guid? employeeId)
    {
        if (!SeesAllAdvances) return await IsOwnAdvanceAsync(employeeUserId, employeeId);
        if (await ApprovalVisibleUserIdsAsync() is not { } visUsers) return true;
        if (employeeUserId is Guid u && visUsers.Contains(u)) return true;
        return employeeId is Guid e && await ApprovalVisibleEmployeeIdsAsync() is { } visEmps && visEmps.Contains(e);
    }

    private async Task<Guid?> OwnEmployeeIdAsync() =>
        await context.Employees.AsNoTracking()
            .Where(e => e.ApplicationUserId == CurrentUserId && e.StoreId == RequiredStoreId)
            .Select(e => (Guid?)e.Id).FirstOrDefaultAsync();

    private async Task<bool> IsOwnAdvanceAsync(Guid? employeeUserId, Guid? employeeId) =>
        employeeUserId == CurrentUserId
        || (employeeId.HasValue && employeeId == await OwnEmployeeIdAsync());

    [HttpPost]
    [Authorize(Policy = PolicyNames.AtLeastEmployee)]
    [RequireModulePermission("AdvanceRequests", ModulePermissionAction.Create)]
    public async Task<ActionResult<AppResponse<AdvanceRequestDto>>> CreateAdvanceRequest([FromBody] CreateAdvanceRequestDto request)
    {
        if (!SeesAllAdvances)
        {
            // Nhân viên chỉ xin ứng cho chính mình — id nhân viên khác trong body bị bỏ qua.
            request.EmployeeUserId = CurrentUserId;
            request.EmployeeId = null;
        }
        else if (request.EmployeeId.HasValue && !await context.Employees.AsNoTracking()
                     .AnyAsync(e => e.Id == request.EmployeeId && e.StoreId == RequiredStoreId))
            return Ok(AppResponse<AdvanceRequestDto>.Error("Nhân viên không thuộc cửa hàng"));
        // QL / Trưởng phòng chỉ lập phiếu cho mình + cấp dưới (Admin / Kế toán: cả cửa hàng).
        if (SeesAllAdvances && await ApprovalVisibleUserIdsAsync() is { } visUsers
            && ((request.EmployeeUserId is Guid tu && !visUsers.Contains(tu))
                || (request.EmployeeId is Guid te && await ApprovalVisibleEmployeeIdsAsync() is { } visEmps && !visEmps.Contains(te))))
            return StatusCode(StatusCodes.Status403Forbidden,
                AppResponse<AdvanceRequestDto>.Fail(ApprovalScopeGuard.OutOfScopeMessage));
        Guid? employeeUserId = request.EmployeeUserId
            ?? (request.EmployeeId == null ? CurrentUserId : (Guid?)null);

        // Kỳ lương trừ ứng: mặc định tháng hiện tại THEO GIỜ VN (máy chủ chạy UTC: 0h–7h ngày 1 trước đây rơi vào tháng trước).
        var now = ZKTecoADMS.Application.Helpers.VnTimeHelper.NowVn();
        if (request.ForMonth is not (>= 1 and <= 12) || request.ForYear is null or < 2000)
        {
            request.ForMonth = now.Month;
            request.ForYear = now.Year;
        }

        var settings = await HrFinanceSettingsHelper.GetAsync(context, RequiredStoreId);
        var installments = Math.Clamp(request.InstallmentCount ?? 1, 1, Math.Max(1, settings.AdvanceMaxInstallments));
        var limitError = await CheckAdvanceLimitAsync(request, employeeUserId, installments, settings);
        if (limitError != null)
            return Ok(AppResponse<AdvanceRequestDto>.Error(limitError));

        var command = new CreateAdvanceRequestCommand(
            RequiredStoreId,
            employeeUserId,
            request.Amount,
            request.Reason,
            request.Note,
            request.ForMonth,
            request.ForYear,
            request.EmployeeId);

        var result = await mediator.Send(command);
        if (result.IsSuccess && result.Data != null && installments > 1)
        {
            var created = await context.AdvanceRequests.AsTracking()
                .FirstOrDefaultAsync(a => a.Id == result.Data.Id);
            if (created != null)
            {
                created.InstallmentCount = installments;
                await context.SaveChangesAsync();
                result.Data.InstallmentCount = installments;
            }
        }
        return Ok(result);
    }

    /// <summary>Hạn mức ứng lương mỗi kỳ (xem trước cho form "Xin ứng").</summary>
    [HttpGet("limit")]
    [Authorize(Policy = PolicyNames.AtLeastEmployee)]
    public async Task<ActionResult<AppResponse<object>>> GetAdvanceLimit(
        [FromQuery] Guid? employeeId, [FromQuery] int? year, [FromQuery] int? month)
    {
        var now = ZKTecoADMS.Application.Helpers.VnTimeHelper.NowVn();
        var y = year ?? now.Year;
        var m = month ?? now.Month;
        // Lương tháng là riêng tư: nhân viên chỉ xem hạn mức của mình; quản lý chỉ xem nhân viên trong cửa hàng.
        var empId = !SeesAllAdvances || employeeId == null
            ? await OwnEmployeeIdAsync()
            : await context.Employees.AsNoTracking()
                .Where(e => e.Id == employeeId && e.StoreId == RequiredStoreId)
                .Select(e => (Guid?)e.Id).FirstOrDefaultAsync();
        // Hạn mức suy ra lương tháng → Quản lý / Trưởng phòng chỉ xem của mình + cấp dưới.
        if (empId.HasValue && SeesAllAdvances && employeeId != null)
        {
            var visible = await VisibleEmployeeIdsAsync();
            if (visible != null && !visible.Contains(empId.Value))
                return StatusCode(StatusCodes.Status403Forbidden, AppResponse<object>.Fail("Không có quyền xem hạn mức của nhân viên này."));
        }
        var settings = await HrFinanceSettingsHelper.GetAsync(context, RequiredStoreId);
        decimal? monthly = empId.HasValue
            ? await HrFinanceSettingsHelper.EstimateMonthlySalaryAsync(context, empId.Value, new DateTime(y, m, 1).AddMonths(1).AddDays(-1))
            : null;
        var limit = HrFinanceSettingsHelper.AdvanceLimit(settings, monthly);
        var used = empId.HasValue ? await UsedInPeriodAsync(empId.Value, y, m) : 0m;
        return Ok(AppResponse<object>.Success(new
        {
            year = y,
            month = m,
            monthlySalary = monthly,
            limitPercent = settings.AdvanceLimitPercent,
            limitAmount = settings.AdvanceLimitAmount,
            limit,
            used,
            remaining = limit.HasValue ? Math.Max(0, limit.Value - used) : (decimal?)null,
            maxInstallments = settings.AdvanceMaxInstallments,
        }));
    }

    private async Task<decimal> UsedInPeriodAsync(Guid employeeId, int year, int month)
    {
        var list = await context.AdvanceRequests.AsNoTracking()
            .Where(a => a.EmployeeId == employeeId
                && (a.Status == AdvanceRequestStatus.Pending || a.Status == AdvanceRequestStatus.Approved))
            .ToListAsync();
        return list.Sum(a => HrFinanceSettingsHelper.AdvanceDeductionForPeriod(a, year, month));
    }

    private async Task<string?> CheckAdvanceLimitAsync(
        CreateAdvanceRequestDto request, Guid? employeeUserId, int installments,
        Domain.Entities.HrFinanceSettings settings)
    {
        var empId = request.EmployeeId;
        if (empId == null && employeeUserId.HasValue)
        {
            var uid = employeeUserId.Value;
            empId = await context.Employees.AsNoTracking()
                .Where(e => e.ApplicationUserId == uid || e.Id == uid)
                .Select(e => (Guid?)e.Id).FirstOrDefaultAsync();
        }
        if (empId == null) return null;

        var y = request.ForYear!.Value;
        var m = request.ForMonth!.Value;
        if (settings.AdvanceMaxRequestsPerPeriod is > 0)
        {
            var count = await context.AdvanceRequests.AsNoTracking()
                .CountAsync(a => a.EmployeeId == empId && a.ForYear == y && a.ForMonth == m
                    && (a.Status == AdvanceRequestStatus.Pending || a.Status == AdvanceRequestStatus.Approved));
            if (count >= settings.AdvanceMaxRequestsPerPeriod)
                return $"Đã đạt số lần ứng tối đa trong kỳ {m:D2}/{y} ({settings.AdvanceMaxRequestsPerPeriod} lần).";
        }

        var monthly = await HrFinanceSettingsHelper.EstimateMonthlySalaryAsync(
            context, empId.Value, new DateTime(y, m, 1).AddMonths(1).AddDays(-1));
        var limit = HrFinanceSettingsHelper.AdvanceLimit(settings, monthly);
        if (limit == null) return null;

        var probe = new Domain.Entities.AdvanceRequest
        {
            Amount = request.Amount, ForYear = y, ForMonth = m, InstallmentCount = installments,
        };
        var need = HrFinanceSettingsHelper.AdvanceDeductionForPeriod(probe, y, m);
        var used = await UsedInPeriodAsync(empId.Value, y, m);
        if (used + need > limit.Value)
        {
            var remaining = Math.Max(0, limit.Value - used);
            return $"Vượt hạn mức ứng kỳ {m:D2}/{y}: hạn mức {limit.Value:N0}đ, đã ứng {used:N0}đ, còn được ứng {remaining:N0}đ"
                + (installments > 1 ? $" (mỗi kỳ trả góp {need:N0}đ)." : ".");
        }
        return null;
    }

    [HttpPost("{id}/approve")]
    [Authorize(Policy = PolicyNames.AtLeastManager)]
    [RequireModulePermission("AdvanceRequests", ModulePermissionAction.Approve)]
    public async Task<ActionResult<AppResponse<AdvanceRequestDto>>> ApproveAdvanceRequest(
        Guid id,
        [FromBody] ApproveAdvanceRequestDto request)
    {
        if (await DenyApprovalAsync(ApprovalScopeGuard.Kind.Advance, id) is { } denied)
            return Ok(AppResponse<AdvanceRequestDto>.Error(denied));
        var storeId = RequiredStoreId;
        var command = new ApproveAdvanceRequestCommand(
            storeId,
            id,
            CurrentUserId,
            request.IsApproved,
            request.RejectionReason,
            request.ApprovedAmount);

        var result = await mediator.Send(command);

        try
        {
            if (result.IsSuccess && request.IsApproved
                && result.Data?.Status == AdvanceRequestStatus.Approved)
            {
                await TryCreateAdvancePendingCashAsync(id, storeId);
            }
        }
        catch { /* finance hook is best-effort */ }

        return Ok(result);
    }

    [HttpDelete("{id}")]
    [Authorize(Policy = PolicyNames.AtLeastEmployee)]
    [RequireModulePermission("AdvanceRequests", ModulePermissionAction.Delete)]
    public async Task<ActionResult<AppResponse<bool>>> DeleteAdvanceRequest(Guid id)
    {
        var adv = await context.AdvanceRequests.AsNoTracking()
            .Where(a => a.Id == id && a.StoreId == RequiredStoreId)
            .Select(a => new { a.IsPaid, a.EmployeeUserId, a.EmployeeId, a.ForYear, a.ForMonth, a.InstallmentCount })
            .FirstOrDefaultAsync();
        if (adv == null)
            return Ok(AppResponse<bool>.Error("Không tìm thấy phiếu ứng lương"));
        // NV chỉ xóa phiếu của mình; QL / Trưởng phòng chỉ phiếu của mình + cấp dưới (xóa phiếu đã chi = hủy phiếu chi).
        if (!await InAdvanceScopeAsync(adv.EmployeeUserId, adv.EmployeeId))
            return Ok(AppResponse<bool>.Error(SeesAllAdvances
                ? ApprovalScopeGuard.OutOfScopeMessage
                : "Chỉ xóa được phiếu ứng của chính mình"));
        // Xóa phiếu đã chi = hủy luôn phiếu chi (sửa chi nhầm). Nhưng nếu kỳ lương trừ khoản này đã chốt thì
        // xóa làm mất khoản trừ đã tính vào bảng lương → chặn.
        if (adv.IsPaid && await DeductPeriodFinalizedAsync(adv.EmployeeId, adv.EmployeeUserId, adv.ForYear, adv.ForMonth, adv.InstallmentCount))
            return Ok(AppResponse<bool>.Error("Khoản ứng đã được trừ vào bảng lương đã chốt — không xóa được"));
        var command = new DeleteAdvanceRequestCommand(RequiredStoreId, id);
        var result = await mediator.Send(command);
        return Ok(result);
    }

    [HttpPost("{id}/undo-approve")]
    [Authorize(Policy = PolicyNames.AtLeastManager)]
    [RequireModulePermission("AdvanceRequests", ModulePermissionAction.Approve)]
    public async Task<ActionResult<AppResponse<AdvanceRequestDto>>> UndoApproveAdvanceRequest(Guid id)
    {
        if (await DenyApprovalAsync(ApprovalScopeGuard.Kind.Advance, id) is { } denied)
            return Ok(AppResponse<AdvanceRequestDto>.Error(denied));
        var storeId = RequiredStoreId;
        var command = new UndoApproveAdvanceRequestCommand(storeId, id, CurrentUserId);
        var result = await mediator.Send(command);

        try
        {
            if (result.IsSuccess)
            {
                var linked = await PaymentFinanceHelper.ResolveLinkedAsync(
                    context, storeId, PaymentFinanceHelper.AdvanceNote(id));
                if (linked != null && !linked.IsPaid)
                {
                    PaymentFinanceHelper.CancelLinkedCashTransaction(linked, "Hoàn duyệt yêu cầu ứng lương");
                    await context.SaveChangesAsync();
                }
            }
        }
        catch { /* finance hook is best-effort */ }

        return Ok(result);
    }

    [HttpPost("{id}/cancel")]
    [Authorize(Policy = PolicyNames.AtLeastEmployee)]
    [RequireModulePermission("AdvanceRequests", ModulePermissionAction.Create)]
    public async Task<ActionResult<AppResponse<bool>>> CancelAdvanceRequest(Guid id)
    {
        // Hủy phiếu của người khác: chỉ khi phiếu thuộc phạm vi quản lý (ngoài phạm vi → chỉ hủy được phiếu của mình).
        var canCancelOthers = User.IsInRole("Manager") || User.IsInRole("Admin");
        if (canCancelOthers)
        {
            var target = await context.AdvanceRequests.AsNoTracking()
                .Where(a => a.Id == id && a.StoreId == RequiredStoreId)
                .Select(a => new { a.EmployeeUserId, a.EmployeeId })
                .FirstOrDefaultAsync();
            canCancelOthers = target == null || await InAdvanceScopeAsync(target.EmployeeUserId, target.EmployeeId);
        }
        var command = new CancelAdvanceRequestCommand(
            RequiredStoreId,
            id,
            CurrentUserId,
            canCancelOthers);
        var result = await mediator.Send(command);
        return Ok(result);
    }

    [HttpPost("{id}/pay")]
    [Authorize(Policy = PolicyNames.AtLeastManager)]
    [RequireModulePermission("AdvanceRequests", ModulePermissionAction.Approve)]
    public async Task<ActionResult<AppResponse<AdvanceRequestDto>>> PayAdvanceRequest(Guid id, [FromBody] PayAdvanceRequestDto? request = null)
    {
        if (await DenyApprovalAsync(ApprovalScopeGuard.Kind.Advance, id) is { } denied)
            return Ok(AppResponse<AdvanceRequestDto>.Error(denied));
        await MoveToOpenPeriodBeforePayAsync(id);
        var command = new PayAdvanceRequestCommand(
            RequiredStoreId,
            id,
            CurrentUserId,
            request?.PaymentMethod);

        var result = await mediator.Send(command);
        return Ok(result);
    }

    [HttpPost("bulk-approve")]
    [Authorize(Policy = PolicyNames.AtLeastManager)]
    [RequireModulePermission("AdvanceRequests", ModulePermissionAction.Approve)]
    public async Task<ActionResult<AppResponse<BulkResultDto>>> BulkApprove([FromBody] BulkApproveDto request)
    {
        var storeId = RequiredStoreId;
        int success = 0, failed = 0;
        foreach (var id in request.Ids)
        {
            try
            {
                if (await DenyApprovalAsync(ApprovalScopeGuard.Kind.Advance, id) != null) { failed++; continue; }
                var command = new ApproveAdvanceRequestCommand(storeId, id, CurrentUserId, true, null);
                var result = await mediator.Send(command);
                if (result.IsSuccess)
                {
                    success++;
                    if (result.Data?.Status == AdvanceRequestStatus.Approved)
                        await TryCreateAdvancePendingCashAsync(id, storeId);
                }
                else failed++;
            }
            catch { failed++; }
        }
        return Ok(AppResponse<BulkResultDto>.Success(new BulkResultDto(success, failed)));
    }

    [HttpPost("bulk-reject")]
    [Authorize(Policy = PolicyNames.AtLeastManager)]
    [RequireModulePermission("AdvanceRequests", ModulePermissionAction.Approve)]
    public async Task<ActionResult<AppResponse<BulkResultDto>>> BulkReject([FromBody] BulkRejectDto request)
    {
        int success = 0, failed = 0;
        foreach (var id in request.Ids)
        {
            try
            {
                if (await DenyApprovalAsync(ApprovalScopeGuard.Kind.Advance, id) != null) { failed++; continue; }
                var command = new ApproveAdvanceRequestCommand(RequiredStoreId, id, CurrentUserId, false, request.Reason);
                var result = await mediator.Send(command);
                if (result.IsSuccess) success++; else failed++;
            }
            catch { failed++; }
        }
        return Ok(AppResponse<BulkResultDto>.Success(new BulkResultDto(success, failed)));
    }

    [HttpPost("bulk-pay")]
    [Authorize(Policy = PolicyNames.AtLeastManager)]
    [RequireModulePermission("AdvanceRequests", ModulePermissionAction.Approve)]
    public async Task<ActionResult<AppResponse<BulkResultDto>>> BulkPay([FromBody] BulkPayDto request)
    {
        int success = 0, failed = 0;
        foreach (var id in request.Ids)
        {
            try
            {
                if (await DenyApprovalAsync(ApprovalScopeGuard.Kind.Advance, id) != null) { failed++; continue; }
                await MoveToOpenPeriodBeforePayAsync(id);
                var command = new PayAdvanceRequestCommand(RequiredStoreId, id, CurrentUserId, request.PaymentMethod);
                var result = await mediator.Send(command);
                if (result.IsSuccess) success++; else failed++;
            }
            catch { failed++; }
        }
        return Ok(AppResponse<BulkResultDto>.Success(new BulkResultDto(success, failed)));
    }

    /// <summary>Kỳ lương trừ khoản ứng (ForMonth … + số kỳ trả dần) đã có phiếu lương chốt (khác nháp)?</summary>
    private async Task<bool> DeductPeriodFinalizedAsync(
        Guid? employeeId, Guid? employeeUserId, int? forYear, int? forMonth, int installmentCount)
    {
        if (forYear is not int fy || forMonth is not int fm) return false;
        var from = fy * 12 + fm - 1;
        var to = from + Math.Max(1, installmentCount) - 1;
        return await context.Payslips.AsNoTracking().AnyAsync(p =>
            p.StoreId == RequiredStoreId && p.Status != PayslipStatus.Draft
            && ((employeeId.HasValue && p.EmployeeId == employeeId)
                || (employeeUserId.HasValue && p.EmployeeUserId == employeeUserId))
            && p.Year * 12 + p.Month - 1 >= from && p.Year * 12 + p.Month - 1 <= to);
    }

    /// <summary>
    /// Chi khoản ứng sau khi kỳ lương trừ nó đã chốt → bảng lương đã chốt không trừ, kỳ sau cũng không (lệch kỳ) →
    /// mất khoản trừ. Trước khi chi: dời «trừ vào lương tháng» sang kỳ đầu tiên chưa chốt của nhân viên đó.
    /// </summary>
    private async Task MoveToOpenPeriodBeforePayAsync(Guid id)
    {
        var adv = await context.AdvanceRequests.AsNoTracking()
            .FirstOrDefaultAsync(a => a.Id == id && a.StoreId == RequiredStoreId);
        if (adv == null || adv.IsPaid || adv.ForYear is not int fy || adv.ForMonth is not int fm) return;
        var closed = (await context.Payslips.AsNoTracking()
                .Where(p => p.StoreId == RequiredStoreId && p.Status != PayslipStatus.Draft
                            && ((adv.EmployeeId.HasValue && p.EmployeeId == adv.EmployeeId)
                                || (adv.EmployeeUserId.HasValue && p.EmployeeUserId == adv.EmployeeUserId))
                            && p.Year * 12 + p.Month - 1 >= fy * 12 + fm - 1)
                .Select(p => p.Year * 12 + p.Month - 1)
                .ToListAsync())
            .ToHashSet();
        var idx = fy * 12 + fm - 1;
        if (!closed.Contains(idx)) return;
        while (closed.Contains(idx)) idx++;
        int ny = idx / 12, nm = idx % 12 + 1;
        await context.AdvanceRequests.Where(a => a.Id == id && a.StoreId == RequiredStoreId && !a.IsPaid)
            .ExecuteUpdateAsync(s => s.SetProperty(a => a.ForYear, ny).SetProperty(a => a.ForMonth, nm)
                .SetProperty(a => a.UpdatedAt, DateTime.UtcNow));
    }

    private async Task TryCreateAdvancePendingCashAsync(Guid advanceId, Guid storeId)
    {
        var advance = await context.AdvanceRequests
            .Include(a => a.Employee)
            .Include(a => a.EmployeeUser)
            .FirstOrDefaultAsync(a => a.Id == advanceId && a.StoreId == storeId);
        if (advance == null) return;

        var cashTx = await PaymentFinanceHelper.CreateAdvancePendingOnApproveAsync(
            context, advance, storeId, CurrentUserId);
        if (cashTx == null) return;

        await CashTransactionNotificationHelper.NotifyOnCreatedAsync(
            context, modulePermissionService, notificationService,
            cashTx, CurrentUserId, storeId);

        try
        {
            if (advance.EmployeeUserId.HasValue && advance.EmployeeUserId != CurrentUserId)
            {
                var payoutAmount = advance.ApprovedAmount ?? advance.Amount;
                await notificationService.CreateAndSendAsync(
                    advance.EmployeeUserId.Value,
                    NotificationType.Info,
                    $"Ứng lương {payoutAmount.ToString("N0", System.Globalization.CultureInfo.GetCultureInfo("vi-VN"))}đ đã duyệt",
                    "Đang chờ kế toán chi tiền",
                    relatedEntityId: advance.Id,
                    relatedEntityType: "AdvanceRequest",
                    fromUserId: CurrentUserId,
                    categoryCode: "payroll",
                    storeId: storeId);
            }
        }
        catch { /* best-effort */ }
    }
}
