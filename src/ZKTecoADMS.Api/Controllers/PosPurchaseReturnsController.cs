using ZKTecoADMS.Application.Helpers;
using Microsoft.AspNetCore.Authorization;
using Microsoft.AspNetCore.Mvc;
using Microsoft.EntityFrameworkCore;
using ZKTecoADMS.Api.Authorization;
using ZKTecoADMS.Api.Controllers.Base;
using ZKTecoADMS.Application.Constants;
using ZKTecoADMS.Application.Models;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Domain.Enums;
using ZKTecoADMS.Infrastructure;
using ZKTecoADMS.Infrastructure.Services;

namespace ZKTecoADMS.Api.Controllers;

[ApiController]
[Route("api/pos/purchase/returns")]
[Authorize]
public class PosPurchaseReturnsController(ZKTecoDbContext dbContext) : AuthenticatedControllerBase
{
    public record ReturnLineInput(
        Guid ProductId, Guid? VariantId, decimal Qty, decimal CostPrice,
        decimal DiscountAmount, string? UnitName, string? LineNote, List<string>? SerialNumbers = null,
        decimal? VatRate = null);

    public record SaveReturnDto(
        Guid? SupplierId, Guid? SourceReceiptId, string? Note,
        decimal DiscountAmount, decimal RefundReceived, DateTime? ReturnDate, string? ReturnedBy,
        bool Complete, List<ReturnLineInput> Lines);

    public record ReturnLineDto(
        Guid Id, Guid ProductId, Guid? VariantId, string ProductCode, string ProductName,
        string? UnitName, decimal Qty, decimal CostPrice, decimal DiscountAmount,
        decimal LineTotal, string? LineNote, bool RequiresSerial = false, List<string>? SerialNumbers = null,
        decimal VatRate = 0, decimal VatAmount = 0);

    public record ReturnDto(
        Guid Id, string ReturnNo, Guid? SupplierId, string? SupplierCode, string? SupplierName,
        Guid? SourceReceiptId, string? SourceReceiptNo, string Status, string? Note,
        decimal TotalQty, decimal TotalAmount, decimal DiscountAmount, decimal RefundDue, decimal RefundReceived,
        DateTime? ReturnDate, string? ReturnedBy, DateTime CreatedAt, string? CreatedBy,
        List<ReturnLineDto> Lines, decimal TotalVat = 0);

    public record ReturnSummaryDto(
        Guid Id, string ReturnNo, Guid? SupplierId, string? SupplierCode, string? SupplierName,
        string Status, decimal TotalAmount, decimal DiscountAmount,
        decimal RefundDue, decimal RefundReceived,
        DateTime? ReturnDate, DateTime CreatedAt, string? CreatedBy, string? ReturnedBy, int LineCount,
        decimal TotalVat = 0);

    [HttpGet]
    [RequireModulePermission("PosPurchaseReturns", ModulePermissionAction.View)]
    public async Task<ActionResult<AppResponse<object>>> List(
        [FromQuery] string? search,
        [FromQuery] string? status,
        [FromQuery] string? statuses,
        [FromQuery] Guid? supplierId,
        [FromQuery] string? createdBy,
        [FromQuery] string? returnedBy,
        [FromQuery] DateTime? from,
        [FromQuery] DateTime? to,
        [FromQuery] string? sort,
        [FromQuery] int page = 1,
        [FromQuery] int pageSize = 50)
    {
        var storeId = RequiredStoreId;
        page = Math.Max(page, 1);
        pageSize = Math.Clamp(pageSize, 1, 200);

        var query = dbContext.PosPurchaseReturns.AsNoTracking()
            .Include(r => r.Supplier)
            .Where(r => r.StoreId == storeId && r.Deleted == null && r.IsActive)
            .ApplyBranchScope(HttpContext.BranchContext());

        if (!string.IsNullOrWhiteSpace(search))
        {
            var s = VnSearch.FoldText(search); // không dấu: «binh» khớp «Bình»
            query = query.Where(r => VnSearch.Has(r.ReturnNo, s) ||
                                     r.Lines.Any(l => VnSearch.Has(l.ProductName, s) ||
                                         (l.ProductCode != null && VnSearch.Has(l.ProductCode, s))));
        }
        if (!string.IsNullOrWhiteSpace(statuses))
        {
            var statusList = statuses.Split(',', StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries)
                .Select(s => Enum.TryParse<PosPurchaseReturnStatus>(s, true, out var x) ? x : (PosPurchaseReturnStatus?)null)
                .Where(x => x.HasValue).Select(x => x!.Value).Distinct().ToList();
            if (statusList.Count > 0)
                query = query.Where(r => statusList.Contains(r.Status));
        }
        else if (Enum.TryParse<PosPurchaseReturnStatus>(status, true, out var st))
            query = query.Where(r => r.Status == st);
        if (supplierId.HasValue) query = query.Where(r => r.SupplierId == supplierId);
        if (!string.IsNullOrWhiteSpace(createdBy))
            query = query.Where(r => r.CreatedBy != null && r.CreatedBy.Contains(createdBy.Trim()));
        if (!string.IsNullOrWhiteSpace(returnedBy))
            query = query.Where(r => r.ReturnedBy != null && r.ReturnedBy.Contains(returnedBy.Trim()));
        // Ngày chọn là ngày VN, cột giờ lưu UTC → lùi 7 giờ (phiếu 0h–7h sáng không rơi sang ngày hôm trước).
        if (from.HasValue) query = query.Where(r => (r.ReturnDate ?? r.CreatedAt) >= from.Value.Date.AddHours(-7));
        if (to.HasValue) query = query.Where(r => (r.ReturnDate ?? r.CreatedAt) < to.Value.Date.AddDays(1).AddHours(-7));

        var total = await query.CountAsync();
        // sort: time_desc (mặc định) | time_asc | value_desc | value_asc | no_asc.
        var ordered = sort switch
        {
            "time_asc" => query.OrderBy(r => r.ReturnDate ?? r.CreatedAt),
            "value_desc" => query.OrderByDescending(r => r.TotalAmount).ThenByDescending(r => r.ReturnDate ?? r.CreatedAt),
            "value_asc" => query.OrderBy(r => r.TotalAmount).ThenByDescending(r => r.ReturnDate ?? r.CreatedAt),
            "no_asc" => query.OrderBy(r => r.ReturnNo),
            _ => query.OrderByDescending(r => r.ReturnDate ?? r.CreatedAt),
        };
        var items = await ordered
            .Skip((page - 1) * pageSize)
            .Take(pageSize)
            .Select(r => new ReturnSummaryDto(
                r.Id, r.ReturnNo, r.SupplierId,
                r.Supplier != null ? r.Supplier.SupplierCode : null,
                r.Supplier != null ? r.Supplier.Name : null,
                r.Status.ToString(), r.TotalAmount, r.DiscountAmount,
                r.TotalAmount + r.TotalVat - r.DiscountAmount,
                r.RefundReceived,
                r.ReturnDate, r.CreatedAt, r.CreatedBy, r.ReturnedBy, r.Lines.Count, r.TotalVat))
            .ToListAsync();

        return Ok(AppResponse<object>.Success(new { total, page, pageSize, items }));
    }

