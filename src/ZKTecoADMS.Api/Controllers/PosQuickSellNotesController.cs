using Microsoft.AspNetCore.Authorization;
using Microsoft.AspNetCore.Mvc;
using Microsoft.EntityFrameworkCore;
using ZKTecoADMS.Api.Authorization;
using ZKTecoADMS.Api.Controllers.Base;
using ZKTecoADMS.Application.Constants;
using ZKTecoADMS.Application.Models;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Infrastructure;

namespace ZKTecoADMS.Api.Controllers;

/// <summary>
/// Sổ tay bán hàng nhanh — mỗi mục là một tên chung kèm danh sách món + số lượng.
/// Thu ngân bấm một mục là cả danh sách vào giỏ (mỗi món một dòng riêng).
/// </summary>
[ApiController]
[Route("api/pos/quick-sell-notes")]
[Authorize]
public class PosQuickSellNotesController(ZKTecoDbContext dbContext) : AuthenticatedControllerBase
{
    public record QuickSellNoteItemDto(
        Guid Id,
        Guid ProductId,
        string ProductName,
        decimal Qty,
        decimal Price,
        int SortOrder,
        Guid? VariantId = null,
        Guid? UnitId = null,
        string? VariantName = null,
        string? UnitName = null);

    public record QuickSellNoteDto(
        Guid Id,
        string Name,
        string? Description,
        int SortOrder,
        List<QuickSellNoteItemDto> Items);

    public record QuickSellNoteItemInput(
        Guid ProductId, decimal? Qty = null, int SortOrder = 0, Guid? VariantId = null, Guid? UnitId = null);

    const int MaxNameLength = 200;
    const int MaxDescriptionLength = 500;
    const int MaxItems = 100;
    const decimal MaxQty = 9999;

    /// <summary>Món còn bán trên màn bán (cùng điều kiện danh mục bán): đã xóa, ngừng kinh doanh, nguyên liệu không
    /// bán trực tiếp, topping lẻ → không hiện trong sổ và không lưu vào sổ.</summary>
    static IQueryable<PosQuickSellNoteItem> Sellable(IQueryable<PosQuickSellNoteItem> q) =>
        q.Where(i => i.Product != null && i.Product.Deleted == null && i.Product.IsActive
                     && i.Product.IsDirectSale && !i.Product.IsTopping);

    string? Validate(QuickSellNoteUpsertDto dto, string name)
    {
        if (string.IsNullOrEmpty(name)) return "Tên sổ tay bắt buộc";
        if (name.Length > MaxNameLength) return $"Tên sổ tay tối đa {MaxNameLength} ký tự";
        if ((dto.Description ?? "").Trim().Length > MaxDescriptionLength)
            return $"Ghi chú tối đa {MaxDescriptionLength} ký tự";
        if (dto.Items is { Count: > MaxItems }) return $"Một mục sổ tay tối đa {MaxItems} món";
        if (dto.Items?.Any(i => i.Qty is > MaxQty) == true) return $"Số lượng mỗi món tối đa {MaxQty:0}";
        return null;
    }

    public record QuickSellNoteUpsertDto(
        string Name,
        string? Description = null,
        int SortOrder = 0,
        List<QuickSellNoteItemInput>? Items = null);

