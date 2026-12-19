using Microsoft.AspNetCore.Authorization;
using Microsoft.AspNetCore.Mvc;
using Microsoft.EntityFrameworkCore;
using ZKTecoADMS.Api.Authorization;
using ZKTecoADMS.Api.Controllers.Base;
using ZKTecoADMS.Api.Services.PaymentGateway;
using ZKTecoADMS.Application.Constants;
using ZKTecoADMS.Application.DTOs.Transactions;
using ZKTecoADMS.Application.Helpers;
using ZKTecoADMS.Application.Interfaces;
using ZKTecoADMS.Application.Models;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Domain.Enums;
using ZKTecoADMS.Infrastructure;

namespace ZKTecoADMS.Api.Controllers;

[ApiController]
[Route("api/[controller]")]
public class BankAccountsController(ZKTecoDbContext context) : AuthenticatedControllerBase
{
    /// <summary>
    /// Lấy danh sách tài khoản ngân hàng
    /// </summary>
    [HttpGet]
    [Authorize(Policy = PolicyNames.AtLeastEmployee)]
    [RequireModulePermission("CashTransaction", ModulePermissionAction.View)]
    public async Task<ActionResult<AppResponse<List<BankAccountDto>>>> GetBankAccounts()
    {
        var storeId = RequiredStoreId;
        
        // Lấy danh sách bank accounts liên kết qua transactions
        var bankAccounts = await context.BankAccounts
            .Where(x => x.StoreId == storeId && x.IsActive)
            .Select(x => new BankAccountDto
            {
                Id = x.Id,
                AccountName = x.AccountName,
                AccountNumber = x.AccountNumber,
                BankCode = x.BankCode,
                BankName = x.BankName,
                BankShortName = x.BankShortName,
                BranchName = x.BranchName,
                BankLogoUrl = x.BankLogoUrl,
                IsDefault = x.IsDefault,
                Note = x.Note,
                VietQRTemplate = x.VietQRTemplate,
                IsActive = x.IsActive,
                TransactionCount = x.Transactions.Count(t => t.IsActive)
            })
            .OrderByDescending(x => x.IsDefault)
            .ThenBy(x => x.BankName)
            .ToListAsync();

        return Ok(AppResponse<List<BankAccountDto>>.Success(bankAccounts));
    }

    /// <summary>
    /// Lấy chi tiết tài khoản ngân hàng
    /// </summary>
    [HttpGet("{id}")]
    [Authorize(Policy = PolicyNames.AtLeastEmployee)]
    [RequireModulePermission("CashTransaction", ModulePermissionAction.View)]
    public async Task<ActionResult<AppResponse<BankAccountDto>>> GetBankAccount(Guid id)
    {
        var storeId = RequiredStoreId;
        var bankAccount = await context.BankAccounts
            .Where(x => x.Id == id && x.StoreId == storeId)
            .Select(x => new BankAccountDto
            {
                Id = x.Id,
                AccountName = x.AccountName,
                AccountNumber = x.AccountNumber,
                BankCode = x.BankCode,
                BankName = x.BankName,
                BankShortName = x.BankShortName,
                BranchName = x.BranchName,
                BankLogoUrl = x.BankLogoUrl,
                IsDefault = x.IsDefault,
                Note = x.Note,
                VietQRTemplate = x.VietQRTemplate,
                IsActive = x.IsActive,
                TransactionCount = x.Transactions.Count(t => t.IsActive)
            })
            .FirstOrDefaultAsync();

        if (bankAccount == null)
            return NotFound(AppResponse<BankAccountDto>.Error("Không tìm thấy tài khoản ngân hàng"));

        return Ok(AppResponse<BankAccountDto>.Success(bankAccount));
    }