    [HttpGet("{id:guid}")]
    [RequireModulePermission("PosPurchaseReturns", ModulePermissionAction.View)]
    public async Task<ActionResult<AppResponse<ReturnDto>>> Get(Guid id)
    {
        var storeId = RequiredStoreId;
        var r = await dbContext.PosPurchaseReturns.AsNoTracking()
            .Include(x => x.Supplier)
            .Include(x => x.SourceReceipt)
            .Include(x => x.Lines)
            .FirstOrDefaultAsync(x => x.Id == id && x.StoreId == storeId && x.Deleted == null);
        if (r == null || PosBranchDocGuard.ReadDenied(HttpContext, r.BranchId))
            return NotFound(AppResponse<ReturnDto>.Fail("Không tìm thấy phiếu trả"));
        return Ok(AppResponse<ReturnDto>.Success(await WithSerialFlagsAsync(MapReturn(r))));
    }

    [HttpGet("from-receipt/{receiptId:guid}")]
    [RequireModulePermission("PosPurchaseReturns", ModulePermissionAction.View)]
    public async Task<ActionResult<AppResponse<ReturnDto>>> FromReceipt(Guid receiptId)
    {
        var storeId = RequiredStoreId;
        var receipt = await dbContext.PosStockReceipts.AsNoTracking()
            .Include(r => r.Supplier)
            .Include(r => r.Lines)
            .FirstOrDefaultAsync(r => r.Id == receiptId && r.StoreId == storeId && r.Deleted == null);
        if (receipt == null || PosBranchDocGuard.ReadDenied(HttpContext, receipt.BranchId)) return NotFound(AppResponse<ReturnDto>.Fail("Không tìm thấy phiếu nhập"));
        // Chỉ phiếu đã nhập kho mới trả được; điền sẵn SL CÒN trả được (trừ phần đã trả / đang trả ở phiếu khác).
        var (src, srcErr) = await PosPurchaseReturnLimits.LoadSourceAsync(dbContext, storeId, receipt.Id, null);
        if (src == null) return BadRequest(AppResponse<ReturnDto>.Fail(srcErr!));

        var inStock = await dbContext.PosProductSerials.AsNoTracking()
            .Where(x => x.StoreId == storeId && x.ReceiptId == receipt.Id && x.Deleted == null &&
                        x.Status == ZKTecoADMS.Domain.Enums.PosSerialStatus.InStock)
            .Select(x => new { x.ProductId, x.SerialNumber }).ToListAsync();

        var returnedLeft = new Dictionary<PosPurchaseReturnLimits.Key, decimal>(src.ReturnedBase);
        var lines = new List<ReturnLineDto>();
        decimal headerDiscount = 0;
        foreach (var sl in src.Lines)
        {
            var l = sl.Line;
            var already = Math.Min(sl.BaseQty, returnedLeft.GetValueOrDefault(sl.Key));
            returnedLeft[sl.Key] = returnedLeft.GetValueOrDefault(sl.Key) - already;
            var remainBase = sl.BaseQty - already;
            if (remainBase <= 0.00005m || l.Qty <= 0) continue;
            var fraction = sl.BaseQty > 0 ? remainBase / sl.BaseQty : 0;
            var lineRate = sl.BaseQty / l.Qty;
            src.Products.TryGetValue(l.ProductId, out var p);
            var qtyInUnit = lineRate > 0 ? remainBase / lineRate : remainBase;
            var wholeEnough = Math.Abs(qtyInUnit - Math.Round(qtyInUnit, 4)) < 0.00001m &&
                              (p?.AllowDecimalQty == true || qtyInUnit == Math.Round(qtyInUnit, 0));
            // Đã trả lẻ (VD trả 10 Lon của 2 Thùng) → phần còn lại tính theo ĐVT gốc cho đúng SL.
            var useLineUnit = fraction >= 1 || wholeEnough || lineRate == 1;
            var qty = useLineUnit ? Math.Round(qtyInUnit, 4) : remainBase;
            var cost = useLineUnit ? l.CostPrice : Math.Round(l.CostPrice / lineRate, 2);
            var unitName = useLineUnit ? l.UnitName : p?.BaseUnitName ?? l.UnitName;
            var variantId = useLineUnit ? l.VariantId : sl.Key.VariantId;
            var disc = Math.Min(Math.Round(l.DiscountAmount * fraction, 0, MidpointRounding.AwayFromZero), qty * cost);
            var lineTotal = PosPurchaseStockHelper.CalcLineTotal(qty, cost, disc);
            var vatRate = l.VatExempt ? 0 : l.VatRate;
            var vatAmount = Math.Round(lineTotal * vatRate / 100m, 0, MidpointRounding.AwayFromZero);
            headerDiscount += sl.AllocDiscount * fraction;
            lines.Add(new ReturnLineDto(
                Guid.Empty, l.ProductId, variantId, l.ProductCode ?? "", l.ProductName, unitName,
                qty, cost, disc, lineTotal, l.LineNote, false,
                inStock.Where(x => x.ProductId == l.ProductId).Select(x => x.SerialNumber).ToList(),
                vatRate, vatAmount));
        }
        if (lines.Count == 0)
            return BadRequest(AppResponse<ReturnDto>.Fail(
                $"Hàng của phiếu nhập {receipt.ReceiptNo} đã trả hết (kể cả phiếu trả đang lưu tạm)"));

        var totalAmount = lines.Sum(x => x.LineTotal);
        var totalVat = lines.Sum(x => x.VatAmount);
        // Chiết khấu phiếu nhập phân bổ theo phần còn trả — không thì trả hàng trừ nợ NCC nhiều hơn số đã mua.
        var discount = Math.Min(Math.Round(headerDiscount, 0, MidpointRounding.AwayFromZero), totalAmount);
        var dto = new ReturnDto(
            Guid.Empty, "", receipt.SupplierId, receipt.Supplier?.SupplierCode, receipt.Supplier?.Name,
            receipt.Id, receipt.ReceiptNo, PosPurchaseReturnStatus.Draft.ToString(), null,
            lines.Sum(x => x.Qty), totalAmount, discount, totalAmount + totalVat - discount, 0,
            DateTime.UtcNow, CurrentUserEmail, receipt.CreatedAt, receipt.CreatedBy, lines, totalVat);
        return Ok(AppResponse<ReturnDto>.Success(await WithSerialFlagsAsync(dto)));
    }

