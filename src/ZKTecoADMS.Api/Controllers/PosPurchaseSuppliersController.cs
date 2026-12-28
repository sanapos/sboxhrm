using ZKTecoADMS.Application.Helpers;
using ZKTecoADMS.Application.Interfaces;
using ClosedXML.Excel;
using Microsoft.AspNetCore.Authorization;
using Microsoft.AspNetCore.Mvc;
using Microsoft.EntityFrameworkCore;
using ZKTecoADMS.Api.Authorization;
using ZKTecoADMS.Api.Controllers.Base;
using ZKTecoADMS.Api.Controllers.Reports;
using ZKTecoADMS.Application.Constants;
using ZKTecoADMS.Api.Services;
using ZKTecoADMS.Application.Models;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Domain.Enums;
using ZKTecoADMS.Infrastructure;

namespace ZKTecoADMS.Api.Controllers;

[ApiController]
[Route("api/pos/purchase/suppliers")]
[Authorize]
public class PosPurchaseSuppliersController(ZKTecoDbContext dbContext) : AuthenticatedControllerBase
{
    public record SupplierGroupDto(Guid Id, string Name);
    public record SupplierGroupCreateDto(string Name);

    public record SupplierDto(
        Guid Id, string SupplierCode, string Name, string? Phone, string? Email,
        string? Address, string? Province, string? Ward, Guid? GroupId, string? GroupName,
        string? CompanyName, string? TaxCode, string? IdentityNo, string? Note,
        decimal TotalPurchase, decimal CurrentDebt, bool IsActive,
        DateTime CreatedAt, string? CreatedBy);

    public record SupplierSaveDto(
        string Name, string? Phone, string? Email, string? Address,
        string? Province, string? Ward, Guid? GroupId,
        string? CompanyName, string? TaxCode, string? IdentityNo, string? Note);

    public record SupplierHistoryItemDto(
        string DocType, Guid Id, string DocNo, DateTime Date, decimal Amount, string Status);

    [HttpGet("groups")]
    [RequireModulePermission("PosProducts", ModulePermissionAction.View)]
    public async Task<ActionResult<AppResponse<List<SupplierGroupDto>>>> GetGroups()
    {
        var storeId = RequiredStoreId;
        var items = await dbContext.PosSupplierGroups.AsNoTracking()
            .Where(g => g.StoreId == storeId && g.Deleted == null && g.IsActive)
            .OrderBy(g => g.Name)
            .Select(g => new SupplierGroupDto(g.Id, g.Name))
            .ToListAsync();
        return Ok(AppResponse<List<SupplierGroupDto>>.Success(items));
    }

    [HttpPost("groups")]
    [RequireModulePermission("PosProducts", ModulePermissionAction.Create)]
    public async Task<ActionResult<AppResponse<SupplierGroupDto>>> CreateGroup([FromBody] SupplierGroupCreateDto dto)
    {
        var storeId = RequiredStoreId;
        var name = dto.Name?.Trim() ?? "";
        if (string.IsNullOrEmpty(name))
            return BadRequest(AppResponse<SupplierGroupDto>.Fail("Tên nhóm không được trống"));
        var g = new PosSupplierGroup
        {
            Id = Guid.NewGuid(), StoreId = storeId, Name = name,
            IsActive = true, CreatedBy = CurrentUserEmail,
        };
        dbContext.PosSupplierGroups.Add(g);
        await dbContext.SaveChangesAsync();
        return Ok(AppResponse<SupplierGroupDto>.Success(new SupplierGroupDto(g.Id, g.Name)));
    }