    /// <summary>
    /// Tạo tài khoản ngân hàng mới
    /// </summary>
    [HttpPost]
    [Authorize(Policy = PolicyNames.AtLeastEmployee)]
    [RequireModulePermission("BankAccount", ModulePermissionAction.Create)]
    // Trước đây máy bán chỉ nạp tài khoản lúc mở màn → QR chuyển khoản hiện tài khoản cũ; giờ báo các máy nạp lại.
    [ZKTecoADMS.Api.Controllers.Filters.NotifyPosFloor("settingsChanged")]
    public async Task<ActionResult<AppResponse<BankAccountDto>>> CreateBankAccount([FromBody] CreateBankAccountDto request,
        [FromServices] ISystemNotificationService notifications)
    {
        var storeId = RequiredStoreId;
        // Số tài khoản nhận cả chữ (tài khoản định danh / gắn loa, vd. «MS00P…»): viết hoa, bỏ dấu chấm / khoảng trắng.
        var accountNumber = NormalizeAccountNumber(request.AccountNumber);
        if (accountNumber == null)
            return BadRequest(AppResponse<BankAccountDto>.Error(
                "Số tài khoản chỉ gồm chữ và số, tối đa 19 ký tự"));
        
        // If set as default, remove default from others
        if (request.IsDefault)
        {
            var existingDefaults = await context.BankAccounts.AsTracking().Where(x => x.StoreId == storeId && x.IsDefault).ToListAsync();
            foreach (var ba in existingDefaults)
                ba.IsDefault = false;
        }

        var bankAccount = new BankAccount
        {
            Id = Guid.NewGuid(),
            AccountName = request.AccountName,
            AccountNumber = accountNumber,
            BankCode = request.BankCode,
            BankName = request.BankName,
            BankShortName = request.BankShortName,
            BranchName = request.BranchName,
            BankLogoUrl = request.BankLogoUrl ?? GetBankLogo(request.BankCode),
            IsDefault = request.IsDefault,
            Note = request.Note,
            VietQRTemplate = request.VietQRTemplate,
            IsActive = true,
            StoreId = storeId
        };

        context.BankAccounts.Add(bankAccount);
        await context.SaveChangesAsync();
        if (bankAccount.IsDefault)
            await SyncTingeeReceiveAccountAsync(storeId, bankAccount.AccountNumber);
        // Báo chủ cửa hàng như khi sửa: thêm tài khoản (nhất là tài khoản mặc định) = đổi nơi tiền khách chuyển về.
        await NotifyMoneyAccountChangedAsync(notifications, storeId,
            bankAccount.IsDefault
                ? $"Thêm tài khoản {bankAccount.AccountNumber} và đặt làm tài khoản nhận tiền mặc định"
                : $"Thêm tài khoản ngân hàng {bankAccount.AccountNumber}");

        return await GetBankAccount(bankAccount.Id);
    }