    [HttpPost]
    [StoreWriteQueue]
    [RequireModulePermission("PosPurchaseReturns", ModulePermissionAction.Edit)]
    public async Task<ActionResult<AppResponse<ReturnDto>>> Create([FromBody] SaveReturnDto dto)
    {
        var storeId = RequiredStoreId;
        // Một giao dịch cho cả phiếu: trừ lô FEFO là UPDATE tự ghi ngay — thiếu giao dịch thì dòng 2 lỗi
        // mà lô của dòng 1 đã bị trừ (phiếu không được tạo). Biến thể size / màu cũng tự SaveChanges khi
        // không có giao dịch → tồn / thẻ kho ghi trước khi có phiếu.
        await using var tx = await dbContext.Database.BeginTransactionAsync();
        var (ret, lines, err) = await BuildReturnAsync(storeId, null, dto);
        if (err != null)
        {
            await tx.RollbackAsync();
            return BadRequest(AppResponse<ReturnDto>.Fail(err));
        }

        try
        {
            if (dto.Complete)
            {
                ret!.Status = PosPurchaseReturnStatus.Completed;
                await PosPurchaseStockHelper.ApplyReturnStockAsync(dbContext, storeId, ret, lines!, CurrentUserEmail);
                await PosPurchaseStockHelper.UpdateSupplierOnReturnCompleteAsync(dbContext, ret);
            }

            dbContext.PosPurchaseReturns.Add(ret!);
            dbContext.PosPurchaseReturnLines.AddRange(lines!);
            if (dto.Complete && ret!.RefundReceived > 0)
                await PosFinanceSyncHelper.SyncPurchaseReturnRefundAsync(dbContext, ret, CurrentUserId);
            await dbContext.SaveChangesAsync();
            await tx.CommitAsync();
        }
        catch (InvalidOperationException ex)
        {
            await tx.RollbackAsync();
            dbContext.ChangeTracker.Clear();
            return BadRequest(AppResponse<ReturnDto>.Fail(ex.Message));
        }
        catch
        {
            await tx.RollbackAsync();
            dbContext.ChangeTracker.Clear();
            throw;
        }
        ret!.Supplier = dto.SupplierId.HasValue
            ? await dbContext.PosSuppliers.AsNoTracking().FirstOrDefaultAsync(s => s.Id == dto.SupplierId)
            : null;
        return Ok(AppResponse<ReturnDto>.Success(await WithSerialFlagsAsync(MapReturn(ret, lines!))));
    }

