using Microsoft.AspNetCore.Authorization;
using Microsoft.AspNetCore.Mvc;
using Microsoft.EntityFrameworkCore;
using ZKTecoADMS.Api.Authorization;
using ZKTecoADMS.Api.Controllers.Base;
using ZKTecoADMS.Application.Constants;
using ZKTecoADMS.Application.Helpers;
using ZKTecoADMS.Application.DTOs.Commons;
using ZKTecoADMS.Application.DTOs.Transactions;
using ZKTecoADMS.Application.Interfaces;
using ZKTecoADMS.Application.Models;
using ZKTecoADMS.Application.Services;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Domain.Enums;
using ZKTecoADMS.Infrastructure;
using ZKTecoADMS.Infrastructure.Services;

namespace ZKTecoADMS.Api.Controllers;

[ApiController]
[Route("api/[controller]")]
public class CashTransactionsController(
    ZKTecoDbContext context,
    ISystemNotificationService notificationService,
    IModulePermissionService modulePermissionService) : AuthenticatedControllerBase
{
    // ═══════════════════════════════════════════════════════════════════════════
    // GIAO DỊCH THU CHI - CASH TRANSACTIONS
    // ═══════════════════════════════════════════════════════════════════════════

    /// <summary>
    /// Lấy danh sách giao dịch thu chi
    /// </summary>
    [HttpGet]
    [Authorize(Policy = PolicyNames.AtLeastEmployee)]
    [RequireModulePermission("CashTransaction", ModulePermissionAction.View)]
    public async Task<ActionResult<AppResponse<PagedResult<CashTransactionDto>>>> GetTransactions(
        [FromQuery] int page = 1,
        [FromQuery] int pageSize = 20,
        [FromQuery] CashTransactionType? type = null,
        [FromQuery] Guid? categoryId = null,
        [FromQuery] CashTransactionStatus? status = null,
        [FromQuery] PaymentMethodType? paymentMethod = null,
        [FromQuery] DateTime? fromDate = null,
        [FromQuery] DateTime? toDate = null,
        [FromQuery] string? search = null,
        [FromQuery] bool? isPaid = null,
        [FromQuery] Guid? accountId = null,
        [FromQuery] bool? cashOnly = null)
    {
        var storeId = RequiredStoreId;

        var query = context.CashTransactions
            .Include(x => x.Category)
            .Include(x => x.BankAccount)
            .Include(x => x.CreatedByUser)
            .Where(x => x.StoreId == storeId && x.IsActive)
            .AsQueryable()
            .ApplyBranchScope(HttpContext.BranchContext()); // quỹ của chi nhánh được xem

        if (type.HasValue)
            query = query.Where(x => x.Type == type.Value);

        if (categoryId.HasValue)
            query = query.Where(x => x.CategoryId == categoryId.Value);
        
        if (status.HasValue)
            query = query.Where(x => x.Status == status.Value);
        
        if (paymentMethod.HasValue)
            query = query.Where(x => x.PaymentMethod == paymentMethod.Value);
        
        if (fromDate.HasValue)
            query = query.Where(x => x.TransactionDate >= fromDate.Value);
        
        if (toDate.HasValue)
            query = query.Where(x => x.TransactionDate <= toDate.Value);
        
        if (isPaid.HasValue)
            query = query.Where(x => x.IsPaid == isPaid.Value);

        // Sao kê theo quỹ: tài khoản ngân hàng cụ thể, hoặc tiền mặt (không gắn tài khoản).
        if (accountId.HasValue)
            query = query.Where(x => x.BankAccountId == accountId.Value);
        else if (cashOnly == true)
            query = query.Where(x => x.BankAccountId == null && x.PaymentMethod == PaymentMethodType.Cash);

        if (!string.IsNullOrEmpty(search))
        {
            var searchPattern = $"%{search}%";
            query = query.Where(x =>
                EF.Functions.ILike(x.TransactionCode, searchPattern) ||
                EF.Functions.ILike(x.Description, searchPattern) ||
                (x.ContactName != null && EF.Functions.ILike(x.ContactName, searchPattern)));
        }

        var totalItems = await query.CountAsync();
        
        var items = await query
            .OrderByDescending(x => x.TransactionDate).ThenBy(x => x.Id) // khóa phụ: xuất Excel ghép nhiều trang
            .Skip((page - 1) * pageSize)
            .Take(pageSize)
            .Select(x => new CashTransactionDto
            {
                Id = x.Id,
                TransactionCode = x.TransactionCode,
                Type = x.Type,
                CategoryId = x.CategoryId,
                CategoryName = x.Category.Name,
                CategoryIcon = x.Category.Icon,
                CategoryColor = x.Category.Color,
                Amount = x.Amount,
                TransactionDate = x.TransactionDate,
                Description = x.Description,
                PaymentMethod = x.PaymentMethod,
                BankAccountId = x.BankAccountId,
                BankAccountName = x.BankAccount != null ? x.BankAccount.AccountName : null,
                Status = x.IsPaid ? CashTransactionStatus.Completed : x.Status,
                ContactName = x.ContactName,
                ContactPhone = x.ContactPhone,
                PaymentReference = x.PaymentReference,
                ReceiptImageUrl = x.ReceiptImageUrl,
                VietQRUrl = x.VietQRUrl,
                IsPaid = x.IsPaid,
                PaidDate = x.PaidDate,
                CreatedByUserId = x.CreatedByUserId,
                CreatedByUserName = x.CreatedByUser.UserName ?? "",
                InternalNote = x.InternalNote,
                Tags = x.Tags,
                SourceType = x.SourceType,
                SourceId = x.SourceId,
                LastModified = x.LastModified
            })
            .ToListAsync();

        for (var i = 0; i < items.Count; i++)
            items[i] = FixTransactionDtoEncoding(items[i]);

        var result = new PagedResult<CashTransactionDto>
        {
            Items = items,
            TotalCount = totalItems,
            PageNumber = page,
            PageSize = pageSize
        };

        return Ok(AppResponse<PagedResult<CashTransactionDto>>.Success(result));
    }

    /// <summary>
    /// Lấy chi tiết giao dịch
    /// </summary>
    [HttpGet("{id}")]
    [Authorize(Policy = PolicyNames.AtLeastEmployee)]
    [RequireModulePermission("CashTransaction", ModulePermissionAction.View)]
    public async Task<ActionResult<AppResponse<CashTransactionDto>>> GetTransaction(Guid id)
    {
        var storeId = RequiredStoreId;
        // Mở theo id: chặn phiếu của chi nhánh ngoài phạm vi (không lọc theo chi nhánh đang chọn trên app).
        var bctx = HttpContext.BranchContext();
        var allowedBranches = bctx is { StoreUsesBranches: true, AllowedBranchIds: { } ab } ? ab.ToList() : null;
        var hqBranch = bctx?.HeadquarterBranchId ?? Guid.Empty;
        
        var transaction = await context.CashTransactions
            .Include(x => x.Category)
            .Include(x => x.BankAccount)
            .Include(x => x.CreatedByUser)
            .Where(x => x.Id == id && x.StoreId == storeId)
            .Where(x => allowedBranches == null || allowedBranches.Contains(x.BranchId ?? hqBranch))
            .Select(x => new CashTransactionDto
            {
                Id = x.Id,
                TransactionCode = x.TransactionCode,
                Type = x.Type,
                CategoryId = x.CategoryId,
                CategoryName = x.Category.Name,
                CategoryIcon = x.Category.Icon,
                CategoryColor = x.Category.Color,
                Amount = x.Amount,
                TransactionDate = x.TransactionDate,
                Description = x.Description,
                PaymentMethod = x.PaymentMethod,
                BankAccountId = x.BankAccountId,
                BankAccountName = x.BankAccount != null ? x.BankAccount.AccountName : null,
                Status = x.IsPaid ? CashTransactionStatus.Completed : x.Status,
                ContactName = x.ContactName,
                ContactPhone = x.ContactPhone,
                PaymentReference = x.PaymentReference,
                ReceiptImageUrl = x.ReceiptImageUrl,
                VietQRUrl = x.VietQRUrl,
                IsPaid = x.IsPaid,
                PaidDate = x.PaidDate,
                CreatedByUserId = x.CreatedByUserId,
                CreatedByUserName = x.CreatedByUser.UserName ?? "",
                InternalNote = x.InternalNote,
                Tags = x.Tags,
                SourceType = x.SourceType,
                SourceId = x.SourceId,
                LastModified = x.LastModified
            })
            .FirstOrDefaultAsync();

        if (transaction == null)
            return NotFound(AppResponse<CashTransactionDto>.Error("Không tìm thấy giao dịch"));

        FixTransactionDtoEncoding(transaction);
        return Ok(AppResponse<CashTransactionDto>.Success(transaction));
    }

    /// <summary>
    /// Tạo giao dịch mới
    /// </summary>
    [HttpPost]
    [Authorize(Policy = PolicyNames.AtLeastEmployee)]
    [RequireModulePermission("CashTransaction", ModulePermissionAction.Create)]
    public async Task<ActionResult<AppResponse<CashTransactionDto>>> CreateTransaction([FromBody] CreateCashTransactionDto request)
    {
        var storeId = RequiredStoreId;
        
        // Validate category
        var category = await context.TransactionCategories
            .FirstOrDefaultAsync(x => x.Id == request.CategoryId && x.IsActive && x.StoreId == storeId);
        
        if (category == null)
            return BadRequest(AppResponse<CashTransactionDto>.Error("Danh mục không hợp lệ"));

        if (category.Type != request.Type)
            return BadRequest(AppResponse<CashTransactionDto>.Error("Danh mục không khớp với loại giao dịch"));

        if (request.Amount <= 0)
            return BadRequest(AppResponse<CashTransactionDto>.Error("Số tiền phải lớn hơn 0"));
        if (!await ValidateBankAccountAsync(storeId, request.BankAccountId))
            return BadRequest(AppResponse<CashTransactionDto>.Error("Tài khoản ngân hàng không hợp lệ"));

        // Generate transaction code (ngày VN — sau 17h UTC đã sang ngày mới theo giờ VN)
        var today = DateTime.UtcNow.AddHours(7);
        var prefix = request.Type == CashTransactionType.Income ? "TH" : "CH";
        var dateStr = today.ToString("yyyyMMdd");
        var transactionCode = await ZKTecoADMS.Infrastructure.Services.CashTransactionCodeHelper.NextAsync(
            context, storeId, $"{prefix}-{dateStr}");

        // Generate VietQR URL if using VietQR payment
        string? vietQrUrl = null;
        if (request.PaymentMethod == PaymentMethodType.VietQR && request.BankAccountId.HasValue)
        {
            var bankAccount = await context.BankAccounts.AsNoTracking()
                .FirstOrDefaultAsync(b => b.Id == request.BankAccountId.Value && b.StoreId == storeId);
            if (bankAccount != null)
            {
                vietQrUrl = VietQRBanks.GenerateVietQRUrl(
                    bankAccount.BankCode,
                    bankAccount.AccountNumber,
                    request.Amount,
                    $"{transactionCode} - {request.Description}",
                    bankAccount.VietQRTemplate);
            }
        }

        var transaction = new CashTransaction
        {
            Id = Guid.NewGuid(),
            TransactionCode = transactionCode,
            Type = request.Type,
            CategoryId = request.CategoryId,
            Amount = request.Amount,
            TransactionDate = request.TransactionDate,
            Description = request.Description,
            PaymentMethod = request.PaymentMethod,
            BankAccountId = request.BankAccountId,
            Status = request.IsPaid ? CashTransactionStatus.Completed : CashTransactionStatus.Pending,
            ContactName = request.ContactName,
            ContactPhone = request.ContactPhone,
            PaymentReference = request.PaymentReference,
            ReceiptImageUrl = request.ReceiptImageUrl,
            VietQRUrl = vietQrUrl,
            IsPaid = request.IsPaid,
            PaidDate = request.IsPaid ? DateTime.UtcNow : null,
            CreatedByUserId = CurrentUserId,
            InternalNote = request.InternalNote,
            Tags = request.Tags,
            // Phiếu lập tay — không suy nguồn từ ghi chú (ghi chú người dùng gõ có thể trùng chuỗi đánh dấu).
            SourceType = CashSources.Manual,
            IsActive = true,
            StoreId = storeId
        };

        context.CashTransactions.Add(transaction);
        for (var attempt = 0; ; attempt++)
        {
            try
            {
                await context.SaveChangesAsync();
                break;
            }
            catch (DbUpdateException ex) when (attempt < 5 &&
                ex.InnerException?.Message.Contains("IX_CashTransactions_StoreId_TransactionCode") == true)
            {
                // Mã phiếu trùng do 2 request cùng store tạo phiếu gần như đồng thời — sinh lại mã mới rồi thử lại.
                transaction.TransactionCode = await ZKTecoADMS.Infrastructure.Services.CashTransactionCodeHelper.NextAsync(
                    context, storeId, $"{prefix}-{dateStr}");
            }
        }

        try
        {
            await CashTransactionNotificationHelper.NotifyOnCreatedAsync(
                context,
                modulePermissionService,
                notificationService,
                transaction,
                CurrentUserId,
                storeId);
        }
        catch { /* notification is best-effort */ }

        // Return with full info
        return await GetTransaction(transaction.Id);
    }

    /// <summary>
    /// Cập nhật giao dịch
    /// </summary>
    [HttpPut("{id}")]
    [Authorize(Policy = PolicyNames.AtLeastEmployee)]
    [RequireModulePermission("CashTransaction", ModulePermissionAction.Edit)]
    public async Task<ActionResult<AppResponse<CashTransactionDto>>> UpdateTransaction(Guid id, [FromBody] UpdateCashTransactionDto request)
    {
        var storeId = RequiredStoreId;
        
        var transaction = await context.CashTransactions
            .AsTracking()
            .Include(x => x.CreatedByUser)
            .FirstOrDefaultAsync(x => x.Id == id && x.StoreId == storeId);

        if (transaction == null)
            return NotFound(AppResponse<CashTransactionDto>.Error("Không tìm thấy giao dịch"));

        // Validate category
        var category = await context.TransactionCategories
            .FirstOrDefaultAsync(x => x.Id == request.CategoryId && x.IsActive && x.StoreId == storeId);
        
        if (category == null)
            return BadRequest(AppResponse<CashTransactionDto>.Error("Danh mục không hợp lệ"));

        if (category.Type != request.Type)
            return BadRequest(AppResponse<CashTransactionDto>.Error("Danh mục không khớp với loại giao dịch"));

        if (request.Amount <= 0)
            return BadRequest(AppResponse<CashTransactionDto>.Error("Số tiền phải lớn hơn 0"));
        if (request.BankAccountId != transaction.BankAccountId && !await ValidateBankAccountAsync(storeId, request.BankAccountId))
            return BadRequest(AppResponse<CashTransactionDto>.Error("Tài khoản ngân hàng không hợp lệ"));

        // Phiếu tự sinh từ chứng từ: số tiền / loại / danh mục / ngày theo chứng từ gốc — sửa ở chứng từ đó.
        var source = CashSources.Resolve(transaction.SourceType, transaction.SourceId, transaction.InternalNote);
        if (source != null)
        {
            var label = CashSources.Label(source.Value.Type);
            if (transaction.Type != request.Type || transaction.Amount != request.Amount
                || transaction.CategoryId != request.CategoryId)
                return Conflict(AppResponse<CashTransactionDto>.Error(
                    $"Phiếu tự động từ «{label}»: số tiền, loại, danh mục đi theo chứng từ gốc — hãy sửa ở chứng từ đó."));
            if (CashSources.IsPos(source.Value.Type) && request.IsPaid != transaction.IsPaid)
                return Conflict(AppResponse<CashTransactionDto>.Error(
                    $"Phiếu tự động từ «{label}»: trạng thái thu / chi theo chứng từ bán hàng — hủy / trả hàng ở chứng từ gốc."));
        }

        // Generate VietQR URL if using VietQR payment
        string? vietQrUrl = transaction.VietQRUrl;
        if (request.PaymentMethod == PaymentMethodType.VietQR && request.BankAccountId.HasValue)
        {
            var bankAccount = await context.BankAccounts.AsNoTracking()
                .FirstOrDefaultAsync(b => b.Id == request.BankAccountId.Value && b.StoreId == storeId);
            if (bankAccount != null)
            {
                vietQrUrl = VietQRBanks.GenerateVietQRUrl(
                    bankAccount.BankCode,
                    bankAccount.AccountNumber,
                    request.Amount,
                    $"{transaction.TransactionCode} - {request.Description}",
                    bankAccount.VietQRTemplate);
            }
        }

        // Nhật ký: phiếu lập tay đã vào quỹ mà đổi số tiền / ngày / loại / danh mục / tài khoản → ghi dấu vào ghi chú nội bộ.
        string? auditLine = null;
        if (source == null && transaction.IsPaid
            && (transaction.Amount != request.Amount || transaction.Type != request.Type
                || transaction.CategoryId != request.CategoryId || transaction.TransactionDate.Date != request.TransactionDate.Date
                || transaction.BankAccountId != request.BankAccountId))
            auditLine = $"[Sửa {DateTime.UtcNow.AddHours(7):dd/MM/yyyy HH:mm} bởi {CurrentUserEmail}: {transaction.Amount:N0}đ → {request.Amount:N0}đ, ngày {transaction.TransactionDate:dd/MM/yyyy} → {request.TransactionDate:dd/MM/yyyy}]";

        transaction.Type = request.Type;
        transaction.CategoryId = request.CategoryId;
        transaction.Amount = request.Amount;
        // Ngày của phiếu tự sinh theo chứng từ gốc (báo cáo theo ngày) — giữ nguyên.
        if (source == null) transaction.TransactionDate = request.TransactionDate;
        transaction.Description = request.Description;
        transaction.PaymentMethod = request.PaymentMethod;
        transaction.BankAccountId = request.BankAccountId;
        transaction.ContactName = request.ContactName;
        transaction.ContactPhone = request.ContactPhone;
        transaction.PaymentReference = request.PaymentReference;
        transaction.ReceiptImageUrl = request.ReceiptImageUrl;
        transaction.VietQRUrl = vietQrUrl;
        // Ghi chú của phiếu tự sinh chứa mã liên kết cũ — giữ nguyên.
        if (source == null) transaction.InternalNote = request.InternalNote;
        if (auditLine != null)
        {
            var note = string.IsNullOrWhiteSpace(transaction.InternalNote) ? auditLine : $"{transaction.InternalNote}\n{auditLine}";
            transaction.InternalNote = note.Length > 2000 ? note[^2000..] : note;
        }
        transaction.Tags = request.Tags;
        transaction.LastModified = DateTime.UtcNow;

        var wasPaid = transaction.IsPaid;
        if (request.IsPaid && !transaction.IsPaid)
        {
            transaction.IsPaid = true;
            transaction.PaidDate = DateTime.UtcNow;
            transaction.Status = CashTransactionStatus.Completed;
        }
        else if (!request.IsPaid)
        {
            transaction.IsPaid = false;
            transaction.PaidDate = null;
            // Nếu đang Completed mà bỏ đánh dấu đã thanh toán, phải lùi Status về Pending —
            // nếu không GetSummary/BuildFundBalancesAsync (lọc theo Status == Completed) vẫn
            // tính giao dịch này vào tổng thu/chi dù đã bỏ trạng thái thanh toán.
            if (transaction.Status == CashTransactionStatus.Completed)
                transaction.Status = CashTransactionStatus.Pending;
        }

        await context.SaveChangesAsync();

        if (!wasPaid && transaction.IsPaid)
        {
            try
            {
                await CashTransactionLinkageHelper.ApplyOnCashPaidAsync(
                    context, notificationService, transaction, CurrentUserId, storeId);
            }
            catch { /* best-effort */ }
        }
        else if (wasPaid && !transaction.IsPaid)
        {
            await RevertSourceAsync(transaction, storeId, deleting: false);
        }

        return await GetTransaction(id);
    }

    /// <summary>?branchId= (kèm chi nhánh con) theo chi nhánh trên phiếu; không truyền → phạm vi chi nhánh của người xem.</summary>
    private async Task<IQueryable<CashTransaction>> ScopeByBranchAsync(
        IQueryable<CashTransaction> query, Guid storeId, Guid? branchId, bool includeChildBranches)
    {
        if (branchId is not Guid bid) return query.ApplyBranchScope(HttpContext.BranchContext());
        // ?branchId= chưa qua kiểm quyền (khác FilterBranchId của middleware): chi nhánh ngoài phạm vi → rỗng,
        // chi nhánh con ngoài phạm vi bị bỏ.
        var ctx = HttpContext.BranchContext();
        if (ctx != null && !ctx.CanAccess(bid)) return query.Where(_ => false);
        var ids = (await BranchQueryHelper.GetBranchIdsIncludingChildrenAsync(context, storeId, bid, includeChildBranches)).ToList();
        if (ctx is { StoreUsesBranches: true, AllowedBranchIds: { } allowed }) ids = ids.Where(allowed.Contains).ToList();
        var hq = await BranchQueryHelper.HeadquarterIdAsync(context, storeId) ?? Guid.Empty;
        return query.Where(x => ids.Contains(x.BranchId ?? hq));
    }

    /// <summary>Như <see cref="ScopeByBranchAsync"/> nhưng cho phiếu chuyển quỹ.</summary>
    private async Task<IQueryable<FundTransfer>> ScopeTransfersAsync(
        IQueryable<FundTransfer> query, Guid storeId, Guid? branchId, bool includeChildBranches)
    {
        if (branchId is not Guid bid) return query.ApplyBranchScope(HttpContext.BranchContext());
        // ?branchId= chưa qua kiểm quyền (khác FilterBranchId của middleware): chi nhánh ngoài phạm vi → rỗng,
        // chi nhánh con ngoài phạm vi bị bỏ.
        var ctx = HttpContext.BranchContext();
        if (ctx != null && !ctx.CanAccess(bid)) return query.Where(_ => false);
        var ids = (await BranchQueryHelper.GetBranchIdsIncludingChildrenAsync(context, storeId, bid, includeChildBranches)).ToList();
        if (ctx is { StoreUsesBranches: true, AllowedBranchIds: { } allowed }) ids = ids.Where(allowed.Contains).ToList();
        var hq = await BranchQueryHelper.HeadquarterIdAsync(context, storeId) ?? Guid.Empty;
        return query.Where(x => ids.Contains(x.BranchId ?? hq));
    }

    /// <summary>Phiếu bị bỏ thanh toán / hủy / xóa → chứng từ gốc về «chưa thanh toán» (lương, ứng, công tác, thưởng phạt).</summary>
    private async Task RevertSourceAsync(CashTransaction transaction, Guid storeId, bool deleting)
    {
        try
        {
            await CashSourceRevert.RevertPaidAsync(context, transaction, storeId, deleting);
            await context.SaveChangesAsync();
        }
        catch { /* best-effort */ }
        try { await PayslipPayments.SyncForVoucherAsync(context, transaction, storeId, CurrentUserId, ensurePending: false); }
        catch { /* best-effort */ }
    }

    /// <summary>
    /// Cập nhật trạng thái giao dịch
    /// </summary>
    [HttpPut("{id}/status")]
    [Authorize(Policy = PolicyNames.AtLeastEmployee)]
    [RequireModulePermission("CashTransaction", ModulePermissionAction.Edit)]
    public async Task<ActionResult<AppResponse<CashTransactionDto>>> UpdateTransactionStatus(
        Guid id, 
        [FromBody] UpdateCashTransactionStatusDto request)
    {
        var storeId = RequiredStoreId;
        
        var transaction = await context.CashTransactions
            .AsTracking()
            .Include(x => x.CreatedByUser)
            .FirstOrDefaultAsync(x => x.Id == id && x.StoreId == storeId);

        if (transaction == null)
            return NotFound(AppResponse<CashTransactionDto>.Error("Không tìm thấy giao dịch"));

        var statusSource = CashSources.Resolve(transaction.SourceType, transaction.SourceId, transaction.InternalNote);
        if (statusSource != null && CashSources.IsPos(statusSource.Value.Type)
            && (request.Status != CashTransactionStatus.Completed || request.IsPaid == false))
            return Conflict(AppResponse<CashTransactionDto>.Error(
                $"Phiếu tự động từ «{CashSources.Label(statusSource.Value.Type)}»: hủy / trả hàng ở chứng từ gốc."));

        var wasPaid = transaction.IsPaid;
        transaction.Status = request.Status;
        transaction.LastModified = DateTime.UtcNow;

        if (request.Status == CashTransactionStatus.Completed)
        {
            transaction.IsPaid = true;
            transaction.PaidDate ??= DateTime.UtcNow;
        }
        else if (request.Status == CashTransactionStatus.Cancelled)
        {
            // Hủy giao dịch phải bỏ luôn cờ đã thanh toán, tránh GetSummary/DTO hiển thị
            // lệch giữa Status=Cancelled và IsPaid=true.
            transaction.IsPaid = false;
            transaction.PaidDate = null;
        }

        if (request.PaymentMethod.HasValue)
        {
            transaction.PaymentMethod = request.PaymentMethod.Value;
            if (request.PaymentMethod == PaymentMethodType.VietQR && request.BankAccountId.HasValue)
            {
                var bankAccount = await context.BankAccounts.AsNoTracking()
                    .FirstOrDefaultAsync(b => b.Id == request.BankAccountId.Value && b.StoreId == storeId);
                if (bankAccount != null)
                {
                    transaction.BankAccountId = bankAccount.Id;
                    transaction.VietQRUrl = VietQRBanks.GenerateVietQRUrl(
                        bankAccount.BankCode,
                        bankAccount.AccountNumber,
                        transaction.Amount,
                        $"{transaction.TransactionCode} - {transaction.Description}",
                        bankAccount.VietQRTemplate);
                }
            }
            else if (request.PaymentMethod == PaymentMethodType.BankTransfer && request.BankAccountId.HasValue)
            {
                transaction.BankAccountId = request.BankAccountId;
            }
        }

        if (request.IsPaid.HasValue)
        {
            transaction.IsPaid = request.IsPaid.Value;
            if (request.IsPaid.Value)
            {
                transaction.PaidDate = DateTime.UtcNow;
                transaction.Status = CashTransactionStatus.Completed;
            }
        }
        else if (request.Status is CashTransactionStatus.Pending or CashTransactionStatus.WaitingPayment && transaction.IsPaid)
        {
            // Đưa phiếu về «chờ» thì phải bỏ cờ đã thanh toán — trước đây GET danh sách tự đổi ngược về Hoàn thành.
            transaction.IsPaid = false;
            transaction.PaidDate = null;
        }

        await context.SaveChangesAsync();

        if (!wasPaid && transaction.IsPaid)
        {
            try
            {
                await CashTransactionLinkageHelper.ApplyOnCashPaidAsync(
                    context, notificationService, transaction, CurrentUserId, storeId);
            }
            catch { /* best-effort */ }
        }
        else if (wasPaid && !transaction.IsPaid)
        {
            // Hủy / bỏ thanh toán → lương, ứng, công tác, thưởng phạt về «chưa thanh toán».
            await RevertSourceAsync(transaction, storeId, deleting: false);
        }

        // Notify the creator if someone else changes the status
        try
        {
            if (transaction.CreatedByUserId != CurrentUserId)
            {
                var statusText = transaction.Status switch
                {
                    CashTransactionStatus.Completed => "đã hoàn thành",
                    CashTransactionStatus.Cancelled => "đã hủy",
                    CashTransactionStatus.WaitingPayment => "chờ thanh toán",
                    _ => "đã cập nhật"
                };
                var kind = transaction.Type == CashTransactionType.Income ? "thu" : "chi";
                var desc = (transaction.Description ?? "").Trim();
                if (desc.Length > 50) desc = desc[..50].TrimEnd() + "…";
                // Tên người đổi trạng thái do bộ định dạng push chèn từ fromUserId.
                await notificationService.CreateAndSendAsync(
                    transaction.CreatedByUserId, NotificationType.Info,
                    $"Phiếu {kind} {transaction.TransactionCode} {statusText}",
                    $"{transaction.Amount.ToString("N0", System.Globalization.CultureInfo.GetCultureInfo("vi-VN"))}đ"
                        + (desc.Length > 0 ? $" · {desc}" : ""),
                    relatedEntityType: "CashTransaction", relatedEntityId: id,
                    fromUserId: CurrentUserId, categoryCode: "transaction", storeId: storeId);
            }
        }
        catch { /* Notification failure should not affect main operation */ }

        return await GetTransaction(id);
    }

    /// <summary>
    /// Xóa giao dịch (soft delete)
    /// </summary>
    [HttpDelete("{id}")]
    [Authorize(Policy = PolicyNames.AtLeastEmployee)]
    [RequireModulePermission("CashTransaction", ModulePermissionAction.Delete)]
    public async Task<ActionResult<AppResponse<bool>>> DeleteTransaction(Guid id)
    {
        var storeId = RequiredStoreId;
        
        var transaction = await context.CashTransactions
            .AsTracking()
            .Include(x => x.CreatedByUser)
            .FirstOrDefaultAsync(x => x.Id == id && x.StoreId == storeId);

        if (transaction == null)
            return NotFound(AppResponse<bool>.Error("Không tìm thấy giao dịch"));

        // Phiếu tự sinh từ chứng từ bán hàng: tiền theo chứng từ — hủy đơn / trả hàng / hủy phiếu ở chứng từ gốc,
        // xóa phiếu quỹ sẽ làm sổ quỹ lệch chứng từ (đơn vẫn «đã thu», công nợ vẫn giảm…).
        var source = CashSources.Resolve(transaction.SourceType, transaction.SourceId, transaction.InternalNote);
        if (source != null && CashSources.IsPos(source.Value.Type))
            return Conflict(AppResponse<bool>.Error(source.Value.Type == CashSources.PosCustomerPayment
                // Phiếu thu nợ khách nay hủy được ở hồ sơ khách (hoàn tác cả «đã trả» của đơn và công nợ).
                ? "Phiếu tự động từ «Khách trả nợ» — hủy phiếu thu nợ ở hồ sơ khách hàng (Công nợ → Hủy phiếu thu), không xóa phiếu quỹ."
                : $"Phiếu tự động từ «{CashSources.Label(source.Value.Type)}» — hủy ở chứng từ gốc, không xóa phiếu quỹ."));

        transaction.IsActive = false;
        transaction.Deleted = DateTime.UtcNow;
        transaction.DeletedBy = CurrentUserId.ToString();
        await context.SaveChangesAsync();

        // Ứng lương / công tác / thưởng phạt / phiếu phạt về «chưa thanh toán»; phiếu lương tính lại số đã trả.
        await RevertSourceAsync(transaction, storeId, deleting: true);

        return Ok(AppResponse<bool>.Success(true));
    }

    /// <summary>
    /// Lấy tổng hợp thu chi
    /// </summary>
    [HttpGet("summary")]
    [Authorize(Policy = PolicyNames.AtLeastEmployee)]
    [RequireModulePermission("CashTransaction", ModulePermissionAction.View)]
    public async Task<ActionResult<AppResponse<CashTransactionSummaryDto>>> GetSummary(
        [FromQuery] DateTime? fromDate = null,
        [FromQuery] DateTime? toDate = null,
        [FromQuery] Guid? branchId = null,
        [FromQuery] bool includeChildBranches = true)
    {
        var storeId = RequiredStoreId;

        // Default to current month in VN local time — using DateTime.UtcNow.Year/Month would
        // flip to the wrong month between 00:00 and 07:00 VN at month boundaries.
        var nowVn = DateTime.UtcNow.AddHours(7);
        var effectiveFrom = fromDate ?? new DateTime(nowVn.Year, nowVn.Month, 1);
        var effectiveTo = toDate ?? nowVn;
        // «Đến ngày» chỉ có ngày (00:00) → tính hết ngày đó. Trước đây so ≤ 00:00: dashboard gửi toDate=…-31 thì phiếu
        // của chính ngày 31 không được tính.
        if (toDate.HasValue && toDate.Value.TimeOfDay == TimeSpan.Zero)
            effectiveTo = toDate.Value.Date.AddDays(1).AddTicks(-1);

        var query = context.CashTransactions.AsNoTracking()
            .Where(x => x.StoreId == storeId &&
                        x.IsActive &&
                        x.Status == CashTransactionStatus.Completed &&
                        x.TransactionDate >= effectiveFrom &&
                        x.TransactionDate <= effectiveTo)
            .AsQueryable();

        // Chi nhánh của khoản tiền = chi nhánh ghi trên phiếu (chưa ghi = trụ sở) — cùng quy ước với danh sách
        // Thu chi và sổ quỹ bán hàng. Trước đây lọc theo chi nhánh của người lập phiếu → 2 màn ra 2 con số.
        query = await ScopeByBranchAsync(query, storeId, branchId, includeChildBranches);

        // Cộng trong CSDL theo (loại, nhóm, ngày) — trước đây nạp mọi phiếu của kỳ (kèm nhóm, người lập) về máy chủ.
        // Nhóm theo cả tên / biểu tượng / màu nhóm như trước (phiếu thuộc nhóm đã xóa không tính, như Include cũ).
        var groups = await query
            .GroupBy(x => new { x.Type, x.CategoryId, x.Category.Name, x.Category.Icon, x.Category.Color, Day = x.TransactionDate.Date })
            .Select(g => new { g.Key.Type, g.Key.CategoryId, g.Key.Name, g.Key.Icon, g.Key.Color, g.Key.Day, Amount = g.Sum(x => x.Amount), Count = g.Count() })
            .ToListAsync();

        var incomeTotal = groups.Where(x => x.Type == CashTransactionType.Income).Sum(x => x.Amount);
        var expenseTotal = groups.Where(x => x.Type == CashTransactionType.Expense).Sum(x => x.Amount);

        // Group by category
        List<CategorySummaryDto> ByCategory(CashTransactionType type, decimal total) => groups
            .Where(x => x.Type == type)
            .GroupBy(x => new { x.CategoryId, x.Name, x.Icon, x.Color })
            .Select(g => new CategorySummaryDto
            {
                CategoryId = g.Key.CategoryId,
                CategoryName = g.Key.Name,
                Icon = g.Key.Icon,
                Color = g.Key.Color,
                Amount = g.Sum(x => x.Amount),
                Count = g.Sum(x => x.Count),
                Percentage = total > 0 ? Math.Round(g.Sum(x => x.Amount) / total * 100, 2) : 0
            })
            .OrderByDescending(x => x.Amount)
            .ToList();
        var incomeByCategory = ByCategory(CashTransactionType.Income, incomeTotal);
        var expenseByCategory = ByCategory(CashTransactionType.Expense, expenseTotal);

        incomeByCategory = incomeByCategory.Select(FixCategorySummaryEncoding).ToList();
        expenseByCategory = expenseByCategory.Select(FixCategorySummaryEncoding).ToList();

        // Daily summary
        var dailySummary = groups
            .GroupBy(x => x.Day)
            .Select(g => new DailySummaryDto
            {
                Date = g.Key,
                Income = g.Where(x => x.Type == CashTransactionType.Income).Sum(x => x.Amount),
                Expense = g.Where(x => x.Type == CashTransactionType.Expense).Sum(x => x.Amount)
            })
            .OrderByDescending(x => x.Date)
            .Take(30)
            .ToList();

        var pendingQuery = context.CashTransactions
            .Where(x => x.StoreId == storeId
                && x.IsActive
                && !x.IsPaid
                && (x.Status == CashTransactionStatus.Pending
                    || x.Status == CashTransactionStatus.WaitingPayment));

        pendingQuery = await ScopeByBranchAsync(pendingQuery, storeId, branchId, includeChildBranches);

        var pendingByType = await pendingQuery
            .GroupBy(x => x.Type)
            .Select(g => new { Type = g.Key, Amount = g.Sum(x => x.Amount), Count = g.Count() })
            .ToListAsync();
        var pendingIncome = pendingByType.Where(x => x.Type == CashTransactionType.Income).ToList();
        var pendingExpense = pendingByType.Where(x => x.Type == CashTransactionType.Expense).ToList();

        var summary = new CashTransactionSummaryDto
        {
            TotalIncome = incomeTotal,
            TotalExpense = expenseTotal,
            TotalTransactions = groups.Sum(x => x.Count),
            IncomeTransactions = groups.Where(x => x.Type == CashTransactionType.Income).Sum(x => x.Count),
            ExpenseTransactions = groups.Where(x => x.Type == CashTransactionType.Expense).Sum(x => x.Count),
            PendingTransactions = pendingByType.Sum(x => x.Count),
            PendingIncomeAmount = pendingIncome.Sum(x => x.Amount),
            PendingExpenseAmount = pendingExpense.Sum(x => x.Amount),
            PendingIncomeCount = pendingIncome.Sum(x => x.Count),
            PendingExpenseCount = pendingExpense.Sum(x => x.Count),
            FromDate = fromDate,
            ToDate = toDate,
            IncomeByCategory = incomeByCategory,
            ExpenseByCategory = expenseByCategory,
            DailySummary = dailySummary
        };

        return Ok(AppResponse<CashTransactionSummaryDto>.Success(summary));
    }

    // ═══════════════════════════════════════════════════════════════════════════
    // VIETQR - TẠO MÃ QR THANH TOÁN
    // ═══════════════════════════════════════════════════════════════════════════

    /// <summary>
    /// Tạo VietQR URL từ thông tin thanh toán
    /// </summary>
    [HttpPost("vietqr/generate")]
    [Authorize(Policy = PolicyNames.AtLeastEmployee)]
    [RequireModulePermission("CashTransaction", ModulePermissionAction.Create)]
    public async Task<ActionResult<AppResponse<VietQRResponseDto>>> GenerateVietQR([FromBody] GenerateVietQRRequest request)
    {
        string bankCode, accountNumber, accountName, bankName, bankLogo;

        if (request.BankAccountId.HasValue)
        {
            var storeId = RequiredStoreId;
            var bankAccount = await context.BankAccounts.AsNoTracking()
                .FirstOrDefaultAsync(b => b.Id == request.BankAccountId.Value && b.StoreId == storeId);
            if (bankAccount == null)
                return BadRequest(AppResponse<VietQRResponseDto>.Error("Không tìm thấy tài khoản ngân hàng"));

            bankCode = bankAccount.BankCode;
            accountNumber = bankAccount.AccountNumber;
            accountName = bankAccount.AccountName;
            bankName = bankAccount.BankName;
            bankLogo = bankAccount.BankLogoUrl ?? "";
        }
        else if (!string.IsNullOrEmpty(request.BankCode) && !string.IsNullOrEmpty(request.AccountNumber))
        {
            bankCode = request.BankCode;
            accountNumber = request.AccountNumber;
            
            // Try to find bank info
            if (VietQRBanks.Banks.TryGetValue(bankCode, out var bankInfo))
            {
                bankName = bankInfo.Name;
                bankLogo = bankInfo.Logo;
            }
            else
            {
                bankName = bankCode;
                bankLogo = "";
            }
            accountName = "";
        }
        else
        {
            return BadRequest(AppResponse<VietQRResponseDto>.Error("Cần cung cấp BankAccountId hoặc BankCode + AccountNumber"));
        }

        var qrUrl = VietQRBanks.GenerateVietQRUrl(
            bankCode,
            accountNumber,
            request.Amount,
            request.Description,
            request.Template);

        var response = new VietQRResponseDto
        {
            QRUrl = qrUrl,
            QRDataUrl = qrUrl,
            BankName = bankName,
            BankLogo = bankLogo,
            AccountNumber = accountNumber,
            AccountName = accountName,
            Amount = request.Amount,
            Description = request.Description
        };

        return Ok(AppResponse<VietQRResponseDto>.Success(response));
    }

    /// <summary>
    /// Lấy danh sách ngân hàng hỗ trợ VietQR
    /// </summary>
    [HttpGet("vietqr/banks")]
    [AllowAnonymous]
    public ActionResult<AppResponse<List<VietQRBankDto>>> GetVietQRBanks()
    {
        var banks = VietQRBanks.Banks
            .Select(x => new VietQRBankDto
            {
                Code = x.Key,
                BIN = x.Value.BIN,
                Name = x.Value.Name,
                ShortName = x.Value.ShortName,
                LogoUrl = x.Value.Logo
            })
            .OrderBy(x => x.ShortName)
            .ToList();

        return Ok(AppResponse<List<VietQRBankDto>>.Success(banks));
    }

    // ═══════════════════════════════════════════════════════════════════════════
    // CHUYỂN QUỸ - FUND TRANSFERS
    // ═══════════════════════════════════════════════════════════════════════════

    [HttpGet("fund-transfers")]
    [Authorize(Policy = PolicyNames.AtLeastEmployee)]
    [RequireModulePermission("CashTransaction", ModulePermissionAction.View)]
    public async Task<ActionResult<AppResponse<PagedResult<FundTransferDto>>>> GetFundTransfers(
        [FromQuery] int page = 1,
        [FromQuery] int pageSize = 20,
        [FromQuery] DateTime? fromDate = null,
        [FromQuery] DateTime? toDate = null,
        [FromQuery] Guid? branchId = null,
        [FromQuery] bool includeChildBranches = true)
    {
        var storeId = RequiredStoreId;
        var query = context.FundTransfers
            .Include(x => x.FromBankAccount)
            .Include(x => x.ToBankAccount)
            .Include(x => x.CreatedByUser)
            .Where(x => x.StoreId == storeId && x.IsActive);
        query = await ScopeTransfersAsync(query, storeId, branchId, includeChildBranches);

        if (fromDate.HasValue)
            query = query.Where(x => x.TransferDate >= fromDate.Value);
        if (toDate.HasValue)
            query = query.Where(x => x.TransferDate <= toDate.Value);

        var total = await query.CountAsync();
        var entities = await query
            .OrderByDescending(x => x.TransferDate).ThenBy(x => x.Id)
            .Skip((page - 1) * pageSize)
            .Take(pageSize)
            .ToListAsync();
        var items = entities.Select(MapFundTransferDto).ToList();

        return Ok(AppResponse<PagedResult<FundTransferDto>>.Success(new PagedResult<FundTransferDto>
        {
            Items = items,
            TotalCount = total,
            PageNumber = page,
            PageSize = pageSize
        }));
    }

    [HttpGet("fund-balances")]
    [Authorize(Policy = PolicyNames.AtLeastEmployee)]
    [RequireModulePermission("CashTransaction", ModulePermissionAction.View)]
    public async Task<ActionResult<AppResponse<List<FundBalanceDto>>>> GetFundBalances(
        [FromQuery] Guid? branchId = null, [FromQuery] bool includeChildBranches = true)
    {
        var storeId = RequiredStoreId;
        var balances = await BuildFundBalancesAsync(storeId, branchId, includeChildBranches);
        return Ok(AppResponse<List<FundBalanceDto>>.Success(balances));
    }

    [HttpPost("fund-transfers")]
    [Authorize(Policy = PolicyNames.AtLeastEmployee)]
    [RequireModulePermission("CashTransaction", ModulePermissionAction.Create)]
    public async Task<ActionResult<AppResponse<FundTransferDto>>> CreateFundTransfer(
        [FromBody] CreateFundTransferDto request)
    {
        var storeId = RequiredStoreId;

        if (request.Amount <= 0)
            return BadRequest(AppResponse<FundTransferDto>.Error("Số tiền phải lớn hơn 0"));

        if (request.FromBankAccountId == request.ToBankAccountId)
            return BadRequest(AppResponse<FundTransferDto>.Error("Quỹ nguồn và quỹ đích phải khác nhau"));

        if (!await ValidateBankAccountAsync(storeId, request.FromBankAccountId))
            return BadRequest(AppResponse<FundTransferDto>.Error("Tài khoản nguồn không hợp lệ"));

        if (!await ValidateBankAccountAsync(storeId, request.ToBankAccountId))
            return BadRequest(AppResponse<FundTransferDto>.Error("Tài khoản đích không hợp lệ"));

        // Quỹ nguồn phải đủ số dư (trong phạm vi chi nhánh đang thao tác) — không để tiền mặt / tài khoản âm.
        var balances = await BuildFundBalancesAsync(storeId, null, true);
        var source = balances.FirstOrDefault(b => b.BankAccountId == request.FromBankAccountId && (request.FromBankAccountId != null || b.IsCash));
        if (source != null && source.Balance < request.Amount)
            return BadRequest(AppResponse<FundTransferDto>.Error($"Quỹ nguồn chỉ còn {source.Balance:N0}đ, không đủ chuyển {request.Amount:N0}đ"));

        var today = DateTime.UtcNow.AddHours(7);
        var dateStr = today.ToString("yyyyMMdd");
        // Số lớn nhất đã cấp trong ngày (cả phiếu đã xóa) + 1 — đếm + 1 trùng mã phiếu còn hiệu lực khi đã xóa
        // một phiếu ở giữa, và lần thử lại cũng đếm ra đúng mã đó → không chuyển quỹ được cả ngày.
        var cqPrefix = $"CQ-{dateStr}-";
        async Task<string> NextTransferCodeAsync()
        {
            var codes = await context.FundTransfers.IgnoreQueryFilters().AsNoTracking()
                .Where(x => x.StoreId == storeId && x.TransferCode.StartsWith(cqPrefix))
                .Select(x => x.TransferCode)
                .ToListAsync();
            return $"{cqPrefix}{DocCodeSeq.Max(codes, cqPrefix) + 1:D4}";
        }
        var transferCode = await NextTransferCodeAsync();

        var transfer = new FundTransfer
        {
            Id = Guid.NewGuid(),
            TransferCode = transferCode,
            FromBankAccountId = request.FromBankAccountId,
            ToBankAccountId = request.ToBankAccountId,
            Amount = request.Amount,
            TransferDate = request.TransferDate,
            Description = request.Description,
            InternalNote = request.InternalNote,
            CreatedByUserId = CurrentUserId,
            StoreId = storeId,
            IsActive = true
        };

        context.FundTransfers.Add(transfer);
        for (var attempt = 0; ; attempt++)
        {
            try
            {
                await context.SaveChangesAsync();
                break;
            }
            catch (DbUpdateException ex) when (attempt < 5 &&
                ex.InnerException?.Message.Contains("IX_FundTransfers_StoreId_TransferCode") == true)
            {
                transfer.TransferCode = await NextTransferCodeAsync();
            }
        }

        var created = await context.FundTransfers
            .Include(x => x.FromBankAccount)
            .Include(x => x.ToBankAccount)
            .Include(x => x.CreatedByUser)
            .FirstAsync(x => x.Id == transfer.Id);

        return Ok(AppResponse<FundTransferDto>.Success(MapFundTransferDto(created)));
    }

    [HttpDelete("fund-transfers/{id}")]
    [Authorize(Policy = PolicyNames.AtLeastEmployee)]
    [RequireModulePermission("CashTransaction", ModulePermissionAction.Delete)]
    public async Task<ActionResult<AppResponse<bool>>> DeleteFundTransfer(Guid id)
    {
        var storeId = RequiredStoreId;
        var transfer = await context.FundTransfers.AsTracking()
            .FirstOrDefaultAsync(x => x.Id == id && x.StoreId == storeId && x.IsActive);
        if (transfer == null)
            return NotFound(AppResponse<bool>.Error("Không tìm thấy phiếu chuyển quỹ"));
        // FundTransfer không nằm trong bộ chặn ghi theo chi nhánh của interceptor → kiểm ở đây.
        if (await PosBranchDocGuard.DeniedAsync(context, HttpContext, storeId, transfer.BranchId) is { } branchDenied)
            return StatusCode(StatusCodes.Status403Forbidden, AppResponse<bool>.Fail(branchDenied));

        // Hủy phiếu = trả tiền từ quỹ đích về quỹ nguồn → quỹ đích phải còn đủ.
        var balances = await BuildFundBalancesAsync(storeId, null, true);
        var dest = balances.FirstOrDefault(b => b.BankAccountId == transfer.ToBankAccountId && (transfer.ToBankAccountId != null || b.IsCash));
        if (dest != null && dest.Balance < transfer.Amount)
            return Conflict(AppResponse<bool>.Error($"Quỹ đích chỉ còn {dest.Balance:N0}đ, không đủ hoàn lại {transfer.Amount:N0}đ — không hủy được phiếu chuyển quỹ này"));

        transfer.IsActive = false;
        transfer.LastModified = DateTime.UtcNow;
        await context.SaveChangesAsync();
        return Ok(AppResponse<bool>.Success(true));
    }

    private async Task<bool> ValidateBankAccountAsync(Guid storeId, Guid? bankAccountId)
    {
        if (!bankAccountId.HasValue) return true;
        return await context.BankAccounts.AnyAsync(x =>
            x.Id == bankAccountId.Value && x.StoreId == storeId && x.IsActive);
    }

    private static FundTransferDto MapFundTransferDto(FundTransfer x) => new()
    {
        Id = x.Id,
        TransferCode = x.TransferCode,
        FromBankAccountId = x.FromBankAccountId,
        FromFundLabel = FormatFundLabel(x.FromBankAccount),
        ToBankAccountId = x.ToBankAccountId,
        ToFundLabel = FormatFundLabel(x.ToBankAccount),
        Amount = x.Amount,
        TransferDate = x.TransferDate,
        Description = x.Description,
        InternalNote = x.InternalNote,
        CreatedByUserId = x.CreatedByUserId,
        CreatedByUserName = x.CreatedByUser?.UserName ?? "",
        CreatedAt = x.CreatedAt
    };

    private static string FormatFundLabel(BankAccount? account)
        => account == null
            ? "Tiền mặt"
            : $"{account.BankShortName ?? account.BankName} - {account.AccountNumber}";

    /// <summary>
    /// Số dư từng quỹ. Phiếu gắn tài khoản ngân hàng thuộc quỹ ngân hàng đó (kể cả khi phương thức ghi «Tiền mặt»);
    /// tiền mặt chỉ gồm phiếu Tiền mặt không gắn tài khoản. Phiếu chuyển khoản / thẻ / ví chưa gán tài khoản
    /// gom vào một dòng riêng — trước đây bị bỏ sót, còn phiếu «Tiền mặt» gắn tài khoản bị cộng cả hai quỹ.
    /// </summary>
    private async Task<List<FundBalanceDto>> BuildFundBalancesAsync(Guid storeId, Guid? branchId = null, bool includeChildBranches = true)
    {
        var cashQuery = await ScopeByBranchAsync(
            context.CashTransactions.AsNoTracking()
                .Where(x => x.StoreId == storeId && x.IsActive && x.Deleted == null
                            && x.Status == CashTransactionStatus.Completed),
            storeId, branchId, includeChildBranches);
        var rows = await cashQuery
            .GroupBy(x => new { x.BankAccountId, IsCash = x.PaymentMethod == PaymentMethodType.Cash })
            .Select(g => new
            {
                g.Key.BankAccountId,
                g.Key.IsCash,
                Net = g.Sum(x => x.Type == CashTransactionType.Income ? x.Amount : -x.Amount),
            })
            .ToListAsync();

        var transfers = await (await ScopeTransfersAsync(
                context.FundTransfers.AsNoTracking().Where(x => x.StoreId == storeId && x.IsActive),
                storeId, branchId, includeChildBranches))
            .Select(x => new { x.FromBankAccountId, x.ToBankAccountId, x.Amount })
            .ToListAsync();
        decimal TransferNet(Guid? fund) =>
            transfers.Where(t => t.ToBankAccountId == fund).Sum(t => t.Amount)
            - transfers.Where(t => t.FromBankAccountId == fund).Sum(t => t.Amount);

        var cashBalance = rows.Where(r => r.BankAccountId == null && r.IsCash).Sum(r => r.Net) + TransferNet(null);
        var result = new List<FundBalanceDto>
        {
            new() { BankAccountId = null, Label = "Tiền mặt", IsCash = true, Balance = cashBalance }
        };

        var bankNet = rows.Where(r => r.BankAccountId != null)
            .GroupBy(r => r.BankAccountId!.Value)
            .ToDictionary(g => g.Key, g => g.Sum(r => r.Net));
        var bankAccounts = await context.BankAccounts.AsNoTracking()
            .Where(x => x.StoreId == storeId)
            .OrderByDescending(x => x.IsDefault)
            .ThenBy(x => x.BankName)
            .ToListAsync();

        foreach (var bank in bankAccounts)
        {
            var balance = bankNet.GetValueOrDefault(bank.Id) + TransferNet(bank.Id);
            // Tài khoản đã ngừng dùng vẫn hiện nếu còn số dư — tiền không «biến mất» khỏi tổng quỹ.
            if (!bank.IsActive && balance == 0) continue;
            result.Add(new FundBalanceDto
            {
                BankAccountId = bank.Id,
                Label = $"{bank.AccountName} ({bank.AccountNumber})" + (bank.IsActive ? "" : " — ngừng dùng"),
                BankShortName = bank.BankShortName ?? bank.BankName,
                IsCash = false,
                Balance = balance
            });
        }

        var unassigned = rows.Where(r => r.BankAccountId == null && !r.IsCash).Sum(r => r.Net);
        if (unassigned != 0)
            result.Add(new FundBalanceDto
            {
                BankAccountId = null,
                Label = "Chuyển khoản / thẻ / ví / khác chưa gán tài khoản",
                BankShortName = "Chưa gán TK",
                IsCash = false,
                Balance = unassigned
            });

        return result;
    }

    private static CashTransactionDto FixTransactionDtoEncoding(CashTransactionDto dto)
        => dto with { CategoryName = VietnameseEncodingFix.TryFix(dto.CategoryName) };

    private static CategorySummaryDto FixCategorySummaryEncoding(CategorySummaryDto dto)
        => dto with { CategoryName = VietnameseEncodingFix.TryFix(dto.CategoryName) };
}