    /// <summary>
    /// Cập nhật tài khoản ngân hàng
    /// </summary>
    [HttpPut("{id}")]
    [Authorize(Policy = PolicyNames.AtLeastEmployee)]
    [RequireModulePermission("BankAccount", ModulePermissionAction.Edit)]
    [ZKTecoADMS.Api.Controllers.Filters.NotifyPosFloor("settingsChanged")]
    public async Task<ActionResult<AppResponse<BankAccountDto>>> UpdateBankAccount(Guid id, [FromBody] UpdateBankAccountDto request,
        [FromServices] ISystemNotificationService notifications)
    {
        var storeId = RequiredStoreId;
        var bankAccount = await context.BankAccounts.AsTracking().FirstOrDefaultAsync(x => x.Id == id && x.StoreId == storeId);
        if (bankAccount == null)
            return NotFound(AppResponse<BankAccountDto>.Error("Không tìm thấy tài khoản ngân hàng"));

        // Trước đây màn «Sửa tài khoản NH» gửi số TK / ngân hàng mới nhưng máy chủ bỏ qua → sửa nhầm số không được.
        // Trường để trống (máy cũ không gửi) = giữ nguyên.
        string? oldNumber = null;
        if (!string.IsNullOrWhiteSpace(request.AccountNumber))
        {
            var newNumber = NormalizeAccountNumber(request.AccountNumber);
            if (newNumber == null)
                return BadRequest(AppResponse<BankAccountDto>.Error("Số tài khoản chỉ gồm chữ và số, tối đa 19 ký tự"));
            if (!string.Equals(newNumber, bankAccount.AccountNumber, StringComparison.OrdinalIgnoreCase))
            {
                // Số VA do Tingee cấp — đổi tay là QR trỏ về số không có thật / mất báo có.
                if (TingeeVaRules.IsVaRecord(bankAccount.AccountNumber, bankAccount.Note))
                    return BadRequest(AppResponse<BankAccountDto>.Error(
                        "Tài khoản VA Tingee không đổi số được — gắn lại tài khoản ở mục Tingee"));
                var dup = await context.BankAccounts.AnyAsync(x => x.StoreId == storeId && x.Id != id
                    && x.Deleted == null && x.AccountNumber.ToUpper() == newNumber);
                if (dup)
                    return BadRequest(AppResponse<BankAccountDto>.Error($"Số tài khoản {newNumber} đã có trong cửa hàng"));
                oldNumber = bankAccount.AccountNumber;
                bankAccount.AccountNumber = newNumber;
            }
        }
        var bankCode = (request.BankCode ?? "").Trim();
        if (bankCode.Length > 0 && !string.Equals(bankCode, bankAccount.BankCode, StringComparison.OrdinalIgnoreCase))
        {
            bankAccount.BankCode = bankCode;
            bankAccount.BankName = string.IsNullOrWhiteSpace(request.BankName) ? bankAccount.BankName : request.BankName.Trim();
            bankAccount.BankShortName = string.IsNullOrWhiteSpace(request.BankShortName) ? null : request.BankShortName.Trim();
            bankAccount.BankLogoUrl = string.IsNullOrWhiteSpace(request.BankLogoUrl) ? GetBankLogo(bankCode) : request.BankLogoUrl;
        }

        // Tài khoản ngừng dùng không được là tài khoản nhận tiền mặc định.
        var wantDefault = request.IsDefault && request.IsActive;
        var clearedDefault = bankAccount.IsDefault && !wantDefault;

        // If set as default, remove default from others
        if (wantDefault && !bankAccount.IsDefault)
        {
            var existingDefaults = await context.BankAccounts
                .AsTracking()
                .Where(x => x.StoreId == storeId && x.IsDefault && x.Id != id)
                .ToListAsync();
            foreach (var ba in existingDefaults)
                ba.IsDefault = false;
        }

        bankAccount.AccountName = request.AccountName;
        bankAccount.BranchName = request.BranchName;
        bankAccount.IsDefault = wantDefault;
        // Ghi chú «Tingee VA» là dấu nhận VA — sửa ghi chú không được xoá mất.
        bankAccount.Note = TingeeVaRules.IsVaRecord(bankAccount.AccountNumber, bankAccount.Note)
            ? TingeeVaRules.VaNote
            : request.Note;
        bankAccount.VietQRTemplate = request.VietQRTemplate;
        bankAccount.IsActive = request.IsActive;
        bankAccount.LastModified = DateTime.UtcNow;

        var becameDefault = wantDefault && context.Entry(bankAccount).Property(x => x.IsDefault).IsModified;
        await context.SaveChangesAsync();
        // Cổng Tingee đang trỏ về số cũ (sửa số gõ nhầm) → trỏ sang số mới.
        if (oldNumber != null)
            await context.PosPaymentGatewaySettings
                .Where(x => x.StoreId == storeId && x.Deleted == null && x.TingeeVaAccountNumber == oldNumber)
                .ExecuteUpdateAsync(s => s
                    .SetProperty(x => x.TingeeVaAccountNumber, bankAccount.AccountNumber)
                    .SetProperty(x => x.UpdatedAt, DateTime.UtcNow));
        // Chỉ đồng bộ VA Tingee về tài khoản còn dùng — không trỏ tiền về tài khoản vừa ngừng.
        if (bankAccount.IsDefault && bankAccount.IsActive)
            await SyncTingeeReceiveAccountAsync(storeId, bankAccount.AccountNumber);
        await NotifyMoneyAccountChangedAsync(notifications, storeId,
            oldNumber != null
                ? $"Tài khoản ngân hàng {oldNumber} đổi số thành {bankAccount.AccountNumber}"
                : becameDefault
                ? $"Tài khoản {bankAccount.AccountNumber} được đặt làm tài khoản nhận tiền mặc định"
                : clearedDefault
                    ? $"Tài khoản {bankAccount.AccountNumber} không còn là tài khoản nhận tiền mặc định"
                    : $"Tài khoản ngân hàng {bankAccount.AccountNumber} được cập nhật");
        var updated = await GetBankAccount(id);
        if (clearedDefault && updated.Result is OkObjectResult { Value: AppResponse<BankAccountDto> body })
            return Ok(AppResponse<BankAccountDto>.Create(true, body.Data, [NoDefaultAccountMessage]));
        return updated;
    }

    /// <summary>Bỏ / ngừng dùng tài khoản mặc định: KHÔNG tự chọn tài khoản khác — báo người dùng tự chọn.</summary>
    internal const string NoDefaultAccountMessage =
        "Cửa hàng chưa có tài khoản nhận tiền mặc định — chọn tài khoản khác làm mặc định để QR thanh toán đúng tài khoản.";