    [HttpPut("{id:guid}")]
    [StoreWriteQueue]
    [RequireModulePermission("PosPurchaseReturns", ModulePermissionAction.Edit)]
    public async Task<ActionResult<AppResponse<ReturnDto>>> Update(Guid id, [FromBody] SaveReturnDto dto)
    {
        var storeId = RequiredStoreId;
        // .AsTracking(): BuildReturnAsync ghi SupplierId/Note/DiscountAmount/... lên ret rồi
        // SaveChangesAsync — thiếu tracking thì thay đổi header bị âm thầm mất.
        var ret = await dbContext.PosPurchaseReturns
            .AsTracking()
            .Include(r => r.Lines)
            .FirstOrDefaultAsync(r => r.Id == id && r.StoreId == storeId && r.Deleted == null);
        if (ret == null) return NotFound(AppResponse<ReturnDto>.Fail("Không tìm thấy phiếu"));
        if (ret.Status != PosPurchaseReturnStatus.Draft)
            return BadRequest(AppResponse<ReturnDto>.Fail("Chỉ sửa được phiếu tạm"));

        dbContext.PosPurchaseReturnLines.RemoveRange(ret.Lines);
        var (_, lines, err) = await BuildReturnAsync(storeId, ret, dto);
        if (err != null) return BadRequest(AppResponse<ReturnDto>.Fail(err));

        if (dto.Complete)
        {
            await using var tx = await dbContext.Database.BeginTransactionAsync();
            try
            {
                var (claimed, claimErr) = await PosDocStatusPersistHelper.SetPurchaseReturnStatusAsync(
                    dbContext, id, storeId,
                    PosPurchaseReturnStatus.Draft, PosPurchaseReturnStatus.Completed,
                    CurrentUserEmail, allowAlready: false);
                if (!claimed)
                {
                    await tx.RollbackAsync();
                    return Conflict(AppResponse<ReturnDto>.Fail(claimErr ?? "Phiếu đã được xử lý"));
                }

                ret.Status = PosPurchaseReturnStatus.Completed;
                await PosPurchaseStockHelper.ApplyReturnStockAsync(
                    dbContext, storeId, ret, lines!, CurrentUserEmail);
                await PosPurchaseStockHelper.UpdateSupplierOnReturnCompleteAsync(dbContext, ret);
                dbContext.PosPurchaseReturnLines.AddRange(lines!);
                if (ret.RefundReceived > 0)
                    await PosFinanceSyncHelper.SyncPurchaseReturnRefundAsync(dbContext, ret, CurrentUserId);
                await dbContext.SaveChangesAsync();
                await tx.CommitAsync();
            }
            catch (InvalidOperationException ex)
            {
                await tx.RollbackAsync();
                return BadRequest(AppResponse<ReturnDto>.Fail(ex.Message));
            }
            catch
            {
                await tx.RollbackAsync();
                throw;
            }
        }
        else
        {
            dbContext.PosPurchaseReturnLines.AddRange(lines!);
            await dbContext.SaveChangesAsync();
        }

        dbContext.ChangeTracker.Clear();
        var freshUpdated = await dbContext.PosPurchaseReturns.AsNoTracking()
            .Include(r => r.Lines).Include(r => r.Supplier).Include(r => r.SourceReceipt)
            .FirstOrDefaultAsync(r => r.Id == id && r.StoreId == storeId && r.Deleted == null);
        if (freshUpdated == null)
            return NotFound(AppResponse<ReturnDto>.Fail("Không tìm thấy phiếu"));
        return Ok(AppResponse<ReturnDto>.Success(await WithSerialFlagsAsync(MapReturn(freshUpdated, freshUpdated.Lines.ToList()))));
    }

    [HttpPost("{id:guid}/copy")]
    [StoreWriteQueue]
    [RequireModulePermission("PosPurchaseReturns", ModulePermissionAction.Edit)]
    public async Task<ActionResult<AppResponse<ReturnDto>>> Copy(Guid id)
    {
        var storeId = RequiredStoreId;
        var src = await dbContext.PosPurchaseReturns.AsNoTracking()
            .Include(r => r.Lines)
            .FirstOrDefaultAsync(r => r.Id == id && r.StoreId == storeId && r.Deleted == null);
        if (src == null || PosBranchDocGuard.ReadDenied(HttpContext, src.BranchId)) return NotFound(AppResponse<ReturnDto>.Fail("Không tìm thấy phiếu"));

        var dto = new SaveReturnDto(
            src.SupplierId, src.SourceReceiptId, src.Note,
            src.DiscountAmount, 0, DateTime.UtcNow, CurrentUserEmail, false,
            src.Lines.InEntryOrder().Select(l => new ReturnLineInput(
                l.ProductId, l.VariantId, l.Qty, l.CostPrice, l.DiscountAmount,
                l.UnitName, l.LineNote, PosSerialRegistry.Parse(l.SerialNumbersText), l.VatRate)).ToList());
        return await Create(dto);
    }

