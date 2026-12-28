using System.Globalization;
using System.Text;
using Microsoft.EntityFrameworkCore;
using ZKTecoADMS.Api.Controllers;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Domain.Enums;
using ZKTecoADMS.Infrastructure;
using ZKTecoADMS.Infrastructure.Services;

namespace ZKTecoADMS.Api.Services;

/// <summary>Mục đích của bộ dòng hàng nhập hàng loạt (dán Excel / chọn file) — quyết định quy tắc kiểm tra.</summary>
public static class PosDocLinePurpose
{
    public const string Purchase = "purchase";
    public const string PurchaseReturn = "purchase-return";
    public const string Count = "count";
    public const string Issue = "issue";
    public const string Transfer = "transfer";
    /// <summary>Nhập tồn đầu kỳ từ Excel (không phải chứng từ — chỉ dùng nội bộ).</summary>
    public const string Opening = "opening";

    public static string? Normalize(string? purpose) => (purpose ?? "").Trim().ToLowerInvariant() switch
    {
        "purchase" or "purchase-receipt" or "receipt" => Purchase,
        "purchase-return" or "purchasereturn" or "return" => PurchaseReturn,
        "count" or "stock-count" => Count,
        "issue" or "stock-issue" or "damage" or "internal-use" => Issue,
        "transfer" => Transfer,
        "opening" or "opening-stock" => Opening,
        _ => null,
    };

    public static bool UsesPrice(string purpose) => purpose is Purchase or PurchaseReturn or Opening;
}

/// <summary>Một dòng đầu vào: mã (mã hàng / mã vạch / SKU biến thể / mã vạch ĐVT) + số lượng và các cột tùy chứng từ.</summary>
public sealed record PosDocLineInput(
    int Row,
    string? Code,
    string? Variant = null,
    string? Unit = null,
    decimal? Qty = null,
    decimal? Price = null,
    decimal? Discount = null,
    decimal? VatRate = null,
    string? LotNo = null,
    DateTime? MfgDate = null,
    DateTime? ExpiryDate = null,
    List<string>? Serials = null,
    string? Note = null,
    /// <summary>Tên hàng trong tệp (bảng kê / hóa đơn của nhà cung cấp): dùng khi không có mã hoặc mã là mã của họ.</summary>
    string? Name = null);

/// <summary>Dòng đã đối chiếu với danh mục hàng (chỉ đọc, không ghi gì).</summary>
public sealed record PosDocLineResolved(
    int Row,
    string Code,
    bool Ok,
    string? Error,
    string? Warning,
    Guid? ProductId,
    string? ProductCode,
    string? ProductName,
    Guid? VariantId,
    string? VariantName,
    Guid? UnitId,
    string UnitName,
    decimal ConversionRate,
    string BaseUnitName,
    decimal Qty,
    decimal? Price,
    decimal? Discount,
    decimal? VatRate,
    string? LotNo,
    string? MfgDate,
    string? ExpiryDate,
    List<string>? Serials,
    string? Note,
    decimal CostPrice,
    decimal? LastPurchasePrice,
    decimal OnHand,
    bool TracksInventory,
    bool HasSerial,
    bool TracksExpiry);

public sealed record PosDocLinesResult(List<PosDocLineResolved> Lines, int OkCount, int ErrorCount);

/// <summary>Giá nhập gần nhất của (hàng, biến thể, ĐVT) từ phiếu nhập đã hoàn thành.</summary>
/// <param name="Price">Đơn giá như đã nhập trên phiếu (gồm VAT nếu dòng nhập «giá gồm VAT»).</param>
/// <param name="NetPrice">Đơn giá chưa VAT theo ĐVT của dòng.</param>
/// <param name="BasePrice">Đơn giá chưa VAT quy về đơn vị cơ bản (biến thể size / màu: theo đơn vị của biến thể).</param>
/// <param name="Discount">Chiết khấu trên 1 đơn vị (chiết khấu dòng ÷ số lượng).</param>
public sealed record PosLastPurchasePrice(
    Guid ProductId, Guid? VariantId, string? UnitName, decimal Price, decimal NetPrice, decimal BasePrice,
    decimal VatRate, bool PriceIncludesVat, decimal Discount, Guid ReceiptId, string ReceiptNo, DateTime Date);