    /// <summary>
    /// Đặt tài khoản làm mặc định
    /// </summary>
    [HttpPut("{id}/set-default")]
    [Authorize(Policy = PolicyNames.AtLeastEmployee)]
    [RequireModulePermission("BankAccount", ModulePermissionAction.Edit)]
    [ZKTecoADMS.Api.Controllers.Filters.NotifyPosFloor("settingsChanged")]
    public async Task<ActionResult<AppResponse<BankAccountDto>>> SetDefaultBankAccount(Guid id,
        [FromServices] ISystemNotificationService notifications)
    {
        var storeId = RequiredStoreId;
        var bankAccount = await context.BankAccounts.AsTracking().FirstOrDefaultAsync(x => x.Id == id && x.StoreId == storeId);
        if (bankAccount == null)
            return NotFound(AppResponse<BankAccountDto>.Error("Không tìm thấy tài khoản ngân hàng"));
        if (!bankAccount.IsActive)
            return BadRequest(AppResponse<BankAccountDto>.Fail(
                "Tài khoản đã ngừng dùng — bật lại tài khoản trước khi đặt làm mặc định."));

        // Remove default from all others
        var existingDefaults = await context.BankAccounts
            .AsTracking()
            .Where(x => x.StoreId == storeId && x.IsDefault)
            .ToListAsync();
        foreach (var ba in existingDefaults)
            ba.IsDefault = false;

        bankAccount.IsDefault = true;
        bankAccount.LastModified = DateTime.UtcNow;

        await context.SaveChangesAsync();
        await SyncTingeeReceiveAccountAsync(storeId, bankAccount.AccountNumber);
        await NotifyMoneyAccountChangedAsync(notifications, storeId,
            $"Tài khoản {bankAccount.AccountNumber} được đặt làm tài khoản nhận tiền mặc định");
        return await GetBankAccount(id);
    }

    /// <summary>
    /// Xóa tài khoản ngân hàng (soft delete)
    /// </summary>
    [HttpDelete("{id}")]
    [Authorize(Policy = PolicyNames.AtLeastEmployee)]
    [RequireModulePermission("BankAccount", ModulePermissionAction.Delete)]
    [ZKTecoADMS.Api.Controllers.Filters.NotifyPosFloor("settingsChanged")]
    public async Task<ActionResult<AppResponse<bool>>> DeleteBankAccount(Guid id,
        [FromServices] ISystemNotificationService notifications)
    {
        var storeId = RequiredStoreId;
        var bankAccount = await context.BankAccounts.AsTracking().FirstOrDefaultAsync(x => x.Id == id && x.StoreId == storeId);
        if (bankAccount == null)
            return NotFound(AppResponse<bool>.Error("Không tìm thấy tài khoản ngân hàng"));

        // Tài khoản đã có chứng từ (phiếu thu chi kể cả đã hủy / xóa mềm, chuyển quỹ, thu tiền hợp đồng) → chỉ ngừng
        // dùng. Trước đây chỉ đếm phiếu thu chi còn hiệu lực nên tài khoản của phiếu chuyển quỹ / phiếu đã hủy bị xóa
        // hẳn — chứng từ mất tài khoản (khóa ngoại SET NULL).
        var referenced = await IsBankAccountReferencedAsync(storeId, id);
        var wasDefault = bankAccount.IsDefault;
        string? message = null;
        if (referenced)
        {
            bankAccount.IsActive = false;
            bankAccount.IsDefault = false;
            bankAccount.LastModified = DateTime.UtcNow;
            message = "Tài khoản đã có chứng từ thu chi / chuyển quỹ nên chỉ ngừng dùng (không xóa hẳn).";
        }
        else
        {
            context.BankAccounts.Remove(bankAccount);
        }

        await context.SaveChangesAsync();
        if (wasDefault)
            message = message == null ? NoDefaultAccountMessage : $"{message} {NoDefaultAccountMessage}";
        await NotifyMoneyAccountChangedAsync(notifications, storeId,
            referenced
                ? $"Tài khoản ngân hàng {bankAccount.AccountNumber} bị ngừng dùng"
                : $"Tài khoản ngân hàng {bankAccount.AccountNumber} bị xóa");
        return Ok(message == null
            ? AppResponse<bool>.Success(true)
            : AppResponse<bool>.Create(true, true, [message]));
    }

    async Task<bool> IsBankAccountReferencedAsync(Guid storeId, Guid id)
    {
        if (await context.CashTransactions.IgnoreQueryFilters().AsNoTracking()
                .AnyAsync(x => x.BankAccountId == id && x.StoreId == storeId))
            return true;
        if (await context.FundTransfers.IgnoreQueryFilters().AsNoTracking()
                .AnyAsync(x => (x.FromBankAccountId == id || x.ToBankAccountId == id) && x.StoreId == storeId))
            return true;
        return await context.Set<PosQuotePayment>().IgnoreQueryFilters().AsNoTracking()
            .AnyAsync(x => x.BankAccountId == id && x.StoreId == storeId);
    }

    /// <summary>Báo quản lý cửa hàng khi tài khoản nhận tiền thay đổi (chống đổi tài khoản trái phép).</summary>
    private async Task NotifyMoneyAccountChangedAsync(ISystemNotificationService notifications, Guid storeId, string message)
    {
        await ZKTecoADMS.Api.Services.StoreOwnerNotifier.NotifyAsync(context, notifications, storeId,
            "Thay đổi tài khoản nhận tiền", $"{message} — bởi {CurrentUserEmail ?? "không rõ"}", "BankAccount", CurrentUserId);
    }

