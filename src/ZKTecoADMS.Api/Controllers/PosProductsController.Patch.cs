using Microsoft.AspNetCore.Authorization;
using Microsoft.AspNetCore.Mvc;
using Microsoft.EntityFrameworkCore;
using ZKTecoADMS.Api.Authorization;
using ZKTecoADMS.Api.Controllers.Base;
using ZKTecoADMS.Application.Constants;
using ZKTecoADMS.Application.Helpers;
using ZKTecoADMS.Application.Models;
using ZKTecoADMS.Domain.Enums;
using ZKTecoADMS.Infrastructure;

namespace ZKTecoADMS.Api.Controllers;

public partial class PosProductsController
{
    public record QuickPatchDto(decimal? BasePrice, decimal? OnHandQty, decimal? CostPrice);

    public record SellingStatusDto(bool IsDirectSale, bool? IsActive);

    public record DailySoldOutDto(bool SoldOut);

    /// <summary>Đổi nhóm hàng cho nhiều hàng một lần. <c>CategoryId</c> null = bỏ khỏi nhóm («Chưa phân nhóm»).</summary>
    public record BulkCategoryDto(List<Guid>? ProductIds, Guid? CategoryId);

    /// Màn «Hàng hóa» chọn nhiều dòng → «Đổi nhóm hàng». Món chuyển sang được xếp cuối nhóm mới theo thứ tự đang có.
    [HttpPut("bulk-category")]
    [RequireModulePermission("PosProducts", ModulePermissionAction.Edit)]
    public async Task<ActionResult<AppResponse<object>>> BulkChangeCategory([FromBody] BulkCategoryDto? dto)
    {
        var ids = dto?.ProductIds?.Where(x => x != Guid.Empty).Distinct().ToList() ?? [];
        if (ids.Count == 0)
            return BadRequest(AppResponse<object>.Fail("Chưa chọn hàng nào"));
        if (ids.Count > 5000)
            return BadRequest(AppResponse<object>.Fail("Mỗi lần đổi tối đa 5000 hàng"));

        var storeId = RequiredStoreId;
        if (dto!.CategoryId is Guid catId &&
            !await dbContext.PosProductCategories.AsNoTracking()
                .AnyAsync(c => c.Id == catId && c.StoreId == storeId && c.Deleted == null))
            return BadRequest(AppResponse<object>.Fail("Không tìm thấy nhóm hàng"));

        var targets = await dbContext.PosProducts.AsNoTracking()
            .Where(p => p.StoreId == storeId && p.Deleted == null && ids.Contains(p.Id) && p.CategoryId != dto.CategoryId)
            .OrderBy(p => p.SortOrder).ThenBy(p => p.Name)
            .Select(p => p.Id)
            .ToListAsync();
        if (targets.Count == 0)
            return Ok(AppResponse<object>.Success(new { updated = 0 }));

        var nextSort = await NextProductSortOrderAsync(storeId, dto.CategoryId);
        var now = DateTime.UtcNow;
        var by = CurrentUserEmail;
        var updated = 0;
        await using var tx = dbContext.Database.IsRelational()
            ? await dbContext.Database.BeginTransactionAsync()
            : null;
        foreach (var id in targets)
        {
            var sort = nextSort++;
            updated += await dbContext.PosProducts
                .Where(p => p.Id == id && p.StoreId == storeId && p.Deleted == null)
                .ExecuteUpdateAsync(s => s
                    .SetProperty(p => p.CategoryId, dto.CategoryId)
                    .SetProperty(p => p.SortOrder, sort)
                    .SetProperty(p => p.UpdatedAt, now)
                    .SetProperty(p => p.UpdatedBy, by));
        }
        if (tx != null) await tx.CommitAsync();
        return Ok(AppResponse<object>.Success(new { updated }));
    }

    public record AppendSaleQuickNoteDto(string? Note, bool Remove = false);