/// <summary>
/// Đối chiếu hàng loạt dòng hàng (dán từ Excel / file) cho phiếu nhập, trả NCC, kiểm kho, xuất kho, chuyển kho.
/// Khớp mã giống màn bán khi quét (<c>PosSalesController.Lookup</c>) và màn chuyển kho (<c>stock/lookup</c>):
/// SKU / mã vạch biến thể → mã vạch ĐVT phụ → mã hàng / mã vạch hàng (mã vạch so cả dạng đệm 0 UPC/EAN/GTIN-14).
/// Mọi truy vấn theo lô (không truy vấn từng dòng) để 5.000 dòng vẫn nhanh.
/// </summary>
public static class PosDocLineResolver
{
    public const int MaxLines = 5000;

    /// <summary>Thông tin khớp nội bộ (nhập tồn đầu kỳ dùng lại để ghi kho).</summary>
    public sealed record Row(PosDocLineResolved Line, bool UnitOnlyVariant, decimal BaseQty);

    sealed record ProdInfo(
        Guid Id, string ProductCode, string? Barcode, string Name, PosProductType ProductType, bool ComboTrackStock,
        string BaseUnitName, decimal CostPrice, decimal OnHandQty, bool RequiresSerial, bool TrackExpiry,
        bool AllowDecimalQty, bool AllowAreaQty, DateTime? Deleted, bool IsActive);

    sealed record VarInfo(Guid Id, Guid ProductId, string SkuCode, string? Barcode, string Name, string? AttributeJson,
        decimal CostPrice, decimal OnHandQty)
    {
        public bool UnitOnly { get; } = PosVariantStockHelper.IsUnitOnlyVariant(AttributeJson);
        public decimal Rate => UnitOnly ? PosVariantStockHelper.ParseConversionRate(AttributeJson) : 1m;
        public string? UnitName => UnitOnly ? PosVariantStockHelper.UnitNameOf(AttributeJson) ?? Name : null;
    }

    sealed record UnitInfo(Guid Id, Guid ProductId, string UnitName, decimal ConversionRate, string? Barcode, bool IsBaseUnit);

    public static async Task<PosDocLinesResult> ResolveAsync(
        ZKTecoDbContext db, Guid storeId, string purpose, Guid? branchId, Guid? supplierId,
        IReadOnlyList<PosDocLineInput> inputs, bool canViewCost, CancellationToken ct = default)
    {
        var rows = await ResolveRowsAsync(db, storeId, purpose, branchId, supplierId, inputs, canViewCost, ct);
        var lines = rows.Select(r => r.Line).ToList();
        return new PosDocLinesResult(lines, lines.Count(l => l.Ok), lines.Count(l => !l.Ok));
    }

    public static async Task<List<Row>> ResolveRowsAsync(
        ZKTecoDbContext db, Guid storeId, string purpose, Guid? branchId, Guid? supplierId,
        IReadOnlyList<PosDocLineInput> inputs, bool canViewCost, CancellationToken ct = default)
    {
        var rows = await ResolveByCodeAsync(db, storeId, purpose, branchId, supplierId, inputs, canViewCost, ct);
        // Không khớp mã → khớp theo TÊN: bảng kê của nhà cung cấp chỉ có tên hàng, hoặc ghi mã riêng của họ.
        var retry = Enumerable.Range(0, rows.Count)
            .Where(i => rows[i].Line is { Ok: false, ProductId: null } && NameOf(inputs[i]) != null).ToList();
        if (retry.Count == 0) return rows;
        var catalog = await db.PosProducts.AsNoTracking()
            .Where(p => p.StoreId == storeId && p.Deleted == null)
            .Select(p => new { p.ProductCode, p.Name }).ToListAsync(ct);
        var exact = catalog.ToLookup(p => PosProductNameMatch.ExactKey(p.Name), p => p.ProductCode);
        var fold = catalog.ToLookup(p => PosProductNameMatch.FoldKey(p.Name), p => p.ProductCode);
        var again = new List<(int Index, PosDocLineInput Input, string? Warning)>();
        foreach (var i in retry)
        {
            var input = inputs[i];
            var name = NameOf(input)!;
            var found = exact[PosProductNameMatch.ExactKey(name)].ToList();
            var loose = found.Count == 0;
            if (loose) found = fold[PosProductNameMatch.FoldKey(name)].ToList();
            if (found.Count == 1)
            {
                var code = Clean(input.Code);
                again.Add((i, input with { Code = found[0] },
                    loose ? $"Khớp theo tên gần giống «{name}» — kiểm tra lại"
                    : code != null && Clean(input.Name) != null ? $"Không có mã «{code}», khớp theo tên hàng" : null));
            }
            else if (found.Count > 1)
                rows[i] = rows[i] with { Line = rows[i].Line with { Error = $"Tên «{name}» trùng ở {found.Count} hàng hóa — ghi thêm mã hàng" } };
            else if (Clean(input.Name) != null)
                rows[i] = rows[i] with { Line = rows[i].Line with { Error = string.IsNullOrWhiteSpace(input.Code)
                    ? $"Chưa có hàng tên «{name}» — tạo hàng trước hoặc sửa tên cho khớp"
                    : $"Không tìm thấy hàng có mã «{input.Code!.Trim()}» hoặc tên «{name}»" } };
        }
        if (again.Count == 0) return rows;
        var second = await ResolveByCodeAsync(db, storeId, purpose, branchId, supplierId, again.Select(a => a.Input).ToList(), canViewCost, ct);
        for (var k = 0; k < again.Count; k++)
        {
            var line = second[k].Line;
            var warn = string.Join("; ", new[] { again[k].Warning, line.Warning }.Where(w => !string.IsNullOrEmpty(w)));
            rows[again[k].Index] = second[k] with { Line = line with { Warning = warn.Length == 0 ? null : warn } };
        }
        return rows;

        // Người dùng dán tên vào ô mã cũng khớp được.
        static string? NameOf(PosDocLineInput i) => Clean(i.Name) ?? Clean(i.Code);
    }

