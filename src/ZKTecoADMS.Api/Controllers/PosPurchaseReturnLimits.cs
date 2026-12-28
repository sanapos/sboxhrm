using Microsoft.EntityFrameworkCore;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Domain.Enums;
using ZKTecoADMS.Infrastructure;

namespace ZKTecoADMS.Api.Controllers;

/// <summary>
/// Giới hạn trả hàng NCC theo phiếu nhập gốc và giá trị trả lại thực (sau chiết khấu dòng + chiết khấu phiếu phân bổ),
/// cùng số tiền trả hàng đã trừ vào công nợ của từng phiếu nhập (để thanh toán NCC không trả quá).
/// Mọi SL so sánh theo đơn vị tồn (ĐVT quy đổi / biến thể chỉ-ĐVT đều quy về hàng cha).
/// </summary>
internal static class PosPurchaseReturnLimits
{
    public readonly record struct Key(Guid ProductId, Guid? VariantId);

    /// <summary>Một dòng phiếu nhập gốc đã quy đổi: SL tồn, tỷ lệ ĐVT, giá trị thực (gồm VAT, trừ CK phiếu phân bổ).</summary>
    public sealed record SourceLine(PosStockReceiptLine Line, Key Key, decimal BaseQty, decimal Rate, decimal NetValue,
        decimal AllocDiscount);

    public sealed class SourceInfo
    {
        public required PosStockReceipt Receipt { get; init; }
        public required List<SourceLine> Lines { get; init; }
        /// <summary>SL (đơn vị tồn) đã trả / đang chờ trả ở các phiếu trả khác (tạm + hoàn thành, chưa hủy).</summary>
        public required Dictionary<Key, decimal> ReturnedBase { get; init; }
        public required Dictionary<Guid, PosProduct> Products { get; init; }

        public decimal ReceivedBase(Key k) => Lines.Where(l => l.Key == k).Sum(l => l.BaseQty);

        /// <summary>Giá trị thực mỗi đơn vị tồn của hàng trong phiếu gốc (gồm VAT, trừ CK dòng + CK phiếu).</summary>
        public decimal ValuePerBase(Key k)
        {
            var q = ReceivedBase(k);
            return q > 0 ? Lines.Where(l => l.Key == k).Sum(l => l.NetValue) / q : 0;
        }

        public decimal Remaining(Key k) => Math.Max(0, ReceivedBase(k) - ReturnedBase.GetValueOrDefault(k));
    }

    sealed record VariantInfo(Guid ProductId, string? AttributeJson);

    static async Task<Dictionary<Guid, VariantInfo>> LoadVariantsAsync(ZKTecoDbContext db, Guid storeId, IEnumerable<Guid?> ids)
    {
        var list = ids.Where(x => x.HasValue).Select(x => x!.Value).Distinct().ToList();
        if (list.Count == 0) return [];
        // Kể cả biến thể đã tắt / đã xóa: phiếu cũ đã dùng nó.
        return await db.PosProductVariants.AsNoTracking().IgnoreQueryFilters()
            .Where(v => list.Contains(v.Id) && v.StoreId == storeId)
            .ToDictionaryAsync(v => v.Id, v => new VariantInfo(v.ProductId, v.AttributeJson));
    }

    /// <summary>Khóa so sánh + SL theo đơn vị tồn của một dòng (biến thể chỉ-ĐVT quy về hàng cha).</summary>
    static (Key Key, decimal BaseQty, decimal Rate) Resolve(
        Guid productId, Guid? variantId, decimal qty, string? unitName, decimal? storedBase, decimal? storedRate,
        Dictionary<Guid, VariantInfo> variants, Dictionary<(Guid ProductId, string Unit), decimal> unitRates)
    {
        if (variantId.HasValue && variants.TryGetValue(variantId.Value, out var v))
        {
            if (PosVariantStockHelper.IsUnitOnlyVariant(v.AttributeJson))
            {
                var r = storedRate is > 0 ? storedRate.Value : PosVariantStockHelper.ParseConversionRate(v.AttributeJson);
                return (new Key(productId, null), storedBase ?? qty * r, r);
            }
            return (new Key(productId, variantId), storedBase ?? qty, 1m);
        }
        var rate = storedRate is > 0 ? storedRate.Value : PosPurchaseStockHelper.UnitRate(unitRates, productId, unitName);
        return (new Key(productId, null), storedBase ?? qty * rate, rate);
    }

