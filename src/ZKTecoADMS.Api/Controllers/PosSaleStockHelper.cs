using Microsoft.EntityFrameworkCore;
using ZKTecoADMS.Application.Helpers;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Domain.Enums;
using ZKTecoADMS.Infrastructure;

namespace ZKTecoADMS.Api.Controllers;

internal sealed class SaleStockPlan
{
    public Dictionary<Guid, PosProduct> Products { get; init; } = [];
    public Dictionary<Guid, PosProductVariant> Variants { get; init; } = [];
    public Dictionary<Guid, List<PosProductComboLine>> ComboLinesMap { get; init; } = [];
    public Dictionary<Guid, List<PosProductRecipeLine>> RecipeLinesMap { get; init; } = [];
    public HashSet<Guid> ProductsNeedingVariantSync { get; } = [];
    /// <summary>Cửa hàng cho bán âm kho — trừ lô FEFO được phép thiếu.</summary>
    public bool AllowNegativeStock { get; init; }
}

internal static class PosSaleStockHelper
{
    /// <summary>
    /// Câu báo khi dòng đơn trỏ tới hàng đã xóa / không thuộc cửa hàng. Trước đây trả «Hàng hóa không hợp lệ: {guid}»
    /// — thu ngân không biết món nào. Dữ liệu cũ: hàng bị xóa lúc còn nằm trên phòng đang mở (nay đã chặn ở DeleteProduct).
    /// </summary>
    /// <summary>
    /// Hàng đã bị xóa nhưng dòng của nó CÓ SẴN trên đơn tạm từ trước (dữ liệu trước khi chặn xóa hàng đang trên đơn
    /// mở, 11/12/2026): nạp lại để lưu / thanh toán đơn đó được. Trước đây mọi lần lưu phòng đó trả 400
    /// «Hàng hóa không hợp lệ» (232 lần / ngày ở một quán karaoke) — thu ngân không thêm món, không tính tiền được.
    /// Món MỚI của hàng đã xóa vẫn bị chặn (không nằm trong <paramref name="keepIds"/>).
    /// </summary>
    internal static async Task AddDeletedPriorProductsAsync(
        ZKTecoDbContext db, Guid storeId, IEnumerable<Guid> wanted, IReadOnlyCollection<Guid>? keepIds,
        Dictionary<Guid, PosProduct> products, bool tracking)
    {
        if (keepIds == null || keepIds.Count == 0) return;
        var missing = wanted.Where(id => !products.ContainsKey(id) && keepIds.Contains(id)).Distinct().ToList();
        if (missing.Count == 0) return;
        var q = db.PosProducts.IgnoreQueryFilters()
            .Where(p => missing.Contains(p.Id) && p.StoreId == storeId);
        var extra = tracking ? await q.AsTracking().ToListAsync() : await q.AsNoTracking().ToListAsync();
        foreach (var p in extra) products[p.Id] = p;
    }

    internal static async Task<string> InvalidLineProductMessageAsync(ZKTecoDbContext db, Guid storeId, Guid productId)
    {
        var p = await db.PosProducts.IgnoreQueryFilters().AsNoTracking()
            .Where(x => x.Id == productId && x.StoreId == storeId)
            .Select(x => new { x.Name, x.Deleted })
            .FirstOrDefaultAsync();
        if (p == null) return $"Hàng hóa không hợp lệ: {productId}";
        return p.Deleted != null
            ? $"«{p.Name}» đã bị xóa khỏi danh mục hàng hóa — bỏ món này khỏi đơn rồi chọn lại món khác"
            : $"«{p.Name}» không bán được (đã ngừng kinh doanh) — bỏ món này khỏi đơn";
    }

    public static string CancelReturnNotePrefix(string orderNo) => $"Hủy đơn: {orderNo}";

    /// <summary>Mở rộng dòng bán + topping (trừ = qty dòng × qty topping).</summary>
    public static List<(Guid ProductId, decimal Qty, Guid? VariantId, Guid? UnitId)> ExpandStockInputsWithToppings(
        IEnumerable<(Guid ProductId, decimal Qty, Guid? VariantId, Guid? UnitId, string? ToppingsJson)> lines)
    {
        var result = new List<(Guid ProductId, decimal Qty, Guid? VariantId, Guid? UnitId)>();
        foreach (var l in lines)
        {
            result.Add((l.ProductId, l.Qty, l.VariantId, l.UnitId));
            foreach (var pick in ParseToppingPicks(l.ToppingsJson))
                result.Add((pick.ProductId, l.Qty * pick.Qty, null, null));
        }
        return result;
    }

    /// <summary>
    /// Định lượng dùng khi bán [productId] ở size [variantId] / đơn vị bán [unitId] (size khai bằng đơn vị «L»):
    /// dòng khai riêng cho biến thể, rồi cho đơn vị; chưa khai riêng → dòng «mọi size» (VariantId, UnitId null).
    /// Rỗng = món không trừ NVL.
    /// </summary>
    public static List<PosProductRecipeLine> RecipeFor(
        IReadOnlyDictionary<Guid, List<PosProductRecipeLine>> map, Guid productId, Guid? variantId, Guid? unitId = null)
    {
        if (!map.TryGetValue(productId, out var all) || all.Count == 0) return [];
        if (variantId.HasValue)
        {
            var own = all.Where(l => l.VariantId == variantId).ToList();
            if (own.Count > 0) return own;
        }
        if (unitId.HasValue)
        {
            var own = all.Where(l => l.UnitId == unitId).ToList();
            if (own.Count > 0) return own;
        }
        return all.Where(l => l.VariantId == null && l.UnitId == null).ToList();
    }

    /// <summary>
    /// Định lượng «mọi size» của thành phần combo (combo không chọn size / đơn vị cho thành phần). Rỗng = thành phần
    /// trừ tồn của chính nó (nếu có quản lý tồn).
    /// </summary>
    public static List<PosProductRecipeLine> ComboComponentRecipe(
        IReadOnlyDictionary<Guid, List<PosProductRecipeLine>> map, PosProduct component) =>
        PosProductTypeRules.AllowsRecipe(component.ProductType) ? RecipeFor(map, component.Id, null) : [];

    /// <summary>Hàng bị trừ kho khi bán 1 combo. <paramref name="FromRecipe"/>: nguyên liệu của thành phần chế biến.</summary>
    public record ComboStockNeed(Guid ProductId, string Name, PosProductType Type, decimal Qty, decimal OnHandQty, bool FromRecipe);

    /// <summary>
    /// Bán 1 combo trừ kho những gì (khớp bước kiểm tồn lúc thanh toán): thành phần tự giữ tồn, còn thành phần có định
    /// lượng thì trừ nguyên liệu của nó; cùng một hàng thì cộng dồn. Combo chỉ gồm dịch vụ → không có dòng nào.
    /// </summary>
    public static async Task<Dictionary<Guid, List<ComboStockNeed>>> ComboStockNeedsAsync(
        ZKTecoDbContext db, IReadOnlyCollection<Guid> comboIds)
    {
        if (comboIds.Count == 0) return [];
        var parts = await db.PosProductComboLines.AsNoTracking()
            .Where(x => comboIds.Contains(x.ComboProductId) && x.Deleted == null && x.ComponentProduct != null)
            .Select(x => new
            {
                x.ComboProductId, x.ComponentProductId, x.Qty, x.ComponentProduct!.Name, x.ComponentProduct.ProductType,
                x.ComponentProduct.ToppingTrackStock, x.ComponentProduct.OnHandQty,
            })
            .ToListAsync();
        var partIds = parts.Where(x => PosProductTypeRules.AllowsRecipe(x.ProductType))
            .Select(x => x.ComponentProductId).Distinct().ToList();
        var recipes = partIds.Count == 0
            ? []
            : await db.PosProductRecipeLines.AsNoTracking()
                .Where(x => partIds.Contains(x.ParentProductId) && x.Deleted == null
                            && x.VariantId == null && x.UnitId == null && x.ComponentProduct != null)
                .Select(x => new
                {
                    x.ParentProductId, x.ComponentProductId, x.Qty, x.ComponentProduct!.Name, x.ComponentProduct.ProductType,
                    x.ComponentProduct.OnHandQty,
                })
                .ToListAsync();
        var recipeOf = recipes.ToLookup(x => x.ParentProductId);
        return parts.GroupBy(x => x.ComboProductId).ToDictionary(g => g.Key, g => g
            .SelectMany(x => recipeOf[x.ComponentProductId].Any()
                ? recipeOf[x.ComponentProductId].Select(r =>
                    new ComboStockNeed(r.ComponentProductId, r.Name, r.ProductType, r.Qty * x.Qty, r.OnHandQty, true))
                : new PosProduct { ProductType = x.ProductType, ToppingTrackStock = x.ToppingTrackStock }.TracksOwnStock()
                    ? [new ComboStockNeed(x.ComponentProductId, x.Name, x.ProductType, x.Qty, x.OnHandQty, false)]
                    : [])
            .GroupBy(n => n.ProductId)
            .Select(n => n.First() with { Qty = n.Sum(x => x.Qty), FromRecipe = n.Any(x => x.FromRecipe) })
            .ToList());
    }

    /// <summary>1 ĐVT bán = ConversionRate × đơn vị cơ bản. Không có UnitId → qty đã là cơ bản.</summary>
    public static decimal QtyInBase(decimal qty, Guid? unitId, IReadOnlyDictionary<Guid, decimal> unitRates)
    {
        if (!unitId.HasValue) return qty;
        if (!unitRates.TryGetValue(unitId.Value, out var rate) || rate <= 0) return qty;
        return qty * rate;
    }

    public static async Task<Dictionary<Guid, decimal>> LoadUnitConversionRatesAsync(
        ZKTecoDbContext db, IEnumerable<Guid?> unitIds)
    {
        var ids = unitIds.Where(id => id.HasValue).Select(id => id!.Value).Distinct().ToList();
        if (ids.Count == 0) return new Dictionary<Guid, decimal>();
        // Gồm cả ĐVT đã xóa: dòng đơn bán trước lúc xóa vẫn phải quy đổi đúng hệ số (bỏ qua → «thùng 24» trừ kho
        // như 1 đơn vị cơ bản). Id lấy từ dòng đơn của chính cửa hàng nên bỏ bộ lọc chung không lộ dữ liệu khác.
        return await db.PosProductUnits.AsNoTracking().IgnoreQueryFilters()
            .Where(u => ids.Contains(u.Id))
            .ToDictionaryAsync(
                u => u.Id,
                u => u.ConversionRate <= 0 ? 1m : u.ConversionRate);
    }

    /// <summary>Tồn khả dụng = OnHand − Reserved (không âm hiển thị khi kiểm tra).</summary>
    public static decimal AvailableOnHand(PosProduct p) => p.OnHandQty - p.ReservedQty;

    /// <summary>Gắn UnitId từ UnitName cho dòng draft cũ (chưa lưu UnitId).</summary>
    public static async Task EnsureLineUnitIdsAsync(
        ZKTecoDbContext db, IEnumerable<PosSaleOrderLine> lines)
    {
        var need = lines
            .Where(l => !l.UnitId.HasValue && !string.IsNullOrWhiteSpace(l.UnitName))
            .ToList();
        if (need.Count == 0) return;

        var productIds = need.Select(l => l.ProductId).Distinct().ToList();
        var units = await db.PosProductUnits.AsNoTracking()
            .Where(u => productIds.Contains(u.ProductId) && u.Deleted == null)
            .Select(u => new { u.Id, u.ProductId, u.UnitName, u.IsBaseUnit, u.ConversionRate })
            .ToListAsync();

        foreach (var line in need)
        {
            var name = line.UnitName!.Trim();
            var match = units.FirstOrDefault(u =>
                u.ProductId == line.ProductId &&
                string.Equals(u.UnitName, name, StringComparison.OrdinalIgnoreCase));
            if (match == null) continue;
            // ĐVT gốc (rate 1) không cần UnitId để quy đổi — nhưng gắn vẫn ổn.
            line.UnitId = match.Id;
        }
    }

    public readonly record struct PosToppingPick(Guid ProductId, decimal Qty, string Name, decimal UnitPrice);