    [HttpGet]
    [RequireModulePermission("PosProducts", ModulePermissionAction.View)]
    public async Task<ActionResult<AppResponse<object>>> List(
        [FromQuery] string? search,
        [FromQuery] Guid? groupId,
        [FromQuery] decimal? debtFrom,
        [FromQuery] decimal? debtTo,
        [FromQuery] decimal? purchaseFrom,
        [FromQuery] decimal? purchaseTo,
        [FromQuery] bool? activeOnly,
        [FromQuery] int page = 1,
        [FromQuery] int pageSize = 50)
    {
        var storeId = RequiredStoreId;
        page = Math.Max(page, 1);
        pageSize = Math.Clamp(pageSize, 1, 200);

        var query = dbContext.PosSuppliers.AsNoTracking()
            .Include(s => s.Group)
            .Where(s => s.StoreId == storeId && s.Deleted == null);

        if (activeOnly != false) query = query.Where(s => s.IsActive);
        if (!string.IsNullOrWhiteSpace(search))
        {
            var s = VnSearch.FoldText(search); // không dấu: «binh» khớp «Bình»
            query = query.Where(x =>
                VnSearch.Has(x.Name, s) ||
                VnSearch.Has(x.SupplierCode, s) ||
                (x.Phone != null && x.Phone.Contains(s)));
        }
        if (groupId.HasValue) query = query.Where(s => s.GroupId == groupId);
        if (debtFrom.HasValue) query = query.Where(s => s.CurrentDebt >= debtFrom);
        if (debtTo.HasValue) query = query.Where(s => s.CurrentDebt <= debtTo);
        if (purchaseFrom.HasValue) query = query.Where(s => s.TotalPurchase >= purchaseFrom);
        if (purchaseTo.HasValue) query = query.Where(s => s.TotalPurchase <= purchaseTo);

        var total = await query.CountAsync();
        var sumDebt = await query.SumAsync(s => s.CurrentDebt);
        var sumPurchase = await query.SumAsync(s => s.TotalPurchase);

        var items = await query.OrderBy(s => s.SupplierCode)
            .Skip((page - 1) * pageSize).Take(pageSize)
            .Select(s => MapSupplier(s))
            .ToListAsync();

        return Ok(AppResponse<object>.Success(new { total, page, pageSize, sumDebt, sumPurchase, items }));
    }

    [HttpGet("{id:guid}")]
    [RequireModulePermission("PosProducts", ModulePermissionAction.View)]
    public async Task<ActionResult<AppResponse<SupplierDto>>> Get(Guid id)
    {
        var storeId = RequiredStoreId;
        var s = await dbContext.PosSuppliers.AsNoTracking()
            .Include(x => x.Group)
            .FirstOrDefaultAsync(x => x.Id == id && x.StoreId == storeId && x.Deleted == null);
        if (s == null) return NotFound(AppResponse<SupplierDto>.Fail("Không tìm thấy NCC"));
        return Ok(AppResponse<SupplierDto>.Success(MapSupplier(s)));
    }

    [HttpGet("{id:guid}/history")]
    [RequireModulePermission("PosProducts", ModulePermissionAction.View)]
    public async Task<ActionResult<AppResponse<List<SupplierHistoryItemDto>>>> History(Guid id)
    {
        var storeId = RequiredStoreId;
        var receipts = await dbContext.PosStockReceipts.AsNoTracking()
            .Where(r => r.SupplierId == id && r.StoreId == storeId && r.Deleted == null)
            .OrderByDescending(r => r.ImportDate ?? r.CreatedAt)
            .Take(100)
            .Select(r => new SupplierHistoryItemDto(
                "Receipt", r.Id, r.ReceiptNo, r.ImportDate ?? r.CreatedAt,
                r.TotalCost - r.DiscountAmount, r.Status.ToString()))
            .ToListAsync();

        var returns = await dbContext.PosPurchaseReturns.AsNoTracking()
            .Where(r => r.SupplierId == id && r.StoreId == storeId && r.Deleted == null)
            .OrderByDescending(r => r.ReturnDate ?? r.CreatedAt)
            .Take(100)
            .Select(r => new SupplierHistoryItemDto(
                "Return", r.Id, r.ReturnNo, r.ReturnDate ?? r.CreatedAt,
                r.TotalAmount + r.TotalVat - r.DiscountAmount, r.Status.ToString()))
            .ToListAsync();

        // Các lần trả tiền nhà cung cấp (trước đây lịch sử không có → không đối chiếu được công nợ).
        var payments = await dbContext.PosSupplierPayments.AsNoTracking()
            .Where(p => p.SupplierId == id && p.StoreId == storeId && p.Deleted == null)
            .OrderByDescending(p => p.PaidAt)
            .Take(100)
            .Select(p => new SupplierHistoryItemDto("Payment", p.Id, p.PaymentNo, p.PaidAt, p.Amount, p.PaymentMethod))
            .ToListAsync();

        var merged = receipts.Concat(returns).Concat(payments).OrderByDescending(x => x.Date).Take(150).ToList();
        return Ok(AppResponse<List<SupplierHistoryItemDto>>.Success(merged));
    }

