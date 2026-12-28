using System.Text.Json;
using Microsoft.EntityFrameworkCore;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Infrastructure;

namespace ZKTecoADMS.Api.Controllers;

/// <summary>
/// Tồn kho kiểu KiotViet: lưu theo đơn vị nhỏ nhất (cơ bản);
/// ĐVT quy đổi chỉ đổi cách hiển thị / nhập (× conversionRate).
/// </summary>
internal static class PosVariantStockHelper
{
    public static decimal ParseConversionRate(string? attributeJson)
    {
        if (string.IsNullOrWhiteSpace(attributeJson)) return 1;
        try
        {
            using var doc = JsonDocument.Parse(attributeJson);
            if (doc.RootElement.TryGetProperty("_conversion", out var el))
            {
                var raw = el.GetString();
                if (decimal.TryParse(raw, System.Globalization.NumberStyles.Any,
                        System.Globalization.CultureInfo.InvariantCulture, out var rate) && rate > 0)
                    return rate;
            }
        }
        catch { /* ignore */ }
        return 1;
    }

    /// <summary>Tên ĐVT / size của biến thể chỉ-đơn-vị («_unit»), null nếu không có.</summary>
    public static string? UnitNameOf(string? attributeJson)
    {
        if (string.IsNullOrWhiteSpace(attributeJson)) return null;
        try
        {
            using var doc = JsonDocument.Parse(attributeJson);
            if (doc.RootElement.ValueKind == JsonValueKind.Object &&
                doc.RootElement.TryGetProperty("_unit", out var el) &&
                el.ValueKind == JsonValueKind.String)
            {
                var s = el.GetString()?.Trim();
                return string.IsNullOrEmpty(s) ? null : s;
            }
        }
        catch { /* ignore */ }
        return null;
    }

    /// <summary>attributeJson của biến thể size / ĐVT (giống hộp «Size / đơn vị» trên app tạo).</summary>
    public static string UnitOnlyAttributeJson(string unitName, decimal conversionRate = 1) =>
        JsonSerializer.Serialize(new Dictionary<string, string>
        {
            ["_unit"] = unitName.Trim(),
            ["_conversion"] = conversionRate.ToString(System.Globalization.CultureInfo.InvariantCulture),
        });

    /// <summary>attributeJson của biến thể size / màu, cùng dạng nút «Tạo biến thể» trên app ghi.</summary>
    public static string AttributeJson(IEnumerable<(string Name, string Value)> attributes, string unitName)
    {
        var map = new Dictionary<string, string>();
        foreach (var (name, value) in attributes) map.TryAdd(name.Trim(), value.Trim());
        map["_unit"] = unitName.Trim();
        map["_conversion"] = "1";
        return JsonSerializer.Serialize(map);
    }

    /// <summary>
    /// Tên hàng đầu tiên trong <paramref name="productIds"/> có biến thể thật (size / màu) giữ tồn riêng, null nếu không có.
    /// Thành phần combo / NVL định lượng trừ thẳng tồn hàng cha; tồn cha lại được đồng bộ = tổng biến thể nên phần trừ
    /// «sống lại» ở lần đồng bộ sau.
    /// </summary>
    public static async Task<string?> FirstWithStockedVariantsAsync(
        ZKTecoDbContext db, Guid storeId, IEnumerable<Guid> productIds)
    {
        var ids = productIds.Distinct().ToList();
        if (ids.Count == 0) return null;
        var rows = await db.PosProductVariants.AsNoTracking()
            .Where(v => ids.Contains(v.ProductId) && v.StoreId == storeId && v.Deleted == null && v.IsActive)
            .Select(v => new { v.ProductId, v.AttributeJson, Name = v.Product != null ? v.Product.Name : "" })
            .ToListAsync();
        return rows.FirstOrDefault(r => !IsUnitOnlyVariant(r.AttributeJson))?.Name;
    }

    public static bool IsUnitOnlyVariant(string? attributeJson)
    {
        if (string.IsNullOrWhiteSpace(attributeJson)) return false;
        try
        {
            using var doc = JsonDocument.Parse(attributeJson);
            if (!doc.RootElement.TryGetProperty("_unit", out var unitEl)) return false;
            if (string.IsNullOrWhiteSpace(unitEl.GetString())) return false;
            foreach (var prop in doc.RootElement.EnumerateObject())
            {
                if (prop.Name.StartsWith('_')) continue;
                if (!string.IsNullOrWhiteSpace(prop.Value.GetString())) return false;
            }
            return true;
        }
        catch
        {
            return false;
        }
    }

