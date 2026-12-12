using Microsoft.AspNetCore.Authorization;
using Microsoft.AspNetCore.Mvc;
using Microsoft.EntityFrameworkCore;
using ZKTecoADMS.Api.Authorization;
using ZKTecoADMS.Api.Controllers.Base;
using ZKTecoADMS.Api.Services;
using ZKTecoADMS.Application.Constants;
using ZKTecoADMS.Application.Models;
using ZKTecoADMS.Domain.Enums;
using ZKTecoADMS.Infrastructure;

namespace ZKTecoADMS.Api.Controllers;

/// <summary>
/// Trợ giúp màn nhập hàng: giá nhập gần nhất theo hàng (từ NCC đang chọn hoặc mọi NCC) và phiếu nhập gần nhất của NCC
/// («Lấy lại phiếu trước»). Chỉ đọc. Đường dẫn chính <c>api/pos/purchase-receipts/…</c>; bí danh dưới
/// <c>api/pos/purchase/receipts/…</c> (cùng nhóm gói chức năng với phiếu nhập).
/// </summary>
[ApiController]
[Route("api/pos/purchase-receipts")]
[Authorize]
public class PosPurchaseReceiptHelpersController(ZKTecoDbContext db) : AuthenticatedControllerBase
{
    public sealed record LastReceiptDto(Guid Id, string ReceiptNo, DateTime Date);

    /// <summary>
    /// Giá của dòng phiếu nhập ĐÃ HOÀN THÀNH mới nhất cho từng (hàng, biến thể, ĐVT). productIds cách nhau dấu phẩy
    /// (tối đa 2.000). <c>price</c> = đơn giá như đã nhập (gồm VAT nếu dòng nhập giá gồm VAT), <c>netPrice</c> = chưa VAT,
    /// <c>basePrice</c> = chưa VAT theo đơn vị cơ bản, <c>discount</c> = chiết khấu trên 1 đơn vị.
    /// </summary>
    [HttpGet("last-prices")]
    [HttpGet("~/api/pos/purchase/receipts/last-prices")]
    [RequireModulePermission("PosPurchaseReceipts", ModulePermissionAction.View)]
    public async Task<ActionResult<AppResponse<List<PosLastPurchasePrice>>>> LastPrices(
        [FromQuery] Guid? supplierId, [FromQuery] string? productIds)
    {
        var storeId = RequiredStoreId;
        var ids = (productIds ?? "").Split(',', StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries)
            .Select(s => Guid.TryParse(s, out var g) ? g : Guid.Empty)
            .Where(g => g != Guid.Empty).Distinct().ToList();
        if (ids.Count == 0) return Ok(AppResponse<List<PosLastPurchasePrice>>.Success([]));
        if (ids.Count > 2000)
            return BadRequest(AppResponse<List<PosLastPurchasePrice>>.Fail("Tối đa 2.000 mặt hàng mỗi lần"));
        var rows = await PosPurchaseLastPrices.LoadAsync(db, storeId, ids, supplierId, HttpContext.RequestAborted);
        return Ok(AppResponse<List<PosLastPurchasePrice>>.Success(rows));
    }

    /// <summary>Phiếu nhập đã hoàn thành gần nhất của NCC (null nếu chưa có).</summary>
    [HttpGet("last")]
    [HttpGet("~/api/pos/purchase/receipts/last")]
    [RequireModulePermission("PosPurchaseReceipts", ModulePermissionAction.View)]
    public async Task<ActionResult<AppResponse<LastReceiptDto?>>> Last([FromQuery] Guid? supplierId)
    {
        var storeId = RequiredStoreId;
        if (supplierId == null) return BadRequest(AppResponse<LastReceiptDto?>.Fail("Chưa chọn nhà cung cấp"));
        var row = await db.PosStockReceipts.AsNoTracking()
            .Where(r => r.StoreId == storeId && r.Deleted == null && r.IsActive && r.SupplierId == supplierId &&
                        r.Status == PosPurchaseReceiptStatus.Completed)
            .ApplyBranchScope(HttpContext.BranchContext())
            .OrderByDescending(r => r.ImportDate ?? r.CreatedAt).ThenByDescending(r => r.CreatedAt)
            .Select(r => new LastReceiptDto(r.Id, r.ReceiptNo, r.ImportDate ?? r.CreatedAt))
            .FirstOrDefaultAsync();
        return Ok(AppResponse<LastReceiptDto?>.Success(row));
    }
}