    static async Task<List<Row>> ResolveByCodeAsync(
        ZKTecoDbContext db, Guid storeId, string purpose, Guid? branchId, Guid? supplierId,
        IReadOnlyList<PosDocLineInput> inputs, bool canViewCost, CancellationToken ct)
    {
        var codes = inputs.Select(i => (i.Code ?? "").Trim()).Where(c => c.Length > 0).ToList();
        var lowerCodes = codes.Select(c => c.ToLowerInvariant()).Distinct().ToList();
        var gtinAll = codes.SelectMany(PosGtin.Variants).Distinct().ToList();

        // ── 1. Ứng viên theo mã (3 truy vấn) ──
        var codeVariants = lowerCodes.Count == 0 ? [] : await db.PosProductVariants.AsNoTracking()
            .Where(v => v.StoreId == storeId && v.Deleted == null && v.IsActive &&
                        (lowerCodes.Contains(v.SkuCode.ToLower()) ||
                         (v.Barcode != null && gtinAll.Contains(v.Barcode.ToLower()))))
            .Select(v => new VarInfo(v.Id, v.ProductId, v.SkuCode, v.Barcode, v.Name, v.AttributeJson, v.CostPrice, v.OnHandQty))
            .ToListAsync(ct);
        var codeUnits = gtinAll.Count == 0 ? [] : await db.PosProductUnits.AsNoTracking()
            .Where(u => u.StoreId == storeId && u.Deleted == null && u.Barcode != null &&
                        gtinAll.Contains(u.Barcode.ToLower()))
            .Select(u => new UnitInfo(u.Id, u.ProductId, u.UnitName, u.ConversionRate, u.Barcode, u.IsBaseUnit))
            .ToListAsync(ct);
        // Gồm cả hàng đã xóa (bộ lọc chung ẩn đi) để báo «đã bị xóa» thay vì «Không tìm thấy»; lọc cửa hàng tường minh.
        var codeProducts = lowerCodes.Count == 0 ? [] : await db.PosProducts.AsNoTracking().IgnoreQueryFilters()
            .Where(p => p.StoreId == storeId &&
                        (lowerCodes.Contains(p.ProductCode.ToLower()) ||
                         (p.Barcode != null && gtinAll.Contains(p.Barcode.ToLower()))))
            .Select(p => p.Id)
            .ToListAsync(ct);

        var productIds = codeVariants.Select(v => v.ProductId)
            .Concat(codeUnits.Select(u => u.ProductId))
            .Concat(codeProducts)
            .Distinct().ToList();

        // ── 2. Chi tiết hàng / biến thể / ĐVT của các hàng ứng viên ──
        var products = productIds.Count == 0 ? new Dictionary<Guid, ProdInfo>() : await db.PosProducts.AsNoTracking().IgnoreQueryFilters()
            .Where(p => p.StoreId == storeId && productIds.Contains(p.Id))
            .Select(p => new ProdInfo(p.Id, p.ProductCode, p.Barcode, p.Name, p.ProductType, p.ComboTrackStock,
                p.BaseUnitName, p.CostPrice, p.OnHandQty, p.RequiresSerial, p.TrackExpiry, p.AllowDecimalQty,
                p.AllowAreaQty, p.Deleted, p.IsActive))
            .ToDictionaryAsync(p => p.Id, ct);
        var liveIds = products.Values.Where(p => p.Deleted == null).Select(p => p.Id).ToList();
        var allVariants = liveIds.Count == 0 ? [] : await db.PosProductVariants.AsNoTracking()
            .Where(v => v.StoreId == storeId && liveIds.Contains(v.ProductId) && v.Deleted == null && v.IsActive)
            .Select(v => new VarInfo(v.Id, v.ProductId, v.SkuCode, v.Barcode, v.Name, v.AttributeJson, v.CostPrice, v.OnHandQty))
            .ToListAsync(ct);
        var variantsByProduct = allVariants.GroupBy(v => v.ProductId).ToDictionary(g => g.Key, g => g.ToList());
        var allUnits = liveIds.Count == 0 ? [] : await db.PosProductUnits.AsNoTracking()
            .Where(u => u.StoreId == storeId && liveIds.Contains(u.ProductId) && u.Deleted == null)
            .Select(u => new UnitInfo(u.Id, u.ProductId, u.UnitName, u.ConversionRate, u.Barcode, u.IsBaseUnit))
            .ToListAsync(ct);
        var unitsByProduct = allUnits.GroupBy(u => u.ProductId).ToDictionary(g => g.Key, g => g.ToList());

        // Xuất kho: dịch vụ có định lượng / combo có thành phần vẫn xuất được (trừ NVL / thành phần).
        HashSet<Guid> withRecipe = [], withCombo = [];
        if (purpose == PosDocLinePurpose.Issue && liveIds.Count > 0)
        {
            withRecipe = (await db.PosProductRecipeLines.AsNoTracking()
                .Where(r => r.StoreId == storeId && liveIds.Contains(r.ParentProductId) && r.Deleted == null)
                .Select(r => r.ParentProductId).Distinct().ToListAsync(ct)).ToHashSet();
            withCombo = (await db.PosProductComboLines.AsNoTracking()
                .Where(c => c.StoreId == storeId && liveIds.Contains(c.ComboProductId) && c.Deleted == null)
                .Select(c => c.ComboProductId).Distinct().ToListAsync(ct)).ToHashSet();
        }

        // ── 3. Tồn (theo chi nhánh nếu có) + giá nhập gần nhất ──
        Dictionary<(Guid, Guid?), decimal>? branchQty = null;
        if (branchId.HasValue && liveIds.Count > 0)
        {
            var hq = BranchStockService.ResolveHeadquarter(await BranchStockService.GetStoreBranchesAsync(db, storeId, ct));
            if (hq != null)
                branchQty = await BranchStockService.GetBranchQtyAsync(db, storeId, branchId.Value, hq, liveIds, ct);
        }
        var lastPrices = liveIds.Count == 0
            ? []
            : await PosPurchaseLastPrices.LoadAsync(db, storeId, liveIds, supplierId, ct);

        // ── 4. Từng dòng ──
        var result = new List<Row>(inputs.Count);
        foreach (var input in inputs)
            result.Add(ResolveOne(input));
        return result;

        Row ResolveOne(PosDocLineInput i)
        {
            var code = (i.Code ?? "").Trim();
            var qty = i.Qty ?? 0;
            Row Fail(string err, ProdInfo? p = null) => new(new PosDocLineResolved(
                i.Row, code, false, err, null, p?.Id, p?.ProductCode, p?.Name, null, null, null,
                p?.BaseUnitName ?? (i.Unit ?? "").Trim(), 1, p?.BaseUnitName ?? "", qty, i.Price, i.Discount, i.VatRate,
                Clean(i.LotNo), Ymd(i.MfgDate), Ymd(i.ExpiryDate), CleanSerials(i.Serials), Clean(i.Note), 0, null, 0,
                p != null && PosProductTypeRules.TracksInventory(p.ProductType), p?.RequiresSerial ?? false,
                p?.TrackExpiry ?? false), false, 0);

            if (code.Length == 0) return Fail("Thiếu mã hàng");
            var lc = code.ToLowerInvariant();
            var gtin = PosGtin.Variants(code);
            var variantText = Clean(i.Variant);
            var unitText = Clean(i.Unit);

            ProdInfo? product = null;
            VarInfo? variant = null;
            UnitInfo? unit = null;

            // a. SKU / mã vạch biến thể
            var vMatches = codeVariants
                .Where(v => (v.SkuCode.ToLowerInvariant() == lc ||
                             (v.Barcode != null && gtin.Contains(v.Barcode.ToLowerInvariant()))) &&
                            products.TryGetValue(v.ProductId, out var vp) && vp.Deleted == null)
                .ToList();
            if (vMatches.Count > 1 && variantText != null)
                vMatches = vMatches.Where(v => SameText(v.Name, variantText) || SameText(v.SkuCode, variantText)).ToList();
            if (vMatches.Count > 1)
                return Fail($"Mã «{code}» trùng ở {vMatches.Count} biến thể — dùng SKU riêng của biến thể");
            if (vMatches.Count == 1)
            {
                variant = vMatches[0];
                product = products[variant.ProductId];
            }

            // b. Mã vạch ĐVT phụ (thùng / lốc)
            if (product == null)
            {
                var uMatches = codeUnits
                    .Where(u => u.Barcode != null && gtin.Contains(u.Barcode.ToLowerInvariant()) &&
                                products.TryGetValue(u.ProductId, out var up) && up.Deleted == null)
                    .ToList();
                if (uMatches.Select(u => u.ProductId).Distinct().Count() > 1)
                    return Fail($"Mã vạch «{code}» trùng ở nhiều hàng hóa — dùng mã hàng");
                if (uMatches.Count >= 1)
                {
                    product = products[uMatches[0].ProductId];
                    var u0 = uMatches.FirstOrDefault(u => unitText != null && SameText(u.UnitName, unitText)) ?? uMatches[0];
                    if (!u0.IsBaseUnit) unit = u0;
                }
            }

            // c. Mã hàng / mã vạch hàng (mã hàng khớp đúng ưu tiên hơn mã vạch)
            if (product == null)
            {
                var pMatches = products.Values
                    .Where(p => p.ProductCode.ToLowerInvariant() == lc ||
                                (p.Barcode != null && gtin.Contains(p.Barcode.ToLowerInvariant())))
                    .ToList();
                var live = pMatches.Where(p => p.Deleted == null).ToList();
                if (live.Count > 1)
                {
                    var exact = live.Where(p => p.ProductCode.ToLowerInvariant() == lc).ToList();
                    if (exact.Count == 1) live = exact;
                }
                if (live.Count > 1)
                    return Fail($"Mã «{code}» trùng ở {live.Count} hàng hóa — dùng mã hàng riêng");
                if (live.Count == 0)
                    return pMatches.Count > 0
                        ? Fail($"Hàng «{pMatches[0].Name}» ({pMatches[0].ProductCode}) đã bị xóa")
                        : Fail($"Không tìm thấy hàng có mã «{code}»");
                product = live[0];
            }

            var pVariants = variantsByProduct.GetValueOrDefault(product.Id) ?? [];
            var pUnits = unitsByProduct.GetValueOrDefault(product.Id) ?? [];
            var warnings = new List<string>();

            // Cột «Biến thể»: chọn biến thể của hàng theo tên / SKU.
            if (variantText != null)
            {
                if (variant != null)
                {
                    if (!SameText(variant.Name, variantText) && !SameText(variant.SkuCode, variantText) &&
                        !SameText(variant.UnitName, variantText))
                        warnings.Add($"Mã khớp biến thể «{variant.Name}» (cột Biến thể ghi «{variantText}»)");
                }
                else
                {
                    var byName = pVariants.Where(v => SameText(v.Name, variantText) || SameText(v.SkuCode, variantText)).ToList();
                    if (byName.Count == 0)
                        byName = pVariants.Where(v => Fold(v.Name) == Fold(variantText)).ToList();
                    if (byName.Count == 0)
                        return Fail($"«{product.Name}» không có biến thể «{variantText}»", product);
                    if (byName.Count > 1)
                        return Fail($"«{product.Name}» có {byName.Count} biến thể tên «{variantText}» — ghi SKU của biến thể", product);
                    variant = byName[0];
                    unit = null;
                }
            }

            // Cột «ĐVT»: ĐVT cơ bản / ĐVT phụ (bảng đơn vị) / biến thể chỉ-ĐVT.
            if (unitText != null)
            {
                if (unit != null)
                {
                    if (!SameText(unit.UnitName, unitText))
                        warnings.Add($"Mã vạch là của ĐVT «{unit.UnitName}» (cột ĐVT ghi «{unitText}»)");
                }
                else if (variant is { UnitOnly: true })
                {
                    if (!SameText(variant.UnitName, unitText) && !SameText(variant.Name, unitText))
                        warnings.Add($"Biến thể là ĐVT «{variant.UnitName}» (cột ĐVT ghi «{unitText}»)");
                }
                else if (SameText(product.BaseUnitName, unitText))
                {
                    // ĐVT cơ bản
                }
                else if (variant == null)
                {
                    var u = pUnits.FirstOrDefault(x => !x.IsBaseUnit && x.ConversionRate > 0 && SameText(x.UnitName, unitText));
                    var uv = u == null
                        ? pVariants.FirstOrDefault(v => v.UnitOnly && (SameText(v.UnitName, unitText) || SameText(v.Name, unitText)))
                        : null;
                    if (u != null) unit = u;
                    else if (uv != null) variant = uv;
                    else if (pUnits.Any(x => x.IsBaseUnit && SameText(x.UnitName, unitText))) { /* ĐVT cơ bản trong bảng */ }
                    else return Fail($"«{product.Name}» không có ĐVT «{unitText}»", product);
                }
                else if (!SameText(product.BaseUnitName, unitText))
                {
                    warnings.Add($"Biến thể «{variant.Name}» tính theo ĐVT «{product.BaseUnitName}» (cột ĐVT ghi «{unitText}»)");
                }
            }

            // Hàng có biến thể thật (size, màu…) phải chọn biến thể — tồn nằm ở từng biến thể.
            var hasRealVariants = pVariants.Any(v => !v.UnitOnly);
            if (hasRealVariants && (variant == null || variant.UnitOnly))
                return Fail($"«{product.Name}» có nhiều biến thể (size, màu…) — ghi rõ cột Biến thể hoặc dùng SKU của biến thể", product);

            // Quy tắc theo chứng từ.
            var tracks = PosProductTypeRules.TracksInventory(product.ProductType) ||
                         (product.ProductType == PosProductType.Combo && product.ComboTrackStock);
            var typeName = PosProductTypeRules.DisplayName(product.ProductType).ToLowerInvariant();
            switch (purpose)
            {
                case PosDocLinePurpose.Count:
                case PosDocLinePurpose.Opening:
                    if (!tracks)
                        return Fail($"«{product.Name}» là {typeName} — không quản lý tồn kho", product);
                    break;
                case PosDocLinePurpose.Transfer:
                    if (!PosProductTypeRules.TracksInventory(product.ProductType))
                        return Fail($"«{product.Name}» là {typeName} — không quản lý tồn kho nên không chuyển kho được", product);
                    break;
                case PosDocLinePurpose.Issue:
                    if (product.ProductType == PosProductType.Combo && !withCombo.Contains(product.Id))
                        return Fail($"Combo «{product.Name}» chưa có thành phần — không xuất được", product);
                    if (product.ProductType == PosProductType.Service && !withRecipe.Contains(product.Id))
                        return Fail($"«{product.Name}» là dịch vụ — không quản lý tồn kho nên không xuất được", product);
                    break;
                default:
                    if (!tracks)
                        warnings.Add($"«{product.Name}» là {typeName} — không quản lý tồn kho");
                    break;
            }

            // ĐVT / quy đổi.
            decimal rate;
            string unitName;
            if (unit != null) { rate = unit.ConversionRate > 0 ? unit.ConversionRate : 1; unitName = unit.UnitName; }
            else if (variant is { UnitOnly: true }) { rate = variant.Rate; unitName = variant.UnitName ?? variant.Name; }
            else { rate = 1; unitName = product.BaseUnitName; }

            // Tồn (theo ĐVT đã khớp).
            decimal onHandBase;
            if (variant is { UnitOnly: false })
                onHandBase = branchQty != null ? branchQty.GetValueOrDefault((product.Id, (Guid?)variant.Id)) : variant.OnHandQty;
            else
                onHandBase = branchQty != null ? branchQty.GetValueOrDefault((product.Id, (Guid?)null)) : product.OnHandQty;
            var onHand = rate > 0 ? onHandBase / rate : onHandBase;

            // Giá vốn theo ĐVT đã khớp + giá nhập gần nhất.
            var costBase = variant is { UnitOnly: false } && variant.CostPrice > 0 ? variant.CostPrice : product.CostPrice;
            var cost = Math.Round(costBase * rate, 4);
            var realVariantId = variant is { UnitOnly: false } ? variant.Id : (Guid?)null;
            var lineVariantId = variant?.Id;
            var last = LastPriceFor(product.Id, lineVariantId, realVariantId, unitName, rate);

            // Số lượng.
            if (i.Qty is null || qty <= 0)
                warnings.Add(i.Qty is null ? "Chưa có số lượng" : "Số lượng phải lớn hơn 0");
            else
            {
                var allowDecimal = product.AllowDecimalQty || product.AllowAreaQty;
                if (!allowDecimal && qty != decimal.Truncate(qty) && rate == 1)
                    warnings.Add($"«{product.Name}» không bán số lẻ — số lượng nên là số nguyên");
                if (purpose is PosDocLinePurpose.Issue or PosDocLinePurpose.Transfer or PosDocLinePurpose.PurchaseReturn &&
                    tracks && qty > onHand)
                    warnings.Add($"Vượt tồn (còn {onHand:0.##} {unitName})");
            }

            var price = i.Price;
            if (purpose == PosDocLinePurpose.Purchase && price is null)
                price = last ?? cost;
            if (price is < 0) return Fail("Đơn giá không được âm", product);
            if (i.Discount is < 0) return Fail("Chiết khấu không được âm", product);
            if (i.VatRate is < 0 or > 100) return Fail("Thuế VAT phải từ 0 đến 100%", product);
            if (purpose is PosDocLinePurpose.Purchase or PosDocLinePurpose.PurchaseReturn &&
                i.Price is decimal p0 && p0 > 0 && last is decimal lp && lp > 0 && Math.Abs(p0 - lp) / lp > 0.2m)
                warnings.Add($"Đơn giá lệch hơn 20% so với giá nhập gần nhất ({lp:N0})");

            if (purpose == PosDocLinePurpose.Purchase && product.TrackExpiry && i.ExpiryDate == null)
                warnings.Add("Hàng theo dõi hạn dùng — thiếu HSD");
            if (i.MfgDate.HasValue && i.ExpiryDate.HasValue && i.MfgDate.Value.Date > i.ExpiryDate.Value.Date)
                return Fail("NSX không được sau HSD", product);
            var lot = Clean(i.LotNo);
            if (lot is { Length: > 50 }) return Fail("Số lô quá dài (tối đa 50 ký tự)", product);

            var serials = CleanSerials(i.Serials);
            if (product.RequiresSerial && purpose != PosDocLinePurpose.Count && purpose != PosDocLinePurpose.Opening && qty > 0)
            {
                var need = (int)Math.Ceiling(qty * rate);
                var have = serials?.Count ?? 0;
                if (have != need) warnings.Add($"Hàng quản lý seri — cần {need} seri (đang có {have})");
                else if (serials!.Distinct(StringComparer.OrdinalIgnoreCase).Count() != have)
                    warnings.Add("Seri bị trùng trong dòng");
            }

            var hideCost = !canViewCost && !PosDocLinePurpose.UsesPrice(purpose);
            var line = new PosDocLineResolved(
                i.Row, code, true, null, warnings.Count > 0 ? string.Join("; ", warnings) : null,
                product.Id, product.ProductCode, product.Name, variant?.Id, variant?.Name, unit?.Id, unitName,
                rate, product.BaseUnitName, qty, price, i.Discount, i.VatRate, lot, Ymd(i.MfgDate), Ymd(i.ExpiryDate),
                serials, Clean(i.Note), hideCost ? 0 : cost, hideCost ? null : last, Math.Round(onHand, 4),
                tracks, product.RequiresSerial, product.TrackExpiry);
            var baseQty = variant is { UnitOnly: false } ? qty : qty * rate;
            return new Row(line, variant?.UnitOnly ?? false, baseQty);
        }

        decimal? LastPriceFor(Guid productId, Guid? lineVariantId, Guid? realVariantId, string unitName, decimal rate)
        {
            var mine = lastPrices.Where(x => x.ProductId == productId).ToList();
            if (mine.Count == 0) return null;
            var exact = mine.FirstOrDefault(x => x.VariantId == lineVariantId && SameText(x.UnitName, unitName));
            if (exact != null) return exact.NetPrice;
            // Cùng biến thể size / màu (hoặc hàng không biến thể) khác ĐVT → quy theo đơn vị cơ bản (lấy phiếu mới nhất).
            var sameStock = mine
                .Where(x => realVariantId != null ? x.VariantId == realVariantId : x.VariantId == null || x.VariantId == lineVariantId)
                .OrderByDescending(x => x.Date)
                .FirstOrDefault();
            if (sameStock == null && realVariantId == null)
                sameStock = mine.OrderByDescending(x => x.Date).FirstOrDefault(x =>
                    !variantsByProduct.GetValueOrDefault(productId, []).Any(v => v.Id == x.VariantId && !v.UnitOnly));
            return sameStock == null ? null : Math.Round(sameStock.BasePrice * rate, 4);
        }
    }