    public static IReadOnlyList<PosToppingPick> ParseToppingPicks(string? toppingsJson)
    {
        if (string.IsNullOrWhiteSpace(toppingsJson)) return Array.Empty<PosToppingPick>();
        try
        {
            using var doc = System.Text.Json.JsonDocument.Parse(toppingsJson);
            if (doc.RootElement.ValueKind != System.Text.Json.JsonValueKind.Array)
                return Array.Empty<PosToppingPick>();
            var picks = new List<PosToppingPick>();
            foreach (var el in doc.RootElement.EnumerateArray())
            {
                if (el.ValueKind != System.Text.Json.JsonValueKind.Object) continue;
                if (!el.TryGetProperty("id", out var idEl) &&
                    !el.TryGetProperty("Id", out idEl) &&
                    !el.TryGetProperty("toppingProductId", out idEl) &&
                    !el.TryGetProperty("ToppingProductId", out idEl))
                    continue;
                Guid g;
                if (idEl.ValueKind == System.Text.Json.JsonValueKind.String)
                {
                    if (!Guid.TryParse(idEl.GetString(), out g)) continue;
                }
                else if (!idEl.TryGetGuid(out g))
                {
                    continue;
                }

                var qty = 1m;
                if ((el.TryGetProperty("qty", out var qtyEl) || el.TryGetProperty("Qty", out qtyEl))
                    && qtyEl.TryGetDecimal(out var q) && q > 0)
                    qty = q;

                var name = "";
                if (el.TryGetProperty("name", out var nameEl) || el.TryGetProperty("Name", out nameEl))
                    name = nameEl.GetString()?.Trim() ?? "";

                var price = 0m;
                if ((el.TryGetProperty("price", out var priceEl) || el.TryGetProperty("Price", out priceEl))
                    && priceEl.TryGetDecimal(out var p))
                    price = p;

                picks.Add(new PosToppingPick(g, qty, name, price));
            }
            return picks;
        }
        catch
        {
            return Array.Empty<PosToppingPick>();
        }
    }

    public static IReadOnlyList<Guid> ParseToppingProductIds(string? toppingsJson) =>
        ParseToppingPicks(toppingsJson).Select(p => p.ProductId).Distinct().ToList();

    public static string? FormatToppingKitchenNote(string? toppingsJson, string? lineNote)
    {
        var parts = new List<string>();
        if (!string.IsNullOrWhiteSpace(toppingsJson))
        {
            try
            {
                using var doc = System.Text.Json.JsonDocument.Parse(toppingsJson);
                if (doc.RootElement.ValueKind == System.Text.Json.JsonValueKind.Array)
                {
                    foreach (var el in doc.RootElement.EnumerateArray())
                    {
                        if (el.ValueKind != System.Text.Json.JsonValueKind.Object) continue;
                        if (!el.TryGetProperty("name", out var nameEl) &&
                            !el.TryGetProperty("Name", out nameEl))
                            continue;
                        var n = nameEl.GetString()?.Trim();
                        if (string.IsNullOrWhiteSpace(n)) continue;
                        var qty = 1m;
                        if ((el.TryGetProperty("qty", out var qtyEl) || el.TryGetProperty("Qty", out qtyEl))
                            && qtyEl.TryGetDecimal(out var q) && q > 0)
                            qty = q;
                        parts.Add(qty > 1 ? $"+ {n} x{qty:0.##}" : $"+ {n}");
                    }
                }
            }
            catch { /* topping hỏng JSON → chỉ in ghi chú dòng */ }
        }
        if (!string.IsNullOrWhiteSpace(lineNote)) parts.Add(lineNote.Trim());
        return parts.Count == 0 ? null : string.Join("\n", parts);
    }

    public static string VoidReturnNotePrefix(string returnNo) => $"Hủy trả hàng: {returnNo}";

    /// <summary>Ghi chú thẻ kho giá vốn món dịch vụ (SL 0).</summary>
    public const string ServiceCostNote = "Giá vốn dịch vụ";

    public static bool IsCustomerReturnTx(PosStockTransaction t) =>
        t.TransactionType == PosStockTransactionType.Return &&
        t.IsActive &&
        (t.Note == null ||
         (!t.Note.StartsWith("Hủy đơn") && !t.Note.StartsWith("Hủy trả hàng")));

    /// <summary>Tiền hoàn một dòng bán (có chiết khấu dòng).</summary>
    /// <summary>
    /// Tiền hoàn cho 1 đơn vị. Dòng tặng / giảm 100% (thành tiền 0 vì có giảm giá) hoàn 0 — trước đây rơi về đơn giá
    /// gốc nên khách trả món được tặng lại nhận tiền. Thành tiền 0 mà không có giảm giá = dữ liệu cũ chưa lưu
    /// thành tiền → vẫn lấy đơn giá.
    /// </summary>
    public static decimal LineUnitRefund(PosSaleOrderLine line)
    {
        if (line.Qty > 0 && line.LineTotal > 0) return line.LineTotal / line.Qty;
        if (line.DiscountAmount > 0) return 0;
        return Math.Max(0, line.UnitPrice);
    }

    public static Task<bool> HasBeenCancelledInStockAsync(
        ZKTecoDbContext db, Guid storeId, PosSaleOrder order) =>
        IsSaleStockFullyReversedAsync(db, storeId, order);

    public static async Task<bool> IsSaleStockFullyReversedAsync(
        ZKTecoDbContext db, Guid storeId, PosSaleOrder order)
    {
        var prefix = CancelReturnNotePrefix(order.OrderNo);
        var saleTotal = await db.PosStockTransactions.AsNoTracking()
            .Where(t => t.SaleOrderId == order.Id && t.StoreId == storeId && t.Deleted == null && t.IsActive &&
                        t.TransactionType == PosStockTransactionType.Sale)
            .SumAsync(t => -t.QtyChange);
        if (saleTotal <= 0) return true; // Không có giao dịch Sale (vd. đơn dịch vụ) → coi như đã đủ hoàn kho.

        var restoredTotal = await db.PosStockTransactions.AsNoTracking()
            .Where(t => t.SaleOrderId == order.Id && t.StoreId == storeId && t.Deleted == null && t.IsActive &&
                        t.TransactionType == PosStockTransactionType.Return &&
                        t.Note != null && t.Note.StartsWith(prefix))
            .SumAsync(t => t.QtyChange);
        return restoredTotal >= saleTotal - 0.0001m;
    }

    /// <summary>
    /// Giành quyền hủy đơn đã hoàn thành (Completed → Cancelled, khóa dòng tới khi commit transaction đang mở).
    /// false = đơn đã bị hủy bởi yêu cầu khác → không hoàn kho / tiền lần hai.
    /// </summary>
    public static async Task<bool> ClaimCancelAsync(ZKTecoDbContext db, Guid storeId, Guid orderId, string? user)
    {
        var claimed = await db.PosSaleOrders
            .Where(o => o.Id == orderId && o.StoreId == storeId && o.Deleted == null &&
                        o.Status == PosSaleOrderStatus.Completed)
            .ExecuteUpdateAsync(setters => setters
                .SetProperty(o => o.Status, PosSaleOrderStatus.Cancelled)
                .SetProperty(o => o.UpdatedAt, DateTime.UtcNow)
                .SetProperty(o => o.UpdatedBy, user)) > 0;
        if (claimed) await LockCustomerAndVoucherOfOrderAsync(db, orderId);
        return claimed;
    }

    /// <summary>
    /// Hủy đơn hoàn điểm / lượt voucher bằng đọc–sửa–ghi trong giao dịch ReadCommitted. Quầy chốt đơn khác cho cùng
    /// khách / cùng voucher đúng lúc đó → lệnh hủy ghi đè số dư cũ (mất điểm vừa trừ, voucher vượt số lượt). Khóa dòng
    /// khách + voucher của đơn tới hết giao dịch: bên bán (RepeatableRead) phải chờ rồi thử lại với số mới.
    /// </summary>
    static async Task LockCustomerAndVoucherOfOrderAsync(ZKTecoDbContext db, Guid orderId)
    {
        if (!PosFloorOpGuard.IsPostgres(db) || db.Database.CurrentTransaction == null) return;
        await db.Database.ExecuteSqlInterpolatedAsync(
            $"SELECT 1 FROM \"PosCustomers\" WHERE \"Id\" = (SELECT \"CustomerId\" FROM \"PosSaleOrders\" WHERE \"Id\" = {orderId}) FOR UPDATE");
        await db.Database.ExecuteSqlInterpolatedAsync(
            $"SELECT 1 FROM \"PosVouchers\" WHERE \"Id\" = (SELECT \"VoucherId\" FROM \"PosSaleOrders\" WHERE \"Id\" = {orderId}) FOR UPDATE");
    }

    /// <returns>true nếu đã hoàn kho (đủ số lượng); false nếu đơn chưa có giao dịch Sale.</returns>
    public static async Task<bool> ReverseSaleOrderAsync(
        ZKTecoDbContext db,
        Guid storeId,
        PosSaleOrder order,
        string? createdBy)
    {
        var saleTxs = await db.PosStockTransactions
            .AsNoTracking()
            .Where(t => t.SaleOrderId == order.Id && t.StoreId == storeId &&
                        t.Deleted == null && t.IsActive &&
                        t.TransactionType == PosStockTransactionType.Sale)
            .ToListAsync();
        if (saleTxs.Count == 0) return false;

        var prefix = CancelReturnNotePrefix(order.OrderNo);
        var restoredByKey = await db.PosStockTransactions.AsNoTracking()
            .Where(t => t.SaleOrderId == order.Id && t.StoreId == storeId && t.Deleted == null && t.IsActive &&
                        t.TransactionType == PosStockTransactionType.Return &&
                        t.Note != null && t.Note.StartsWith(prefix))
            .GroupBy(t => new { t.ProductId, t.VariantId, t.LotId })
            .Select(g => new { g.Key, Qty = g.Sum(x => x.QtyChange) })
            .ToListAsync();
        var restoredMap = restoredByKey.ToDictionary(
            x => (x.Key.ProductId, x.Key.VariantId, x.Key.LotId), x => x.Qty);

        var productIds = saleTxs.Select(t => t.ProductId).Distinct().ToList();
        var products = await db.PosProducts
            .AsTracking()
            .Where(p => productIds.Contains(p.Id) && p.StoreId == storeId && p.Deleted == null)
            .ToDictionaryAsync(p => p.Id);

        var variantIds = saleTxs.Where(t => t.VariantId.HasValue)
            .Select(t => t.VariantId!.Value).Distinct().ToList();
        var variants = variantIds.Count == 0
            ? new Dictionary<Guid, PosProductVariant>()
            : await db.PosProductVariants
                .AsTracking()
                .Where(v => variantIds.Contains(v.Id) && v.StoreId == storeId && v.Deleted == null)
                .ToDictionaryAsync(v => v.Id);

        var touchedProducts = new HashSet<Guid>();
        var restoredAny = false;
        foreach (var tx in saleTxs)
        {
            if (!products.TryGetValue(tx.ProductId, out var p)) continue;
            var sold = -tx.QtyChange;
            if (sold <= 0) continue;
            var already = restoredMap.GetValueOrDefault((tx.ProductId, tx.VariantId, tx.LotId));
            var restore = sold - already;
            if (restore <= 0.0001m) continue;
            restoredAny = true;
            PosProductVariant? variant = null;
            if (tx.VariantId.HasValue)
                variants.TryGetValue(tx.VariantId.Value, out variant);

            decimal qtyAfter;
            if (variant != null)
            {
                if (PosVariantStockHelper.IsUnitOnlyVariant(variant.AttributeJson))
                {
                    p.CostPrice = Math.Round(PosPurchaseStockHelper.WeightedAverageCost(p.OnHandQty, p.CostPrice, restore, tx.UnitCost is > 0 ? tx.UnitCost.Value : p.CostPrice), 4);
                    p.OnHandQty += restore;
                    qtyAfter = p.OnHandQty;
                    p.UpdatedAt = DateTime.UtcNow;
                    p.UpdatedBy = createdBy;
                }
                else
                {
                    variant.CostPrice = Math.Round(PosPurchaseStockHelper.WeightedAverageCost(variant.OnHandQty, variant.CostPrice, restore, tx.UnitCost is > 0 ? tx.UnitCost.Value : variant.CostPrice), 4);
                    variant.OnHandQty += restore;
                    qtyAfter = variant.OnHandQty;
                    variant.UpdatedAt = DateTime.UtcNow;
                    variant.UpdatedBy = createdBy;
                    touchedProducts.Add(p.Id);
                }
            }
            else
            {
                p.CostPrice = Math.Round(PosPurchaseStockHelper.WeightedAverageCost(p.OnHandQty, p.CostPrice, restore, tx.UnitCost is > 0 ? tx.UnitCost.Value : p.CostPrice), 4);
                    p.OnHandQty += restore;
                qtyAfter = p.OnHandQty;
                p.UpdatedAt = DateTime.UtcNow;
                p.UpdatedBy = createdBy;
            }

            db.PosStockTransactions.Add(new PosStockTransaction
            {
                Id = Guid.NewGuid(),
                StoreId = storeId,
                ProductId = p.Id,
                VariantId = variant?.Id,
                LotId = tx.LotId,
                TransactionType = PosStockTransactionType.Return,
                QtyChange = restore,
                QtyAfter = qtyAfter,
                // Giá vốn lúc bán (dòng bán gốc) — báo cáo không phải tự suy giá vốn hàng nhập lại khi hủy đơn.
                UnitCost = tx.UnitCost,
                ReferenceNo = order.OrderNo,
                SaleOrderId = order.Id,
                Note = CancelReturnNotePrefix(order.OrderNo),
                IsActive = true,
                CreatedBy = createdBy,
            });

            if (tx.LotId.HasValue)
                await PosStockLotHelper.RestoreLotQtyAsync(db, storeId, tx.LotId.Value, restore, createdBy);
        }

        foreach (var pid in touchedProducts)
            await PosVariantStockHelper.SyncParentStockFromVariantsAsync(db, products[pid]);
        return restoredAny;
    }

