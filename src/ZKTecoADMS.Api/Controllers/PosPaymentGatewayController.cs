using Microsoft.AspNetCore.Authorization;
using Microsoft.AspNetCore.Mvc;
using Microsoft.EntityFrameworkCore;
using ZKTecoADMS.Api.Authorization;
using ZKTecoADMS.Api.Controllers.Base;
using ZKTecoADMS.Api.Controllers.Filters;
using ZKTecoADMS.Api.Services;
using ZKTecoADMS.Api.Services.PaymentGateway;
using ZKTecoADMS.Application.Constants;
using ZKTecoADMS.Application.Models;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Domain.Enums;
using ZKTecoADMS.Infrastructure;

namespace ZKTecoADMS.Api.Controllers;

[ApiController]
[Route("api/pos/payment-gateway")]
[Authorize]
public class PosPaymentGatewayController(
    ZKTecoDbContext db,
    IPosPaymentGatewayService gateway,
    IPosNotificationCreditService creditService,
    IPosPlatformNotificationCreditService platformCreditService,
    IPosPlatformTingeeSettingService platformTingeeService,
    ITingeeMerchantProvisioningService tingeeProvision) : AuthenticatedControllerBase
{
    private bool TryGetStoreId(out Guid storeId)
    {
        storeId = Guid.Empty;
        if (CurrentStoreId is { } sid && sid != Guid.Empty)
        {
            storeId = sid;
            return true;
        }
        return false;
    }

    [HttpGet("settings")]
    [RequireModulePermission("PosSell", ModulePermissionAction.View)]
    public async Task<ActionResult<AppResponse<PaymentGatewaySettingDto>>> GetSettings(CancellationToken ct)
    {
        if (!TryGetStoreId(out var storeId))
            return BadRequest(AppResponse<PaymentGatewaySettingDto>.Fail("Thiếu cửa hàng"));
        var dto = await gateway.GetSettingsAsync(storeId, ct);
        if (dto == null)
        {
            dto = new PaymentGatewaySettingDto(
                PosPaymentNotifyProvider.VietQr.ToString(),
                false, null, false, null, null, null, false, false);
        }
        return Ok(AppResponse<PaymentGatewaySettingDto>.Success(dto));
    }

    /// <summary>Cổng nhận tiền chuyển khoản: chỉ người có quyền sửa «Tài khoản ngân hàng».</summary>
    [HttpPut("settings")]
    [RequireModulePermission("BankAccount", ModulePermissionAction.Edit)]
    // Trước đây máy bán chỉ nạp cổng thanh toán lúc mở màn; giờ báo các máy nạp lại.
    [ZKTecoADMS.Api.Controllers.Filters.NotifyPosFloor("settingsChanged")]
    public async Task<ActionResult<AppResponse<PaymentGatewaySettingDto>>> UpsertSettings(
        [FromBody] PaymentGatewaySettingUpsertRequest req, CancellationToken ct,
        [FromServices] ZKTecoADMS.Application.Interfaces.ISystemNotificationService notifications)
    {
        if (!TryGetStoreId(out var storeId))
            return BadRequest(AppResponse<PaymentGatewaySettingDto>.Fail("Thiếu cửa hàng"));
        req = PaymentGatewaySettingsGuard.ForStoreUser(req, User.IsInRole(nameof(Roles.SuperAdmin)));
        PaymentGatewaySettingDto dto;
        try
        {
            dto = await gateway.UpsertSettingsAsync(storeId, req, CurrentUserEmail, ct);
        }
        catch (InvalidOperationException ex)
        {
            return BadRequest(AppResponse<PaymentGatewaySettingDto>.Fail(ex.Message));
        }
        await StoreOwnerNotifier.NotifyAsync(db, notifications, storeId, "Thay đổi cổng thanh toán",
            $"Cấu hình nhận tiền chuyển khoản ({dto.DefaultTransferProvider}) được cập nhật — bởi {CurrentUserEmail ?? "không rõ"}",
            "PaymentGateway", CurrentUserId);
        return Ok(AppResponse<PaymentGatewaySettingDto>.Success(dto));
    }

    public record TransferOrderRequest(List<string?>? Order);
    public record TransferOrderDto(IReadOnlyList<string> Order);

    /// <summary>
    /// Sắp thứ tự ưu tiên tài khoản nhận chuyển khoản trên màn bán hàng (đứng đầu = mặc định khi bấm «Chuyển khoản»).
    /// Trước đây thứ tự cố định Tingee → VietQR → từng STK → loa MoMo, thu ngân phải đổi tay ở mỗi đơn.
    /// </summary>
    [HttpPut("transfer-order")]
    [RequireModulePermission("BankAccount", ModulePermissionAction.Edit)]
    [ZKTecoADMS.Api.Controllers.Filters.NotifyPosFloor("settingsChanged")]
    public async Task<ActionResult<AppResponse<TransferOrderDto>>> SetTransferOrder(
        [FromBody] TransferOrderRequest req, CancellationToken ct,
        [FromServices] ZKTecoADMS.Application.Interfaces.ISystemNotificationService notifications)
    {
        if (!TryGetStoreId(out var storeId))
            return BadRequest(AppResponse<TransferOrderDto>.Fail("Thiếu cửa hàng"));
        var bankIds = (await db.BankAccounts.AsNoTracking()
            .Where(x => x.StoreId == storeId && x.IsActive)
            .Select(x => x.Id).ToListAsync(ct)).ToHashSet();
        var order = TransferPriorityOrder.Normalize(req.Order, bankIds);
        if (order.Count == 0 && req.Order is { Count: > 0 })
            return BadRequest(AppResponse<TransferOrderDto>.Fail("Tài khoản đã bị xóa hoặc ngừng dùng — tải lại rồi sắp xếp lại"));

        var row = await GetOrCreateGatewayRowAsync(storeId, ct);
        var changed = !TransferPriorityOrder.Read(row.ExtraJson).SequenceEqual(order);
        if (changed)
        {
            row.ExtraJson = TransferPriorityOrder.Write(row.ExtraJson, order);
            row.UpdatedAt = DateTime.UtcNow;
            row.UpdatedBy = CurrentUserEmail;
            await db.SaveChangesAsync(ct);
            await StoreOwnerNotifier.NotifyAsync(db, notifications, storeId, "Thay đổi tài khoản nhận tiền",
                $"Thứ tự ưu tiên tài khoản nhận chuyển khoản trên màn bán được sắp lại — bởi {CurrentUserEmail ?? "không rõ"}",
                "PaymentGateway", CurrentUserId);
        }
        return Ok(AppResponse<TransferOrderDto>.Success(new TransferOrderDto(order)));
    }

    [HttpGet("credits")]
    [RequireModulePermission("PosSell", ModulePermissionAction.View)]
    public async Task<ActionResult<AppResponse<NotificationCreditBalanceDto>>> GetCredits(CancellationToken ct)
    {
        if (!TryGetStoreId(out var storeId))
            return BadRequest(AppResponse<NotificationCreditBalanceDto>.Fail("Thiếu cửa hàng"));
        var bal = await creditService.GetBalanceAsync(storeId, ct);
        return Ok(AppResponse<NotificationCreditBalanceDto>.Success(bal));
    }

    [HttpGet("credit-packages")]
    [RequireModulePermission("PosSell", ModulePermissionAction.View)]
    public async Task<ActionResult<AppResponse<List<NotificationCreditPackageDto>>>> ListPublicPackages(
        CancellationToken ct)
    {
        var rows = await db.PosNotificationCreditPackages.AsNoTracking()
            .Where(x => x.IsActive && x.IsPublic && x.Deleted == null)
            .OrderBy(x => x.SortOrder).ThenBy(x => x.Price)
            .Select(x => new NotificationCreditPackageDto(
                x.Id, x.Name, x.CreditCount, x.Price, x.Description, x.IsActive, x.IsPublic, x.SortOrder))
            .ToListAsync(ct);
        return Ok(AppResponse<List<NotificationCreditPackageDto>>.Success(rows));
    }

    [HttpGet("credit-ledgers")]
    [RequireModulePermission("PosSell", ModulePermissionAction.View)]
    public async Task<ActionResult<AppResponse<List<NotificationCreditLedgerDto>>>> ListCreditLedgers(
        [FromQuery] int limit = 50,
        CancellationToken ct = default)
    {
        if (!TryGetStoreId(out var storeId))
            return BadRequest(AppResponse<List<NotificationCreditLedgerDto>>.Fail("Thiếu cửa hàng"));

        limit = Math.Clamp(limit, 1, 200);
        var rows = await db.PosNotificationCreditLedgers.AsNoTracking()
            .Where(x => x.StoreId == storeId && x.Deleted == null)
            .OrderByDescending(x => x.CreatedAt)
            .Take(limit)
            .Select(x => new NotificationCreditLedgerDto(
                x.Id,
                x.Delta,
                x.BalanceAfter,
                x.Source.ToString(),
                x.ProviderTransactionCode,
                x.Note,
                x.CreatedAt))
            .ToListAsync(ct);
        return Ok(AppResponse<List<NotificationCreditLedgerDto>>.Success(rows));
    }

    [HttpPost("credit-purchases")]
    [RequireModulePermission("PosSell", ModulePermissionAction.Create)]
    public async Task<ActionResult<AppResponse<NotificationCreditPurchaseDto>>> CreateCreditPurchase(
        [FromBody] CreateCreditPurchaseRequest req, CancellationToken ct)
    {
        if (!TryGetStoreId(out var storeId))
            return BadRequest(AppResponse<NotificationCreditPurchaseDto>.Fail("Thiếu cửa hàng"));
        try
        {
            var dto = await gateway.CreateCreditPurchaseAsync(storeId, req, CurrentUserEmail, ct);
            return Ok(AppResponse<NotificationCreditPurchaseDto>.Success(dto));
        }
        catch (InvalidOperationException ex)
        {
            return BadRequest(AppResponse<NotificationCreditPurchaseDto>.Fail(ex.Message));
        }
    }

    [HttpGet("credit-purchases")]
    [RequireModulePermission("PosSell", ModulePermissionAction.View)]
    public async Task<ActionResult<AppResponse<List<NotificationCreditPurchaseDto>>>> ListCreditPurchases(
        [FromQuery] string? status,
        [FromQuery] int limit = 20,
        CancellationToken ct = default)
    {
        if (!TryGetStoreId(out var storeId))
            return BadRequest(AppResponse<List<NotificationCreditPurchaseDto>>.Fail("Thiếu cửa hàng"));
        var rows = await gateway.ListCreditPurchasesAsync(storeId, status, limit, ct);
        return Ok(AppResponse<List<NotificationCreditPurchaseDto>>.Success(rows));
    }

    [HttpGet("credit-purchases/{id:guid}")]
    [RequireModulePermission("PosSell", ModulePermissionAction.View)]
    public async Task<ActionResult<AppResponse<NotificationCreditPurchaseDto>>> GetCreditPurchase(
        Guid id, CancellationToken ct)
    {
        if (!TryGetStoreId(out var storeId))
            return BadRequest(AppResponse<NotificationCreditPurchaseDto>.Fail("Thiếu cửa hàng"));
        var dto = await gateway.GetCreditPurchaseAsync(storeId, id, ct);
        if (dto == null)
            return NotFound(AppResponse<NotificationCreditPurchaseDto>.Fail("Không tìm thấy đơn mua credit"));
        return Ok(AppResponse<NotificationCreditPurchaseDto>.Success(dto));
    }

    [HttpPost("transfer-intents")]
    [RequireModulePermission("PosSell", ModulePermissionAction.Create)]
    public async Task<ActionResult<AppResponse<TransferPaymentIntentDto>>> CreateIntent(
        [FromBody] CreateTransferIntentRequest req, CancellationToken ct)
    {
        if (!TryGetStoreId(out var storeId))
            return BadRequest(AppResponse<TransferPaymentIntentDto>.Fail("Thiếu cửa hàng"));
        try
        {
            var dto = await gateway.CreateTransferIntentAsync(storeId, req, CurrentUserEmail, ct);
            return Ok(AppResponse<TransferPaymentIntentDto>.Success(dto));
        }
        catch (InvalidOperationException ex)
        {
            return BadRequest(AppResponse<TransferPaymentIntentDto>.Fail(ex.Message));
        }
    }

    [HttpGet("transfer-intents")]
    [RequireModulePermission("PosSell", ModulePermissionAction.View)]
    public async Task<ActionResult<AppResponse<List<TransferPaymentIntentDto>>>> ListIntents(
        [FromQuery] string? status,
        [FromQuery] int limit = 50,
        [FromQuery] DateTime? from = null,
        [FromQuery] DateTime? to = null,
        CancellationToken ct = default)
    {
        if (!TryGetStoreId(out var storeId))
            return BadRequest(AppResponse<List<TransferPaymentIntentDto>>.Fail("Thiếu cửa hàng"));
        var rows = await gateway.ListTransferIntentsAsync(storeId, status, limit, from, to, ct);
        return Ok(AppResponse<List<TransferPaymentIntentDto>>.Success(rows));
    }

    [HttpGet("transfer-intents/{id:guid}")]
    [RequireModulePermission("PosSell", ModulePermissionAction.View)]
    public async Task<ActionResult<AppResponse<TransferPaymentIntentDto>>> GetIntent(Guid id, CancellationToken ct)
    {
        if (!TryGetStoreId(out var storeId))
            return BadRequest(AppResponse<TransferPaymentIntentDto>.Fail("Thiếu cửa hàng"));
        var dto = await gateway.GetTransferIntentAsync(storeId, id, ct);
        if (dto == null)
            return NotFound(AppResponse<TransferPaymentIntentDto>.Fail("Không tìm thấy"));
        return Ok(AppResponse<TransferPaymentIntentDto>.Success(dto));
    }

    [HttpPost("transfer-intents/{id:guid}/complete")]
    [RequireModulePermission("PosSell", ModulePermissionAction.Edit)]
    public async Task<ActionResult<AppResponse<TransferPaymentIntentDto>>> CompleteIntent(
        Guid id, CancellationToken ct)
    {
        if (!TryGetStoreId(out var storeId))
            return BadRequest(AppResponse<TransferPaymentIntentDto>.Fail("Thiếu cửa hàng"));
        var row = await db.PosTransferPaymentIntents.AsTracking()
            .FirstOrDefaultAsync(x => x.Id == id && x.StoreId == storeId && x.Deleted == null, ct);
        if (row == null)
            return NotFound(AppResponse<TransferPaymentIntentDto>.Fail("Không tìm thấy"));
        if (row.Status != PosTransferPaymentIntentStatus.Confirmed)
            return BadRequest(AppResponse<TransferPaymentIntentDto>.Fail("Đơn chưa được xác nhận chuyển khoản"));
        row.Status = PosTransferPaymentIntentStatus.Completed;
        row.CompletedAt = DateTime.UtcNow;
        row.UpdatedAt = DateTime.UtcNow;
        row.UpdatedBy = CurrentUserEmail;
        await db.SaveChangesAsync(ct);
        var dto = await gateway.GetTransferIntentAsync(storeId, id, ct);
        return Ok(AppResponse<TransferPaymentIntentDto>.Success(dto!));
    }

    public record TransferReviewRequest(string? Note);

    /// <summary>
    /// Báo cáo đối soát: đánh dấu một khoản tiền về «Đã xử lý» (đã rà tay) kèm ghi chú → rời mục «Cần rà».
    /// Chỉ cho khoản ĐÃ nhận tiền; gọi lại = sửa ghi chú.
    /// </summary>
    [HttpPost("transfer-intents/{id:guid}/review")]
    [RequireModulePermission("PosSell", ModulePermissionAction.Edit)]
    public async Task<ActionResult<AppResponse<TransferPaymentIntentDto>>> ReviewIntent(
        Guid id, [FromBody] TransferReviewRequest? req, CancellationToken ct)
        => await SetReviewAsync(id, mark: true, req?.Note, ct);

    [HttpDelete("transfer-intents/{id:guid}/review")]
    [RequireModulePermission("PosSell", ModulePermissionAction.Edit)]
    public async Task<ActionResult<AppResponse<TransferPaymentIntentDto>>> UnreviewIntent(
        Guid id, CancellationToken ct)
        => await SetReviewAsync(id, mark: false, null, ct);

    async Task<ActionResult<AppResponse<TransferPaymentIntentDto>>> SetReviewAsync(
        Guid id, bool mark, string? note, CancellationToken ct)
    {
        if (!TryGetStoreId(out var storeId))
            return BadRequest(AppResponse<TransferPaymentIntentDto>.Fail("Thiếu cửa hàng"));
        var row = await db.PosTransferPaymentIntents.AsTracking()
            .FirstOrDefaultAsync(x => x.Id == id && x.StoreId == storeId && x.Deleted == null, ct);
        if (row == null)
            return NotFound(AppResponse<TransferPaymentIntentDto>.Fail("Không tìm thấy giao dịch"));
        if (mark && row.Status is not (PosTransferPaymentIntentStatus.Confirmed
                or PosTransferPaymentIntentStatus.Completed or PosTransferPaymentIntentStatus.Underpaid))
            return BadRequest(AppResponse<TransferPaymentIntentDto>.Fail("Giao dịch chưa nhận tiền — chưa có gì để đối soát"));

        row.TransferContent = mark
            ? TransferReview.Apply(row.TransferContent, DateTime.UtcNow, CurrentUserEmail, note)
            : TransferReview.Strip(row.TransferContent);
        row.UpdatedAt = DateTime.UtcNow;
        row.UpdatedBy = CurrentUserEmail;
        await db.SaveChangesAsync(ct);
        return Ok(AppResponse<TransferPaymentIntentDto>.Success(PosPaymentGatewayService.MapIntent(row)));
    }

    // ── SuperAdmin: quản lý gói & cấp credit ────────────────────────────────

    [HttpGet("admin/credit-packages")]
    [Authorize(Roles = nameof(Roles.SuperAdmin))]
    public async Task<ActionResult<AppResponse<List<NotificationCreditPackageDto>>>> AdminListPackages(
        CancellationToken ct)
    {
        var rows = await db.PosNotificationCreditPackages.AsNoTracking()
            .Where(x => x.Deleted == null)
            .OrderBy(x => x.SortOrder).ThenBy(x => x.Name)
            .Select(x => new NotificationCreditPackageDto(
                x.Id, x.Name, x.CreditCount, x.Price, x.Description, x.IsActive, x.IsPublic, x.SortOrder))
            .ToListAsync(ct);
        return Ok(AppResponse<List<NotificationCreditPackageDto>>.Success(rows));
    }

    public record UpsertCreditPackageRequest(
        string Name, int CreditCount, decimal Price, string? Description,
        bool IsActive = true, bool IsPublic = true, int SortOrder = 0);

    [HttpPost("admin/credit-packages")]
    [Authorize(Roles = nameof(Roles.SuperAdmin))]
    public async Task<ActionResult<AppResponse<NotificationCreditPackageDto>>> AdminCreatePackage(
        [FromBody] UpsertCreditPackageRequest req, CancellationToken ct)
    {
        var pkg = new PosNotificationCreditPackage
        {
            Id = Guid.NewGuid(),
            Name = req.Name.Trim(),
            CreditCount = Math.Max(1, req.CreditCount),
            Price = Math.Max(0, req.Price),
            Description = req.Description?.Trim(),
            IsActive = req.IsActive,
            IsPublic = req.IsPublic,
            SortOrder = req.SortOrder,
            CreatedBy = CurrentUserEmail,
        };
        db.PosNotificationCreditPackages.Add(pkg);
        await db.SaveChangesAsync(ct);
        return Ok(AppResponse<NotificationCreditPackageDto>.Success(new NotificationCreditPackageDto(
            pkg.Id, pkg.Name, pkg.CreditCount, pkg.Price, pkg.Description,
            pkg.IsActive, pkg.IsPublic, pkg.SortOrder)));
    }

    [HttpPut("admin/credit-packages/{id:guid}")]
    [Authorize(Roles = nameof(Roles.SuperAdmin))]
    public async Task<ActionResult<AppResponse<NotificationCreditPackageDto>>> AdminUpdatePackage(
        Guid id, [FromBody] UpsertCreditPackageRequest req, CancellationToken ct)
    {
        var pkg = await db.PosNotificationCreditPackages.AsTracking()
            .FirstOrDefaultAsync(x => x.Id == id && x.Deleted == null, ct);
        if (pkg == null)
            return NotFound(AppResponse<NotificationCreditPackageDto>.Fail("Không tìm thấy gói"));
        pkg.Name = req.Name.Trim();
        pkg.CreditCount = Math.Max(1, req.CreditCount);
        pkg.Price = Math.Max(0, req.Price);
        pkg.Description = req.Description?.Trim();
        pkg.IsActive = req.IsActive;
        pkg.IsPublic = req.IsPublic;
        pkg.SortOrder = req.SortOrder;
        pkg.UpdatedAt = DateTime.UtcNow;
        pkg.UpdatedBy = CurrentUserEmail;
        await db.SaveChangesAsync(ct);
        return Ok(AppResponse<NotificationCreditPackageDto>.Success(new NotificationCreditPackageDto(
            pkg.Id, pkg.Name, pkg.CreditCount, pkg.Price, pkg.Description,
            pkg.IsActive, pkg.IsPublic, pkg.SortOrder)));
    }

    public record GrantCreditsRequest(Guid StoreId, int CreditCount, string? Note);

    [HttpPost("admin/grant-credits")]
    [Authorize(Roles = nameof(Roles.SuperAdmin))]
    public async Task<ActionResult<AppResponse<NotificationCreditBalanceDto>>> AdminGrantCredits(
        [FromBody] GrantCreditsRequest req, CancellationToken ct)
    {
        if (req.CreditCount <= 0)
            return BadRequest(AppResponse<NotificationCreditBalanceDto>.Fail("Số lượng phải > 0"));

        var (ok, err) = await platformCreditService.TryAllocateToStoreAsync(
            req.StoreId,
            req.CreditCount,
            PosNotificationCreditLedgerSource.AdminGrant,
            null,
            req.Note,
            CurrentUserEmail,
            ct);
        if (!ok)
            return BadRequest(AppResponse<NotificationCreditBalanceDto>.Fail(err ?? "Không cấp được credit"));

        var bal = await creditService.GetBalanceAsync(req.StoreId, ct);
        return Ok(AppResponse<NotificationCreditBalanceDto>.Success(bal));
    }

    public record PlatformTopUpRequest(int CreditCount, decimal CostPerCredit = 200, string? Note = null);

    [HttpGet("admin/platform-credits")]
    [Authorize(Roles = nameof(Roles.SuperAdmin))]
    public async Task<ActionResult<AppResponse<PlatformCreditBalanceDto>>> AdminPlatformCredits(CancellationToken ct)
    {
        var bal = await platformCreditService.GetBalanceAsync(ct);
        return Ok(AppResponse<PlatformCreditBalanceDto>.Success(bal));
    }

    [HttpPost("admin/platform-credits/top-up")]
    [Authorize(Roles = nameof(Roles.SuperAdmin))]
    public async Task<ActionResult<AppResponse<PlatformCreditBalanceDto>>> AdminPlatformTopUp(
        [FromBody] PlatformTopUpRequest req, CancellationToken ct)
    {
        if (req.CreditCount <= 0)
            return BadRequest(AppResponse<PlatformCreditBalanceDto>.Fail("Số lượng phải > 0"));
        await platformCreditService.TopUpAsync(
            req.CreditCount, Math.Max(0, req.CostPerCredit), req.Note, CurrentUserEmail, ct);
        var bal = await platformCreditService.GetBalanceAsync(ct);
        return Ok(AppResponse<PlatformCreditBalanceDto>.Success(bal));
    }

    [HttpGet("admin/platform-credit-ledgers")]
    [Authorize(Roles = nameof(Roles.SuperAdmin))]
    public async Task<ActionResult<AppResponse<List<PlatformCreditLedgerDto>>>> AdminPlatformLedgers(
        [FromQuery] int limit = 50, CancellationToken ct = default)
    {
        var rows = await platformCreditService.ListLedgersAsync(limit, ct);
        return Ok(AppResponse<List<PlatformCreditLedgerDto>>.Success(rows));
    }

    [HttpGet("admin/platform-tingee-settings")]
    [Authorize(Roles = nameof(Roles.SuperAdmin))]
    public async Task<ActionResult<AppResponse<PlatformTingeeSettingDto>>> AdminGetPlatformTingee(CancellationToken ct)
    {
        var dto = await platformTingeeService.GetSettingsAsync(ct);
        return Ok(AppResponse<PlatformTingeeSettingDto>.Success(dto));
    }

    [HttpPut("admin/platform-tingee-settings")]
    [Authorize(Roles = nameof(Roles.SuperAdmin))]
    public async Task<ActionResult<AppResponse<PlatformTingeeSettingDto>>> AdminUpsertPlatformTingee(
        [FromBody] PlatformTingeeSettingUpsertRequest req, CancellationToken ct)
    {
        var dto = await platformTingeeService.UpsertSettingsAsync(req, CurrentUserEmail, ct);
        return Ok(AppResponse<PlatformTingeeSettingDto>.Success(dto));
    }

    [HttpGet("admin/credit-purchases-report")]
    [Authorize(Roles = nameof(Roles.SuperAdmin))]
    public async Task<ActionResult<AppResponse<CreditPurchasesAdminReportDto>>> AdminCreditPurchasesReport(
        [FromQuery] int limit = 50,
        CancellationToken ct = default)
    {
        limit = Math.Clamp(limit, 1, 200);

        var baseQ = db.PosNotificationCreditPurchases.AsNoTracking()
            .Where(x => x.Deleted == null);

        var paidQ = baseQ.Where(x => x.Status == PosNotificationCreditPurchaseStatus.Paid);
        var pendingQ = baseQ.Where(x => x.Status == PosNotificationCreditPurchaseStatus.Pending);

        var totalPaidAmount = await paidQ.SumAsync(x => x.AmountPaid, ct);
        var totalPendingAmount = await pendingQ.SumAsync(x => x.AmountPaid, ct);
        var totalCreditsPaid = await paidQ.SumAsync(x => (int?)x.CreditCount, ct) ?? 0;
        var totalCreditsPending = await pendingQ.SumAsync(x => (int?)x.CreditCount, ct) ?? 0;

        var items = await baseQ
            .OrderByDescending(x => x.CreatedAt)
            .Take(limit)
            .Select(x => new NotificationCreditPurchaseAdminDto(
                x.Id,
                x.StoreId,
                x.Store!.Name,
                x.PackageId,
                x.Package != null ? x.Package.Name : "Gói credit",
                x.CreditCount,
                x.AmountPaid,
                x.Status.ToString(),
                x.ExternalPaymentRef,
                x.PaidAt,
                x.Note,
                x.CreatedAt))
            .ToListAsync(ct);

        return Ok(AppResponse<CreditPurchasesAdminReportDto>.Success(
            new CreditPurchasesAdminReportDto(
                totalPaidAmount,
                totalPendingAmount,
                totalCreditsPaid,
                totalCreditsPending,
                items)));
    }

    public record AdminTingeeStoreRequest(Guid StoreId);
    public record AdminTingeeProvisionBody(Guid StoreId, string? Name, string? Phone, string? Email);
    public record AdminTingeeLinkBankBody(
        Guid StoreId,
        string BankBin,
        string AccountNumber,
        string AccountName,
        string? Identity,
        string? Mobile,
        string? AccountType,
        bool IsNotifyAccountNumber = true);
    public record AdminTingeeConfirmVaBody(Guid StoreId, string BankBin, string ConfirmId, string? OtpNumber);
    public record AdminTingeeApplyVaBody(Guid StoreId, string VaAccountNumber);
    public record StoreTingeeLinkBankBody(
        string BankBin,
        string AccountNumber,
        string AccountName,
        string? Identity,
        string? Mobile,
        string? AccountType,
        bool IsNotifyAccountNumber = true);
    public record StoreTingeeConfirmVaBody(string BankBin, string ConfirmId, string? OtpNumber);
    public record StoreTingeeApplyVaBody(string VaAccountNumber);

    [HttpGet("admin/tingee-store")]
    [Authorize(Roles = nameof(Roles.SuperAdmin))]
    public async Task<ActionResult<AppResponse<TingeeStoreProvisionDto>>> AdminTingeeStore(
        [FromQuery] Guid storeId, CancellationToken ct)
    {
        if (storeId == Guid.Empty)
            return BadRequest(AppResponse<TingeeStoreProvisionDto>.Fail("Thiếu cửa hàng"));
        return await TryTingee(() => tingeeProvision.GetStatusAsync(storeId, ct));
    }

    [HttpPost("admin/tingee-provision")]
    [Authorize(Roles = nameof(Roles.SuperAdmin))]
    public async Task<ActionResult<AppResponse<TingeeStoreProvisionDto>>> AdminTingeeProvision(
        [FromBody] AdminTingeeProvisionBody req, CancellationToken ct)
    {
        if (req.StoreId == Guid.Empty)
            return BadRequest(AppResponse<TingeeStoreProvisionDto>.Fail("Thiếu cửa hàng"));
        return await TryTingee(() => tingeeProvision.ProvisionAsync(
            req.StoreId, new TingeeProvisionRequest(req.Name, req.Phone, req.Email), CurrentUserEmail, ct));
    }

    [HttpPost("admin/tingee-link-bank")]
    [Authorize(Roles = nameof(Roles.SuperAdmin))]
    public async Task<ActionResult<AppResponse<TingeeStoreProvisionDto>>> AdminTingeeLinkBank(
        [FromBody] AdminTingeeLinkBankBody req, CancellationToken ct)
    {
        if (req.StoreId == Guid.Empty)
            return BadRequest(AppResponse<TingeeStoreProvisionDto>.Fail("Thiếu cửa hàng"));
        return await TryTingee(() => tingeeProvision.LinkBankAsync(
            req.StoreId,
            new TingeeLinkBankRequest(
                req.BankBin, req.AccountNumber, req.AccountName, req.Identity, req.Mobile,
                req.AccountType ?? "personal-account", req.IsNotifyAccountNumber),
            CurrentUserEmail, ct));
    }

    [HttpPost("admin/tingee-confirm-va")]
    [Authorize(Roles = nameof(Roles.SuperAdmin))]
    public async Task<ActionResult<AppResponse<TingeeStoreProvisionDto>>> AdminTingeeConfirmVa(
        [FromBody] AdminTingeeConfirmVaBody req, CancellationToken ct)
    {
        if (req.StoreId == Guid.Empty)
            return BadRequest(AppResponse<TingeeStoreProvisionDto>.Fail("Thiếu cửa hàng"));
        return await TryTingee(() => tingeeProvision.ConfirmVaAsync(
            req.StoreId, new TingeeConfirmVaRequest(req.BankBin, req.ConfirmId, req.OtpNumber),
            CurrentUserEmail, ct));
    }

    [HttpPost("admin/tingee-bank-link-session")]
    [Authorize(Roles = nameof(Roles.SuperAdmin))]
    public async Task<ActionResult<AppResponse<TingeeStoreProvisionDto>>> AdminTingeeBankLinkSession(
        [FromBody] AdminTingeeStoreRequest req, CancellationToken ct)
    {
        if (req.StoreId == Guid.Empty)
            return BadRequest(AppResponse<TingeeStoreProvisionDto>.Fail("Thiếu cửa hàng"));
        return await TryTingee(() => tingeeProvision.CreateBankLinkSessionAsync(req.StoreId, ct));
    }

    [HttpPost("admin/tingee-apply-va")]
    [Authorize(Roles = nameof(Roles.SuperAdmin))]
    public async Task<ActionResult<AppResponse<TingeeStoreProvisionDto>>> AdminTingeeApplyVa(
        [FromBody] AdminTingeeApplyVaBody req, CancellationToken ct)
    {
        if (req.StoreId == Guid.Empty)
            return BadRequest(AppResponse<TingeeStoreProvisionDto>.Fail("Thiếu cửa hàng"));
        return await TryTingee(() => tingeeProvision.ApplyVaAsync(
            req.StoreId, req.VaAccountNumber, CurrentUserEmail, ct));
    }

    [HttpGet("tingee/banks")]
    [RequireModulePermission("PosSell", ModulePermissionAction.View)]
    public async Task<ActionResult<AppResponse<List<TingeeSupportedBankDto>>>> StoreTingeeBanks(
        CancellationToken ct)
    {
        var banks = await tingeeProvision.ListSupportedBanksAsync(ct);
        return Ok(AppResponse<List<TingeeSupportedBankDto>>.Success(banks));
    }

    [HttpGet("admin/tingee-banks")]
    [Authorize(Roles = nameof(Roles.SuperAdmin))]
    public async Task<ActionResult<AppResponse<List<TingeeSupportedBankDto>>>> AdminTingeeBanks(
        CancellationToken ct)
    {
        var banks = await tingeeProvision.ListSupportedBanksAsync(ct);
        return Ok(AppResponse<List<TingeeSupportedBankDto>>.Success(banks));
    }

    [HttpGet("tingee/status")]
    [RequireModulePermission("PosSell", ModulePermissionAction.View)]
    public async Task<ActionResult<AppResponse<TingeeStoreProvisionDto>>> StoreTingeeStatus(CancellationToken ct)
    {
        if (!TryGetStoreId(out var storeId))
            return BadRequest(AppResponse<TingeeStoreProvisionDto>.Fail("Thiếu cửa hàng"));
        return await TryTingee(() => tingeeProvision.GetStatusAsync(storeId, ct));
    }

    // Đổi tài khoản nhận tiền Tingee = đổi nơi tiền khách chuyển về: cùng quyền với thiết lập cổng thanh toán
    // (Tài khoản NH · Sửa). Trước đây chỉ cần Bán hàng · Sửa — thu ngân / order cũng đổi được.
    [HttpPost("tingee/link-bank")]
    [RequireModulePermission("BankAccount", ModulePermissionAction.Edit)]
    public async Task<ActionResult<AppResponse<TingeeStoreProvisionDto>>> StoreTingeeLinkBank(
        [FromBody] StoreTingeeLinkBankBody req, CancellationToken ct)
    {
        if (!TryGetStoreId(out var storeId))
            return BadRequest(AppResponse<TingeeStoreProvisionDto>.Fail("Thiếu cửa hàng"));
        return await TryTingee(() => tingeeProvision.LinkBankAsync(
            storeId,
            new TingeeLinkBankRequest(
                req.BankBin, req.AccountNumber, req.AccountName, req.Identity, req.Mobile,
                req.AccountType ?? "personal-account", req.IsNotifyAccountNumber),
            CurrentUserEmail, ct));
    }

    [HttpPost("tingee/confirm-va")]
    [RequireModulePermission("BankAccount", ModulePermissionAction.Edit)]
    public async Task<ActionResult<AppResponse<TingeeStoreProvisionDto>>> StoreTingeeConfirmVa(
        [FromBody] StoreTingeeConfirmVaBody req, CancellationToken ct)
    {
        if (!TryGetStoreId(out var storeId))
            return BadRequest(AppResponse<TingeeStoreProvisionDto>.Fail("Thiếu cửa hàng"));
        return await TryTingee(() => tingeeProvision.ConfirmVaAsync(
            storeId, new TingeeConfirmVaRequest(req.BankBin, req.ConfirmId, req.OtpNumber),
            CurrentUserEmail, ct));
    }

    [HttpPost("tingee/bank-link-session")]
    [RequireModulePermission("BankAccount", ModulePermissionAction.Edit)]
    public async Task<ActionResult<AppResponse<TingeeStoreProvisionDto>>> StoreTingeeBankLinkSession(
        CancellationToken ct)
    {
        if (!TryGetStoreId(out var storeId))
            return BadRequest(AppResponse<TingeeStoreProvisionDto>.Fail("Thiếu cửa hàng"));
        return await TryTingee(() => tingeeProvision.CreateBankLinkSessionAsync(storeId, ct));
    }

    [HttpPost("tingee/apply-va")]
    [RequireModulePermission("BankAccount", ModulePermissionAction.Edit)]
    public async Task<ActionResult<AppResponse<TingeeStoreProvisionDto>>> StoreTingeeApplyVa(
        [FromBody] StoreTingeeApplyVaBody req, CancellationToken ct)
    {
        if (!TryGetStoreId(out var storeId))
            return BadRequest(AppResponse<TingeeStoreProvisionDto>.Fail("Thiếu cửa hàng"));
        return await TryTingee(() => tingeeProvision.ApplyVaAsync(
            storeId, req.VaAccountNumber, CurrentUserEmail, ct));
    }

    async Task<ActionResult<AppResponse<TingeeStoreProvisionDto>>> TryTingee(
        Func<Task<TingeeStoreProvisionDto>> run)
    {
        try
        {
            var dto = await run();
            return Ok(AppResponse<TingeeStoreProvisionDto>.Success(dto));
        }
        catch (InvalidOperationException ex)
        {
            return BadRequest(AppResponse<TingeeStoreProvisionDto>.Fail(ex.Message));
        }
    }

    // --- MoMo speaker relay ---

    [HttpGet("momo-speakers")]
    [RequireModulePermission("BankAccount", ModulePermissionAction.View)]
    public async Task<ActionResult<AppResponse<List<MomoSpeakerDto>>>> GetMomoSpeakers(CancellationToken ct)
    {
        if (!TryGetStoreId(out var storeId))
            return BadRequest(AppResponse<List<MomoSpeakerDto>>.Fail("Thiếu cửa hàng"));
        var row = await db.PosPaymentGatewaySettings.AsNoTracking()
            .FirstOrDefaultAsync(x => x.StoreId == storeId && x.Deleted == null, ct);
        var list = MomoSpeakerMapping.ParseList(row?.ExtraJson)
            .Select(e => new MomoSpeakerDto(e.MomoStoreId, e.BranchId, !string.IsNullOrWhiteSpace(e.Key))).ToList();
        return Ok(AppResponse<List<MomoSpeakerDto>>.Success(list));
    }

    public record MomoSpeakerKeyRequest(string? MomoStoreId);
    public record MomoSpeakerKeyDto(string MomoStoreId, string Key);

    /// <summary>
    /// Sinh khóa riêng cho một loa MoMo (trả MỘT lần; tạo lại = thay khóa cũ). Loa gửi khóa qua header
    /// X-Sbox-Speaker-Key hoặc ?k= trên URL webhook. Chỉ loa có khóa mới được «tự xác nhận» đơn — payload MoMo không
    /// có chữ ký, thiếu khóa thì ai biết mã loa cũng gửi được tiền giả. Trước đây không có chỗ nào khai khóa được.
    /// </summary>
    [HttpPost("momo-speakers/key")]
    [RequireModulePermission("BankAccount", ModulePermissionAction.Edit)]
    public async Task<ActionResult<AppResponse<MomoSpeakerKeyDto>>> CreateMomoSpeakerKey(
        [FromBody] MomoSpeakerKeyRequest req, CancellationToken ct)
    {
        if (!TryGetStoreId(out var storeId))
            return BadRequest(AppResponse<MomoSpeakerKeyDto>.Fail("Thiếu cửa hàng"));
        var sid = (req.MomoStoreId ?? "").Trim();
        var row = await db.PosPaymentGatewaySettings.AsTracking()
            .FirstOrDefaultAsync(x => x.StoreId == storeId && x.Deleted == null, ct);
        var list = MomoSpeakerMapping.ParseList(row?.ExtraJson);
        var idx = list.FindIndex(e => string.Equals(e.MomoStoreId, sid, StringComparison.OrdinalIgnoreCase));
        if (row == null || sid.Length == 0 || idx < 0)
            return BadRequest(AppResponse<MomoSpeakerKeyDto>.Fail("Lưu mã loa trước rồi mới tạo khóa"));
        var key = Convert.ToBase64String(System.Security.Cryptography.RandomNumberGenerator.GetBytes(18))
            .Replace('+', '-').Replace('/', '_').TrimEnd('=');
        list[idx] = list[idx] with { Key = key };
        row.ExtraJson = MomoSpeakerMapping.Serialize(row.ExtraJson, list);
        row.UpdatedAt = DateTime.UtcNow;
        row.UpdatedBy = CurrentUserEmail;
        await db.SaveChangesAsync(ct);
        return Ok(AppResponse<MomoSpeakerKeyDto>.Success(new MomoSpeakerKeyDto(list[idx].MomoStoreId, key)));
    }

    [HttpPut("momo-speakers")]
    [RequireModulePermission("BankAccount", ModulePermissionAction.Edit)]
    public async Task<ActionResult<AppResponse<List<MomoSpeakerDto>>>> SetMomoSpeakers(
        [FromBody] List<MomoSpeakerDto> req, CancellationToken ct)
    {
        if (!TryGetStoreId(out var storeId))
            return BadRequest(AppResponse<List<MomoSpeakerDto>>.Fail("Thiếu cửa hàng"));
        var entries = req.Select(r =>
            new MomoSpeakerMapping.SpeakerEntry((r.MomoStoreId ?? "").Trim(), r.BranchId))
            .Where(e => !string.IsNullOrWhiteSpace(e.MomoStoreId)).ToList();
        var dup = entries.GroupBy(e => e.MomoStoreId, StringComparer.OrdinalIgnoreCase)
            .FirstOrDefault(g => g.Count() > 1);
        if (dup != null)
            return BadRequest(AppResponse<List<MomoSpeakerDto>>.Fail($"Mã loa «{dup.Key}» bị nhập 2 lần"));
        // Một mã loa chỉ thuộc MỘT cửa hàng: trùng thì máy chủ không biết tiền về của ai và bỏ qua cả hai.
        foreach (var e in entries)
        {
            var needle = $"\"{e.MomoStoreId}\"";
            var others = await db.PosPaymentGatewaySettings.AsNoTracking()
                .Where(x => x.StoreId != storeId && x.Deleted == null
                    && x.ExtraJson != null && x.ExtraJson.Contains(needle))
                .Select(x => x.ExtraJson)
                .ToListAsync(ct);
            if (others.Any(j => MomoSpeakerMapping.HasMomoStoreId(j, e.MomoStoreId)))
                return BadRequest(AppResponse<List<MomoSpeakerDto>>.Fail(
                    $"Mã loa «{e.MomoStoreId}» đang được cửa hàng khác dùng — kiểm tra lại mã in trên loa"));
        }

        var row = await GetOrCreateGatewayRowAsync(storeId, ct);
        row.ExtraJson = MomoSpeakerMapping.Serialize(row.ExtraJson, entries);
        row.UpdatedAt = DateTime.UtcNow;
        row.UpdatedBy = CurrentUserEmail;
        await db.SaveChangesAsync(ct);
        return Ok(AppResponse<List<MomoSpeakerDto>>.Success(
            MomoSpeakerMapping.ParseList(row.ExtraJson)
                .Select(e => new MomoSpeakerDto(e.MomoStoreId, e.BranchId, !string.IsNullOrWhiteSpace(e.Key))).ToList()));
    }

    public record MomoSpeakerDto(string? MomoStoreId, Guid? BranchId, bool HasKey = false);

    // --- Loa MoMo: tự xác nhận theo số tiền + mẫu VietQR động ---

    // Máy bán đọc để hiện nguồn «Loa MoMo» + dựng mã QR (chỉ xem, như danh sách tài khoản ở /sales/bank-accounts).
    // Trước đây cần quyền Tài khoản NH · Xem → thu ngân không thấy loa. Sửa vẫn cần Tài khoản NH · Sửa.
    [HttpGet("momo-config")]
    [RequireAnyModulePermission(ModulePermissionAction.View, "PosSell", "BankAccount")]
    public async Task<ActionResult<AppResponse<MomoConfigDto>>> GetMomoConfig(CancellationToken ct)
    {
        if (!TryGetStoreId(out var storeId))
            return BadRequest(AppResponse<MomoConfigDto>.Fail("Thiếu cửa hàng"));
        var row = await db.PosPaymentGatewaySettings.AsNoTracking()
            .FirstOrDefaultAsync(x => x.StoreId == storeId && x.Deleted == null, ct);
        var tpl = MomoSpeakerMapping.GetVietQr(row?.ExtraJson);
        return Ok(AppResponse<MomoConfigDto>.Success(new MomoConfigDto(
            MomoSpeakerMapping.IsAutoConfirmEnabled(row?.ExtraJson),
            tpl?.BankBin,
            tpl?.AccountNumber,
            tpl?.Service)));
    }

    [HttpPut("momo-config")]
    [RequireModulePermission("BankAccount", ModulePermissionAction.Edit)]
    public async Task<ActionResult<AppResponse<MomoConfigDto>>> SetMomoConfig(
        [FromBody] MomoConfigUpsert req, CancellationToken ct)
    {
        if (!TryGetStoreId(out var storeId))
            return BadRequest(AppResponse<MomoConfigDto>.Fail("Thiếu cửa hàng"));
        var row = await GetOrCreateGatewayRowAsync(storeId, ct);

        // Mẫu VietQR: client gửi chuỗi QR tĩnh quét/dán từ loa → bóc BIN + số tài khoản.
        MomoVietQr.Template? tpl = MomoSpeakerMapping.GetVietQr(row.ExtraJson);
        if (req.VietQrRaw != null)
        {
            var raw = req.VietQrRaw.Trim();
            if (raw.Length == 0)
            {
                tpl = null; // xóa mẫu
                row.ExtraJson = MomoSpeakerMapping.SetVietQr(row.ExtraJson, null);
            }
            else
            {
                var parsed = MomoVietQr.TryParseStatic(raw);
                if (parsed == null)
                    return BadRequest(AppResponse<MomoConfigDto>.Fail(
                        "Mã VietQR của loa không hợp lệ (cần chuỗi QR NAPAS có BIN + số tài khoản)"));
                tpl = parsed;
                row.ExtraJson = MomoSpeakerMapping.SetVietQr(row.ExtraJson, parsed, raw);
            }
        }
        if (req.AutoConfirm.HasValue)
            row.ExtraJson = MomoSpeakerMapping.SetAutoConfirm(row.ExtraJson, req.AutoConfirm.Value);

        row.UpdatedAt = DateTime.UtcNow;
        row.UpdatedBy = CurrentUserEmail;
        await db.SaveChangesAsync(ct);

        return Ok(AppResponse<MomoConfigDto>.Success(new MomoConfigDto(
            MomoSpeakerMapping.IsAutoConfirmEnabled(row.ExtraJson),
            tpl?.BankBin,
            tpl?.AccountNumber,
            tpl?.Service)));
    }

    /// <summary>
    /// Dòng thiết lập cổng thanh toán của cửa hàng (đã theo dõi để ghi). Chưa có thì tạo — cửa hàng chỉ dùng loa
    /// MoMo, chưa từng lưu Tingee, trước đây bị báo «Chưa bật thanh toán tự động» và không lưu được loa.
    /// DbContext mặc định NoTracking — thiếu AsTracking thì SaveChanges không ghi gì (bật «Tự xác nhận» rồi tải
    /// QR lên thấy công tắc tự tắt vì DB chưa từng lưu).
    /// </summary>
    async Task<PosPaymentGatewaySetting> GetOrCreateGatewayRowAsync(Guid storeId, CancellationToken ct)
    {
        var row = await db.PosPaymentGatewaySettings.AsTracking()
            .FirstOrDefaultAsync(x => x.StoreId == storeId && x.Deleted == null, ct);
        if (row != null) return row;
        row = new PosPaymentGatewaySetting
        {
            Id = Guid.NewGuid(),
            StoreId = storeId,
            IsActive = true,
            CreatedBy = CurrentUserEmail,
        };
        db.PosPaymentGatewaySettings.Add(row);
        return row;
    }

    public record MomoConfigDto(bool AutoConfirm, string? VietQrBin, string? VietQrAccount, string? VietQrService);
    public record MomoConfigUpsert(bool? AutoConfirm, string? VietQrRaw);
}
