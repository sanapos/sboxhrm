using Microsoft.AspNetCore.Mvc;
using Microsoft.EntityFrameworkCore;
using ZKTecoADMS.Api.Authorization;
using ZKTecoADMS.Application.Constants;
using ZKTecoADMS.Application.Models;
using ZKTecoADMS.Domain.Enums;
using ZKTecoADMS.Infrastructure.Services;

namespace ZKTecoADMS.Api.Controllers;

/// <summary>Gợi ý chuyển kho: hàng ở kho đến dưới tồn tối thiểu, kho đi còn hàng → đề xuất số cần chuyển.</summary>
public partial class BranchOperationsController
{
    public record TransferSuggestionDto(
        Guid ProductId, Guid? VariantId, string ProductCode, string Name, string? VariantName, string UnitName,
        decimal ToQty, decimal MinQty, decimal MaxQty, decimal FromQty, decimal SuggestQty);

    /// <summary>
    /// Hàng hóa có tồn tối thiểu (Min) mà tồn ở kho đến thấp hơn Min (cùng luật «tồn thấp» của tổng quan chi nhánh):
    /// đề xuất = (Max nếu có, không thì Min) − tồn kho đến, không vượt tồn kho đi (kho đi hết hàng → bỏ). Hàng có biến thể
    /// size / màu: xét từng biến thể với Min / Max của mặt hàng. Sắp theo mức thiếu (tồn / Min tăng dần).
    /// </summary>
    [HttpGet("transfers/suggest")]
    [RequireModulePermission("PosProducts", ModulePermissionAction.View)]
    public async Task<ActionResult<AppResponse<List<TransferSuggestionDto>>>> SuggestTransfer(
        [FromQuery] Guid fromBranchId, [FromQuery] Guid toBranchId, [FromQuery] int limit = 200)
    {
        var storeId = RequiredStoreId;
        var branches = await BranchStockService.GetStoreBranchesAsync(db, storeId);
        if (branches.All(b => b.Id != fromBranchId) || branches.All(b => b.Id != toBranchId))
            return Ok(AppResponse<List<TransferSuggestionDto>>.Fail("Chi nhánh không hợp lệ"));
        if (fromBranchId == toBranchId)
            return Ok(AppResponse<List<TransferSuggestionDto>>.Fail("Kho đi và kho đến phải khác nhau"));
        if (!branchCtx.CanAccess(fromBranchId))
            return Ok(AppResponse<List<TransferSuggestionDto>>.Fail("Bạn chỉ được chuyển hàng từ chi nhánh mình quản lý"));
        limit = Math.Clamp(limit, 1, 1000);
        var hq = branchCtx.HeadquarterBranchId ?? BranchStockService.ResolveHeadquarter(branches);

        var products = await db.PosProducts.AsNoTracking()
            .Where(p => p.StoreId == storeId && p.Deleted == null && p.IsActive &&
                        (p.ProductType == PosProductType.Goods || p.ProductType == PosProductType.Material
                         || p.ProductType == PosProductType.Topping) && p.MinStockQty > 0)
            .Select(p => new
            {
                p.Id, p.ProductCode, p.Name, p.BaseUnitName, p.MinStockQty, p.MaxStockQty,
                AllowDecimal = p.AllowDecimalQty || p.AllowAreaQty,
            })
            .ToListAsync();
        if (products.Count == 0) return Ok(AppResponse<List<TransferSuggestionDto>>.Success([]));
        var ids = products.Select(p => p.Id).ToList();
        var variants = (await db.PosProductVariants.AsNoTracking()
                .Where(v => v.StoreId == storeId && ids.Contains(v.ProductId) && v.Deleted == null && v.IsActive)
                .Select(v => new { v.Id, v.ProductId, v.Name, v.SkuCode, v.AttributeJson })
                .ToListAsync())
            .Where(v => !PosVariantStockHelper.IsUnitOnlyVariant(v.AttributeJson))
            .GroupBy(v => v.ProductId)
            .ToDictionary(g => g.Key, g => g.ToList());
        var toQty = await BranchStockService.GetBranchQtyAsync(db, storeId, toBranchId, hq, ids);
        var fromQty = await BranchStockService.GetBranchQtyAsync(db, storeId, fromBranchId, hq, ids);

        var result = new List<(TransferSuggestionDto Dto, decimal Ratio)>();
        void Consider(Guid productId, Guid? variantId, string code, string name, string? variantName, string unit,
            decimal min, decimal max, bool allowDecimal)
        {
            var to = toQty.GetValueOrDefault((productId, variantId));
            if (to >= min) return;
            var from = fromQty.GetValueOrDefault((productId, variantId));
            if (from <= 0) return;
            var need = (max > 0 ? max : min) - to;
            if (!allowDecimal)
            {
                need = Math.Ceiling(need);
                from = Math.Floor(from);
            }
            var qty = Math.Min(need, from);
            if (qty <= 0) return;
            result.Add((new TransferSuggestionDto(productId, variantId, code, name, variantName, unit, to, min, max,
                fromQty.GetValueOrDefault((productId, variantId)), qty), min > 0 ? to / min : 0));
        }

        foreach (var p in products)
        {
            if (variants.TryGetValue(p.Id, out var vs) && vs.Count > 0)
                foreach (var v in vs)
                    Consider(p.Id, v.Id, string.IsNullOrWhiteSpace(v.SkuCode) ? p.ProductCode : v.SkuCode, p.Name, v.Name,
                        p.BaseUnitName, p.MinStockQty, p.MaxStockQty, p.AllowDecimal);
            else
                Consider(p.Id, null, p.ProductCode, p.Name, null, p.BaseUnitName, p.MinStockQty, p.MaxStockQty, p.AllowDecimal);
        }

        var list = result
            .OrderBy(x => x.Ratio).ThenByDescending(x => x.Dto.SuggestQty).ThenBy(x => x.Dto.Name)
            .Take(limit).Select(x => x.Dto).ToList();
        return Ok(AppResponse<List<TransferSuggestionDto>>.Success(list));
    }
}