    public static decimal ToBaseQty(decimal qtyInUnit, decimal conversionRate) =>
        qtyInUnit * (conversionRate > 0 ? conversionRate : 1);

    public static decimal ToDisplayQty(decimal baseQty, decimal conversionRate) =>
        conversionRate > 0 ? baseQty / conversionRate : baseQty;

    public static decimal ResolveVariantDisplayQty(
        decimal productBaseQty, string? attributeJson, decimal storedVariantQty)
    {
        if (!IsUnitOnlyVariant(attributeJson)) return storedVariantQty;
        return ToDisplayQty(productBaseQty, ParseConversionRate(attributeJson));
    }

    public static async Task<bool> UsesSharedBaseStockAsync(ZKTecoDbContext db, Guid productId)
    {
        var jsonList = await db.PosProductVariants.AsNoTracking()
            .Where(v => v.ProductId == productId && v.Deleted == null && v.IsActive)
            .Select(v => v.AttributeJson)
            .ToListAsync();
        if (jsonList.Count == 0) return true;
        return jsonList.All(IsUnitOnlyVariant);
    }

    public static decimal ApplyStockDelta(
        PosProduct product,
        PosProductVariant? variant,
        decimal qtyInUnit,
        bool add)
    {
        if (variant != null && IsUnitOnlyVariant(variant.AttributeJson))
        {
            var baseDelta = ToBaseQty(qtyInUnit, ParseConversionRate(variant.AttributeJson));
            product.OnHandQty += add ? baseDelta : -baseDelta;
            return product.OnHandQty;
        }

        if (variant != null)
        {
            variant.OnHandQty += add ? qtyInUnit : -qtyInUnit;
            return variant.OnHandQty;
        }

        product.OnHandQty += add ? qtyInUnit : -qtyInUnit;
        return product.OnHandQty;
    }

    public static decimal StockDeltaInBase(PosProductVariant? variant, decimal qtyInUnit)
    {
        if (variant != null && IsUnitOnlyVariant(variant.AttributeJson))
            return ToBaseQty(qtyInUnit, ParseConversionRate(variant.AttributeJson));
        return qtyInUnit;
    }

    /// <summary>
    /// Ngược của StockDeltaInBase — quy đổi QtyChange đã lưu ở đơn vị cơ bản (do StockDeltaInBase
    /// tạo ra khi ghi PosStockTransaction) trở lại đơn vị bán (ĐVT quy đổi), để so sánh/hiển thị
    /// đúng với PosSaleOrderLine.Qty (luôn lưu theo ĐVT bán, không phải đơn vị cơ bản).
    /// Thiếu bước quy đổi này khiến "đã trả" hiển thị sai (VD: bán 3 Thùng, trả 2 Thùng nhưng
    /// hiển thị 5 nếu 1 Thùng = 2.5 đơn vị cơ bản).
    /// </summary>
    public static decimal ToSaleUnitQty(decimal baseQtyChange, string? variantAttributeJson)
    {
        if (!IsUnitOnlyVariant(variantAttributeJson)) return baseQtyChange;
        return ToDisplayQty(baseQtyChange, ParseConversionRate(variantAttributeJson));
    }

    public static bool TryApplyVariantStockEdit(
        ZKTecoDbContext db,
        Guid storeId,
        Guid productId,
        PosProductVariant entity,
        decimal newQtyInUnit,
        string? createdBy)
    {
        if (entity.Product == null) return false;

        if (IsUnitOnlyVariant(entity.AttributeJson))
        {
            var oldBase = entity.Product.OnHandQty;
            var newBase = ToBaseQty(newQtyInUnit, ParseConversionRate(entity.AttributeJson));
            if (oldBase == newBase) return false;
            entity.Product.OnHandQty = newBase;
            PosStockRecording.RecordAdjustIfChanged(
                db, storeId, productId, entity.Id, oldBase, newBase, createdBy);
            return true;
        }

        var oldQty = entity.OnHandQty;
        if (oldQty == newQtyInUnit) return false;
        entity.OnHandQty = newQtyInUnit;
        PosStockRecording.RecordAdjustIfChanged(
            db, storeId, productId, entity.Id, oldQty, newQtyInUnit, createdBy);
        return true;
    }