    [HttpPost("{id:guid}/complete")]
    [StoreWriteQueue]
    [RequireModulePermission("PosPurchaseReturns", ModulePermissionAction.Edit)]
    public async Task<ActionResult<AppResponse<ReturnDto>>> Complete(Guid id)
    {
        var storeId = RequiredStoreId;
        // .AsTracking(): ReturnDate/ReturnedBy ghi trên ret rồi SaveChangesAsync.
        var ret = await dbContext.PosPurchaseReturns
            .AsTracking()
            .Include(r => r.Lines).Include(r => r.Supplier).Include(r => r.SourceReceipt)
            .FirstOrDefaultAsync(r => r.Id == id && r.StoreId == storeId && r.Deleted == null);
        if (ret == null) return NotFound(AppResponse<ReturnDto>.Fail("Không tìm thấy phiếu"));
        if (ret.Status != PosPurchaseReturnStatus.Draft)
            return BadRequest(AppResponse<ReturnDto>.Fail("Phiếu không ở trạng thái tạm"));
        // Phiếu tạm lưu từ trước: kiểm lại phiếu nhập gốc còn hiệu lực + SL còn trả được (phiếu khác có thể đã trả).
        if (ret.SourceReceiptId.HasValue)
        {
            var (src, srcErr) = await PosPurchaseReturnLimits.LoadSourceAsync(
                dbContext, storeId, ret.SourceReceiptId.Value, ret.Id);
            if (src == null) return BadRequest(AppResponse<ReturnDto>.Fail(srcErr!));
            var (_, limitErr) = await PosPurchaseReturnLimits.CheckLinesAsync(dbContext, storeId, src,
                ret.Lines.Where(l => l.Deleted == null)
                    .Select(l => new PosPurchaseReturnLimits.ReturnLineCheck(l.ProductId, l.VariantId, l.Qty, l.UnitName, l.ProductName))
                    .ToList());
            if (limitErr != null) return BadRequest(AppResponse<ReturnDto>.Fail(limitErr));
        }

        await using var tx = await dbContext.Database.BeginTransactionAsync();
        try
        {
            var (claimed, claimErr) = await PosDocStatusPersistHelper.SetPurchaseReturnStatusAsync(
                dbContext, id, storeId,
                PosPurchaseReturnStatus.Draft, PosPurchaseReturnStatus.Completed,
                CurrentUserEmail, allowAlready: false);
            if (!claimed)
            {
                await tx.RollbackAsync();
                return Conflict(AppResponse<ReturnDto>.Fail(claimErr ?? "Phiếu đã được xử lý"));
            }

            ret.Status = PosPurchaseReturnStatus.Completed;
            ret.ReturnDate ??= DateTime.UtcNow;
            ret.ReturnedBy ??= CurrentUserEmail;
            await PosPurchaseStockHelper.ApplyReturnStockAsync(
                dbContext, storeId, ret, ret.Lines.ToList(), CurrentUserEmail);
            await PosPurchaseStockHelper.UpdateSupplierOnReturnCompleteAsync(dbContext, ret);
            await PosFinanceSyncHelper.SyncPurchaseReturnRefundAsync(dbContext, ret, CurrentUserId);
            await dbContext.SaveChangesAsync();
            await tx.CommitAsync();
        }
        catch (InvalidOperationException ex)
        {
            await tx.RollbackAsync();
            return BadRequest(AppResponse<ReturnDto>.Fail(ex.Message));
        }
        catch
        {
            await tx.RollbackAsync();
            throw;
        }

        dbContext.ChangeTracker.Clear();
        var fresh = await dbContext.PosPurchaseReturns.AsNoTracking()
            .Include(r => r.Lines).Include(r => r.Supplier).Include(r => r.SourceReceipt)
            .FirstOrDefaultAsync(r => r.Id == id && r.StoreId == storeId && r.Deleted == null);
        if (fresh == null)
            return NotFound(AppResponse<ReturnDto>.Fail("Không tìm thấy phiếu"));
        return Ok(AppResponse<ReturnDto>.Success(await WithSerialFlagsAsync(MapReturn(fresh))));
    }