    internal static string? Clean(string? s) => string.IsNullOrWhiteSpace(s) ? null : s.Trim();

    static List<string>? CleanSerials(List<string>? s)
    {
        if (s == null) return null;
        var list = s.Where(x => !string.IsNullOrWhiteSpace(x)).Select(x => x.Trim()).ToList();
        return list.Count == 0 ? null : list;
    }

    internal static string? Ymd(DateTime? d) => d?.ToString("yyyy-MM-dd", CultureInfo.InvariantCulture);

    static bool SameText(string? a, string? b) =>
        a != null && b != null && string.Equals(a.Trim(), b.Trim(), StringComparison.OrdinalIgnoreCase);

    /// <summary>Bỏ dấu, chữ thường, chỉ giữ chữ / số — so tên biến thể / tiêu đề cột không phân biệt dấu.</summary>
    internal static string Fold(string? s)
    {
        if (string.IsNullOrWhiteSpace(s)) return "";
        var sb = new StringBuilder(s.Length);
        foreach (var ch in s.Trim().ToLowerInvariant().Normalize(NormalizationForm.FormD))
        {
            if (CharUnicodeInfo.GetUnicodeCategory(ch) == UnicodeCategory.NonSpacingMark) continue;
            var c = ch == 'đ' ? 'd' : ch;
            if (char.IsLetterOrDigit(c)) sb.Append(c);
        }
        return sb.ToString();
    }
}