    public sealed record SupplierPayAllDto(decimal Amount, string? PaymentMethod, DateTime? PaidAt, string? Note);

    /// <summary>
    /// Trả nợ NCC một lần cho nhiều phiếu nhập: chia vào phiếu còn nợ cũ trước (FIFO), mỗi phiếu một phiếu chi.
    /// (Trước đây chỉ trả được từng phiếu.)
    /// </summary>
    [HttpPost("{id:guid}/pay")]
    [StoreWriteQueue]
    [RequireModulePermission("PosPurchaseReceipts", ModulePermissionAction.Edit)]
    public async Task<ActionResult<AppResponse<object>>> PayAll(Guid id, [FromBody] SupplierPayAllDto dto)
    {
        var storeId = RequiredStoreId;
        if (dto.Amount <= 0) return BadRequest(AppResponse<object>.Fail("Số tiền phải > 0"));
        var supplier = await dbContext.PosSuppliers.AsTracking()
            .FirstOrDefaultAsync(s => s.Id == id && s.StoreId == storeId && s.Deleted == null);
        if (supplier == null) return NotFound(AppResponse<object>.Fail("Không tìm thấy nhà cung cấp"));
        var receipts = await dbContext.PosStockReceipts.AsTracking()
            .Where(r => r.StoreId == storeId && r.SupplierId == id && r.Deleted == null
                        && r.Status == PosPurchaseReceiptStatus.Completed)
            .OrderBy(r => r.ImportDate ?? r.CreatedAt).ThenBy(r => r.CreatedAt)
            .ToListAsync();
        // Phần còn phải trả của từng phiếu trừ cả trả hàng NCC đã trừ nợ (trước đây bỏ qua → trả dư cho phiếu đã trả hàng).
        var credits = await PosPurchaseReturnLimits.ReturnCreditByReceiptAsync(
            dbContext, storeId, receipts.Select(r => r.Id).ToList());
        decimal DueOf(PosStockReceipt r) => PosPurchaseReturnLimits.Outstanding(r, credits.GetValueOrDefault(r.Id));
        var allOpen = receipts.Where(r => DueOf(r) > 0).ToList();
        // Tài khoản giới hạn chi nhánh chỉ trả các phiếu của chi nhánh mình được thao tác. Trước đây trả gộp phân bổ
        // vào phiếu nhập của mọi chi nhánh (phiếu chi ghi chi nhánh khác).
        var open = new List<PosStockReceipt>();
        foreach (var r in allOpen)
            if (await PosBranchDocGuard.DeniedAsync(dbContext, HttpContext, storeId, r.BranchId, BranchAction.Create) == null)
                open.Add(r);
        // Nợ thật của NCC là CurrentDebt (đã gồm nợ đầu kỳ / điều chỉnh / trả hàng). Trước đây lấy max(nợ các phiếu,
        // CurrentDebt) → trả vượt nợ thật, CurrentDebt bị chặn ở 0 nên khoản trả dư biến mất không dấu vết.
        var totalDue = Math.Max(0, supplier.CurrentDebt);
        if (open.Count < allOpen.Count)
        {
            // Nợ ngoài phiếu (đầu kỳ / điều chỉnh) vẫn trả được; phần nợ phiếu của chi nhánh khác thì không.
            var offReceipt = Math.Max(0, supplier.CurrentDebt - allOpen.Sum(DueOf));
            totalDue = Math.Min(totalDue, open.Sum(DueOf) + offReceipt);
        }
        if (dto.Amount > totalDue)
            return BadRequest(AppResponse<object>.Fail(
                $"Số tiền vượt công nợ bạn được trả của nhà cung cấp ({totalDue:N0}đ, đã trừ các phiếu trả hàng"
                + (open.Count < allOpen.Count ? " và phiếu của chi nhánh khác" : "") + ")"));

        // Mọi phiếu chi + số dư lưu trong một lần SaveChanges (một giao dịch).
        var left = dto.Amount;
        var paid = new List<object>();
        foreach (var r in open)
        {
            if (left <= 0) break;
            var part = Math.Min(left, DueOf(r));
            var pay = await PosPurchaseStockHelper.PayReceiptAsync(dbContext, storeId, r, supplier, part,
                dto.PaymentMethod, dto.PaidAt, string.IsNullOrWhiteSpace(dto.Note) ? $"Trả nợ gộp — phiếu {r.ReceiptNo}" : dto.Note,
                CurrentUserEmail, CurrentUserId);
            paid.Add(new { receiptId = r.Id, r.ReceiptNo, amount = part, paymentNo = pay.PaymentNo });
            left -= part;
        }
        if (left > 0)
        {
            var pay = await PosPurchaseStockHelper.PayOpeningDebtAsync(dbContext, storeId, supplier, left,
                dto.PaymentMethod, dto.PaidAt, string.IsNullOrWhiteSpace(dto.Note) ? "Trả nợ đầu kỳ / ngoài phiếu" : dto.Note,
                CurrentUserEmail, CurrentUserId);
            paid.Add(new { receiptId = (Guid?)null, ReceiptNo = (string?)null, amount = left, paymentNo = pay.PaymentNo });
        }
        await dbContext.SaveChangesAsync();
        return Ok(AppResponse<object>.Success(new { paid, remainingDebt = supplier.CurrentDebt }));
    }