    [HttpPost("{id:guid}/cancel")]
    [StoreWriteQueue]
    [RequireModulePermission("PosPurchaseReturns", ModulePermissionAction.Edit)]
    public async Task<ActionResult<AppResponse<ReturnDto>>> Cancel(Guid id)
    {
        var storeId = RequiredStoreId;
        var ret = await dbContext.PosPurchaseReturns
            .Include(r => r.Lines).Include(r => r.Supplier).Include(r => r.SourceReceipt)
            .FirstOrDefaultAsync(r => r.Id == id && r.StoreId == storeId && r.Deleted == null);
        if (ret == null) return NotFound(AppResponse<ReturnDto>.Fail("Không tìm thấy phiếu"));
        if (await PosBranchDocGuard.DeniedAsync(dbContext, HttpContext, storeId, ret.BranchId) is { } branchDenied)
            return StatusCode(StatusCodes.Status403Forbidden, AppResponse<ReturnDto>.Fail(branchDenied));
        if (ret.Status != PosPurchaseReturnStatus.Completed)
            return BadRequest(AppResponse<ReturnDto>.Fail("Chỉ hủy được phiếu đã trả hàng — phiếu tạm dùng Xóa"));
        if (ret.RefundReceived > 0)
            return BadRequest(AppResponse<ReturnDto>.Fail("Phiếu đã có tiền NCC trả — không thể hủy"));

        await using var tx = await dbContext.Database.BeginTransactionAsync();
        try
        {
            await PosPurchaseStockHelper.ReverseReturnStockAsync(
                dbContext, storeId, ret, ret.Lines.ToList(), CurrentUserEmail);
            await PosPurchaseStockHelper.ReverseSupplierOnReturnCancelAsync(dbContext, ret);
            await dbContext.SaveChangesAsync();

            var (statusOk, statusErr) = await PosDocStatusPersistHelper.SetPurchaseReturnStatusAsync(
                dbContext, id, storeId,
                PosPurchaseReturnStatus.Completed, PosPurchaseReturnStatus.Cancelled, CurrentUserEmail,
                allowAlready: false); // huỷ trùng → rollback, không trừ kho / cộng nợ lần 2
            if (!statusOk)
            {
                await tx.RollbackAsync();
                return BadRequest(AppResponse<ReturnDto>.Fail(statusErr!));
            }

            await tx.CommitAsync();
        }
        catch (InvalidOperationException ex)
        {
            await tx.RollbackAsync();
            return BadRequest(AppResponse<ReturnDto>.Fail(ex.Message));
        }
        catch
        {
            await tx.RollbackAsync();
            throw;
        }

        dbContext.ChangeTracker.Clear();
        var fresh = await dbContext.PosPurchaseReturns.AsNoTracking()
            .Include(r => r.Lines).Include(r => r.Supplier).Include(r => r.SourceReceipt)
            .FirstOrDefaultAsync(r => r.Id == id && r.StoreId == storeId && r.Deleted == null);
        if (fresh == null)
            return NotFound(AppResponse<ReturnDto>.Fail("Không tìm thấy phiếu"));
        return Ok(AppResponse<ReturnDto>.Success(await WithSerialFlagsAsync(MapReturn(fresh))));
    }

    [HttpDelete("{id:guid}")]
    [StoreWriteQueue]
    [RequireModulePermission("PosPurchaseReturns", ModulePermissionAction.Edit)]
    public async Task<ActionResult<AppResponse<object>>> Delete(Guid id)
    {
        var storeId = RequiredStoreId;
        var ret = await dbContext.PosPurchaseReturns
            .FirstOrDefaultAsync(r => r.Id == id && r.StoreId == storeId && r.Deleted == null);
        if (ret == null) return NotFound(AppResponse<object>.Fail("Không tìm thấy phiếu"));
        if (await PosBranchDocGuard.DeniedAsync(dbContext, HttpContext, storeId, ret.BranchId) is { } branchDenied)
            return StatusCode(StatusCodes.Status403Forbidden, AppResponse<object>.Fail(branchDenied));
        if (ret.Status == PosPurchaseReturnStatus.Completed)
            return BadRequest(AppResponse<object>.Fail("Phiếu đã trả hàng — hãy Hủy trước khi xóa"));

        var (deleteOk, deleteErr) = await PosDocStatusPersistHelper.SoftDeletePurchaseReturnAsync(
            dbContext, id, storeId, CurrentUserEmail);
        if (!deleteOk)
            return BadRequest(AppResponse<object>.Fail(deleteErr!));

        dbContext.ChangeTracker.Clear();
        return Ok(AppResponse<object>.Success(new { deleted = true }));
    }