    /// Thu ngân thêm / xóa ghi chú nhanh ngay trên màn bán — lưu vào món để lần sau gợi ý.
    [HttpPatch("{id:guid}/sale-quick-notes")]
    [RequireAnyActionOnModule("PosSell", ModulePermissionAction.Create, ModulePermissionAction.Edit)]
    public async Task<ActionResult<AppResponse<object>>> AppendSaleQuickNote(
        Guid id, [FromBody] AppendSaleQuickNoteDto dto)
    {
        var note = (dto.Note ?? "").Trim();
        if (note.Length == 0)
            return BadRequest(AppResponse<object>.Fail("Thiếu ghi chú"));
        if (note.Length > 80) note = note[..80];

        var storeId = RequiredStoreId;
        var entity = await dbContext.PosProducts
            .AsTracking()
            .FirstOrDefaultAsync(p => p.Id == id && p.StoreId == storeId && p.Deleted == null);
        if (entity == null)
            return NotFound(AppResponse<object>.Fail("Không tìm thấy hàng hóa"));

        var list = PosSaleQuickNotesHelper.Parse(entity.SaleQuickNotesJson);
        if (dto.Remove)
            list.RemoveAll(x => x.Equals(note, StringComparison.OrdinalIgnoreCase));
        else if (!list.Any(x => x.Equals(note, StringComparison.OrdinalIgnoreCase)))
            list.Add(note);
        entity.SaleQuickNotesJson = PosSaleQuickNotesHelper.Serialize(list);
        entity.UpdatedAt = DateTime.UtcNow;
        entity.UpdatedBy = CurrentUserEmail;
        await dbContext.SaveChangesAsync();
        return Ok(AppResponse<object>.Success(new { saleQuickNotes = list }));
    }

    [HttpPatch("{id:guid}/quick")]
    [RequireModulePermission("PosProducts", ModulePermissionAction.Edit)]
    public async Task<ActionResult<AppResponse<PosProductDto>>> QuickPatch(Guid id, [FromBody] QuickPatchDto dto)
    {
        var storeId = RequiredStoreId;
        var entity = await dbContext.PosProducts
            .AsTracking()
            .FirstOrDefaultAsync(p => p.Id == id && p.StoreId == storeId && p.Deleted == null);
        if (entity == null)
            return NotFound(AppResponse<PosProductDto>.Fail("Không tìm thấy hàng hóa"));

        // Giá bán / giá vốn sửa nhanh được cho mọi loại (dịch vụ, combo…); tồn kho chỉ hàng có theo dõi tồn.
        var tracksStock = PosProductTypeRules.TracksInventory(entity.ProductType);
        if (dto.OnHandQty.HasValue && !tracksStock)
            return BadRequest(AppResponse<PosProductDto>.Fail("Chỉ hàng hóa / NVL / topping mới sửa nhanh tồn kho"));
        if (dto.BasePrice is < 0 || dto.CostPrice is < 0)
            return BadRequest(AppResponse<PosProductDto>.Fail("Giá không được âm"));
        // Hàng có biến thể giữ tồn riêng: tồn hàng = tổng biến thể (lần bán / nhập sau tự tính lại) — sửa thẳng số hàng
        // cha thì thẻ kho ghi một dòng mà tồn bị ghi đè lại sau đó, thẻ kho lệch. Giống form sửa hàng: sửa tồn từng biến thể.
        if (dto.OnHandQty is decimal wantQty && wantQty != entity.OnHandQty &&
            !await PosVariantStockHelper.UsesSharedBaseStockAsync(dbContext, entity.Id))
            return BadRequest(AppResponse<PosProductDto>.Fail(
                "Hàng quản lý tồn theo biến thể (size / màu) — sửa tồn ở từng biến thể"));

        if (dto.BasePrice.HasValue) entity.BasePrice = dto.BasePrice.Value;
        if (dto.CostPrice.HasValue && await CanViewCostAsync())
        {
            var oldCost = entity.CostPrice;
            var newCost = dto.CostPrice.Value;
            if (oldCost != newCost)
            {
                entity.CostPrice = newCost;
                // Thẻ kho chỉ ghi đổi giá vốn cho hàng có tồn (dịch vụ / combo không có thẻ kho).
                if (tracksStock)
                    PosStockRecording.RecordCostChangeIfChanged(
                        dbContext, storeId, entity.Id, null, entity.OnHandQty,
                        oldCost, newCost, CurrentUserEmail);
            }
        }
        if (dto.OnHandQty.HasValue)
        {
            var oldQty = entity.OnHandQty;
            var newQty = dto.OnHandQty.Value;
            if (oldQty != newQty)
            {
                entity.OnHandQty = newQty;
                PosStockRecording.RecordAdjustIfChanged(
                    dbContext, storeId, entity.Id, null, oldQty, newQty, CurrentUserEmail);
            }
        }
        entity.UpdatedAt = DateTime.UtcNow;
        entity.UpdatedBy = CurrentUserEmail;
        await dbContext.SaveChangesAsync();
        await SyncBaseUnitAsync(entity);

        var result = await MapProductAsync(entity.Id, storeId);
        return Ok(AppResponse<PosProductDto>.Success(result!));
    }