    public record SupplierDebtAdjustDto(decimal NewBalance, string? Reason, DateTime? At = null);

    /// <summary>Nhập nợ đầu kỳ / điều chỉnh công nợ nhà cung cấp về số đúng (có lý do, ghi sổ công nợ).</summary>
    [HttpPost("{id:guid}/debt-adjust")]
    [StoreWriteQueue]
    [RequireModulePermission("PosDebtAdjust", ModulePermissionAction.Edit)]
    public async Task<ActionResult<AppResponse<object>>> AdjustDebt(Guid id, [FromBody] SupplierDebtAdjustDto dto)
    {
        var storeId = RequiredStoreId;
        // Số âm = NCC còn nợ lại cửa hàng (trả dư / chờ NCC hoàn tiền).
        var reason = dto.Reason?.Trim();
        if (string.IsNullOrEmpty(reason)) return BadRequest(AppResponse<object>.Fail("Nhập lý do điều chỉnh"));
        var s = await dbContext.PosSuppliers.AsTracking()
            .FirstOrDefaultAsync(x => x.Id == id && x.StoreId == storeId && x.Deleted == null);
        if (s == null) return NotFound(AppResponse<object>.Fail("Không tìm thấy nhà cung cấp"));
        if (dto.NewBalance == s.CurrentDebt) return BadRequest(AppResponse<object>.Fail("Công nợ không đổi"));
        var hasLedger = await dbContext.PosDebtLedgerEntries.AnyAsync(e =>
            e.StoreId == storeId && e.PartyType == PosDebtLedger.Supplier && e.PartyId == id);
        var before = s.CurrentDebt;
        s.CurrentDebt = Math.Round(dto.NewBalance, 0);
        s.UpdatedAt = DateTime.UtcNow;
        s.UpdatedBy = CurrentUserEmail;
        PosDebtLedger.Add(dbContext, storeId, PosDebtLedger.Supplier, s.Id, before, s.CurrentDebt,
            hasLedger || before != 0 ? "Adjust" : "Opening", null, null, reason,
            dto.At?.ToUniversalTime() ?? DateTime.UtcNow, CurrentUserEmail);
        await dbContext.SaveChangesAsync();
        return Ok(AppResponse<object>.Success(new { id, before, currentDebt = s.CurrentDebt }));
    }

    /// <summary>Sổ đối chiếu công nợ NCC trong kỳ (đầu kỳ, từng phát sinh, cuối kỳ).</summary>
    [HttpGet("{id:guid}/statement")]
    [RequireModulePermission("PosProducts", ModulePermissionAction.View)]
    public async Task<ActionResult<AppResponse<object>>> Statement(Guid id, [FromQuery] DateTime? from, [FromQuery] DateTime? to)
    {
        var storeId = RequiredStoreId;
        var s = await dbContext.PosSuppliers.AsNoTracking()
            .FirstOrDefaultAsync(x => x.Id == id && x.StoreId == storeId && x.Deleted == null);
        if (s == null) return NotFound(AppResponse<object>.Fail("Không tìm thấy nhà cung cấp"));
        return Ok(AppResponse<object>.Success(
            await PosDebtStatement.BuildAsync(dbContext, storeId, PosDebtLedger.Supplier, id, s.CurrentDebt, from, to, HttpContext.BranchContext())));
    }