    [HttpGet]
    [RequireModulePermission("PosSell", ModulePermissionAction.View)]
    public async Task<ActionResult<AppResponse<List<QuickSellNoteDto>>>> List()
    {
        var storeId = RequiredStoreId;
        var notes = await dbContext.PosQuickSellNotes.AsNoTracking()
            .Where(n => n.StoreId == storeId && n.Deleted == null && n.IsActive)
            .OrderBy(n => n.SortOrder).ThenBy(n => n.Name)
            .ToListAsync();
        if (notes.Count == 0)
            return Ok(AppResponse<List<QuickSellNoteDto>>.Success([]));

        var noteIds = notes.Select(n => n.Id).ToList();
        // Món đã xóa / ngừng bán thì bỏ qua — sổ tay cũ không làm hỏng màn bán.
        var items = await Sellable(dbContext.PosQuickSellNoteItems.AsNoTracking()
                .Include(i => i.Product)
                .Where(i => noteIds.Contains(i.NoteId) && i.StoreId == storeId &&
                            i.Deleted == null && i.IsActive))
            .OrderBy(i => i.SortOrder)
            .ToListAsync();
        var names = await OptionNamesAsync(storeId, items);
        var byNote = items.Where(names.Keep).GroupBy(i => i.NoteId).ToDictionary(g => g.Key, g => g.ToList());

        var result = notes.Select(n => MapNote(n, byNote.GetValueOrDefault(n.Id) ?? [], names)).ToList();
        return Ok(AppResponse<List<QuickSellNoteDto>>.Success(result));
    }

    [HttpPost]
    [RequireModulePermission("PosSell", ModulePermissionAction.Create)]
    public async Task<ActionResult<AppResponse<QuickSellNoteDto>>> Create(
        [FromBody] QuickSellNoteUpsertDto dto)
    {
        var storeId = RequiredStoreId;
        var name = (dto.Name ?? "").Trim();
        if (Validate(dto, name) is { } invalid)
            return BadRequest(AppResponse<QuickSellNoteDto>.Fail(invalid));

        var entity = new PosQuickSellNote
        {
            Id = Guid.NewGuid(),
            StoreId = storeId,
            Name = name,
            Description = Trimmed(dto.Description),
            SortOrder = dto.SortOrder,
            IsActive = true,
            CreatedBy = CurrentUserEmail,
        };
        dbContext.PosQuickSellNotes.Add(entity);
        await dbContext.SaveChangesAsync();
        await SyncItemsAsync(storeId, entity.Id, dto.Items);
        return Ok(AppResponse<QuickSellNoteDto>.Success(await LoadNoteAsync(storeId, entity.Id)));
    }

    [HttpPut("{id:guid}")]
    [RequireModulePermission("PosSell", ModulePermissionAction.Edit)]
    public async Task<ActionResult<AppResponse<QuickSellNoteDto>>> Update(
        Guid id, [FromBody] QuickSellNoteUpsertDto dto)
    {
        var storeId = RequiredStoreId;
        // Context mặc định NoTracking — sửa entity phải AsTracking thì SaveChanges mới ghi.
        var entity = await dbContext.PosQuickSellNotes.AsTracking()
            .FirstOrDefaultAsync(n => n.Id == id && n.StoreId == storeId && n.Deleted == null);
        if (entity == null)
            return NotFound(AppResponse<QuickSellNoteDto>.Fail("Không tìm thấy sổ tay"));

        var name = (dto.Name ?? "").Trim();
        if (Validate(dto, name) is { } invalid)
            return BadRequest(AppResponse<QuickSellNoteDto>.Fail(invalid));

        entity.Name = name;
        entity.Description = Trimmed(dto.Description);
        entity.SortOrder = dto.SortOrder;
        entity.UpdatedAt = DateTime.UtcNow;
        entity.UpdatedBy = CurrentUserEmail;
        await dbContext.SaveChangesAsync();
        await SyncItemsAsync(storeId, entity.Id, dto.Items);
        return Ok(AppResponse<QuickSellNoteDto>.Success(await LoadNoteAsync(storeId, entity.Id)));
    }

    [HttpDelete("{id:guid}")]
    [RequireModulePermission("PosSell", ModulePermissionAction.Delete)]
    public async Task<ActionResult<AppResponse<object>>> Delete(Guid id)
    {
        var storeId = RequiredStoreId;
        var entity = await dbContext.PosQuickSellNotes.AsTracking()
            .FirstOrDefaultAsync(n => n.Id == id && n.StoreId == storeId && n.Deleted == null);
        if (entity == null)
            return NotFound(AppResponse<object>.Fail("Không tìm thấy sổ tay"));

        var now = DateTime.UtcNow;
        entity.Deleted = now;
        entity.DeletedBy = CurrentUserEmail;
        entity.IsActive = false;

        var items = await dbContext.PosQuickSellNoteItems.AsTracking()
            .Where(i => i.NoteId == id && i.StoreId == storeId && i.Deleted == null)
            .ToListAsync();
        foreach (var i in items)
        {
            i.Deleted = now;
            i.DeletedBy = CurrentUserEmail;
            i.IsActive = false;
        }

        await dbContext.SaveChangesAsync();
        return Ok(AppResponse<object>.Success(new { id }));
    }