    public static async Task UpdateCustomerOnSaleCompleteAsync(
        ZKTecoDbContext db, Guid storeId, PosSaleOrder order)
    {
        if (!order.CustomerId.HasValue) return;
        var customer = await db.PosCustomers.AsTracking()
            .FirstOrDefaultAsync(c => c.Id == order.CustomerId && c.StoreId == storeId && c.Deleted == null);
        if (customer == null) return;
        customer.TotalPurchase += order.Total;
        var debt = order.PayableTotal - order.PaidAmount;
        var before = customer.CurrentDebt;
        if (debt > 0) customer.CurrentDebt += debt;
        PosDebtLedger.Add(db, storeId, PosDebtLedger.Customer, customer.Id, before, customer.CurrentDebt,
            "Sale", order.Id, order.OrderNo, $"Bán hàng — còn nợ {debt:N0}đ", order.SaleDate ?? DateTime.UtcNow,
            branchId: order.BranchId);
        customer.UpdatedAt = DateTime.UtcNow;
    }

    public static async Task ReverseCustomerOnSaleCancelAsync(
        ZKTecoDbContext db, Guid storeId, PosSaleOrder order)
    {
        if (!order.CustomerId.HasValue) return;
        var customer = await db.PosCustomers.AsTracking()
            .FirstOrDefaultAsync(c => c.Id == order.CustomerId && c.StoreId == storeId && c.Deleted == null);
        if (customer == null) return;
        customer.TotalPurchase = Math.Max(0, customer.TotalPurchase - order.Total);
        var debt = order.PayableTotal - order.PaidAmount;
        var before = customer.CurrentDebt;
        if (debt > 0) customer.CurrentDebt = Math.Max(0, customer.CurrentDebt - debt);
        PosDebtLedger.Add(db, storeId, PosDebtLedger.Customer, customer.Id, before, customer.CurrentDebt,
            "SaleCancel", order.Id, order.OrderNo, "Hủy đơn bán", branchId: order.BranchId);
        customer.UpdatedAt = DateTime.UtcNow;
    }

    /// <param name="debtReduction">Phần tiền trả trừ vào nợ còn lại của đơn (tính trước khi giảm tiền đã trả của đơn).</param>
    public static async Task UpdateCustomerOnReturnAsync(
        ZKTecoDbContext db, Guid storeId, PosSaleOrder order, decimal refundTotal, decimal debtReduction)
    {
        if (!order.CustomerId.HasValue || refundTotal <= 0) return;
        var customer = await db.PosCustomers.AsTracking()
            .FirstOrDefaultAsync(c => c.Id == order.CustomerId && c.StoreId == storeId && c.Deleted == null);
        if (customer == null) return;
        customer.TotalPurchase = Math.Max(0, customer.TotalPurchase - refundTotal);
        var before = customer.CurrentDebt;
        if (debtReduction > 0)
            customer.CurrentDebt = Math.Max(0, customer.CurrentDebt - debtReduction);
        PosDebtLedger.Add(db, storeId, PosDebtLedger.Customer, customer.Id, before, customer.CurrentDebt,
            "Return", order.Id, order.OrderNo, $"Khách trả hàng {refundTotal:N0}đ — trừ vào nợ {debtReduction:N0}đ",
            branchId: order.BranchId);
        customer.UpdatedAt = DateTime.UtcNow;
    }

    /// <summary>Giá vốn bình quân lúc bán của hàng trong đơn (hoàn đúng giá đã ghi khi bán, không lấy giá vốn hiện tại).</summary>
    static async Task<decimal> SaleUnitCostAsync(
        ZKTecoDbContext db, Guid storeId, Guid orderId, Guid productId, Guid? variantId, decimal fallback)
    {
        var agg = await db.PosStockTransactions.AsNoTracking()
            .Where(t => t.SaleOrderId == orderId && t.StoreId == storeId && t.ProductId == productId &&
                        t.VariantId == variantId && t.Deleted == null && t.IsActive &&
                        t.TransactionType == PosStockTransactionType.Sale && t.QtyChange < 0)
            .GroupBy(_ => 1)
            .Select(g => new { Qty = g.Sum(x => -x.QtyChange), Amount = g.Sum(x => x.LineAmount ?? 0) })
            .FirstOrDefaultAsync();
        return agg != null && agg.Qty > 0 ? agg.Amount / agg.Qty : fallback;
    }

    private static decimal ResolveUnitCost(PosProduct product, PosProductVariant? variant)
    {
        if (variant != null && !PosVariantStockHelper.IsUnitOnlyVariant(variant.AttributeJson))
            return variant.CostPrice > 0 ? variant.CostPrice : product.CostPrice;
        return product.CostPrice;
    }

    private static async Task ApplyFefoSaleDeductionAsync(
        ZKTecoDbContext db,
        Guid storeId,
        PosSaleOrder order,
        PosProduct product,
        PosProductVariant? variant,
        decimal saleLineQty,
        string note,
        string? createdBy,
        SaleStockPlan plan)
    {
        var baseDeduct = variant != null
            ? PosVariantStockHelper.StockDeltaInBase(variant, saleLineQty)
            : saleLineQty;
        var variantId = variant?.Id;

        decimal qtyAfter;
        if (variant != null)
        {
            if (PosVariantStockHelper.IsUnitOnlyVariant(variant.AttributeJson))
            {
                product.OnHandQty -= baseDeduct;
                product.UpdatedAt = DateTime.UtcNow;
                product.UpdatedBy = createdBy;
                qtyAfter = product.OnHandQty;
            }
            else
            {
                variant.OnHandQty -= saleLineQty;
                variant.UpdatedAt = DateTime.UtcNow;
                variant.UpdatedBy = createdBy;
                qtyAfter = variant.OnHandQty;
                plan.ProductsNeedingVariantSync.Add(product.Id);
            }
        }
        else
        {
            product.OnHandQty -= saleLineQty;
            product.UpdatedAt = DateTime.UtcNow;
            product.UpdatedBy = createdBy;
            qtyAfter = product.OnHandQty;
        }

        var (allocations, lotErr) = await PosStockLotHelper.AllocateFefoAsync(
            db, storeId, product.Id, variantId, baseDeduct, product, createdBy,
            allowShortfall: plan.AllowNegativeStock, skipExpired: true, branchId: order.BranchId);
        if (lotErr != null)
            throw new InvalidOperationException(lotErr);

        foreach (var alloc in allocations!)
        {
            db.PosStockTransactions.Add(new PosStockTransaction
            {
                Id = Guid.NewGuid(),
                StoreId = storeId,
                ProductId = product.Id,
                VariantId = variantId,
                LotId = alloc.LotId,
                TransactionType = PosStockTransactionType.Sale,
                QtyChange = -alloc.Qty,
                QtyAfter = qtyAfter,
                UnitCost = alloc.UnitCost,
                LineAmount = alloc.Qty * alloc.UnitCost,
                ReferenceNo = order.OrderNo,
                SaleOrderId = order.Id,
                Note = note,
                IsActive = true,
                CreatedBy = createdBy,
            });
        }
    }

    private static async Task ApplyFefoComboComponentSaleAsync(
        ZKTecoDbContext db,
        Guid storeId,
        PosSaleOrder order,
        PosProduct component,
        decimal deduct,
        string note,
        string? createdBy,
        bool allowShortfall)
    {
        component.OnHandQty -= deduct;
        component.UpdatedAt = DateTime.UtcNow;
        component.UpdatedBy = createdBy;

        var (allocations, lotErr) = await PosStockLotHelper.AllocateFefoAsync(
            db, storeId, component.Id, null, deduct, component, createdBy, allowShortfall, skipExpired: true,
            branchId: order.BranchId);
        if (lotErr != null)
            throw new InvalidOperationException(lotErr);

        foreach (var alloc in allocations!)
        {
            db.PosStockTransactions.Add(new PosStockTransaction
            {
                Id = Guid.NewGuid(),
                StoreId = storeId,
                ProductId = component.Id,
                LotId = alloc.LotId,
                TransactionType = PosStockTransactionType.Sale,
                QtyChange = -alloc.Qty,
                QtyAfter = component.OnHandQty,
                UnitCost = alloc.UnitCost,
                LineAmount = alloc.Qty * alloc.UnitCost,
                ReferenceNo = order.OrderNo,
                SaleOrderId = order.Id,
                Note = note,
                IsActive = true,
                CreatedBy = createdBy,
            });
        }
    }


    /// <summary>
    /// Nhu cầu tồn (base) để giữ chỗ draft — gộp variant unit-only vào parent ReservedQty.
    /// Không trừ OnHand; dùng chung logic combo/recipe/topping với PrepareSaleStock.
    /// </summary>
    public static async Task<(Dictionary<Guid, decimal> needs, string? error)> ComputeDraftReserveNeedsAsync(
        ZKTecoDbContext db,
        Guid storeId,
        IEnumerable<(Guid ProductId, decimal Qty, Guid? VariantId, Guid? UnitId)> lineInputs,
        IReadOnlyCollection<Guid>? keepDeletedProductIds = null)
    {
        // Dòng số lượng 0 không giữ chỗ gì. Trước đây một dòng 0 đã lỡ lưu làm mọi lần lưu, xóa, thu tiền của đơn đều bị từ chối
        // «Số lượng không hợp lệ», kể cả khi xóa chính dòng đó.
        var inputs = lineInputs.Where(l => l.Qty > 0).ToList();
        var needs = new Dictionary<Guid, decimal>();
        if (inputs.Count == 0) return (needs, null);

        // Tái dùng Prepare (allowNegative) để validate cấu trúc + nạp product/combo/recipe.
        var (plan, err) = await PrepareSaleStockAsync(db, storeId, inputs, allowNegativeStock: true,
            keepDeletedProductIds: keepDeletedProductIds);
        if (err != null || plan == null) return (needs, err ?? "Không tính được nhu cầu tồn");

        var unitRates = await LoadUnitConversionRatesAsync(db, inputs.Select(l => l.UnitId));
        foreach (var line in inputs)
        {
            if (!plan.Products.TryGetValue(line.ProductId, out var p)) continue;
            // Dịch vụ có định lượng (đồ pha chế khai là dịch vụ) vẫn giữ chỗ NVL như lúc thanh toán trừ NVL — trước đây
            // bỏ qua hẳn dịch vụ → bàn lưu nháp 5 ly không giữ cà phê, quầy khác bán hết, tới lúc thu tiền mới báo thiếu.
            if (p.ProductType == PosProductType.Service
                && RecipeFor(plan.RecipeLinesMap, p.Id, line.VariantId, line.UnitId).Count == 0) continue;

            var lineBaseQty = line.VariantId.HasValue
                ? line.Qty
                : QtyInBase(line.Qty, line.UnitId, unitRates);

            var recipeLines = RecipeFor(plan.RecipeLinesMap, p.Id, line.VariantId, line.UnitId);
            if (line.VariantId.HasValue && recipeLines.Count == 0)
            {
                if (!plan.Variants.TryGetValue(line.VariantId.Value, out var v)) continue;
                var baseNeed = PosVariantStockHelper.StockDeltaInBase(v, line.Qty);
                // Unit-only / shared stock: giữ chỗ trên parent. Variant riêng: cũng cộng parent để AvailableOnHand phản ánh.
                needs[p.Id] = needs.GetValueOrDefault(p.Id) + baseNeed;
                continue;
            }

            if (recipeLines.Count > 0)
            {
                foreach (var cl in recipeLines)
                    needs[cl.ComponentProductId] =
                        needs.GetValueOrDefault(cl.ComponentProductId) + cl.Qty * (cl.UnitId != null ? line.Qty : lineBaseQty);
            }
            else if (p.ProductType == PosProductType.Combo &&
                     plan.ComboLinesMap.TryGetValue(p.Id, out var comboLines))
            {
                foreach (var cl in comboLines)
                {
                    if (!plan.Products.TryGetValue(cl.ComponentProductId, out var draftComp)) continue;
                    var compRecipe = ComboComponentRecipe(plan.RecipeLinesMap, draftComp);
                    if (compRecipe.Count > 0)
                    {
                        foreach (var rl in compRecipe)
                            needs[rl.ComponentProductId] =
                                needs.GetValueOrDefault(rl.ComponentProductId) + rl.Qty * cl.Qty * lineBaseQty;
                        continue;
                    }
                    if (!draftComp.TracksOwnStock()) continue;
                    needs[cl.ComponentProductId] =
                        needs.GetValueOrDefault(cl.ComponentProductId) + cl.Qty * lineBaseQty;
                }
                if (p.ComboTrackStock)
                    needs[p.Id] = needs.GetValueOrDefault(p.Id) + lineBaseQty;
            }
            else if (!p.SkipsOwnSaleStock())
            {
                // Topping tắt «Quản lý tồn kho»: không giữ chỗ chính topping (như dịch vụ).
                needs[p.Id] = needs.GetValueOrDefault(p.Id) + lineBaseQty;
            }
        }

        return (needs, null);
    }