    /// <summary>Tồn hàng cha + từng biến thể trong CSDL (chưa tính thay đổi đang giữ trong DbContext).</summary>
    internal sealed record VariantStockSnapshot(
        Guid ProductId,
        decimal ParentQty,
        Dictionary<Guid, (bool Active, bool Real, decimal Qty)> Variants)
    {
        /// <summary>Tồn hàng cha đang = tổng biến thể giữ tồn riêng (có ít nhất một biến thể thuộc tính đang bán).</summary>
        public bool DerivedFromVariants => Variants.Values.Any(v => v.Active && v.Real);
    }

    /// <summary>Chụp tồn hàng cha + biến thể từ CSDL — gọi trước SaveChanges của thao tác thêm / xóa / bật lại biến thể.</summary>
    public static async Task<VariantStockSnapshot> CaptureVariantStockAsync(ZKTecoDbContext db, Guid productId)
    {
        var parent = await db.PosProducts.AsNoTracking().IgnoreQueryFilters()
            .Where(p => p.Id == productId)
            .Select(p => (decimal?)p.OnHandQty)
            .FirstOrDefaultAsync() ?? 0m;
        var rows = await db.PosProductVariants.AsNoTracking().IgnoreQueryFilters()
            .Where(v => v.ProductId == productId)
            .Select(v => new { v.Id, v.IsActive, v.Deleted, v.AttributeJson, v.OnHandQty })
            .ToListAsync();
        return new VariantStockSnapshot(productId, parent, rows.ToDictionary(
            v => v.Id,
            v => (v.Deleted == null && v.IsActive, !IsUnitOnlyVariant(v.AttributeJson), v.OnHandQty)));
    }

    /// <summary>
    /// Biến thể vào / rời tổng tồn hàng cha (tạo biến thể có tồn, xóa / ngừng, bật lại, chuyển hàng sang quản lý theo
    /// biến thể) → ghi thẻ kho cho phần tồn hàng cha thay đổi mà chưa có dòng thẻ kho nào giải thích, rồi đặt tồn hàng cha
    /// = tổng biến thể ngay trong lượt lưu này (để interceptor chi nhánh thấy thẻ kho và chênh lệch tồn cùng lúc).
    /// Quy ước như bán / nhập biến thể: mỗi biến động biến thể là MỘT dòng có VariantId (không ghi thêm dòng hàng cha).
    /// Gọi trước SaveChanges, sau khi đã sửa biến thể (đang theo dõi) và ghi các dòng sửa tồn tay.
    /// Hàng không còn biến thể giữ tồn riêng → tồn hàng cha giữ nguyên (như SyncParentStockFromVariantsAsync), không ghi gì.
    /// </summary>
    public static async Task RecordVariantMembershipAsync(
        ZKTecoDbContext db, Guid storeId, VariantStockSnapshot before, string? createdBy, string removedReason = "Xóa biến thể")
    {
        var pid = before.ProductId;
        var tracked = db.ChangeTracker.Entries<PosProductVariant>()
            .Where(e => e.Entity.ProductId == pid && e.State != EntityState.Detached)
            .ToList();
        var after = new Dictionary<Guid, (bool Active, bool Real, decimal Qty, PosProductVariant? Entity)>();
        foreach (var (id, b) in before.Variants)
            after[id] = (b.Active, b.Real, b.Qty, null);
        foreach (var e in tracked)
        {
            var v = e.Entity;
            after[v.Id] = (e.State != EntityState.Deleted && v.Deleted == null && v.IsActive,
                !IsUnitOnlyVariant(v.AttributeJson), v.OnHandQty, v);
        }
        if (!after.Values.Any(a => a.Active && a.Real)) return;

        var product = await db.PosProducts.AsTracking().FirstOrDefaultAsync(p => p.Id == pid);
        if (product == null) return;

        var pending = db.ChangeTracker.Entries<PosStockTransaction>()
            .Where(e => e.State == EntityState.Added && e.Entity.ProductId == pid)
            .Select(e => e.Entity)
            .ToList();
        var derivedBefore = before.DerivedFromVariants;
        decimal explained = pending.Sum(t => t.QtyChange);
        decimal parentAfter = 0;

        foreach (var (id, a) in after)
        {
            before.Variants.TryGetValue(id, out var b);
            var existed = before.Variants.ContainsKey(id);
            var contribBefore = existed && derivedBefore && b.Active && b.Real ? b.Qty : 0;
            var contribAfter = a.Active && a.Real ? a.Qty : 0;
            parentAfter += contribAfter;
            if (!a.Real && !(existed && b.Real)) continue; // size / ĐVT dùng chung tồn hàng cha
            if (!a.Active && !(existed && b.Active)) continue; // đã ngừng từ trước — không thuộc tổng tồn hàng

            var unexplained = contribAfter - contribBefore - pending.Where(t => t.VariantId == id).Sum(t => t.QtyChange);
            if (unexplained == 0) continue;

            var name = a.Entity?.Name ?? "";
            var cost = a.Entity != null ? PosStockRecording.VariantCost(product, a.Entity) : product.CostPrice;
            if (!existed)
            {
                PosStockRecording.RecordOpening(db, storeId, pid, id, unexplained, cost, createdBy,
                    $"Tồn đầu kỳ khi tạo biến thể «{name}»", a.Qty);
            }
            else if (b.Active && !a.Active)
            {
                // Biến thể bị XÓA: tồn của nó về 0 luôn (thẻ kho biến thể = 0, tồn chi nhánh của biến thể cũng trừ theo
                // các dòng tách chi nhánh). Chỉ ngừng bán (chưa xóa) thì giữ số để bật lại được.
                var deleted = a.Entity is { Deleted: not null };
                if (deleted) a.Entity!.OnHandQty = 0;
                await PosStockRecording.RecordSplitByBranchAsync(db, storeId, pid, id, unexplained,
                    deleted ? 0 : a.Qty, cost, $"{removedReason} «{name}»", createdBy);
            }
            else if (!b.Active && a.Active)
            {
                await PosStockRecording.RecordSplitByBranchAsync(db, storeId, pid, id, unexplained, a.Qty, cost,
                    $"Bật lại biến thể «{name}»", createdBy);
            }
            else
            {
                PosStockRecording.RecordAdjustIfChanged(db, storeId, pid, id, a.Qty - unexplained, a.Qty, createdBy,
                    $"Đồng bộ tồn biến thể «{name}» vào tồn hàng", cost);
            }
            explained += unexplained;
        }

        // Phần còn lại: hàng chuyển từ tồn chung sang quản lý theo biến thể (tồn cũ của hàng được thay bằng tổng
        // biến thể) hoặc tồn hàng cha cũ lệch tổng biến thể.
        var residual = parentAfter - before.ParentQty - explained;
        if (residual != 0)
            PosStockRecording.RecordOpening(db, storeId, pid, null, residual, product.CostPrice, createdBy,
                derivedBefore
                    ? "Đồng bộ tồn hàng = tổng tồn các biến thể"
                    : "Chuyển sang quản lý tồn theo biến thể (tồn hàng = tổng tồn các biến thể)",
                parentAfter);

        if (product.OnHandQty != parentAfter)
        {
            product.OnHandQty = parentAfter;
            product.UpdatedAt = DateTime.UtcNow;
        }
    }