    /// <summary>
    /// Lấy danh sách ngân hàng hỗ trợ VietQR
    /// </summary>
    [HttpGet("vietqr-banks")]
    [Authorize(Policy = PolicyNames.AtLeastManager)]
    public ActionResult<AppResponse<List<object>>> GetVietQRBanks()
    {
        var banks = VietQRBanks.Banks.Select(b => new
        {
            code = b.Key,
            bin = b.Value.BIN,
            name = b.Value.Name,
            shortName = b.Value.ShortName,
            logo = b.Value.Logo
        }).ToList<object>();

        return Ok(AppResponse<List<object>>.Success(banks));
    }

    /// <summary>
    /// Chuẩn hóa số tài khoản: viết hoa, bỏ khoảng trắng / dấu chấm / gạch. Nhận CHỮ + SỐ (tài khoản định danh,
    /// tài khoản gắn loa của ngân hàng có chữ), tối đa 19 ký tự như VietQR (NAPAS). Không hợp lệ → null.
    /// </summary>
    public static string? NormalizeAccountNumber(string? raw)
    {
        var sb = new System.Text.StringBuilder();
        foreach (var c in raw ?? "")
        {
            if (char.IsWhiteSpace(c) || c is '.' or '-' or '_') continue;
            var u = char.ToUpperInvariant(c);
            if (u is (>= 'A' and <= 'Z') or (>= '0' and <= '9')) sb.Append(u);
            else return null;
        }
        return sb.Length is >= 4 and <= 19 ? sb.ToString() : null;
    }

    private string GetBankLogo(string bankCode)
    {
        if (VietQRBanks.Banks.TryGetValue(bankCode, out var bankInfo))
            return bankInfo.Logo;
        return "";
    }

    /// <summary>Không ghi đè VA Tingee (TGE…) khi đổi STK mặc định của cửa hàng.</summary>
    async Task SyncTingeeReceiveAccountAsync(Guid storeId, string? accountNumber)
    {
        var number = (accountNumber ?? "").Trim();
        if (number.Length == 0) return;
        var gw = await context.PosPaymentGatewaySettings.AsTracking()
            .FirstOrDefaultAsync(x => x.StoreId == storeId && x.Deleted == null);
        if (gw == null) return;
        var current = (gw.TingeeVaAccountNumber ?? "").Trim();
        if (TingeeVaRules.ShouldKeepVa(current, await TingeeVaRules.IsStoreVaAsync(context, storeId, current),
                number, await TingeeVaRules.IsStoreVaAsync(context, storeId, number)))
            return;
        gw.TingeeVaAccountNumber = number;
        gw.UpdatedAt = DateTime.UtcNow;
        await context.SaveChangesAsync();
    }
}

[ApiController]
[Route("api/[controller]")]
public class TransactionCategoriesController(ZKTecoDbContext context, ICacheService cacheService) : AuthenticatedControllerBase
{
    /// <summary>
    /// Lấy danh sách danh mục giao dịch
    /// </summary>
    [HttpGet]
    [Authorize(Policy = PolicyNames.AtLeastEmployee)]
    [RequireModulePermission("CashTransaction", ModulePermissionAction.View)]
    public async Task<ActionResult<AppResponse<List<TransactionCategoryDto>>>> GetCategories(
        [FromQuery] CashTransactionType? type = null,
        [FromQuery] bool includeInactive = false)
    {
        var storeId = RequiredStoreId;
        var query = context.TransactionCategories
            .Include(x => x.ParentCategory)
            .Include(x => x.SubCategories)
            .Where(x => x.StoreId == storeId && x.ParentCategoryId == null)
            .AsQueryable();

        if (!includeInactive)
            query = query.Where(x => x.IsActive);
        
        if (type.HasValue)
            query = query.Where(x => x.Type == type.Value);

        var categories = await query
            .OrderBy(x => x.SortOrder)
            .ThenBy(x => x.Name)
            .Select(x => new TransactionCategoryDto
            {
                Id = x.Id,
                Name = x.Name,
                Description = x.Description,
                Type = x.Type,
                Icon = x.Icon,
                Color = x.Color,
                SortOrder = x.SortOrder,
                ParentCategoryId = x.ParentCategoryId,
                ParentCategoryName = x.ParentCategory != null ? x.ParentCategory.Name : null,
                IsSystem = x.IsSystem,
                IsActive = x.IsActive,
                TransactionCount = x.Transactions.Count(t => t.IsActive),
                SubCategories = x.SubCategories
                    .Where(sc => sc.IsActive)
                    .OrderBy(sc => sc.SortOrder)
                    .Select(sc => new TransactionCategoryDto
                    {
                        Id = sc.Id,
                        Name = sc.Name,
                        Description = sc.Description,
                        Type = sc.Type,
                        Icon = sc.Icon,
                        Color = sc.Color,
                        SortOrder = sc.SortOrder,
                        ParentCategoryId = sc.ParentCategoryId,
                        IsSystem = sc.IsSystem,
                        IsActive = sc.IsActive,
                        TransactionCount = sc.Transactions.Count(t => t.IsActive)
                    })
                    .ToList()
            })
            .ToListAsync();

        categories = categories.Select(FixCategoryDtoEncoding).ToList();

        return Ok(AppResponse<List<TransactionCategoryDto>>.Success(categories));
    }