    /// <summary>Dịch vụ tính giờ trong các hàng này — chỉ dòng của chúng được phép có số lượng 0 (phòng vừa mở).</summary>
    internal static async Task<HashSet<Guid>> TimedServiceIdsAsync(
        ZKTecoDbContext db, Guid storeId, IEnumerable<Guid> productIds, CancellationToken ct = default)
    {
        var ids = productIds.Distinct().ToList();
        var modes = PosServiceBillingHelper.TimedModes;
        return (await db.PosProducts.IgnoreQueryFilters().AsNoTracking()
            .Where(p => ids.Contains(p.Id) && p.StoreId == storeId && p.ProductType == PosProductType.Service
                        && modes.Contains(p.ServiceBillingMode))
            .Select(p => p.Id).ToListAsync(ct)).ToHashSet();
    }

    /// <summary>
    /// Bỏ khỏi đơn tạm những dòng số lượng 0 đã lỡ lưu (xem <see cref="PosQtyRules.Clean"/>) trước khi hoàn thành theo dòng trên
    /// máy chủ. Dòng tính giờ đang 0 vẫn giữ.
    /// </summary>
    internal static async Task DropZeroQtyLinesAsync(
        ZKTecoDbContext db, Guid storeId, PosSaleOrder order, CancellationToken ct = default)
    {
        var empty = order.Lines.Where(l => l.Deleted == null && l.Qty == 0).ToList();
        if (empty.Count == 0) return;
        var timed = await TimedServiceIdsAsync(db, storeId, empty.Select(l => l.ProductId), ct);
        foreach (var line in empty.Where(l => !timed.Contains(l.ProductId)))
        {
            order.Lines.Remove(line);
            db.PosSaleOrderLines.Remove(line);
        }
    }

    /// <summary>
    /// Đồng bộ ReservedQty: nhả nhu cầu draft cũ, giữ chỗ nhu cầu mới.
    /// </summary>
    public static async Task<string?> SyncDraftStockReservationAsync(
        ZKTecoDbContext db,
        Guid storeId,
        IEnumerable<(Guid ProductId, decimal Qty, Guid? VariantId, Guid? UnitId, string? ToppingsJson)>? priorLines,
        IEnumerable<(Guid ProductId, decimal Qty, Guid? VariantId, Guid? UnitId, string? ToppingsJson)>? nextLines,
        bool allowNegativeStock)
    {
        var priorExpanded = ExpandStockInputsWithToppings(priorLines ?? []);
        var nextExpanded = ExpandStockInputsWithToppings(nextLines ?? []);

        // Hàng đã xóa nhưng dòng có sẵn trên đơn (dữ liệu trước khi chặn xóa) → vẫn tính được, không báo «đã bị xóa»
        // mỗi lần lưu (xem AddDeletedPriorProductsAsync). Món mới của hàng đã xóa vẫn bị chặn.
        var keepDeleted = priorExpanded.Select(x => x.ProductId).ToHashSet();
        var (priorNeeds, err1) = await ComputeDraftReserveNeedsAsync(db, storeId, priorExpanded, keepDeleted);
        if (err1 != null && priorExpanded.Count > 0) return err1;
        var (nextNeeds, err2) = await ComputeDraftReserveNeedsAsync(db, storeId, nextExpanded, keepDeleted);
        if (err2 != null && nextExpanded.Count > 0) return err2;

        if (!allowNegativeStock
            && await CheckDraftVariantHoldAsync(db, storeId, priorExpanded, nextExpanded) is { } variantErr)
            return variantErr;

        var allIds = priorNeeds.Keys.Union(nextNeeds.Keys).ToList();
        if (allIds.Count == 0) return null;

        var products = await db.PosProducts.AsTracking()
            .Where(p => allIds.Contains(p.Id) && p.StoreId == storeId && p.Deleted == null)
            .ToDictionaryAsync(p => p.Id);

        foreach (var pid in allIds)
        {
            var delta = nextNeeds.GetValueOrDefault(pid) - priorNeeds.GetValueOrDefault(pid);
            if (delta == 0) continue;
            if (!products.TryGetValue(pid, out var p)) continue;
            if (p.SkipsOwnSaleStock()) continue;

            if (delta > 0 && !allowNegativeStock)
            {
                var avail = AvailableOnHand(p);
                if (avail < delta)
                    return $"Không đủ tồn kho: {p.Name} (cần thêm {delta:0.###}, còn khả dụng {avail:0.###})";
            }

            p.ReservedQty = Math.Max(0m, p.ReservedQty + delta);
            p.UpdatedAt = DateTime.UtcNow;
        }

        return null;
    }

    /// <summary>
    /// Giữ chỗ theo từng biến thể có tồn riêng (size / màu): biến thể không có cột «đang giữ» nên cộng SL các đơn tạm
    /// khác đang giữ đúng biến thể đó từ dòng đơn tạm trong DB. Trước đây chỉ giữ trên hàng cha → 10 áo M, đơn tạm 1 giữ 3
    /// mà đơn tạm 2 vẫn giữ được 8, tới lúc chốt đơn 1 mới báo thiếu.
    /// <paramref name="priorLines"/> = dòng đơn này đang lưu trong DB (trừ ra khỏi phần «đơn khác giữ»).
    /// </summary>
    static async Task<string?> CheckDraftVariantHoldAsync(
        ZKTecoDbContext db, Guid storeId,
        IReadOnlyCollection<(Guid ProductId, decimal Qty, Guid? VariantId, Guid? UnitId)> priorLines,
        IReadOnlyCollection<(Guid ProductId, decimal Qty, Guid? VariantId, Guid? UnitId)> nextLines)
    {
        static Dictionary<Guid, decimal> ByVariant(
            IEnumerable<(Guid ProductId, decimal Qty, Guid? VariantId, Guid? UnitId)> lines) => lines
            .Where(l => l.VariantId.HasValue && l.Qty > 0)
            .GroupBy(l => l.VariantId!.Value)
            .ToDictionary(g => g.Key, g => g.Sum(x => x.Qty));
        var prior = ByVariant(priorLines);
        var next = ByVariant(nextLines);
        var grown = next.Where(kv => kv.Value > prior.GetValueOrDefault(kv.Key) + 0.0001m).Select(kv => kv.Key).ToList();
        if (grown.Count == 0) return null;

        var variants = await db.PosProductVariants.AsNoTracking()
            .Where(v => grown.Contains(v.Id) && v.StoreId == storeId && v.Deleted == null)
            .ToListAsync();
        var productIds = variants.Select(v => v.ProductId).Distinct().ToList();
        // Món có định lượng (theo size hoặc chung) trừ nguyên liệu, không trừ tồn biến thể.
        var recipeProducts = (await db.PosProductRecipeLines.AsNoTracking()
            .Where(r => productIds.Contains(r.ParentProductId) && r.StoreId == storeId && r.Deleted == null)
            .Select(r => r.ParentProductId).Distinct().ToListAsync()).ToHashSet();
        var tracked = variants
            .Where(v => !PosVariantStockHelper.IsUnitOnlyVariant(v.AttributeJson) && !recipeProducts.Contains(v.ProductId))
            .ToList();
        if (tracked.Count == 0) return null;

        var ids = tracked.Select(v => v.Id).ToList();
        var heldInDrafts = await db.PosSaleOrderLines.AsNoTracking()
            .Where(l => l.StoreId == storeId && l.Deleted == null && l.VariantId != null && ids.Contains(l.VariantId.Value)
                && db.PosSaleOrders.Any(o => o.Id == l.SaleOrderId && o.Deleted == null && o.Status == PosSaleOrderStatus.Draft))
            .GroupBy(l => l.VariantId!.Value)
            .Select(g => new { g.Key, Qty = g.Sum(x => x.Qty) })
            .ToDictionaryAsync(x => x.Key, x => x.Qty);
        foreach (var v in tracked)
        {
            var others = Math.Max(0m, heldInDrafts.GetValueOrDefault(v.Id) - prior.GetValueOrDefault(v.Id));
            var free = v.OnHandQty - others;
            var need = next[v.Id];
            if (free < need)
                return others > 0
                    ? $"Không đủ tồn kho: {v.Name} (cần {need:0.##}, còn {Math.Max(0, free):0.##} — đơn tạm khác đang giữ {others:0.##})"
                    : $"Không đủ tồn kho: {v.Name} (cần {need:0.##}, còn {v.OnHandQty:0.##})";
        }
        return null;
    }