    public static async Task SyncParentStockFromVariantsAsync(ZKTecoDbContext db, PosProduct product)
    {
        if (await UsesSharedBaseStockAsync(db, product.Id))
            return;

        var tracked = await db.PosProducts.AsTracking()
            .FirstOrDefaultAsync(p => p.Id == product.Id && p.Deleted == null);
        if (tracked == null) return;

        // Cộng theo giá trị ĐANG GIỮ trong DbContext (biến thể vừa trừ / cộng chưa lưu) — trước đây SumAsync đọc DB
        // nên tồn hàng cha luôn chậm một bước (bán 2M + 1L mà cha vẫn 20).
        var fromDb = await db.PosProductVariants.AsTracking()
            .Where(v => v.ProductId == product.Id)
            .ToListAsync();
        var variants = fromDb
            .Concat(db.PosProductVariants.Local.Where(v => v.ProductId == product.Id))
            .DistinctBy(v => v.Id)
            .Where(v => v.Deleted == null && v.IsActive)
            .ToList();
        if (variants.Count == 0) return;

        tracked.OnHandQty = variants.Sum(v => v.OnHandQty);
        tracked.BasePrice = variants.Min(v => v.BasePrice);
        tracked.UpdatedAt = DateTime.UtcNow;
        // Trong transaction (bán / trả / nhập / kiểm kho) nơi gọi tự lưu trước khi commit — lưu giữa chừng ở đây
        // làm vỡ khóa ngoại khi đơn bán mới chưa được thêm (bán thẳng hàng có size / màu lỗi 500).
        if (db.Database.CurrentTransaction == null)
            await db.SaveChangesAsync();
    }
}