    [HttpPatch("{id:guid}/selling-status")]
    [RequireModulePermission("PosProducts", ModulePermissionAction.Edit)]
    public async Task<ActionResult<AppResponse<PosProductDto>>> PatchSellingStatus(
        Guid id, [FromBody] SellingStatusDto dto)
    {
        var storeId = RequiredStoreId;
        var entity = await dbContext.PosProducts
            .AsTracking()
            .FirstOrDefaultAsync(p => p.Id == id && p.StoreId == storeId && p.Deleted == null);
        if (entity == null)
            return NotFound(AppResponse<PosProductDto>.Fail("Không tìm thấy hàng hóa"));

        entity.IsDirectSale = dto.IsDirectSale;
        if (dto.IsActive.HasValue)
            entity.IsActive = dto.IsActive.Value;
        if (entity.ProductType == Domain.Enums.PosProductType.Material)
        {
            entity.IsDirectSale = false;
            entity.IsTopping = false;
        }
        else if (entity.ProductType == Domain.Enums.PosProductType.Topping)
        {
            entity.IsDirectSale = false;
            entity.IsTopping = true;
        }
        entity.UpdatedAt = DateTime.UtcNow;
        entity.UpdatedBy = CurrentUserEmail;
        await dbContext.SaveChangesAsync();

        var result = await MapProductAsync(entity.Id, storeId);
        return Ok(AppResponse<PosProductDto>.Success(result!));
    }

    /// <summary>Thu ngân báo hết / tạm khóa món trong ngày KD — qua ngày tự mở bán lại.</summary>
    [HttpPatch("{id:guid}/daily-sold-out")]
    [RequireAnyActionOnModule("PosSell", ModulePermissionAction.Create, ModulePermissionAction.Edit)]
    public async Task<ActionResult<AppResponse<object>>> PatchDailySoldOut(
        Guid id, [FromBody] DailySoldOutDto dto)
    {
        var storeId = RequiredStoreId;
        var entity = await dbContext.PosProducts
            .AsTracking()
            .FirstOrDefaultAsync(p => p.Id == id && p.StoreId == storeId && p.Deleted == null);
        if (entity == null)
            return NotFound(AppResponse<object>.Fail("Không tìm thấy hàng hóa"));

        var bizDate = await ResolveStoreBusinessDateAsync(storeId);
        entity.DailySoldOutOn = dto.SoldOut ? bizDate.Date : null;
        entity.UpdatedAt = DateTime.UtcNow;
        entity.UpdatedBy = CurrentUserEmail;
        await dbContext.SaveChangesAsync();

        var locked = PosDailySoldOutHelper.IsLockedToday(entity.DailySoldOutOn, bizDate);
        return Ok(AppResponse<object>.Success(new { isDailySoldOut = locked }));
    }
}