    public static async Task<(SaleStockPlan? plan, string? error)> PrepareSaleStockAsync(
        ZKTecoDbContext db,
        Guid storeId,
        IEnumerable<(Guid ProductId, decimal Qty, Guid? VariantId, Guid? UnitId)> lineInputs,
        bool allowNegativeStock = false,
        Guid? branchId = null,
        Guid? hqBranchId = null,
        bool offlinePaid = false,
        IReadOnlyCollection<Guid>? keepDeletedProductIds = null)
    {
        var inputs = lineInputs.ToList();
        var productIds = inputs.Select(l => l.ProductId).Distinct().ToList();
        var variantIds = inputs.Where(l => l.VariantId.HasValue)
            .Select(l => l.VariantId!.Value).Distinct().ToList();
        var unitRates = await LoadUnitConversionRatesAsync(db, inputs.Select(l => l.UnitId));

    var products = await db.PosProducts.AsTracking()
            .Where(p => productIds.Contains(p.Id) && p.StoreId == storeId && p.Deleted == null)
            .ToDictionaryAsync(p => p.Id);
        await AddDeletedPriorProductsAsync(db, storeId, productIds, keepDeletedProductIds, products, tracking: true);

        var variants = variantIds.Count == 0
            ? new Dictionary<Guid, PosProductVariant>()
            : offlinePaid
                // Đơn offline đã thu tiền: loại hàng bị tắt / xóa sau lúc bán vẫn nhận (đơn kẹt «lỗi» = mất doanh thu).
                ? await db.PosProductVariants.AsTracking().IgnoreQueryFilters()
                    .Where(v => variantIds.Contains(v.Id) && v.StoreId == storeId)
                    .ToDictionaryAsync(v => v.Id)
                : await db.PosProductVariants.AsTracking()
                    .Where(v => variantIds.Contains(v.Id) && v.StoreId == storeId && v.Deleted == null && v.IsActive)
                    .ToDictionaryAsync(v => v.Id);

        var variantsByProduct = await db.PosProductVariants
            .Where(v => productIds.Contains(v.ProductId) && v.StoreId == storeId &&
                        v.Deleted == null && v.IsActive)
            .GroupBy(v => v.ProductId)
            .ToDictionaryAsync(
                g => g.Key,
                g => g.Select(v => v.AttributeJson).ToList());

        var comboIds = products.Values
            .Where(p => p.ProductType == PosProductType.Combo)
            .Select(p => p.Id).ToList();
        var comboLinesMap = comboIds.Count == 0
            ? new Dictionary<Guid, List<PosProductComboLine>>()
            : await db.PosProductComboLines.AsNoTracking()
                .Where(c => comboIds.Contains(c.ComboProductId) && c.StoreId == storeId && c.Deleted == null)
                .GroupBy(c => c.ComboProductId)
                .ToDictionaryAsync(g => g.Key, g => g.ToList());

        // Thành phần combo có định lượng (trà sữa pha chế trong combo «trà sữa + bánh») cũng nạp công thức: bán combo
        // trừ NVL như bán lẻ món đó. Trước đây chỉ xét tồn riêng của thành phần → combo không trừ NVL, còn thành phần
        // là hàng hóa có công thức (tồn 0) thì báo «không đủ tồn» / âm kho.
        var recipeParentIds = products.Values
            .Where(p => p.ProductType != PosProductType.Combo)
            .Select(p => p.Id)
            .Concat(comboLinesMap.Values.SelectMany(v => v.Select(x => x.ComponentProductId)))
            .Distinct().ToList();
        var recipeLinesMap = recipeParentIds.Count == 0
            ? new Dictionary<Guid, List<PosProductRecipeLine>>()
            : await db.PosProductRecipeLines.AsNoTracking()
                .Where(c => recipeParentIds.Contains(c.ParentProductId) && c.StoreId == storeId && c.Deleted == null)
                .GroupBy(c => c.ParentProductId)
                .ToDictionaryAsync(g => g.Key, g => g.ToList());

        var componentIds = comboLinesMap.Values.SelectMany(v => v.Select(x => x.ComponentProductId))
            .Concat(recipeLinesMap.Values.SelectMany(v => v.Select(x => x.ComponentProductId)))
            .Distinct().ToList();
        var missingComponentIds = componentIds.Where(id => !products.ContainsKey(id)).ToList();
        if (missingComponentIds.Count > 0)
        {
            var extra = await db.PosProducts.AsTracking()
                .Where(p => missingComponentIds.Contains(p.Id) && p.StoreId == storeId && p.Deleted == null)
                .ToListAsync();
            foreach (var p in extra) products[p.Id] = p;
        }

        var stockNeeds = new Dictionary<Guid, decimal>();
        var variantStockNeeds = new Dictionary<Guid, decimal>();
        foreach (var line in inputs)
        {
            if (!products.TryGetValue(line.ProductId, out var p))
                return (null, await InvalidLineProductMessageAsync(db, storeId, line.ProductId));
            // Dịch vụ tính giờ: SL do hệ thống tính từ phút dùng (1,75 giờ; 0 giờ khi còn trong phút miễn / đã gồm phí mở)
            // → không áp quy tắc SL nguyên và không trừ kho.
            var timedService = p.ProductType == PosProductType.Service && PosServiceBillingHelper.IsTimed(p.ServiceBillingMode);
            if (line.Qty <= 0)
            {
                if (timedService) continue;
                return (null, $"Số lượng không hợp lệ: {p.Name}");
            }
            // offlinePaid: đơn offline đã thu tiền — bỏ qua cờ «Bán số lẻ» (có thể bị tắt sau khi bán), giữ luật seri / gói buổi.
            var qtyRuleErr = timedService || (offlinePaid && PosQtyRules.CanUseDecimal(p))
                ? null
                : PosQtyRules.ValidateLineQty(p, line.Qty, "Bán hàng");
            if (qtyRuleErr != null)
                return (null, qtyRuleErr);

            var variantAttrs = variantsByProduct.GetValueOrDefault(p.Id);
            var hasVariants = variantAttrs is { Count: > 0 };
            if (hasVariants && !line.VariantId.HasValue)
            {
                var sharedBaseStock = variantAttrs!.All(PosVariantStockHelper.IsUnitOnlyVariant);
                if (!sharedBaseStock)
                    return (null, $"«{p.Name}» có hàng cùng loại — vui lòng chọn loại cụ thể");
            }

            // Qty dòng là ĐVT bán — quy về cơ bản khi có UnitId (không có VariantId).
            var lineBaseQty = line.VariantId.HasValue
                ? line.Qty
                : QtyInBase(line.Qty, line.UnitId, unitRates);

            var recipeLines = RecipeFor(recipeLinesMap, p.Id, line.VariantId, line.UnitId);
            // Biến thể của dịch vụ (size cà phê…) không có tồn — đi nhánh dịch vụ bên dưới,
            // không đòi tồn biến thể (trước đây báo hết hàng / trừ kho biến thể).
            if (line.VariantId.HasValue && recipeLines.Count == 0)
            {
                if (!variants.TryGetValue(line.VariantId.Value, out var v))
                    return (null, "Biến thể không hợp lệ");
                if (v.ProductId != p.Id)
                    return (null, "Biến thể không thuộc hàng hóa này");
                if (PosProductTypeRules.TracksInventory(p.ProductType))
                {
                    variantStockNeeds[line.VariantId.Value] =
                        variantStockNeeds.GetValueOrDefault(line.VariantId.Value) + line.Qty;
                    continue;
                }
            }

            if (recipeLines.Count > 0)
            {
                foreach (var cl in recipeLines)
                {
                    if (!products.TryGetValue(cl.ComponentProductId, out var comp))
                        return (null, $"NVL của «{p.Name}» không hợp lệ");
                    if (!PosProductTypeRules.IsRecipeComponent(comp.ProductType))
                        return (null, $"NVL «{comp.Name}» phải là nguyên vật liệu hoặc hàng hóa");
                    var need = cl.Qty * (cl.UnitId != null ? line.Qty : lineBaseQty); // định lượng của đơn vị «L» tính theo ly bán, không nhân quy đổi
                    stockNeeds[cl.ComponentProductId] = stockNeeds.GetValueOrDefault(cl.ComponentProductId) + need;
                }
            }
            else if (p.ProductType == PosProductType.Combo)
            {
                if (!comboLinesMap.TryGetValue(p.Id, out var comboLines) || comboLines.Count == 0)
                    return (null, $"Combo «{p.Name}» chưa có thành phần");
                foreach (var cl in comboLines)
                {
                    if (!products.TryGetValue(cl.ComponentProductId, out var comp))
                        return (null, "Thành phần combo không hợp lệ");
                    if (PosQtyRules.ValidateComboComponentQty(p, comp, line.Qty, "Bán hàng") is { } comboQtyErr)
                        return (null, comboQtyErr);
                    var compRecipe = ComboComponentRecipe(recipeLinesMap, comp);
                    if (compRecipe.Count > 0)
                    {
                        foreach (var rl in compRecipe)
                        {
                            if (!products.TryGetValue(rl.ComponentProductId, out var nvl))
                                return (null, $"NVL của «{comp.Name}» không hợp lệ");
                            if (!PosProductTypeRules.IsRecipeComponent(nvl.ProductType))
                                return (null, $"NVL «{nvl.Name}» phải là nguyên vật liệu hoặc hàng hóa");
                            stockNeeds[rl.ComponentProductId] =
                                stockNeeds.GetValueOrDefault(rl.ComponentProductId) + rl.Qty * cl.Qty * lineBaseQty;
                        }
                        continue;
                    }
                    if (!comp.TracksOwnStock())
                        continue;
                    var need = cl.Qty * lineBaseQty;
                    stockNeeds[cl.ComponentProductId] = stockNeeds.GetValueOrDefault(cl.ComponentProductId) + need;
                }
                if (p.ComboTrackStock)
                    stockNeeds[p.Id] = stockNeeds.GetValueOrDefault(p.Id) + lineBaseQty;
            }
            else if (p.SkipsOwnSaleStock())
            {
                // Dịch vụ / topping tắt «Quản lý tồn kho», không định lượng: không kiểm tra / trừ tồn kho.
            }
            else
            {
                stockNeeds[p.Id] = stockNeeds.GetValueOrDefault(p.Id) + lineBaseQty;
            }
        }

        // Biến thể chỉ khác ĐVT (Thùng 24 / Lốc 6) dùng chung tồn của hàng: cộng dồn theo ĐVT cơ bản cùng các dòng bán
        // lẻ của chính hàng đó. Trước đây kiểm từng dòng riêng: còn 24 lon, đơn «1 Thùng + 6 Lon» qua cả hai → tồn −6;
        // chi nhánh không kiểm biến thể ĐVT → chi nhánh hết lon vẫn bán được thùng.
        var unitOnlyBaseByProduct = new Dictionary<Guid, decimal>();
        foreach (var (vid, need) in variantStockNeeds)
        {
            var v = variants[vid];
            if (!PosVariantStockHelper.IsUnitOnlyVariant(v.AttributeJson)) continue;
            unitOnlyBaseByProduct[v.ProductId] = unitOnlyBaseByProduct.GetValueOrDefault(v.ProductId)
                + PosVariantStockHelper.StockDeltaInBase(v, need);
        }

        if (!allowNegativeStock)
        {
            foreach (var (pid, uoNeed) in unitOnlyBaseByProduct)
            {
                var p = products[pid];
                var total = uoNeed + stockNeeds.GetValueOrDefault(pid);
                var avail = AvailableOnHand(p);
                if (avail < total)
                    return (null, $"Không đủ tồn kho: {p.Name} (cần {total:0.##} theo ĐVT cơ bản, còn {avail:0.##})");
            }
            foreach (var (vid, need) in variantStockNeeds)
            {
                var v = variants[vid];
                var p = products[v.ProductId];
                var baseNeed = PosVariantStockHelper.StockDeltaInBase(v, need);
                if (p.TrackExpiry)
                {
                    var lotQty = await PosStockLotHelper.GetAvailableLotQtyAsync(db, storeId, p.Id, vid);
                    if (lotQty < baseNeed)
                        return (null, $"Không đủ tồn lô/HSD: {v.Name} (cần {baseNeed:0.###}, còn {lotQty:0.###})");
                }
                if (PosVariantStockHelper.IsUnitOnlyVariant(v.AttributeJson))
                {
                    var avail = AvailableOnHand(p);
                    if (avail < baseNeed)
                        return (null, $"Không đủ tồn kho: {p.Name} (cần {baseNeed:0.###}, còn {avail:0.###})");
                }
                else
                {
                    // Biến thể riêng: kiểm tra OnHand biến thể + tồn khả dụng parent (đã trừ ReservedQty đa máy).
                    var avail = AvailableOnHand(p);
                    if (avail < baseNeed)
                        return (null, $"Không đủ tồn kho: {v.Name} (cần {baseNeed:0.###}, còn khả dụng {avail:0.###})");
                    if (v.OnHandQty < need)
                        return (null, $"Không đủ tồn kho: {v.Name} (cần {need:0.###}, còn {v.OnHandQty:0.###})");
                }
            }

            foreach (var (pid, need) in stockNeeds)
            {
                var p = products[pid];
                if (p.TrackExpiry)
                {
                    var lotQty = await PosStockLotHelper.GetAvailableLotQtyAsync(db, storeId, pid, null);
                    if (lotQty < need)
                        return (null, $"Không đủ tồn lô/HSD: {p.Name} (cần {need:0.###}, còn {lotQty:0.###})");
                }
                var avail = AvailableOnHand(p);
                if (avail < need)
                    return (null, $"Không đủ tồn kho: {p.Name} (cần {need:0.###}, còn {avail:0.###})");
            }
        }

        // Cửa hàng có chi nhánh: bán không vượt tồn của chính chi nhánh đang bán (không chỉ tổng cửa hàng).
        if (!allowNegativeStock && branchId.HasValue)
        {
            var ids = stockNeeds.Keys
                .Concat(variantStockNeeds.Keys.Select(vid => variants[vid].ProductId)).Distinct().ToList();
            var bq = await ZKTecoADMS.Infrastructure.Services.BranchStockService.GetBranchQtyAsync(
                db, storeId, branchId.Value, hqBranchId, ids);
            foreach (var (pid, need) in stockNeeds)
            {
                var have = bq.GetValueOrDefault((pid, (Guid?)null));
                if (need > have)
                    return (null, $"Chi nhánh đang bán chỉ còn {have:0.##} «{products[pid].Name}» (cần {need:0.##}) — chuyển kho về chi nhánh này hoặc bán ở chi nhánh khác");
            }
            foreach (var (pid, uoNeed) in unitOnlyBaseByProduct)
            {
                var total = uoNeed + stockNeeds.GetValueOrDefault(pid);
                var have = bq.GetValueOrDefault((pid, (Guid?)null));
                if (total > have)
                    return (null, $"Chi nhánh đang bán chỉ còn {have:0.##} «{products[pid].Name}» (cần {total:0.##} theo ĐVT cơ bản) — chuyển kho về chi nhánh này hoặc bán ở chi nhánh khác");
            }
            foreach (var (vid, need) in variantStockNeeds)
            {
                var v = variants[vid];
                if (PosVariantStockHelper.IsUnitOnlyVariant(v.AttributeJson)) continue;
                var have = bq.GetValueOrDefault((v.ProductId, (Guid?)vid));
                if (need > have)
                    return (null, $"Chi nhánh đang bán chỉ còn {have:0.##} «{v.Name}» (cần {need:0.##})");
            }
        }

        return (new SaleStockPlan
        {
            Products = products,
            Variants = variants,
            ComboLinesMap = comboLinesMap,
            RecipeLinesMap = recipeLinesMap,
            AllowNegativeStock = allowNegativeStock,
        }, null);
    }