/// <summary>Giá nhập gần nhất theo (hàng, biến thể, ĐVT) — 2 truy vấn gộp, không truy vấn từng hàng.</summary>
public static class PosPurchaseLastPrices
{
    public static async Task<List<PosLastPurchasePrice>> LoadAsync(
        ZKTecoDbContext db, Guid storeId, IReadOnlyCollection<Guid> productIds, Guid? supplierId, CancellationToken ct = default)
    {
        if (productIds.Count == 0) return [];
        var ids = productIds.Distinct().ToList();
        var lines = db.PosStockReceiptLines.AsNoTracking()
            .Where(l => l.StoreId == storeId && l.Deleted == null && ids.Contains(l.ProductId) &&
                        l.Receipt!.StoreId == storeId && l.Receipt.Deleted == null &&
                        l.Receipt.Status == PosPurchaseReceiptStatus.Completed && l.Qty > 0);
        if (supplierId.HasValue) lines = lines.Where(l => l.Receipt!.SupplierId == supplierId);

        // 1. Ngày phiếu mới nhất của từng (hàng, biến thể, ĐVT).
        var latest = await lines
            .GroupBy(l => new { l.ProductId, l.VariantId, l.UnitName })
            .Select(g => new { g.Key.ProductId, g.Key.VariantId, g.Key.UnitName, Date = g.Max(l => l.Receipt!.ImportDate ?? l.Receipt.CreatedAt) })
            .ToListAsync(ct);
        if (latest.Count == 0) return [];
        var dates = latest.Select(x => x.Date).Distinct().ToList();

        // 2. Các dòng đúng ngày đó (tập nhỏ) → chọn dòng của phiếu mới nhất cho từng khóa.
        var rows = await lines
            .Where(l => dates.Contains(l.Receipt!.ImportDate ?? l.Receipt.CreatedAt))
            .Select(l => new
            {
                l.ProductId, l.VariantId, l.UnitName, l.Qty, l.CostPrice, l.DiscountAmount, l.VatRate, l.VatIncluded,
                l.ConversionRate, l.CreatedAt,
                ReceiptId = l.ReceiptId, l.Receipt!.ReceiptNo,
                Date = l.Receipt.ImportDate ?? l.Receipt.CreatedAt,
                ReceiptCreated = l.Receipt.CreatedAt,
            })
            .ToListAsync(ct);

        var latestByKey = latest
            .GroupBy(x => (x.ProductId, x.VariantId, Unit: (x.UnitName ?? "").Trim().ToLowerInvariant()))
            .ToDictionary(g => g.Key, g => g.Max(x => x.Date));
        return rows
            .Where(r => latestByKey.TryGetValue((r.ProductId, r.VariantId, (r.UnitName ?? "").Trim().ToLowerInvariant()), out var d) && d == r.Date)
            .GroupBy(r => (r.ProductId, r.VariantId, Unit: (r.UnitName ?? "").Trim().ToLowerInvariant()))
            .Select(g => g.OrderByDescending(r => r.ReceiptCreated).ThenByDescending(r => r.CreatedAt).First())
            .Select(r =>
            {
                var rate = r.ConversionRate is > 0 ? r.ConversionRate.Value : 1m;
                var gross = r.VatIncluded && r.VatRate > 0
                    ? Math.Round(r.CostPrice * (1 + r.VatRate / 100m), 0, MidpointRounding.AwayFromZero)
                    : r.CostPrice;
                return new PosLastPurchasePrice(
                    r.ProductId, r.VariantId, r.UnitName, gross, r.CostPrice, Math.Round(r.CostPrice / rate, 4),
                    r.VatRate, r.VatIncluded, r.Qty > 0 ? Math.Round(r.DiscountAmount / r.Qty, 4) : 0,
                    r.ReceiptId, r.ReceiptNo, r.Date);
            })
            .OrderBy(x => x.ProductId).ThenBy(x => x.VariantId)
            .ToList();
    }
}