    /// <summary>
    /// Lấy danh sách danh mục dạng phẳng (flat list)
    /// </summary>
    [HttpGet("flat")]
    [Authorize(Policy = PolicyNames.AtLeastEmployee)]
    [RequireModulePermission("CashTransaction", ModulePermissionAction.View)]
    public async Task<ActionResult<AppResponse<List<TransactionCategoryDto>>>> GetCategoriesFlat(
        [FromQuery] CashTransactionType? type = null)
    {
        var storeId = RequiredStoreId;
        var cacheKey = $"categories_flat_{storeId}_{type?.ToString() ?? "all"}";
        
        var categories = await cacheService.GetOrCreateAsync(cacheKey, async () =>
        {
            var query = context.TransactionCategories
                .Include(x => x.ParentCategory)
                .Where(x => x.StoreId == storeId && x.IsActive)
                .AsQueryable();
            
            if (type.HasValue)
                query = query.Where(x => x.Type == type.Value);

            return await query
                .OrderBy(x => x.Type)
                .ThenBy(x => x.SortOrder)
                .ThenBy(x => x.Name)
                .Select(x => new TransactionCategoryDto
                {
                    Id = x.Id,
                    Name = x.Name,
                    Description = x.Description,
                    Type = x.Type,
                    Icon = x.Icon,
                    Color = x.Color,
                    SortOrder = x.SortOrder,
                    ParentCategoryId = x.ParentCategoryId,
                    ParentCategoryName = x.ParentCategory != null ? x.ParentCategory.Name : null,
                    IsSystem = x.IsSystem,
                    IsActive = x.IsActive,
                    TransactionCount = x.Transactions.Count(t => t.IsActive)
                })
                .ToListAsync();
        }, TimeSpan.FromMinutes(10));

        var fixedCategories = categories!.Select(FixCategoryDtoEncoding).ToList();
        return Ok(AppResponse<List<TransactionCategoryDto>>.Success(fixedCategories));
    }

    /// <summary>
    /// Tạo danh mục mới
    /// </summary>
    [HttpPost]
    [Authorize(Policy = PolicyNames.AtLeastEmployee)]
    [RequireModulePermission("CashTransaction", ModulePermissionAction.Create)]
    public async Task<ActionResult<AppResponse<TransactionCategoryDto>>> CreateCategory([FromBody] CreateTransactionCategoryDto request)
    {
        var storeId = RequiredStoreId;
        
        // Validate parent category
        if (request.ParentCategoryId.HasValue)
        {
            var parent = await context.TransactionCategories.FirstOrDefaultAsync(x => x.Id == request.ParentCategoryId.Value && x.StoreId == storeId);
            if (parent == null)
                return BadRequest(AppResponse<TransactionCategoryDto>.Error("Danh mục cha không tồn tại"));
            if (parent.Type != request.Type)
                return BadRequest(AppResponse<TransactionCategoryDto>.Error("Danh mục cha không cùng loại"));
        }

        var category = new TransactionCategory
        {
            Id = Guid.NewGuid(),
            Name = request.Name,
            Description = request.Description,
            Type = request.Type,
            Icon = request.Icon,
            Color = request.Color,
            SortOrder = request.SortOrder,
            ParentCategoryId = request.ParentCategoryId,
            IsSystem = false,
            IsActive = true,
            StoreId = storeId
        };

        context.TransactionCategories.Add(category);
        await context.SaveChangesAsync();
        cacheService.RemoveByPrefix("categories_flat_");

        return await GetCategory(category.Id);
    }