    private static string? Trimmed(string? s)
    {
        var t = (s ?? "").Trim();
        return t.Length == 0 ? null : t;
    }

    /// <summary>Tên loại hàng / đơn vị của các món; loại / đơn vị đã xóa thì bỏ món đó (không thêm nhầm loại khác).</summary>
    sealed record OptionNames(Dictionary<Guid, string> Variants, Dictionary<Guid, string> Units)
    {
        public bool Keep(PosQuickSellNoteItem i) =>
            (i.VariantId is not Guid v || Variants.ContainsKey(v)) && (i.UnitId is not Guid u || Units.ContainsKey(u));
    }

    async Task<OptionNames> OptionNamesAsync(Guid storeId, IReadOnlyCollection<PosQuickSellNoteItem> items)
    {
        var variantIds = items.Where(i => i.VariantId.HasValue).Select(i => i.VariantId!.Value).Distinct().ToList();
        var unitIds = items.Where(i => i.UnitId.HasValue).Select(i => i.UnitId!.Value).Distinct().ToList();
        var variants = variantIds.Count == 0
            ? []
            : await dbContext.PosProductVariants.AsNoTracking()
                .Where(v => variantIds.Contains(v.Id) && v.StoreId == storeId && v.Deleted == null && v.IsActive)
                .ToDictionaryAsync(v => v.Id, v => v.Name);
        var units = unitIds.Count == 0
            ? []
            : await dbContext.PosProductUnits.AsNoTracking()
                .Where(u => unitIds.Contains(u.Id) && u.StoreId == storeId && u.Deleted == null && u.IsActive)
                .ToDictionaryAsync(u => u.Id, u => u.UnitName);
        return new(variants, units);
    }

    private static QuickSellNoteDto MapNote(PosQuickSellNote n, List<PosQuickSellNoteItem> items, OptionNames names) =>
        new(
            n.Id,
            n.Name,
            n.Description,
            n.SortOrder,
            items.Select(i => new QuickSellNoteItemDto(
                i.Id,
                i.ProductId,
                i.Product?.Name ?? "",
                i.Qty,
                i.Product?.BasePrice ?? 0,
                i.SortOrder,
                i.VariantId,
                i.UnitId,
                i.VariantId is Guid v ? names.Variants.GetValueOrDefault(v) : null,
                i.UnitId is Guid u ? names.Units.GetValueOrDefault(u) : null)).ToList());

    private async Task<QuickSellNoteDto> LoadNoteAsync(Guid storeId, Guid noteId)
    {
        var note = await dbContext.PosQuickSellNotes.AsNoTracking()
            .FirstAsync(n => n.Id == noteId && n.StoreId == storeId);
        var items = await Sellable(dbContext.PosQuickSellNoteItems.AsNoTracking()
                .Include(i => i.Product)
                .Where(i => i.NoteId == noteId && i.StoreId == storeId &&
                            i.Deleted == null && i.IsActive))
            .OrderBy(i => i.SortOrder)
            .ToListAsync();
        var names = await OptionNamesAsync(storeId, items);
        return MapNote(note, items.Where(names.Keep).ToList(), names);
    }