    public static async Task ApplySaleStockAsync(
        ZKTecoDbContext db,
        Guid storeId,
        PosSaleOrder order,
        List<PosSaleOrderLine> lines,
        SaleStockPlan plan,
        string? createdBy)
    {
        var unitRates = await LoadUnitConversionRatesAsync(db, lines.Select(l => l.UnitId));
        foreach (var line in lines)
        {
            var p = plan.Products[line.ProductId];
            plan.Variants.TryGetValue(line.VariantId ?? Guid.Empty, out var soldVariant);
            if (line.VariantId == null) soldVariant = null;

            // Variant: Qty theo ĐVT biến thể (StockDeltaInBase tự quy đổi).
            // Không variant: Qty × ConversionRate của PosProductUnit → cơ bản.
            var deductQty = soldVariant != null
                ? line.Qty
                : QtyInBase(line.Qty, line.UnitId, unitRates);

            var recipeLines = RecipeFor(plan.RecipeLinesMap, p.Id, soldVariant?.Id, line.UnitId);
            if (soldVariant != null && recipeLines.Count == 0
                && PosProductTypeRules.TracksInventory(p.ProductType))
            {
                var note = $"Bán hàng POS — {soldVariant.SkuCode}";
                await ApplyFefoSaleDeductionAsync(
                    db, storeId, order, p, soldVariant, deductQty, note, createdBy, plan);
            }
            else if (recipeLines.Count > 0)
            {
                foreach (var cl in recipeLines)
                {
                    var comp = plan.Products[cl.ComponentProductId];
                    var deduct = cl.Qty * (cl.UnitId != null ? line.Qty : deductQty);
                    await ApplyFefoComboComponentSaleAsync(
                        db, storeId, order, comp, deduct,
                        $"Định lượng: {p.Name}", createdBy, plan.AllowNegativeStock);
                }
            }
            else if (p.ProductType == PosProductType.Combo &&
                     plan.ComboLinesMap.TryGetValue(p.Id, out var comboLines))
            {
                foreach (var cl in comboLines)
                {
                    var comp = plan.Products[cl.ComponentProductId];
                    var compRecipe = ComboComponentRecipe(plan.RecipeLinesMap, comp);
                    if (compRecipe.Count > 0)
                    {
                        foreach (var rl in compRecipe)
                        {
                            if (!plan.Products.TryGetValue(rl.ComponentProductId, out var nvl)) continue;
                            await ApplyFefoComboComponentSaleAsync(
                                db, storeId, order, nvl, rl.Qty * cl.Qty * deductQty,
                                $"Bán combo: {p.Name} — định lượng {comp.Name}", createdBy, plan.AllowNegativeStock);
                        }
                        continue;
                    }
                    if (!comp.TracksOwnStock()) continue;
                    var deduct = cl.Qty * deductQty;
                    await ApplyFefoComboComponentSaleAsync(
                        db, storeId, order, comp, deduct,
                        $"Bán combo: {p.Name}", createdBy, plan.AllowNegativeStock);
                }
                if (p.ComboTrackStock)
                {
                    await ApplyFefoSaleDeductionAsync(
                        db, storeId, order, p, null, deductQty, $"Bán combo: {p.Name}", createdBy, plan);
                }
            }
            else if (p.ProductType == PosProductType.Service)
            {
                // Dịch vụ: không trừ tồn — chỉ ghi giá vốn (SL 0) để báo cáo lãi lỗ tính đúng giá vốn món.
                if (p.CostPrice > 0)
                {
                    db.PosStockTransactions.Add(new PosStockTransaction
                    {
                        Id = Guid.NewGuid(),
                        StoreId = storeId,
                        ProductId = p.Id,
                        TransactionType = PosStockTransactionType.Sale,
                        QtyChange = 0,
                        QtyAfter = p.OnHandQty,
                        UnitCost = p.CostPrice,
                        LineAmount = Math.Round(p.CostPrice * line.Qty, 4),
                        ReferenceNo = order.OrderNo,
                        SaleOrderId = order.Id,
                        Note = ServiceCostNote,
                        IsActive = true,
                        CreatedBy = createdBy,
                    });
                }
            }
            else if (p.SkipsOwnSaleStock())
            {
                // Topping tắt «Quản lý tồn kho» bán thành dòng riêng: khớp bước kiểm tồn / giữ chỗ (không trừ) — trước
                // đây vẫn trừ nên tồn âm dần và có thẻ kho bán.
            }
            else
            {
                await ApplyFefoSaleDeductionAsync(
                    db, storeId, order, p, null, deductQty, "Bán hàng POS", createdBy, plan);
            }

            // Topping gắn dòng: trừ tồn = SL món × SL topping.
            foreach (var pick in ParseToppingPicks(line.ToppingsJson))
            {
                if (!plan.Products.TryGetValue(pick.ProductId, out var toppingProduct)) continue;
                if (toppingProduct.ProductType == PosProductType.Service) continue;
                var toppingQty = line.Qty * pick.Qty;
                var toppingHasRecipe = RecipeFor(plan.RecipeLinesMap, toppingProduct.Id, null).Count > 0;
                // Topping tắt «Quản lý tồn kho» và không định lượng: bán không trừ tồn (quán nước tự làm trân châu…).
                if (!toppingHasRecipe && toppingProduct.SkipsOwnSaleStock()) continue;
                // Topping có định lượng (trân châu = bột năng + đường…): trừ NVL — khớp lúc kiểm tra tồn / giữ chỗ
                // (Prepare / ComputeDraftReserveNeeds nhận topping như một dòng bán), không trừ chính topping.
                var toppingRecipe = RecipeFor(plan.RecipeLinesMap, toppingProduct.Id, null);
                if (toppingRecipe.Count > 0)
                {
                    foreach (var cl in toppingRecipe)
                    {
                        if (!plan.Products.TryGetValue(cl.ComponentProductId, out var comp)) continue;
                        await ApplyFefoComboComponentSaleAsync(
                            db, storeId, order, comp, cl.Qty * toppingQty,
                            $"Định lượng: {toppingProduct.Name}", createdBy, plan.AllowNegativeStock);
                    }
                    continue;
                }
                await ApplyFefoSaleDeductionAsync(
                    db, storeId, order, toppingProduct, null, toppingQty,
                    $"Topping — {p.Name}", createdBy, plan);
            }
        }

        foreach (var pid in plan.ProductsNeedingVariantSync)
            await PosVariantStockHelper.SyncParentStockFromVariantsAsync(db, plan.Products[pid]);
    }

    /// <param name="returnQty">Biến thể: SL theo ĐVT biến thể; không biến thể: SL đơn vị cơ bản (đã quy đổi ĐVT bán).</param>
    /// <returns>Giá vốn hàng trả (cộng lại kho).</returns>
    public static async Task<decimal> ApplySaleReturnLineAsync(
        ZKTecoDbContext db,
        Guid storeId,
        PosSaleOrder order,
        PosProduct product,
        PosProductVariant? variant,
        decimal returnQty,
        decimal lineRefund,
        string returnNo,
        string note,
        string? createdBy,
        HashSet<Guid> touchedProducts)
    {
        decimal txChange;
        decimal qtyAfter;
        if (variant != null)
        {
            txChange = PosVariantStockHelper.StockDeltaInBase(variant, returnQty);
            qtyAfter = PosVariantStockHelper.ApplyStockDelta(product, variant, returnQty, add: true);
            variant.UpdatedAt = DateTime.UtcNow;
            variant.UpdatedBy = createdBy;
            product.UpdatedAt = DateTime.UtcNow;
            product.UpdatedBy = createdBy;
            if (!PosVariantStockHelper.IsUnitOnlyVariant(variant.AttributeJson))
                touchedProducts.Add(product.Id);
        }
        else
        {
            product.OnHandQty += returnQty;
            product.UpdatedAt = DateTime.UtcNow;
            product.UpdatedBy = createdBy;
            qtyAfter = product.OnHandQty;
            txChange = returnQty;
        }

        var lotRestores = await PosStockLotHelper.PlanReturnLotRestoreAsync(
            db, storeId, order.Id, product.Id, variant?.Id, txChange,
            await SaleUnitCostAsync(db, storeId, order.Id, product.Id, variant?.Id, ResolveUnitCost(product, variant)));
        await PosStockLotHelper.ApplyReturnLotRestoreAsync(db, storeId, lotRestores, createdBy);

        // Hàng trả nhập lại kho theo giá vốn LÚC BÁN → tính lại giá vốn bình quân như một lần nhập. Trước đây giữ
        // nguyên: bán hết lô 100, nhập lô 200, khách trả 10 cái lô cũ → bình quân vẫn 200 (đúng 150), giá vốn các lần
        // bán sau và giá trị tồn bị thổi lên.
        var restoredValue = lotRestores.Sum(a => a.Qty * a.UnitCost);
        if (txChange > 0 && restoredValue > 0)
        {
            if (variant != null && !PosVariantStockHelper.IsUnitOnlyVariant(variant.AttributeJson))
            {
                if (returnQty > 0)
                    variant.CostPrice = Math.Round(PosPurchaseStockHelper.WeightedAverageCost(
                        variant.OnHandQty - returnQty, variant.CostPrice, returnQty, restoredValue / returnQty), 4);
            }
            else
            {
                product.CostPrice = Math.Round(PosPurchaseStockHelper.WeightedAverageCost(
                    product.OnHandQty - txChange, product.CostPrice, txChange, restoredValue / txChange), 4);
            }
        }

        var firstAlloc = true;
        foreach (var alloc in lotRestores)
        {
            db.PosStockTransactions.Add(new PosStockTransaction
            {
                Id = Guid.NewGuid(),
                StoreId = storeId,
                ProductId = product.Id,
                VariantId = variant?.Id,
                LotId = alloc.LotId,
                TransactionType = PosStockTransactionType.Return,
                QtyChange = alloc.Qty,
                QtyAfter = qtyAfter,
                UnitCost = alloc.UnitCost,
                LineAmount = firstAlloc ? lineRefund : 0,
                ReferenceNo = returnNo,
                SaleOrderId = order.Id,
                Note = note,
                IsActive = true,
                CreatedBy = createdBy,
            });
            firstAlloc = false;
        }
        return lotRestores.Sum(a => a.Qty * a.UnitCost);
    }