    /// <summary>
    /// Nạp phiếu nhập gốc (phải đã hoàn thành) + SL đã trả ở các phiếu trả khác (trừ <paramref name="excludeReturnId"/>).
    /// </summary>
    public static async Task<(SourceInfo? Info, string? Error)> LoadSourceAsync(
        ZKTecoDbContext db, Guid storeId, Guid receiptId, Guid? excludeReturnId)
    {
        var receipt = await db.PosStockReceipts.AsNoTracking()
            .Include(r => r.Lines)
            .FirstOrDefaultAsync(r => r.Id == receiptId && r.StoreId == storeId && r.Deleted == null);
        if (receipt == null) return (null, "Phiếu nhập gốc không hợp lệ");
        if (receipt.Status != PosPurchaseReceiptStatus.Completed)
            return (null, $"Phiếu nhập {receipt.ReceiptNo} chưa nhập kho hoặc đã hủy — chỉ trả hàng theo phiếu nhập đã hoàn thành");

        var srcLines = receipt.Lines.Where(l => l.Deleted == null).InEntryOrder();
        var returnLines = await db.PosPurchaseReturnLines.AsNoTracking()
            .Where(l => l.StoreId == storeId && l.Deleted == null &&
                        db.PosPurchaseReturns.Any(r => r.Id == l.ReturnId && r.SourceReceiptId == receiptId &&
                                                       r.StoreId == storeId && r.Deleted == null &&
                                                       r.Status != PosPurchaseReturnStatus.Cancelled &&
                                                       (excludeReturnId == null || r.Id != excludeReturnId)))
            .ToListAsync();

        var productIds = srcLines.Select(l => l.ProductId).Concat(returnLines.Select(l => l.ProductId)).Distinct().ToList();
        var products = await db.PosProducts.AsNoTracking()
            .Where(p => productIds.Contains(p.Id) && p.StoreId == storeId)
            .ToDictionaryAsync(p => p.Id);
        var variants = await LoadVariantsAsync(db, storeId,
            srcLines.Select(l => l.VariantId).Concat(returnLines.Select(l => l.VariantId)));
        var unitRates = await PosPurchaseStockHelper.LoadUnitRatesByNameAsync(db, productIds);

        var gross = srcLines.Sum(l => l.LineTotal + l.VatAmount);
        var receiptDiscount = Math.Clamp(receipt.DiscountAmount, 0, Math.Max(0, gross));
        var lines = new List<SourceLine>();
        foreach (var l in srcLines)
        {
            var (key, baseQty, rate) = Resolve(l.ProductId, l.VariantId, l.Qty, l.UnitName, l.BaseQty, l.ConversionRate,
                variants, unitRates);
            var lineGross = l.LineTotal + l.VatAmount;
            var alloc = gross > 0 ? receiptDiscount * lineGross / gross : 0;
            lines.Add(new SourceLine(l, key, baseQty, rate, Math.Max(0, lineGross - alloc), alloc));
        }

        var returned = new Dictionary<Key, decimal>();
        foreach (var l in returnLines)
        {
            var (key, baseQty, _) = Resolve(l.ProductId, l.VariantId, l.Qty, l.UnitName, l.BaseQty, l.ConversionRate,
                variants, unitRates);
            returned[key] = returned.GetValueOrDefault(key) + baseQty;
        }

        return (new SourceInfo { Receipt = receipt, Lines = lines, ReturnedBase = returned, Products = products }, null);
    }

    public sealed record ReturnLineCheck(Guid ProductId, Guid? VariantId, decimal Qty, string? UnitName, string Name);