    private async Task SyncItemsAsync(Guid storeId, Guid noteId, List<QuickSellNoteItemInput>? items)
    {
        var existing = await dbContext.PosQuickSellNoteItems.AsTracking()
            .Where(i => i.NoteId == noteId && i.StoreId == storeId && i.Deleted == null)
            .ToListAsync();

        if (items == null || items.Count == 0)
        {
            foreach (var e in existing)
            {
                e.Deleted = DateTime.UtcNow;
                e.DeletedBy = CurrentUserEmail;
                e.IsActive = false;
            }
            if (existing.Count > 0) await dbContext.SaveChangesAsync();
            return;
        }

        var wantIds = items.Select(i => i.ProductId).Distinct().ToList();
        // Chỉ nhận món đang bán được — trước đây lưu được cả nguyên liệu / topping lẻ / món ngừng kinh doanh.
        var validSet = (await dbContext.PosProducts.AsNoTracking()
            .Where(p => wantIds.Contains(p.Id) && p.StoreId == storeId && p.Deleted == null
                        && p.IsActive && p.IsDirectSale && !p.IsTopping)
            .Select(p => p.Id)
            .ToListAsync()).ToHashSet();
        var wantVariants = items.Where(i => i.VariantId.HasValue).Select(i => i.VariantId!.Value).Distinct().ToList();
        var variantOwner = wantVariants.Count == 0
            ? []
            : await dbContext.PosProductVariants.AsNoTracking()
                .Where(v => wantVariants.Contains(v.Id) && v.StoreId == storeId && v.Deleted == null)
                .ToDictionaryAsync(v => v.Id, v => v.ProductId);
        var wantUnits = items.Where(i => i.UnitId.HasValue).Select(i => i.UnitId!.Value).Distinct().ToList();
        var unitOwner = wantUnits.Count == 0
            ? []
            : await dbContext.PosProductUnits.AsNoTracking()
                .Where(u => wantUnits.Contains(u.Id) && u.StoreId == storeId && u.Deleted == null)
                .ToDictionaryAsync(u => u.Id, u => u.ProductId);

        static (Guid, Guid?, Guid?) K(Guid p, Guid? v, Guid? u) => (p, v, u);
        var keep = new HashSet<(Guid, Guid?, Guid?)>();
        var sort = 0;
        foreach (var input in items)
        {
            if (!validSet.Contains(input.ProductId)) continue;
            // Loại hàng / đơn vị không thuộc món này thì bỏ (về mặc định), không lưu id lạ.
            var variantId = input.VariantId is Guid v && variantOwner.GetValueOrDefault(v) == input.ProductId ? v : (Guid?)null;
            var unitId = input.UnitId is Guid u && unitOwner.GetValueOrDefault(u) == input.ProductId ? u : (Guid?)null;
            // Cùng món + loại + đơn vị gửi 2 lần: giữ dòng đầu, không tạo dòng trùng.
            if (!keep.Add(K(input.ProductId, variantId, unitId))) continue;
            var qty = input.Qty is > 0 ? Math.Min(input.Qty.Value, MaxQty) : 1;
            var order = input.SortOrder != 0 ? input.SortOrder : sort;
            var row = existing.FirstOrDefault(e =>
                e.ProductId == input.ProductId && e.VariantId == variantId && e.UnitId == unitId);
            if (row == null)
            {
                dbContext.PosQuickSellNoteItems.Add(new PosQuickSellNoteItem
                {
                    Id = Guid.NewGuid(),
                    StoreId = storeId,
                    NoteId = noteId,
                    ProductId = input.ProductId,
                    VariantId = variantId,
                    UnitId = unitId,
                    Qty = qty,
                    SortOrder = order,
                    IsActive = true,
                    CreatedBy = CurrentUserEmail,
                });
            }
            else
            {
                row.Qty = qty;
                row.SortOrder = order;
                row.IsActive = true;
                row.UpdatedAt = DateTime.UtcNow;
                row.UpdatedBy = CurrentUserEmail;
            }
            sort++;
        }

        foreach (var e in existing.Where(e => !keep.Contains(K(e.ProductId, e.VariantId, e.UnitId))))
        {
            e.Deleted = DateTime.UtcNow;
            e.DeletedBy = CurrentUserEmail;
            e.IsActive = false;
        }

        await dbContext.SaveChangesAsync();
    }
}