    public static async Task<decimal> ApplyComboReturnComponentAsync(
        ZKTecoDbContext db,
        Guid storeId,
        PosSaleOrder order,
        PosProduct component,
        decimal restoreQty,
        decimal lineRefund,
        string returnNo,
        string note,
        string? createdBy)
    {
        component.OnHandQty += restoreQty;
        component.UpdatedAt = DateTime.UtcNow;
        component.UpdatedBy = createdBy;

        var lotRestores = await PosStockLotHelper.PlanReturnLotRestoreAsync(
            db, storeId, order.Id, component.Id, null, restoreQty,
            await SaleUnitCostAsync(db, storeId, order.Id, component.Id, null, component.CostPrice));
        await PosStockLotHelper.ApplyReturnLotRestoreAsync(db, storeId, lotRestores, createdBy);

        var firstComboAlloc = true;
        foreach (var alloc in lotRestores)
        {
            db.PosStockTransactions.Add(new PosStockTransaction
            {
                Id = Guid.NewGuid(),
                StoreId = storeId,
                ProductId = component.Id,
                LotId = alloc.LotId,
                TransactionType = PosStockTransactionType.Return,
                QtyChange = alloc.Qty,
                QtyAfter = component.OnHandQty,
                UnitCost = alloc.UnitCost,
                LineAmount = firstComboAlloc ? lineRefund : 0,
                ReferenceNo = returnNo,
                SaleOrderId = order.Id,
                Note = note,
                IsActive = true,
                CreatedBy = createdBy,
            });
            firstComboAlloc = false;
        }
        return lotRestores.Sum(a => a.Qty * a.UnitCost);
    }

    /// <summary>Hoàn topping gắn dòng khi trả món (SL topping = SL trả × SL topping trên dòng).</summary>
    /// <param name="costByTopping">Nếu có: cộng giá vốn hoàn theo từng topping (ghi vào sổ trả hàng).</param>
    public static async Task<decimal> ApplyToppingReturnAsync(
        ZKTecoDbContext db, Guid storeId, PosSaleOrder order, PosSaleOrderLine line, decimal returnQty,
        string returnNo, string note, string? createdBy, Dictionary<Guid, decimal>? costByTopping = null)
    {
        decimal cost = 0;
        var picks = ParseToppingPicks(line.ToppingsJson);
        if (picks.Count == 0) return 0;
        // Phần đã trừ lúc bán (thẻ kho của đơn): hoàn theo tỷ lệ SL trả / SL đã bán, không theo định lượng / cờ tồn
        // HIỆN TẠI — sửa định lượng trân châu 20g → 30g sau khi bán thì trước đây hoàn 30g dù chỉ trừ 20g.
        var soldRows = await db.PosStockTransactions.AsNoTracking()
            .Where(t => t.SaleOrderId == order.Id && t.StoreId == storeId && t.Deleted == null && t.IsActive
                        && t.TransactionType == PosStockTransactionType.Sale && t.QtyChange < 0 && t.Note != null
                        && (t.Note.StartsWith("Định lượng: ") || t.Note.StartsWith("Topping — ")))
            .GroupBy(t => new { t.Note, t.ProductId })
            .Select(g => new { Note = g.Key.Note!, g.Key.ProductId, Qty = g.Sum(x => -x.QtyChange) })
            .ToListAsync();
        var liveLines = order.Lines.Where(l => l.Deleted == null).ToList();
        foreach (var pick in picks)
        {
            var before = cost;
            var topping = await db.PosProducts.IgnoreQueryFilters().AsTracking()
                .FirstOrDefaultAsync(p => p.Id == pick.ProductId && p.StoreId == storeId);
            if (topping == null || topping.ProductType == PosProductType.Service) continue;
            var toppingQty = returnQty * pick.Qty;
            var soldAsPick = liveLines.Sum(l => l.Qty * ParseToppingPicks(l.ToppingsJson)
                .Where(x => x.ProductId == topping.Id).Sum(x => x.Qty));
            var soldStandalone = liveLines.Where(l => l.ProductId == topping.Id).Sum(l => l.Qty);
            var recipeRows = soldRows.Where(r => r.Note == "Định lượng: " + topping.Name).ToList();
            var plainRows = soldRows.Where(r => r.ProductId == topping.Id && r.Note.StartsWith("Topping — ")).ToList();
            if (recipeRows.Count > 0 && soldAsPick + soldStandalone > 0)
            {
                var ratio = toppingQty / (soldAsPick + soldStandalone);
                foreach (var r in recipeRows)
                {
                    var comp = await db.PosProducts.AsTracking()
                        .FirstOrDefaultAsync(p => p.Id == r.ProductId && p.StoreId == storeId);
                    if (comp == null) continue;
                    cost += await ApplyComboReturnComponentAsync(
                        db, storeId, order, comp, r.Qty * ratio, 0, returnNo,
                        $"{note} — {PosSaleReturnLedger.RecipeReturnMarker} {topping.Name}", createdBy);
                }
                if (costByTopping != null && cost != before)
                    costByTopping[topping.Id] = costByTopping.GetValueOrDefault(topping.Id) + (cost - before);
                continue;
            }
            if (plainRows.Count > 0 && soldAsPick > 0)
            {
                var restore = plainRows.Sum(r => r.Qty) * toppingQty / soldAsPick;
                cost += await ApplyComboReturnComponentAsync(
                    db, storeId, order, topping, restore, 0, returnNo, $"{note} — topping", createdBy);
                if (costByTopping != null && cost != before)
                    costByTopping[topping.Id] = costByTopping.GetValueOrDefault(topping.Id) + (cost - before);
                continue;
            }
            if (soldRows.Count > 0)
                continue; // đơn có ghi thẻ kho topping / định lượng nhưng không có của topping này → lúc bán không trừ
            // Đơn cũ không tách được thẻ kho: theo định lượng / cờ tồn hiện tại như trước.
            // Topping có định lượng: lúc bán trừ NVL → trả hàng cộng lại NVL.
            var recipe = await db.PosProductRecipeLines.AsNoTracking()
                .Where(c => c.ParentProductId == topping.Id && c.StoreId == storeId && c.Deleted == null
                            && c.VariantId == null && c.UnitId == null)
                .ToListAsync();
            if (recipe.Count > 0)
            {
                foreach (var cl in recipe)
                {
                    var comp = await db.PosProducts.AsTracking()
                        .FirstOrDefaultAsync(p => p.Id == cl.ComponentProductId && p.StoreId == storeId && p.Deleted == null);
                    if (comp == null) continue;
                    cost += await ApplyComboReturnComponentAsync(
                        db, storeId, order, comp, cl.Qty * toppingQty, 0, returnNo,
                        $"{note} — {PosSaleReturnLedger.RecipeReturnMarker} {topping.Name}", createdBy);
                }
            }
            else if (!topping.SkipsOwnSaleStock())
            {
                // Topping tắt «Quản lý tồn kho»: lúc bán không trừ → trả hàng không cộng lại.
                cost += await ApplyComboReturnComponentAsync(
                    db, storeId, order, topping, toppingQty, 0, returnNo, $"{note} — topping", createdBy);
            }
            if (costByTopping != null && cost != before)
                costByTopping[topping.Id] = costByTopping.GetValueOrDefault(topping.Id) + (cost - before);
        }
        return cost;
    }

    public static async Task<bool> HasReturnBeenVoidedAsync(
        ZKTecoDbContext db, Guid storeId, Guid orderId, string returnNo)
    {
        var ledger = await db.PosSaleReturnLines.AsNoTracking()
            .Where(r => r.SaleOrderId == orderId && r.StoreId == storeId && r.Deleted == null && r.ReturnNo == returnNo)
            .Select(r => r.IsVoided)
            .ToListAsync();
        if (ledger.Count > 0) return ledger.All(v => v);
        return await db.PosStockTransactions.AsNoTracking().AnyAsync(t =>
            t.SaleOrderId == orderId && t.StoreId == storeId && t.Deleted == null &&
            t.ReferenceNo == returnNo &&
            t.Note != null && t.Note.StartsWith(VoidReturnNotePrefix(returnNo)));
    }