    [HttpPost]
    [StoreWriteQueue]
    [RequireModulePermission("PosProducts", ModulePermissionAction.Create)]
    public async Task<ActionResult<AppResponse<SupplierDto>>> Create([FromBody] SupplierSaveDto dto)
    {
        var storeId = RequiredStoreId;
        var name = dto.Name?.Trim() ?? "";
        if (string.IsNullOrEmpty(name))
            return BadRequest(AppResponse<SupplierDto>.Fail("Tên NCC không được trống"));

        await using var codeTx = await PosStoreLock.BeginAsync(dbContext, storeId, PosStoreLock.Supplier);
        var entity = new PosSupplier
        {
            Id = Guid.NewGuid(),
            StoreId = storeId,
            SupplierCode = await PosPurchaseStockHelper.NextSupplierCodeAsync(dbContext, storeId),
            Name = name,
            Phone = dto.Phone?.Trim(),
            Email = dto.Email?.Trim(),
            Address = dto.Address?.Trim(),
            Province = dto.Province?.Trim(),
            Ward = dto.Ward?.Trim(),
            GroupId = dto.GroupId,
            CompanyName = dto.CompanyName?.Trim(),
            TaxCode = dto.TaxCode?.Trim(),
            IdentityNo = dto.IdentityNo?.Trim(),
            Note = dto.Note?.Trim(),
            IsActive = true,
            CreatedBy = CurrentUserEmail,
        };
        dbContext.PosSuppliers.Add(entity);
        await dbContext.SaveChangesAsync();
        if (codeTx != null) await codeTx.CommitAsync();
        entity.Group = dto.GroupId.HasValue
            ? await dbContext.PosSupplierGroups.AsNoTracking().FirstOrDefaultAsync(g => g.Id == dto.GroupId)
            : null;
        return Ok(AppResponse<SupplierDto>.Success(MapSupplier(entity)));
    }

    [HttpPut("{id:guid}")]
    [RequireModulePermission("PosProducts", ModulePermissionAction.Edit)]
    public async Task<ActionResult<AppResponse<SupplierDto>>> Update(Guid id, [FromBody] SupplierSaveDto dto)
    {
        var storeId = RequiredStoreId;
        var entity = await dbContext.PosSuppliers.AsTracking()
            .Include(s => s.Group)
            .FirstOrDefaultAsync(x => x.Id == id && x.StoreId == storeId && x.Deleted == null);
        if (entity == null) return NotFound(AppResponse<SupplierDto>.Fail("Không tìm thấy NCC"));

        var name = dto.Name?.Trim() ?? "";
        if (string.IsNullOrEmpty(name))
            return BadRequest(AppResponse<SupplierDto>.Fail("Tên NCC không được trống"));

        entity.Name = name;
        entity.Phone = dto.Phone?.Trim();
        entity.Email = dto.Email?.Trim();
        entity.Address = dto.Address?.Trim();
        entity.Province = dto.Province?.Trim();
        entity.Ward = dto.Ward?.Trim();
        entity.GroupId = dto.GroupId;
        entity.CompanyName = dto.CompanyName?.Trim();
        entity.TaxCode = dto.TaxCode?.Trim();
        entity.IdentityNo = dto.IdentityNo?.Trim();
        entity.Note = dto.Note?.Trim();
        entity.UpdatedAt = DateTime.UtcNow;
        entity.UpdatedBy = CurrentUserEmail;
        await dbContext.SaveChangesAsync();
        entity.Group = dto.GroupId.HasValue
            ? await dbContext.PosSupplierGroups.AsNoTracking().FirstOrDefaultAsync(g => g.Id == dto.GroupId)
            : null;
        return Ok(AppResponse<SupplierDto>.Success(MapSupplier(entity)));
    }

    [HttpPost("{id:guid}/deactivate")]
    [RequireModulePermission("PosProducts", ModulePermissionAction.Edit)]
    public async Task<ActionResult<AppResponse<SupplierDto>>> Deactivate(Guid id)
    {
        var storeId = RequiredStoreId;
        var entity = await dbContext.PosSuppliers.AsTracking()
            .Include(s => s.Group)
            .FirstOrDefaultAsync(x => x.Id == id && x.StoreId == storeId && x.Deleted == null);
        if (entity == null) return NotFound(AppResponse<SupplierDto>.Fail("Không tìm thấy NCC"));
        entity.IsActive = false;
        entity.UpdatedAt = DateTime.UtcNow;
        await dbContext.SaveChangesAsync();
        return Ok(AppResponse<SupplierDto>.Success(MapSupplier(entity)));
    }