    private async Task<(PosPurchaseReturn? ret, List<PosPurchaseReturnLine>? lines, string? error)>
        BuildReturnAsync(Guid storeId, PosPurchaseReturn? existing, SaveReturnDto dto)
    {
        if (dto.Lines == null || dto.Lines.Count == 0) return (null, null, "Phiếu trống");

        foreach (var line in dto.Lines)
        {
            if (!await dbContext.PosProducts.AnyAsync(p => p.Id == line.ProductId && p.StoreId == storeId && p.Deleted == null))
                return (null, null, "Hàng hóa không hợp lệ");
            if (line.Qty <= 0) return (null, null, "Số lượng phải > 0");
            if (line.CostPrice < 0) return (null, null, "Đơn giá không được âm");
            if (line.DiscountAmount < 0) return (null, null, "Giảm giá dòng không được âm");
            if (line.DiscountAmount > line.Qty * line.CostPrice)
                return (null, null, "Giảm giá dòng không được lớn hơn thành tiền");
            if (line.VatRate is < 0 or > 100) return (null, null, "Thuế suất VAT phải từ 0 đến 100%");
        }

        Guid? supplierId = dto.SupplierId;
        PosPurchaseReturnLimits.SourceInfo? source = null;
        if (dto.SourceReceiptId.HasValue)
        {
            // Phiếu gốc phải đã nhập kho; SL đã trả ở phiếu khác (tạm + hoàn thành) tính để chặn trả quá SL nhập.
            var (src, srcErr) = await PosPurchaseReturnLimits.LoadSourceAsync(
                dbContext, storeId, dto.SourceReceiptId.Value, existing?.Id);
            if (src == null) return (null, null, srcErr);
            source = src;
            if (supplierId.HasValue && src.Receipt.SupplierId.HasValue && supplierId != src.Receipt.SupplierId)
                return (null, null, $"Nhà cung cấp khác với phiếu nhập gốc {src.Receipt.ReceiptNo}");
            supplierId ??= src.Receipt.SupplierId;
        }
        // Thiếu check này trước đây: supplierId lấy thẳng từ client, không xác nhận thuộc
        // store hiện tại → NCC id giả/khác store gây lỗi 500 (FK violation) hoặc tệ hơn là
        // cộng/trừ nhầm công nợ của NCC thuộc store khác nếu id đó tồn tại thật.
        if (supplierId.HasValue && !await dbContext.PosSuppliers.AnyAsync(s =>
                s.Id == supplierId && s.StoreId == storeId && s.Deleted == null))
            return (null, null, "Nhà cung cấp không hợp lệ");

        var ret = existing ?? new PosPurchaseReturn
        {
            Id = Guid.NewGuid(),
            StoreId = storeId,
            BranchId = WorkBranchId,
            ReturnNo = await PosPurchaseStockHelper.NextReturnNoAsync(dbContext, storeId),
            IsActive = true,
            CreatedBy = CurrentUserEmail,
            Status = PosPurchaseReturnStatus.Draft,
        };

        ret.SupplierId = supplierId;
        ret.SourceReceiptId = dto.SourceReceiptId;
        ret.Note = dto.Note?.Trim();
        ret.DiscountAmount = dto.DiscountAmount;
        ret.RefundReceived = dto.RefundReceived;
        ret.ReturnDate = dto.ReturnDate ?? DateTime.UtcNow;
        ret.ReturnedBy = dto.ReturnedBy?.Trim() ?? CurrentUserEmail;

        var productIds = dto.Lines.Select(l => l.ProductId).Distinct().ToList();
        var products = await dbContext.PosProducts.AsNoTracking()
            .Where(p => productIds.Contains(p.Id) && p.StoreId == storeId).ToDictionaryAsync(p => p.Id);
        var variantIds = dto.Lines.Where(l => l.VariantId.HasValue).Select(l => l.VariantId!.Value).Distinct().ToList();
        // Biến thể đã tắt vẫn trả được (hàng nhập theo biến thể đó), nhưng phải thuộc đúng hàng + cửa hàng —
        // trước đây không kiểm: biến thể của hàng khác làm trừ tồn nhầm hàng.
        var variants = variantIds.Count == 0
            ? new Dictionary<Guid, PosProductVariant>()
            : await dbContext.PosProductVariants.AsNoTracking()
                .Where(v => variantIds.Contains(v.Id) && v.StoreId == storeId && v.Deleted == null)
                .ToDictionaryAsync(v => v.Id);
        foreach (var line in dto.Lines.Where(l => l.VariantId.HasValue))
            if (!variants.TryGetValue(line.VariantId!.Value, out var v) || v.ProductId != line.ProductId)
                return (null, null, "Biến thể không hợp lệ");

        // VAT đầu vào trả lại: thuế suất theo dòng phiếu nhập gốc (cùng hàng / biến thể); không có phiếu gốc thì theo
        // lần nhập gần nhất của hàng đó. App gửi VatRate thì dùng số đó.
        var srcRates = new Dictionary<(Guid ProductId, Guid? VariantId), decimal>();
        if (dto.SourceReceiptId.HasValue)
            foreach (var g in (await dbContext.PosStockReceiptLines.AsNoTracking()
                         .Where(l => l.ReceiptId == dto.SourceReceiptId && l.StoreId == storeId && l.Deleted == null)
                         .Select(l => new { l.ProductId, l.VariantId, l.VatRate, l.VatExempt })
                         .ToListAsync()).GroupBy(l => (l.ProductId, l.VariantId)))
                srcRates[g.Key] = g.First().VatExempt ? 0 : g.First().VatRate;
        var missing = productIds.Where(pid => !srcRates.Keys.Any(k => k.ProductId == pid)).ToList();
        var lastRates = new Dictionary<Guid, decimal>();
        if (missing.Count > 0)
            foreach (var x in await dbContext.PosStockReceiptLines.AsNoTracking()
                         .Where(l => l.StoreId == storeId && l.Deleted == null && missing.Contains(l.ProductId)
                             && dbContext.PosStockReceipts.Any(r => r.Id == l.ReceiptId && r.Deleted == null
                                 && r.Status == PosPurchaseReceiptStatus.Completed))
                         .OrderByDescending(l => l.CreatedAt)
                         .Select(l => new { l.ProductId, Rate = l.VatExempt ? 0 : l.VatRate })
                         .Take(500)
                         .ToListAsync())
                lastRates.TryAdd(x.ProductId, x.Rate);
        decimal RateFor(ReturnLineInput l)
        {
            if (l.VatRate.HasValue) return l.VatRate.Value;
            if (srcRates.TryGetValue((l.ProductId, l.VariantId), out var exact)) return exact;
            foreach (var kv in srcRates)
                if (kv.Key.ProductId == l.ProductId) return kv.Value;
            return lastRates.GetValueOrDefault(l.ProductId);
        }

        var lines = new List<PosPurchaseReturnLine>();
        decimal totalQty = 0, totalAmount = 0, totalVat = 0;
        foreach (var line in dto.Lines)
        {
            if (!products.TryGetValue(line.ProductId, out var p)) continue;
            PosProductVariant? variant = null;
            if (line.VariantId.HasValue) variants.TryGetValue(line.VariantId.Value, out variant);
            var lineTotal = PosPurchaseStockHelper.CalcLineTotal(line.Qty, line.CostPrice, line.DiscountAmount);
            var vatRate = Math.Max(0, RateFor(line));
            var vatAmount = Math.Round(lineTotal * vatRate / 100m, 0, MidpointRounding.AwayFromZero);
            totalQty += line.Qty;
            totalAmount += lineTotal;
            totalVat += vatAmount;
            lines.Add(new PosPurchaseReturnLine
            {
                Id = Guid.NewGuid(),
                StoreId = storeId,
                ReturnId = ret.Id,
                ProductId = p.Id,
                VariantId = variant?.Id,
                ProductName = variant?.Name ?? p.Name,
                ProductCode = variant?.SkuCode ?? p.ProductCode,
                UnitName = line.UnitName ?? PosPurchaseStockHelper.ParseUnitName(variant?.AttributeJson) ?? p.BaseUnitName,
                Qty = line.Qty,
                CostPrice = line.CostPrice,
                DiscountAmount = line.DiscountAmount,
                LineTotal = lineTotal,
                VatRate = vatRate,
                VatAmount = vatAmount,
                LineNote = line.LineNote?.Trim(),
                SerialNumbersText = p.RequiresSerial && line.SerialNumbers is { Count: > 0 }
                    ? PosSerialRegistry.Join(line.SerialNumbers) : null,
                IsActive = true,
                CreatedBy = CurrentUserEmail,
            });
        }
        ret.TotalQty = totalQty;
        ret.TotalAmount = totalAmount;
        ret.TotalVat = totalVat;
        // RefundDue âm = NCC «nợ ngược» cửa hàng một khoản không có thật.
        if (ret.DiscountAmount < 0) return (null, null, "Giảm giá phiếu không được âm");
        // Theo phiếu nhập: giảm giá có thể gồm CK phiếu nhập phân bổ (tính trên tiền hàng + VAT).
        if (ret.DiscountAmount > totalAmount + (source != null ? totalVat : 0))
            return (null, null, "Giảm giá phiếu không được lớn hơn tổng tiền hàng");
        if (source != null)
        {
            // SL trả ≤ SL nhập − đã trả ở phiếu khác; giá trị trả ≤ giá trị thực đã mua (sau CK dòng + CK phiếu nhập
            // phân bổ theo giá trị) — trước đây trả theo đơn giá chưa trừ CK phiếu → công nợ NCC giảm nhiều hơn số đã mua.
            var (maxValue, limitErr) = await PosPurchaseReturnLimits.CheckLinesAsync(dbContext, storeId, source,
                lines.Select(l => new PosPurchaseReturnLimits.ReturnLineCheck(l.ProductId, l.VariantId, l.Qty, l.UnitName, l.ProductName))
                    .ToList());
            if (limitErr != null) return (null, null, limitErr);
            var net = totalAmount + totalVat - ret.DiscountAmount;
            if (net - maxValue >= 1)
                ret.DiscountAmount = totalAmount + totalVat - maxValue;
        }
        if (ret.RefundReceived < 0) return (null, null, "Tiền NCC hoàn không được âm");
        if (ret.RefundReceived > totalAmount + totalVat - ret.DiscountAmount)
            return (null, null, "Tiền NCC hoàn không được lớn hơn số cần hoàn");
        ret.RefundDue = totalAmount + totalVat - ret.DiscountAmount - ret.RefundReceived;
        if (existing != null)
        {
            existing.UpdatedAt = DateTime.UtcNow;
            existing.UpdatedBy = CurrentUserEmail;
        }
        return (ret, lines, null);
    }