    /// <summary>Hủy phiếu trả hàng bán — trừ lại kho, hoàn tác tiền trên đơn.</summary>
    public static async Task<(decimal RefundReversed, List<(Guid ProductId, Guid? VariantId, decimal Qty)> WarrantyLines, string? Error)>
        ReverseCustomerSaleReturnAsync(
            ZKTecoDbContext db,
            Guid storeId,
            PosSaleOrder order,
            string returnNo,
            string? createdBy)
    {
        if (await HasReturnBeenVoidedAsync(db, storeId, order.Id, returnNo))
            return (0, [], "Phiếu trả đã hủy");

        // DbContext mặc định NoTracking — thiếu AsTracking khiến "tx.IsActive = false" dưới đây
        // không được lưu, làm phiếu trả vẫn tính là "còn hiệu lực" sau khi đã hủy (order.Total
        // hoàn tác đúng nhưng ReturnStatus/ReturnedQty hiển thị sai — dữ liệu không đồng bộ).
        var txs = await db.PosStockTransactions
            .AsTracking()
            .Where(t => t.SaleOrderId == order.Id && t.StoreId == storeId &&
                        t.Deleted == null && t.IsActive &&
                        t.TransactionType == PosStockTransactionType.Return &&
                        t.ReferenceNo == returnNo &&
                        (t.Note == null || !t.Note.StartsWith("Hủy đơn")))
            .ToListAsync();

        var ledgerRows = await db.PosSaleReturnLines.AsTracking()
            .Where(r => r.SaleOrderId == order.Id && r.StoreId == storeId && r.Deleted == null &&
                        r.ReturnNo == returnNo && !r.IsVoided)
            .ToListAsync();
        if (txs.Count == 0 && ledgerRows.Count == 0)
            return (0, [], "Không tìm thấy phiếu trả hoặc đã hủy");

        // Sổ trả hàng là nguồn tiền hoàn; phiếu cũ: thẻ kho (combo / định lượng ghi trùng theo thành phần → lấy 1 lần).
        var refundTotal = ledgerRows.Count > 0
            ? ledgerRows.Sum(r => r.RefundAmount)
            : PosSaleReturnLedger.LegacySlipRefund(txs);
        foreach (var r in ledgerRows)
        {
            r.IsVoided = true;
            r.VoidedAt = DateTime.UtcNow;
            r.UpdatedAt = DateTime.UtcNow;
            r.UpdatedBy = createdBy;
        }

        var productIds = txs.Select(t => t.ProductId).Distinct().ToList();
        var products = await db.PosProducts
            .AsTracking()
            .Where(p => productIds.Contains(p.Id) && p.StoreId == storeId && p.Deleted == null)
            .ToDictionaryAsync(p => p.Id);

        var variantIds = txs.Where(t => t.VariantId.HasValue).Select(t => t.VariantId!.Value).Distinct().ToList();
        var variants = variantIds.Count == 0
            ? new Dictionary<Guid, PosProductVariant>()
            : await db.PosProductVariants
                .AsTracking()
                .Where(v => variantIds.Contains(v.Id) && v.StoreId == storeId && v.Deleted == null)
                .ToDictionaryAsync(v => v.Id);

        var touchedProducts = new HashSet<Guid>();
        var warrantyLines = new List<(Guid ProductId, Guid? VariantId, decimal Qty)>();
        var voidNote = VoidReturnNotePrefix(returnNo);

        // Cửa hàng cho bán âm: tồn đang âm vẫn hủy được phiếu trả (như lúc bán) — trước đây luôn chặn nên đơn kẹt,
        // không hủy được phiếu trả cũng không hủy được đơn.
        var allowNegativeStock = await db.PosStoreSellSettings.AsNoTracking()
            .Where(s => s.StoreId == storeId)
            .Select(s => s.AllowNegativeStock)
            .FirstOrDefaultAsync();
        foreach (var tx in txs)
        {
            if (!products.TryGetValue(tx.ProductId, out var product)) continue;
            PosProductVariant? variant = null;
            if (tx.VariantId.HasValue)
                variants.TryGetValue(tx.VariantId.Value, out variant);

            var deduct = tx.QtyChange;
            decimal qtyAfter;
            if (variant != null)
            {
                // tx.QtyChange đã được quy đổi sang đơn vị cơ bản khi tạo phiếu trả (StockDeltaInBase)
                // — nếu gọi lại ApplyStockDelta (vốn nhận đầu vào ở đơn vị bán và tự quy đổi) sẽ bị
                // quy đổi 2 lần, trừ kho sai (VD: trả 2 Thùng = 5 đơn vị cơ bản, hủy trả lại trừ tiếp
                // 5 × hệ số quy đổi thay vì chỉ 5). Trừ thẳng theo đơn vị cơ bản đã lưu.
                if (PosVariantStockHelper.IsUnitOnlyVariant(variant.AttributeJson))
                {
                    product.CostPrice = PosPurchaseStockHelper.ReverseWeightedAverageCost(
                        product.OnHandQty, product.CostPrice, deduct, tx.UnitCost ?? 0);
                    product.OnHandQty -= deduct;
                    qtyAfter = product.OnHandQty;
                }
                else
                {
                    variant.CostPrice = PosPurchaseStockHelper.ReverseWeightedAverageCost(
                        variant.OnHandQty, variant.CostPrice, deduct, tx.UnitCost ?? 0);
                    variant.OnHandQty -= deduct;
                    qtyAfter = variant.OnHandQty;
                    touchedProducts.Add(product.Id);
                }
                variant.UpdatedAt = DateTime.UtcNow;
                variant.UpdatedBy = createdBy;
                product.UpdatedAt = DateTime.UtcNow;
                product.UpdatedBy = createdBy;
            }
            else
            {
                if (!allowNegativeStock && product.OnHandQty < deduct)
                    return (0, [], $"Không đủ tồn để hủy trả: {product.Name}");
                // Hủy phiếu trả = bỏ lần «nhập lại» theo giá vốn lúc bán → tính ngược giá vốn bình quân.
                product.CostPrice = PosPurchaseStockHelper.ReverseWeightedAverageCost(
                    product.OnHandQty, product.CostPrice, deduct, tx.UnitCost ?? 0);
                product.OnHandQty -= deduct;
                product.UpdatedAt = DateTime.UtcNow;
                product.UpdatedBy = createdBy;
                qtyAfter = product.OnHandQty;
            }

            if (tx.LotId.HasValue)
            {
                var (lotOk, lotErr) = await PosStockLotHelper.DeductLotQtyAsync(
                    db, storeId, tx.LotId.Value, deduct, createdBy);
                if (!lotOk)
                    return (0, [], lotErr);
            }

            tx.IsActive = false;

            db.PosStockTransactions.Add(new PosStockTransaction
            {
                Id = Guid.NewGuid(),
                StoreId = storeId,
                ProductId = product.Id,
                VariantId = variant?.Id,
                LotId = tx.LotId,
                TransactionType = PosStockTransactionType.StockOut,
                QtyChange = -deduct,
                QtyAfter = qtyAfter,
                UnitCost = tx.UnitCost,
                ReferenceNo = returnNo,
                SaleOrderId = order.Id,
                Note = voidNote,
                IsActive = true,
                CreatedBy = createdBy,
            });

            // MarkReturnedAsync (lúc trả hàng) nhận Qty ở đơn vị bán — Unmark cũng phải cùng đơn vị,
            // nếu không "Take(N)" số phiếu bảo hành cần khôi phục sẽ sai khi có quy đổi ĐVT.
            var warrantyQty = PosVariantStockHelper.ToSaleUnitQty(deduct, variant?.AttributeJson);
            warrantyLines.Add((tx.ProductId, tx.VariantId, warrantyQty));
        }

        foreach (var pid in touchedProducts)
            await PosVariantStockHelper.SyncParentStockFromVariantsAsync(db, products[pid]);

        // Phiếu có sổ trả hàng: số cần khôi phục bảo hành = SL trả theo ĐVT bán ghi trên sổ. Thẻ kho ở đơn vị cơ bản →
        // dòng bán theo ĐVT «Thùng 24» khôi phục 24 phiếu bảo hành thay vì 1 (kéo theo phiếu của lần trả khác còn hiệu lực).
        var ledgerWarranty = await db.PosSaleReturnLines.AsNoTracking()
            .Where(r => r.SaleOrderId == order.Id && r.StoreId == storeId && r.Deleted == null && r.ReturnNo == returnNo)
            .GroupBy(r => new { r.ProductId, r.VariantId })
            .Select(g => new { g.Key.ProductId, g.Key.VariantId, Qty = g.Sum(x => x.Qty) })
            .ToListAsync();
        if (ledgerWarranty.Count > 0)
            warrantyLines = ledgerWarranty.Select(x => (x.ProductId, x.VariantId, x.Qty)).ToList();

        // Lúc trả chỉ phần hoàn tiền mặt (phiếu chi) làm giảm tiền đã trả; phần trừ nợ thì không
        // → hủy phiếu chỉ cộng lại đúng phần đó (phần trừ nợ cộng lại vào nợ ở ReverseCustomerOnReturnVoidAsync).
        var cashMarker = $"{ZKTecoADMS.Infrastructure.Services.PosFinanceSyncHelper.CustomerReturnMarker}{order.Id}|{returnNo}";
        var cashRefunded = await db.CashTransactions.AsNoTracking()
            .Where(c => c.StoreId == storeId && c.Deleted == null && c.IsActive && c.InternalNote == cashMarker)
            .SumAsync(c => (decimal?)c.Amount) ?? 0m;
        order.Total += refundTotal;
        // Phiếu chi của đúng phiếu trả này = số tiền mặt đã hoàn (có thể gồm phần VAT trả lại) → cộng lại đủ số đó.
        order.PaidAmount += cashRefunded;
        order.SubTotal += refundTotal;
        order.UpdatedAt = DateTime.UtcNow;
        order.UpdatedBy = createdBy;

        return (refundTotal, warrantyLines, null);
    }

    /// <param name="debtCap">Trần tiền nợ cộng lại (tiền hàng + VAT đã trả lại); null = tiền hàng.</param>
    public static async Task ReverseCustomerOnReturnVoidAsync(
        ZKTecoDbContext db, Guid storeId, PosSaleOrder order, decimal refundTotal, decimal? debtCap = null)
    {
        if (!order.CustomerId.HasValue || refundTotal <= 0) return;
        var customer = await db.PosCustomers.AsTracking()
            .FirstOrDefaultAsync(c => c.Id == order.CustomerId && c.StoreId == storeId && c.Deleted == null);
        if (customer == null) return;
        customer.TotalPurchase += refundTotal;
        // Phải thu gồm VAT / phụ thu / phí giao như lúc bán (trước đây chỉ tiền hàng).
        var balanceAfterVoid = order.PayableTotal - order.PaidAmount;
        var debtIncrease = Math.Min(debtCap ?? refundTotal, Math.Max(0, balanceAfterVoid));
        var before = customer.CurrentDebt;
        if (debtIncrease > 0)
            customer.CurrentDebt += debtIncrease;
        PosDebtLedger.Add(db, storeId, PosDebtLedger.Customer, customer.Id, before, customer.CurrentDebt,
            "ReturnVoid", order.Id, order.OrderNo, "Hủy phiếu trả hàng", branchId: order.BranchId);
        customer.UpdatedAt = DateTime.UtcNow;
    }

    /// <summary>Mã HĐ: HD + dd + MM + yyyy + STT (giờ VN). 0001…9999 rồi 10000…; qua ngày reset 0001.</summary>
    public static bool TryParseHdOrderNoDate(string? orderNo, out DateTime dateVn)
    {
        dateVn = default;
        if (string.IsNullOrWhiteSpace(orderNo) || orderNo.Length < 10) return false;
        if (!orderNo.StartsWith("HD", StringComparison.OrdinalIgnoreCase)) return false;
        var body = orderNo[2..];
        if (body.Length < 8) return false;
        if (!int.TryParse(body.AsSpan(0, 2), out var d) ||
            !int.TryParse(body.AsSpan(2, 2), out var m) ||
            !int.TryParse(body.AsSpan(4, 4), out var y))
            return false;
        try
        {
            dateVn = new DateTime(y, m, d);
            return true;
        }
        catch
        {
            return false;
        }
    }

    public static bool IsOfficialHdOrderNo(string? orderNo) =>
        TryParseHdOrderNoDate(orderNo, out _);

    /// <summary>Chỉ cấp số HĐ mới cho TMP / BAN / mã trống — giữ HDddMMyyyy đã gán (nháp bàn ngày cũ).</summary>
    public static bool NeedsOfficialOrderNo(string? orderNo) =>
        !IsOfficialHdOrderNo(orderNo);

    public static bool IsClosedOffDay(string? orderNo, DateTime createdAtUtc, DateTime saleAtUtc)
    {
        var saleVn = VnTimeHelper.UtcToVn(saleAtUtc).Date;
        if (TryParseHdOrderNoDate(orderNo, out var noDate))
            return noDate.Date != saleVn;
        return VnTimeHelper.UtcToVn(createdAtUtc).Date != saleVn;
    }

    public static async Task<string> NextOrderNoAsync(
        ZKTecoDbContext db, Guid storeId, DateTime? saleDate = null)
    {
        var local = saleDate.HasValue ? VnTimeHelper.UtcToVn(saleDate.Value) : VnTimeHelper.NowVn();
        var prefix = $"HD{local.Day:D2}{local.Month:D2}{local.Year}";
        // Chỉ lấy 1 mã lớn nhất trong ngày (ORDER BY length+lex) — tránh load toàn bộ OrderNo khi data lớn.
        var maxNo = await db.PosSaleOrders.IgnoreQueryFilters()
            .AsNoTracking()
            .Where(o => o.StoreId == storeId
                && o.OrderNo.StartsWith(prefix)
                && o.OrderNo.Length > prefix.Length)
            .OrderByDescending(o => o.OrderNo.Length)
            .ThenByDescending(o => o.OrderNo)
            .Select(o => o.OrderNo)
            .FirstOrDefaultAsync();
        var max = 0;
        if (maxNo != null && maxNo.Length > prefix.Length
            && int.TryParse(maxNo.AsSpan(prefix.Length), out var n))
            max = n;
        var next = max + 1;
        // Hỗ trợ > 9999 đơn/ngày: D4 cho 1..9999, sau đó không pad (HD…10000).
        return next <= 9999
            ? prefix + next.ToString("D4")
            : prefix + next.ToString();
    }

    /// <summary>Thứ tự HĐ trong ngày và tổng tiền HĐ tích lũy đến đơn này.</summary>
    public static async Task<(int DailyOrderIndex, decimal DailySalesTotal)> GetDailyPrintContextAsync(
        ZKTecoDbContext db, Guid storeId, PosSaleOrder order)
    {
        if (order.Status != PosSaleOrderStatus.Completed)
            return (0, 0);

        var anchor = order.SaleDate ?? order.CreatedAt;
        // Chuyển mốc ngày VN → lấy cửa sổ ±1 ngày rồi lọc client (tránh string.Compare trên SQL).
        var windowStart = anchor.AddDays(-1);
        var windowEnd = anchor.AddDays(1);

        var dayOrders = await db.PosSaleOrders.AsNoTracking()
            .Where(o => o.StoreId == storeId && o.Deleted == null && o.IsActive
                && o.Status == PosSaleOrderStatus.Completed
                && (o.SaleDate ?? o.CreatedAt) >= windowStart
                && (o.SaleDate ?? o.CreatedAt) < windowEnd)
            .Select(o => new
            {
                Time = o.SaleDate ?? o.CreatedAt,
                o.OrderNo,
                o.Total,
            })
            .ToListAsync();

        var orderDay = VnTimeHelper.UtcToVn(anchor).Date;
        var sameDay = dayOrders
            .Where(o => VnTimeHelper.UtcToVn(o.Time).Date == orderDay)
            .ToList();

        var orderNo = order.OrderNo ?? "";
        var index = sameDay.Count(o =>
            o.Time < anchor
            || (o.Time == anchor
                && string.Compare(o.OrderNo, orderNo, StringComparison.Ordinal) <= 0));

        var cumulative = sameDay
            .Where(o =>
                o.Time < anchor
                || (o.Time == anchor
                    && string.Compare(o.OrderNo, orderNo, StringComparison.Ordinal) <= 0))
            .Sum(o => o.Total);

        return (index, cumulative);
    }

    public static async Task<string> NextCustomerCodeAsync(ZKTecoDbContext db, Guid storeId)
    {
        const string prefix = "KH";
        var existing = await db.PosCustomers.AsNoTracking()
            .Where(c => c.StoreId == storeId && c.CustomerCode.StartsWith(prefix))
            .Select(c => c.CustomerCode)
            .ToListAsync();
        var max = 0;
        foreach (var no in existing)
        {
            var numPart = no.Length > 2 ? no[2..] : "";
            if (int.TryParse(numPart, out var n) && n > max) max = n;
        }
        return prefix + (max + 1).ToString("D6");
    }
}