    [HttpPost("{id:guid}/activate")]
    [RequireModulePermission("PosProducts", ModulePermissionAction.Edit)]
    public async Task<ActionResult<AppResponse<SupplierDto>>> Activate(Guid id)
    {
        var storeId = RequiredStoreId;
        var entity = await dbContext.PosSuppliers.AsTracking()
            .Include(s => s.Group)
            .FirstOrDefaultAsync(x => x.Id == id && x.StoreId == storeId && x.Deleted == null);
        if (entity == null) return NotFound(AppResponse<SupplierDto>.Fail("Không tìm thấy NCC"));
        entity.IsActive = true;
        await dbContext.SaveChangesAsync();
        return Ok(AppResponse<SupplierDto>.Success(MapSupplier(entity)));
    }

    [HttpDelete("{id:guid}")]
    [RequireModulePermission("PosProducts", ModulePermissionAction.Delete)]
    public async Task<ActionResult<AppResponse<bool>>> Delete(Guid id)
    {
        var storeId = RequiredStoreId;
        var entity = await dbContext.PosSuppliers.AsTracking()
            .FirstOrDefaultAsync(x => x.Id == id && x.StoreId == storeId && x.Deleted == null);
        if (entity == null) return NotFound(AppResponse<bool>.Fail("Không tìm thấy NCC"));
        if (await dbContext.PosStockReceipts.AnyAsync(r => r.SupplierId == id && r.Deleted == null))
            return BadRequest(AppResponse<bool>.Fail("NCC đã có phiếu nhập — ngừng hoạt động thay vì xóa"));
        entity.Deleted = DateTime.UtcNow;
        entity.DeletedBy = CurrentUserEmail;
        entity.IsActive = false;
        await dbContext.SaveChangesAsync();
        return Ok(AppResponse<bool>.Success(true));
    }

    [HttpGet("export/excel")]
    [RequireModulePermission("PosProducts", ModulePermissionAction.Export)]
    public async Task<IActionResult> ExportExcel()
    {
        var storeId = RequiredStoreId;
        var items = await dbContext.PosSuppliers.AsNoTracking()
            .Where(s => s.StoreId == storeId && s.Deleted == null && s.IsActive)
            .OrderBy(s => s.SupplierCode).ToListAsync();

        using var workbook = new XLWorkbook();
        var ws = workbook.Worksheets.Add("Nha cung cap");
        var headers = new[] { "Mã NCC", "Tên", "ĐT", "Email", "Nợ cần trả", "Tổng mua", "Trạng thái" };
        var meta = ReportExcelMeta.FromUser(User, "DANH SÁCH NHÀ CUNG CẤP", null, null,
            new[] { $"Tổng: {items.Count}" }, items.Count);
        var (headerRow, dataStartRow) = ReportExcelLayout.ApplyMeta(ws, meta, headers.Length);
        ReportExcelLayout.ApplyHeaderRow(ws, headerRow, headers);
        var row = dataStartRow;
        foreach (var s in items)
        {
            ws.Cell(row, 1).Value = s.SupplierCode;
            ws.Cell(row, 2).Value = s.Name;
            ws.Cell(row, 3).Value = s.Phone ?? "";
            ws.Cell(row, 4).Value = s.Email ?? "";
            ws.Cell(row, 5).Value = s.CurrentDebt;
            ws.Cell(row, 6).Value = s.TotalPurchase;
            ws.Cell(row, 7).Value = s.IsActive ? "Đang hoạt động" : "Ngừng";
            row++;
        }
        ws.Columns(1, headers.Length).AdjustToContents();
        using var stream = new MemoryStream();
        workbook.SaveAs(stream);
        return File(stream.ToArray(),
            "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet",
            $"NCC_{DateTime.Now:yyyyMMdd}.xlsx");
    }

    private static SupplierDto MapSupplier(PosSupplier s) => new(
        s.Id, s.SupplierCode, s.Name, s.Phone, s.Email, s.Address, s.Province, s.Ward,
        s.GroupId, s.Group?.Name, s.CompanyName, s.TaxCode, s.IdentityNo, s.Note,
        s.TotalPurchase, s.CurrentDebt, s.IsActive, s.CreatedAt, s.CreatedBy);
}