    /// <summary>
    /// Lấy chi tiết danh mục
    /// </summary>
    [HttpGet("{id}")]
    [Authorize(Policy = PolicyNames.AtLeastEmployee)]
    [RequireModulePermission("CashTransaction", ModulePermissionAction.View)]
    public async Task<ActionResult<AppResponse<TransactionCategoryDto>>> GetCategory(Guid id)
    {
        var storeId = RequiredStoreId;
        var category = await context.TransactionCategories
            .Include(x => x.ParentCategory)
            .Where(x => x.Id == id && x.StoreId == storeId)
            .Select(x => new TransactionCategoryDto
            {
                Id = x.Id,
                Name = x.Name,
                Description = x.Description,
                Type = x.Type,
                Icon = x.Icon,
                Color = x.Color,
                SortOrder = x.SortOrder,
                ParentCategoryId = x.ParentCategoryId,
                ParentCategoryName = x.ParentCategory != null ? x.ParentCategory.Name : null,
                IsSystem = x.IsSystem,
                IsActive = x.IsActive,
                TransactionCount = x.Transactions.Count(t => t.IsActive)
            })
            .FirstOrDefaultAsync();

        if (category == null)
            return NotFound(AppResponse<TransactionCategoryDto>.Error("Không tìm thấy danh mục"));

        return Ok(AppResponse<TransactionCategoryDto>.Success(FixCategoryDtoEncoding(category)));
    }

    /// <summary>
    /// Cập nhật danh mục
    /// </summary>
    [HttpPut("{id}")]
    [Authorize(Policy = PolicyNames.AtLeastEmployee)]
    [RequireModulePermission("CashTransaction", ModulePermissionAction.Edit)]
    public async Task<ActionResult<AppResponse<TransactionCategoryDto>>> UpdateCategory(Guid id, [FromBody] UpdateTransactionCategoryDto request)
    {
        var storeId = RequiredStoreId;
        var category = await context.TransactionCategories.AsTracking().FirstOrDefaultAsync(x => x.Id == id && x.StoreId == storeId);
        if (category == null)
            return NotFound(AppResponse<TransactionCategoryDto>.Error("Không tìm thấy danh mục"));

        // Validate parent category
        if (request.ParentCategoryId.HasValue && request.ParentCategoryId.Value != id)
        {
            var parent = await context.TransactionCategories.FirstOrDefaultAsync(x => x.Id == request.ParentCategoryId.Value && x.StoreId == storeId);
            if (parent == null)
                return BadRequest(AppResponse<TransactionCategoryDto>.Error("Danh mục cha không tồn tại"));
            if (parent.Type != category.Type)
                return BadRequest(AppResponse<TransactionCategoryDto>.Error("Danh mục cha không cùng loại"));
        }

        category.Name = request.Name;
        category.Description = request.Description;
        category.Icon = request.Icon;
        category.Color = request.Color;
        category.SortOrder = request.SortOrder;
        category.IsActive = request.IsActive;
        if (!category.IsSystem)
            category.ParentCategoryId = request.ParentCategoryId;
        category.LastModified = DateTime.UtcNow;

        await context.SaveChangesAsync();
        cacheService.RemoveByPrefix("categories_flat_");
        return await GetCategory(id);
    }

    /// <summary>
    /// Xóa danh mục (soft delete)
    /// </summary>
    [HttpDelete("{id}")]
    [Authorize(Policy = PolicyNames.AtLeastEmployee)]
    [RequireModulePermission("CashTransaction", ModulePermissionAction.Delete)]
    public async Task<ActionResult<AppResponse<bool>>> DeleteCategory(Guid id)
    {
        var storeId = RequiredStoreId;
        var category = await context.TransactionCategories.AsTracking().FirstOrDefaultAsync(x => x.Id == id && x.StoreId == storeId);
        if (category == null)
            return NotFound(AppResponse<bool>.Error("Không tìm thấy danh mục"));

        var usedCount = await context.CashTransactions.CountAsync(x => x.CategoryId == id && x.IsActive);
        if (category.IsSystem || usedCount > 0)
        {
            category.IsActive = false;
            category.LastModified = DateTime.UtcNow;
        }
        else
        {
            context.TransactionCategories.Remove(category);
        }

        await context.SaveChangesAsync();
        cacheService.RemoveByPrefix("categories_flat_");
        return Ok(AppResponse<bool>.Success(true));
    }