    /// <summary>
    /// Kiểm SL trả từng hàng ≤ SL nhập − SL đã trả ở phiếu khác. Trả về giá trị trả tối đa (gồm VAT, sau CK) của các dòng.
    /// </summary>
    public static async Task<(decimal MaxValue, string? Error)> CheckLinesAsync(
        ZKTecoDbContext db, Guid storeId, SourceInfo src, IReadOnlyCollection<ReturnLineCheck> lines)
    {
        var productIds = lines.Select(l => l.ProductId).Distinct().ToList();
        var variants = await LoadVariantsAsync(db, storeId, lines.Select(l => l.VariantId));
        var unitRates = await PosPurchaseStockHelper.LoadUnitRatesByNameAsync(db, productIds);

        var want = new Dictionary<Key, decimal>();
        var names = new Dictionary<Key, string>();
        foreach (var l in lines)
        {
            var (key, baseQty, _) = Resolve(l.ProductId, l.VariantId, l.Qty, l.UnitName, null, null, variants, unitRates);
            want[key] = want.GetValueOrDefault(key) + baseQty;
            names.TryAdd(key, l.Name);
        }

        decimal maxValue = 0;
        foreach (var (key, qty) in want)
        {
            var received = src.ReceivedBase(key);
            var name = names[key];
            if (received <= 0)
                return (0, $"«{name}» không có trong phiếu nhập {src.Receipt.ReceiptNo}");
            var returned = src.ReturnedBase.GetValueOrDefault(key);
            var remaining = Math.Max(0, received - returned);
            if (qty > remaining + 0.00005m)
            {
                var unit = src.Products.TryGetValue(key.ProductId, out var p) ? p.BaseUnitName : "";
                return (0, remaining <= 0
                    ? $"«{name}» của phiếu nhập {src.Receipt.ReceiptNo} đã trả hết (nhập {received:0.###} {unit}, đã trả / đang trả ở phiếu khác {returned:0.###})"
                    : $"«{name}» chỉ còn trả được {remaining:0.###} {unit} theo phiếu nhập {src.Receipt.ReceiptNo} (nhập {received:0.###}, đã trả / đang trả ở phiếu khác {returned:0.###})");
            }
            maxValue += qty * src.ValuePerBase(key);
        }
        return (Math.Round(maxValue, 0, MidpointRounding.AwayFromZero), null);
    }

    /// <summary>
    /// Số tiền trả hàng NCC đã trừ vào công nợ của từng phiếu nhập: tổng (tiền hàng + VAT − giảm giá − tiền NCC đã hoàn)
    /// của phiếu trả ĐÃ HOÀN THÀNH gắn phiếu nhập đó.
    /// </summary>
    public static async Task<Dictionary<Guid, decimal>> ReturnCreditByReceiptAsync(
        ZKTecoDbContext db, Guid storeId, IReadOnlyCollection<Guid> receiptIds)
    {
        if (receiptIds.Count == 0) return [];
        var ids = receiptIds.Distinct().ToList();
        var rows = await db.PosPurchaseReturns.AsNoTracking()
            .Where(r => r.StoreId == storeId && r.Deleted == null && r.SourceReceiptId != null &&
                        ids.Contains(r.SourceReceiptId.Value) && r.Status == PosPurchaseReturnStatus.Completed)
            .GroupBy(r => r.SourceReceiptId!.Value)
            .Select(g => new { Id = g.Key, Credit = g.Sum(r => r.TotalAmount + r.TotalVat - r.DiscountAmount - r.RefundReceived) })
            .ToListAsync();
        return rows.ToDictionary(x => x.Id, x => Math.Max(0, x.Credit));
    }

    /// <summary>Còn phải trả NCC của phiếu nhập = tổng phiếu − đã trả − phần trả hàng đã trừ nợ (không âm).</summary>
    public static decimal Outstanding(PosStockReceipt r, decimal returnCredit) =>
        Math.Max(0, r.GrandTotal - r.PaidAmount - returnCredit);
}
