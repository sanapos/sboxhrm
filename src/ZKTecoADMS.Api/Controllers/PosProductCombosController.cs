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

namespace ZKTecoADMS.Api.Controllers;

[ApiController]
[Route("api/pos/products/{comboProductId:guid}/combo-lines")]
[Authorize]
public class PosProductCombosController(ZKTecoDbContext dbContext) : AuthenticatedControllerBase
{
    public record ComboLineDto(
        Guid Id,
        Guid ComponentProductId,
        string ComponentProductCode,
        string ComponentProductName,
        decimal Qty,
        decimal ComponentOnHandQty,
        decimal ComponentBasePrice,
        string ComponentUnitName,
        string? ComponentProductType = null,
        string CommissionMode = "None",
        decimal CommissionPercent = 0,
        decimal CommissionFixed = 0,
        bool TrackStock = true);

    public record ComboLineInput(Guid ComponentProductId, decimal Qty, bool? TrackStock = null);

    public record SaveComboLinesDto(List<ComboLineInput> Lines);

    [HttpGet]
    [RequireModulePermission("PosProducts", ModulePermissionAction.View)]
    public async Task<ActionResult<AppResponse<List<ComboLineDto>>>> GetComboLines(Guid comboProductId)
    {
        var storeId = RequiredStoreId;
        if (!await IsComboProductAsync(comboProductId, storeId))
            return NotFound(AppResponse<List<ComboLineDto>>.Fail("Không tìm thấy combo"));

        var items = await dbContext.PosProductComboLines
            .AsNoTracking()
            .Include(x => x.ComponentProduct)
            .Where(x => x.ComboProductId == comboProductId && x.StoreId == storeId && x.Deleted == null)
            .OrderBy(x => x.CreatedAt)
            .Select(x => new ComboLineDto(
                x.Id,
                x.ComponentProductId,
                x.ComponentProduct != null ? x.ComponentProduct.ProductCode : "",
                x.ComponentProduct != null ? x.ComponentProduct.Name : "",
                x.Qty,
                x.ComponentProduct != null ? x.ComponentProduct.OnHandQty : 0,
                x.ComponentProduct != null ? x.ComponentProduct.BasePrice : 0,
                x.ComponentProduct != null ? x.ComponentProduct.BaseUnitName : "",
                x.ComponentProduct != null ? x.ComponentProduct.ProductType.ToString() : null,
                x.ComponentProduct != null ? x.ComponentProduct.CommissionMode.ToString() : "None",
                x.ComponentProduct != null ? x.ComponentProduct.CommissionPercent : 0,
                x.ComponentProduct != null ? x.ComponentProduct.CommissionFixed : 0,
                x.ComponentProduct != null
                && (x.ComponentProduct.ProductType == PosProductType.Goods
                    || x.ComponentProduct.ProductType == PosProductType.Material
                    || (x.ComponentProduct.ProductType == PosProductType.Topping && x.ComponentProduct.ToppingTrackStock))))
            .ToListAsync();

        return Ok(AppResponse<List<ComboLineDto>>.Success(items));
    }

    [HttpPut]
    [RequireModulePermission("PosProducts", ModulePermissionAction.Edit)]
    public async Task<ActionResult<AppResponse<List<ComboLineDto>>>> SaveComboLines(
        Guid comboProductId, [FromBody] SaveComboLinesDto dto)
    {
        var storeId = RequiredStoreId;
        var combo = await dbContext.PosProducts.AsTracking()
            .FirstOrDefaultAsync(p => p.Id == comboProductId && p.StoreId == storeId && p.Deleted == null);
        if (combo == null)
            return NotFound(AppResponse<List<ComboLineDto>>.Fail("Không tìm thấy hàng hóa"));
        // Trước đây endpoint gán thẳng loại Combo cho bất kỳ hàng nào: hàng có tồn → tồn nằm chết, không ghi thẻ kho,
        // biến thể / tính giờ còn nguyên. Đổi loại phải qua sửa hàng (chuẩn hóa + ghi thẻ kho).
        if (combo.ProductType != PosProductType.Combo)
            return BadRequest(AppResponse<List<ComboLineDto>>.Fail(
                $"«{combo.Name}» đang là {PosProductTypeRules.DisplayName(combo.ProductType).ToLowerInvariant()}, không phải combo — "
                + "đổi loại hàng thành Combo rồi mới lưu thành phần."));

        var lines = dto.Lines ?? [];
        if (lines.Count == 0)
            return BadRequest(AppResponse<List<ComboLineDto>>.Fail("Combo cần ít nhất 1 thành phần"));

        foreach (var line in lines)
        {
            if (line.ComponentProductId == comboProductId)
                return BadRequest(AppResponse<List<ComboLineDto>>.Fail("Combo không thể chứa chính nó"));
            if (line.Qty <= 0)
                return BadRequest(AppResponse<List<ComboLineDto>>.Fail("Số lượng thành phần phải > 0"));
        }

        var componentIds = lines.Select(l => l.ComponentProductId).Distinct().ToList();
        var components = await dbContext.PosProducts.AsNoTracking()
            .Where(p => componentIds.Contains(p.Id) && p.StoreId == storeId && p.Deleted == null)
            .Select(p => new { p.Id, p.ProductType, p.Name })
            .ToListAsync();
        var componentMap = components.ToDictionary(c => c.Id);
        if (componentMap.Count != componentIds.Count)
            return BadRequest(AppResponse<List<ComboLineDto>>.Fail("Thành phần không hợp lệ"));

        foreach (var cid in componentIds)
        {
            var comp = componentMap[cid];
            if (comp.ProductType == Domain.Enums.PosProductType.Combo)
                return BadRequest(AppResponse<List<ComboLineDto>>.Fail("Combo không thể chứa combo khác"));
            if (!Domain.Enums.PosProductTypeRules.IsComboComponent(comp.ProductType))
                return BadRequest(AppResponse<List<ComboLineDto>>.Fail(
                    $"«{comp.Name}» không thể làm thành phần combo"));
        }
        if (await PosVariantStockHelper.FirstWithStockedVariantsAsync(dbContext, storeId, components
                .Where(c => Domain.Enums.PosProductTypeRules.TracksInventory(c.ProductType)).Select(c => c.Id)) is { } vName)
            return BadRequest(AppResponse<List<ComboLineDto>>.Fail(
                $"«{vName}» có biến thể (size, màu…) giữ tồn riêng — combo không chọn được biến thể nên không trừ đúng kho. Tạo combo theo từng biến thể bằng hàng riêng."));

        await PosProductComboLinePersistHelper.ReplaceLinesAsync(
            dbContext,
            storeId,
            comboProductId,
            lines.Select(l =>
            {
                var type = componentMap[l.ComponentProductId].ProductType;
                return (l.ComponentProductId, l.Qty, Domain.Enums.PosProductTypeRules.TracksInventory(type));
            }).ToList(),
            CurrentUserEmail);

        combo.UpdatedAt = DateTime.UtcNow;
        combo.UpdatedBy = CurrentUserEmail;
        await dbContext.SaveChangesAsync();

        return await GetComboLines(comboProductId);
    }

    private Task<bool> IsComboProductAsync(Guid id, Guid storeId) =>
        dbContext.PosProducts.AnyAsync(p => p.Id == id && p.StoreId == storeId && p.Deleted == null);
}