    /// <summary>
    /// Đồng bộ danh mục hệ thống Thu + Chi (bổ sung thiếu, sửa tên/type, kích hoạt lại).
    /// </summary>
    [HttpPost("init-default")]
    [Authorize(Policy = PolicyNames.AtLeastEmployee)]
    [RequireModulePermission("CashTransaction", ModulePermissionAction.Create)]
    public async Task<ActionResult<AppResponse<object>>> InitDefaultCategories()
    {
        var storeId = RequiredStoreId;
        var existing = await context.TransactionCategories
            .Where(x => x.StoreId == storeId)
            .ToListAsync();

        var added = 0;
        var repaired = 0;
        var reactivated = 0;
        var typeFixed = 0;

        foreach (var def in VietnameseEncodingFix.DefaultTransactionCategories())
        {
            // Khớp theo tên (kể cả type sai trong DB)
            var match = existing.FirstOrDefault(c =>
                VietnameseEncodingFix.CategoryNamesMatch(c.Name, def.Name));

            // Khớp theo hệ thống + loại + thứ tự (tên cũ bị lỗi font nặng)
            match ??= existing.FirstOrDefault(c =>
                c.IsSystem && c.Type == def.Type && c.SortOrder == def.SortOrder);

            if (match == null)
            {
                var created = new TransactionCategory
                {
                    Id = Guid.NewGuid(),
                    Name = def.Name,
                    Type = def.Type,
                    Icon = def.Icon,
                    Color = def.Color,
                    IsSystem = true,
                    IsActive = true,
                    SortOrder = def.SortOrder,
                    StoreId = storeId,
                };
                context.TransactionCategories.Add(created);
                existing.Add(created);
                added++;
                continue;
            }

            var changed = false;

            if (!VietnameseEncodingFix.CategoryNamesMatch(match.Name, def.Name))
            {
                match.Name = def.Name;
                repaired++;
                changed = true;
            }

            if (match.Type != def.Type)
            {
                match.Type = def.Type;
                typeFixed++;
                changed = true;
            }

            if (match.Icon != def.Icon)
            {
                match.Icon = def.Icon;
                changed = true;
            }

            if (match.Color != def.Color)
            {
                match.Color = def.Color;
                changed = true;
            }

            if (match.SortOrder != def.SortOrder)
            {
                match.SortOrder = def.SortOrder;
                changed = true;
            }

            if (!match.IsActive)
            {
                match.IsActive = true;
                reactivated++;
                changed = true;
            }

            if (changed)
                match.LastModified = DateTime.UtcNow;
        }

        if (context.ChangeTracker.HasChanges())
        {
            await context.SaveChangesAsync();
            cacheService.RemoveByPrefix("categories_flat_");
        }

        var incomeCount = existing.Count(c =>
            c.IsActive && c.Type == CashTransactionType.Income && c.IsSystem);
        var expenseCount = existing.Count(c =>
            c.IsActive && c.Type == CashTransactionType.Expense && c.IsSystem);

        return Ok(AppResponse<object>.Success(new
        {
            added,
            repaired,
            reactivated,
            typeFixed,
            systemIncome = incomeCount,
            systemExpense = expenseCount,
        }));
    }

    /// <summary>
    /// Sửa tên danh mục bị lỗi font (mojibake) trong DB.
    /// </summary>
    [HttpPost("repair-encoding")]
    [Authorize(Policy = PolicyNames.AtLeastEmployee)]
    [RequireModulePermission("CashTransaction", ModulePermissionAction.Edit)]
    public async Task<ActionResult<AppResponse<object>>> RepairCategoryEncoding()
    {
        var storeId = RequiredStoreId;
        var categories = await context.TransactionCategories.AsTracking()
            .Where(x => x.StoreId == storeId)
            .ToListAsync();

        var updated = 0;
        foreach (var cat in categories)
        {
            var fixedName = VietnameseEncodingFix.TryFix(cat.Name);
            var fixedDesc = cat.Description != null ? VietnameseEncodingFix.TryFix(cat.Description) : null;
            if (fixedName != cat.Name || fixedDesc != cat.Description)
            {
                cat.Name = fixedName;
                if (fixedDesc != null) cat.Description = fixedDesc;
                cat.LastModified = DateTime.UtcNow;
                updated++;
            }
        }

        if (updated > 0)
        {
            await context.SaveChangesAsync();
            cacheService.RemoveByPrefix("categories_flat_");
        }

        return Ok(AppResponse<object>.Success(new { updated, total = categories.Count }));
    }

    private static TransactionCategoryDto FixCategoryDtoEncoding(TransactionCategoryDto dto)
        => dto with
        {
            Name = VietnameseEncodingFix.TryFix(dto.Name),
            Description = dto.Description != null
                ? VietnameseEncodingFix.TryFix(dto.Description)
                : null,
            ParentCategoryName = dto.ParentCategoryName != null
                ? VietnameseEncodingFix.TryFix(dto.ParentCategoryName)
                : null,
            SubCategories = dto.SubCategories.Select(FixCategoryDtoEncoding).ToList()
        };
}