    /// <summary>Gắn cờ «bắt buộc seri» cho từng dòng để màn hình biết dòng nào cần chọn seri máy trả.</summary>
    private async Task<ReturnDto> WithSerialFlagsAsync(ReturnDto dto)
    {
        var ids = dto.Lines.Select(l => l.ProductId).Distinct().ToList();
        var set = (await dbContext.PosProducts.AsNoTracking()
            .Where(p => ids.Contains(p.Id) && p.RequiresSerial).Select(p => p.Id).ToListAsync()).ToHashSet();
        return dto with { Lines = dto.Lines.Select(l => l with { RequiresSerial = set.Contains(l.ProductId) }).ToList() };
    }

    private static ReturnDto MapReturn(PosPurchaseReturn r, List<PosPurchaseReturnLine>? linesOverride = null)
    {
        var lines = (linesOverride ?? r.Lines).InEntryOrder();
        return new ReturnDto(
            r.Id, r.ReturnNo, r.SupplierId, r.Supplier?.SupplierCode, r.Supplier?.Name,
            r.SourceReceiptId, r.SourceReceipt?.ReceiptNo, r.Status.ToString(), r.Note,
            r.TotalQty, r.TotalAmount, r.DiscountAmount, r.RefundDue, r.RefundReceived,
            r.ReturnDate, r.ReturnedBy, r.CreatedAt, r.CreatedBy,
            lines.Select(l => new ReturnLineDto(
                l.Id, l.ProductId, l.VariantId, l.ProductCode ?? "", l.ProductName, l.UnitName,
                l.Qty, l.CostPrice, l.DiscountAmount, l.LineTotal, l.LineNote,
                false, PosSerialRegistry.Parse(l.SerialNumbersText), l.VatRate, l.VatAmount)).ToList(),
            r.TotalVat);
    }
}
