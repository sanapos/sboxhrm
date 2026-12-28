using Microsoft.EntityFrameworkCore;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Domain.Enums;
using ZKTecoADMS.Infrastructure;

namespace ZKTecoADMS.Api.Controllers;

internal static class PosPurchaseStockHelper
{
    public static decimal CalcLineTotal(decimal qty, decimal costPrice, decimal discount) =>
        Math.Max(0, qty * costPrice - discount);

    public static decimal WeightedAverageCost(decimal oldQty, decimal oldCost, decimal addQty, decimal addCost)
    {
        if (addQty <= 0) return oldCost;
        var newQty = oldQty + addQty;
        if (newQty <= 0) return addCost;
        if (oldQty <= 0) return addCost;
        return (oldQty * oldCost + addQty * addCost) / newQty;
    }

    /// <summary>
    /// Giá vốn bình quân trước khi nhập lô [removedQty] giá [removedCost] (hủy phiếu nhập).
    /// Không còn đủ tồn để suy ngược → giữ giá vốn hiện tại.
    /// </summary>
    public static decimal ReverseWeightedAverageCost(
        decimal currentQty, decimal currentCost, decimal removedQty, decimal removedCost)
    {
        if (removedQty <= 0 || removedCost <= 0) return currentCost;
        var remaining = currentQty - removedQty;
        if (remaining <= 0) return currentCost;
        var cost = (currentQty * currentCost - removedQty * removedCost) / remaining;
        return cost > 0 ? Math.Round(cost, 4) : currentCost;
    }

    /// <summary>
    /// Đơn giá nhập thực của từng dòng (theo ĐVT dòng): (SL × đơn giá − CK dòng − phần CK phiếu phân bổ theo giá trị) ÷ SL.
    /// Giá vốn bình quân và giá trị nhập trên thẻ kho dùng giá này (trước đây dùng đơn giá chưa trừ chiết khấu).
    /// </summary>
    public static Dictionary<Guid, decimal> NetUnitCosts(PosStockReceipt receipt, IReadOnlyCollection<PosStockReceiptLine> lines)
    {
        var nets = lines.ToDictionary(l => l.Id, l => CalcLineTotal(l.Qty, l.CostPrice, l.DiscountAmount));
        var sum = nets.Values.Sum();
        var receiptDiscount = Math.Clamp(receipt.DiscountAmount, 0, sum);
        return lines.ToDictionary(l => l.Id, l =>
        {
            if (l.Qty <= 0) return l.CostPrice;
            var net = nets[l.Id];
            var alloc = sum > 0 ? receiptDiscount * net / sum : 0;
            return Math.Max(0, (net - alloc) / l.Qty);
        });
    }

    /// <summary>
    /// ĐVT quy đổi khai trong bảng đơn vị của hàng (VD Thùng = 24 Lon) — tra theo tên ĐVT trên dòng phiếu
    /// khi dòng không chọn biến thể ĐVT. Không khớp → 1 (đơn vị cơ bản).
    /// </summary>
    public static async Task<Dictionary<(Guid ProductId, string Unit), decimal>> LoadUnitRatesByNameAsync(
        ZKTecoDbContext db, IEnumerable<Guid> productIds)
    {
        var ids = productIds.Distinct().ToList();
        var rows = await db.PosProductUnits.AsNoTracking()
            .Where(u => ids.Contains(u.ProductId) && u.Deleted == null && !u.IsBaseUnit && u.ConversionRate > 0)
            .Select(u => new { u.ProductId, u.UnitName, u.ConversionRate })
            .ToListAsync();
        var map = new Dictionary<(Guid, string), decimal>();
        foreach (var r in rows)
            map.TryAdd((r.ProductId, r.UnitName.Trim().ToLowerInvariant()), r.ConversionRate);
        return map;
    }

    public static decimal UnitRate(Dictionary<(Guid ProductId, string Unit), decimal> rates, Guid productId, string? unitName) =>
        !string.IsNullOrWhiteSpace(unitName) && rates.TryGetValue((productId, unitName.Trim().ToLowerInvariant()), out var r) ? r : 1m;

    /// <summary>
    /// Dòng không chọn biến thể cho hàng có biến thể thật (size / màu, tồn theo từng biến thể): trừ / cộng vào tổng
    /// của hàng rồi lần đồng bộ sau tính lại tổng theo biến thể → số nhập / xuất «biến mất» (xuất 5 áo từ báo giá rồi
    /// bán 1 cái size M thì 5 áo quay lại kho). Chặn như bán hàng / chuyển kho.
    /// </summary>
    static async Task RequireVariantOnLinesAsync(ZKTecoDbContext db, Guid storeId, IEnumerable<Guid> productIdsWithoutVariant)
    {
        if (await PosVariantStockHelper.FirstWithStockedVariantsAsync(db, storeId, productIdsWithoutVariant) is { } name)
            throw new InvalidOperationException(
                $"«{name}» có biến thể (size / màu…) — chọn biến thể cho dòng này rồi lưu lại phiếu.");
    }

    public static async Task ApplyReceiptStockAsync(
        ZKTecoDbContext db,
        Guid storeId,
        PosStockReceipt receipt,
        List<PosStockReceiptLine> lines,
        string? createdBy)
    {
        var productIds = lines.Select(l => l.ProductId).Distinct().ToList();
        var products = await db.PosProducts
            .AsTracking()
            .Where(p => productIds.Contains(p.Id) && p.StoreId == storeId && p.Deleted == null)
            .ToDictionaryAsync(p => p.Id);
        await RequireVariantOnLinesAsync(db, storeId, lines.Where(l => l.VariantId == null).Select(l => l.ProductId));

        var variantIds = lines.Where(l => l.VariantId.HasValue).Select(l => l.VariantId!.Value).Distinct().ToList();
        // Không lọc IsActive: hủy phiếu (ReverseReceiptStockAsync) cũng tìm biến thể kể cả đã tắt — hai chiều
        // phải cùng một quy tắc, không thì nhập vào biến thể mà hủy lại trừ hàng cha (hoặc ngược lại).
        var variants = variantIds.Count == 0
            ? new Dictionary<Guid, PosProductVariant>()
            : await db.PosProductVariants
                .AsTracking()
                .Where(v => variantIds.Contains(v.Id) && v.StoreId == storeId && v.Deleted == null)
                .ToDictionaryAsync(v => v.Id);

        var netUnit = NetUnitCosts(receipt, lines);
        var unitRates = await LoadUnitRatesByNameAsync(db, productIds);
        var touchedProducts = new HashSet<Guid>();
        foreach (var line in lines)
        {
            if (!products.TryGetValue(line.ProductId, out var p)) continue;
            var unitPrice = netUnit.GetValueOrDefault(line.Id, line.CostPrice);
            PosProductVariant? variant = null;
            if (line.VariantId.HasValue)
                variants.TryGetValue(line.VariantId.Value, out variant);

            decimal qtyAfter;
            decimal txQtyChange;
            decimal? unitCost = null;
            decimal? lineAmount = null;
            Guid? lotId = null;
            if (variant != null)
            {
                txQtyChange = PosVariantStockHelper.StockDeltaInBase(variant, line.Qty);
                // Lưu tỷ lệ / SL tồn đã cộng — hủy phiếu dùng lại đúng số này dù biến thể bị sửa quy đổi sau đó.
                line.ConversionRate = PosVariantStockHelper.IsUnitOnlyVariant(variant.AttributeJson)
                    ? PosVariantStockHelper.ParseConversionRate(variant.AttributeJson) : 1m;
                line.BaseQty = txQtyChange;
                qtyAfter = PosVariantStockHelper.ApplyStockDelta(p, variant, line.Qty, add: true);
                if (line.CostPrice > 0)
                {
                    if (PosVariantStockHelper.IsUnitOnlyVariant(variant.AttributeJson))
                    {
                        var rate = PosVariantStockHelper.ParseConversionRate(variant.AttributeJson);
                        var costPerBase = rate > 0 ? unitPrice / rate : unitPrice;
                        p.CostPrice = WeightedAverageCost(p.OnHandQty - txQtyChange, p.CostPrice, txQtyChange, costPerBase);
                        unitCost = costPerBase;
                    }
                    else
                    {
                        variant.CostPrice = WeightedAverageCost(
                            variant.OnHandQty - line.Qty, variant.CostPrice, line.Qty, unitPrice);
                        // Giá nhập lô này (không phải bình quân sau nhập).
                        unitCost = txQtyChange != 0 ? unitPrice * line.Qty / txQtyChange : unitPrice;
                    }
                }
                variant.UpdatedAt = DateTime.UtcNow;
                variant.UpdatedBy = createdBy;
                p.UpdatedAt = DateTime.UtcNow;
                p.UpdatedBy = createdBy;
                touchedProducts.Add(p.Id);
                lineAmount = unitPrice * line.Qty;
            }
            else
            {
                // Nhập theo ĐVT quy đổi (VD 2 Thùng × 24) → tồn / giá vốn tính theo đơn vị cơ bản.
                var rate = UnitRate(unitRates, p.Id, line.UnitName);
                var baseQty = line.Qty * rate;
                var costPerBase = unitPrice / rate;
                line.ConversionRate = rate;
                line.BaseQty = baseQty;
                p.OnHandQty += baseQty;
                if (line.CostPrice > 0)
                {
                    p.CostPrice = WeightedAverageCost(
                        p.OnHandQty - baseQty, p.CostPrice, baseQty, costPerBase);
                    // Thẻ kho ghi giá nhập của lô này (trước đây ghi giá vốn bình quân sau nhập → giá trị nhập sai).
                    unitCost = costPerBase;
                }
                p.UpdatedAt = DateTime.UtcNow;
                p.UpdatedBy = createdBy;
                qtyAfter = p.OnHandQty;
                txQtyChange = baseQty;
                lineAmount = line.Qty * unitPrice;
            }

            if (PosStockLotHelper.ShouldTrackLot(p, line))
            {
                var lotUnitCost = unitCost ?? line.CostPrice;
                var lot = PosStockLotHelper.CreateLotFromReceiptLine(
                    storeId, receipt, line, txQtyChange, lotUnitCost, createdBy);
                db.PosStockLots.Add(lot);
                lotId = lot.Id;
            }

            db.PosStockTransactions.Add(new PosStockTransaction
            {
                Id = Guid.NewGuid(),
                StoreId = storeId,
                ProductId = p.Id,
                VariantId = variant?.Id,
                LotId = lotId,
                TransactionType = PosStockTransactionType.StockIn,
                QtyChange = txQtyChange,
                QtyAfter = qtyAfter,
                UnitCost = unitCost,
                LineAmount = lineAmount,
                ReferenceNo = receipt.ReceiptNo,
                StockReceiptId = receipt.Id,
                Note = receipt.Note?.Trim() ?? "Nhập hàng",
                IsActive = true,
                CreatedBy = createdBy,
            });
        }

        foreach (var pid in touchedProducts)
            await PosVariantStockHelper.SyncParentStockFromVariantsAsync(db, products[pid]);

        await PosSerialRegistry.ReceiveAsync(db, storeId, receipt, lines, products, createdBy);
    }

    /// <summary>Hoàn tồn khi hủy phiếu nhập đã hoàn thành.</summary>
    public static async Task ReverseReceiptStockAsync(
        ZKTecoDbContext db,
        Guid storeId,
        PosStockReceipt receipt,
        List<PosStockReceiptLine> lines,
        string? createdBy)
    {
        await PosSerialRegistry.RemoveForReceiptAsync(db, storeId, receipt.Id, createdBy);

        var productIds = lines.Select(l => l.ProductId).Distinct().ToList();
        var products = await db.PosProducts
            .AsTracking()
            .Where(p => productIds.Contains(p.Id) && p.StoreId == storeId && p.Deleted == null)
            .ToDictionaryAsync(p => p.Id);

        var variantIds = lines.Where(l => l.VariantId.HasValue).Select(l => l.VariantId!.Value).Distinct().ToList();
        // Không lọc IsActive: biến thể đã tắt sau khi nhập vẫn phải trừ đúng chỗ đã cộng (trước đây rơi về hàng cha).
        var variants = variantIds.Count == 0
            ? new Dictionary<Guid, PosProductVariant>()
            : await db.PosProductVariants
                .AsTracking()
                .Where(v => variantIds.Contains(v.Id) && v.StoreId == storeId && v.Deleted == null)
                .ToDictionaryAsync(v => v.Id);

        // Lô do phiếu này tạo (còn hoặc đã bán hết) — snapshot, trừ bằng UPDATE atomic.
        var receiptLots = await PosStockLotHelper.LoadReceiptLotsAsync(db, storeId, receipt.Id);
        var lotLeft = receiptLots.ToDictionary(l => l.Id, l => l.QtyOnHand);

        var netUnit = NetUnitCosts(receipt, lines);
        var unitRates = await LoadUnitRatesByNameAsync(db, productIds);
        var touchedProducts = new HashSet<Guid>();
        var pending = new List<(PosStockReceiptLine Line, PosProduct P, PosProductVariant? Variant, decimal BaseQty,
            decimal QtyAfter, decimal CostPerBase, List<LotAllocation> Parts, decimal Shortfall)>();
        foreach (var line in lines)
        {
            if (!products.TryGetValue(line.ProductId, out var p)) continue;
            var unitPrice = netUnit.GetValueOrDefault(line.Id, line.CostPrice);
            PosProductVariant? variant = null;
            if (line.VariantId.HasValue)
                variants.TryGetValue(line.VariantId.Value, out variant);

            decimal qtyAfter;
            decimal txQtyChange;
            decimal costPerBase;
            if (variant != null)
            {
                var unitOnly = PosVariantStockHelper.IsUnitOnlyVariant(variant.AttributeJson);
                // Tỷ lệ / SL tồn đã lưu lúc hoàn thành phiếu; phiếu cũ (NULL) → tính theo biến thể hiện tại.
                var rate = line.ConversionRate is > 0 ? line.ConversionRate.Value
                    : unitOnly ? PosVariantStockHelper.ParseConversionRate(variant.AttributeJson) : 1m;
                txQtyChange = line.BaseQty ?? (unitOnly ? line.Qty * rate : line.Qty);
                costPerBase = txQtyChange != 0 ? unitPrice * line.Qty / txQtyChange : unitPrice;
                if (unitOnly)
                {
                    if (p.OnHandQty < txQtyChange)
                        throw new InvalidOperationException($"Không đủ tồn để hủy phiếu: {line.ProductName}");
                }
                else if (variant.OnHandQty < txQtyChange)
                {
                    throw new InvalidOperationException($"Không đủ tồn để hủy phiếu: {line.ProductName}");
                }
                // Trả giá vốn bình quân về như trước khi nhập phiếu này.
                if (line.CostPrice > 0)
                {
                    if (unitOnly)
                    {
                        var oldCost = p.CostPrice;
                        p.CostPrice = ReverseWeightedAverageCost(p.OnHandQty, p.CostPrice, txQtyChange, costPerBase);
                        PosStockRecording.RecordCostChangeIfChanged(
                            db, storeId, p.Id, null, p.OnHandQty - txQtyChange, oldCost, p.CostPrice, createdBy, receipt.BranchId);
                    }
                    else
                    {
                        variant.CostPrice = ReverseWeightedAverageCost(
                            variant.OnHandQty, variant.CostPrice, txQtyChange, costPerBase);
                    }
                }
                if (unitOnly)
                {
                    p.OnHandQty -= txQtyChange;
                    qtyAfter = p.OnHandQty;
                }
                else
                {
                    variant.OnHandQty -= txQtyChange;
                    qtyAfter = variant.OnHandQty;
                }
                variant.UpdatedAt = DateTime.UtcNow;
                variant.UpdatedBy = createdBy;
                p.UpdatedAt = DateTime.UtcNow;
                p.UpdatedBy = createdBy;
                touchedProducts.Add(p.Id);
            }
            else
            {
                var rate = line.ConversionRate is > 0 ? line.ConversionRate.Value : UnitRate(unitRates, p.Id, line.UnitName);
                var baseQty = line.BaseQty ?? line.Qty * rate;
                costPerBase = baseQty != 0 ? unitPrice * line.Qty / baseQty : unitPrice;
                if (p.OnHandQty < baseQty)
                    throw new InvalidOperationException($"Không đủ tồn để hủy phiếu: {line.ProductName}");
                if (line.CostPrice > 0)
                {
                    // Trả giá vốn bình quân về như trước khi nhập phiếu này.
                    var oldCost = p.CostPrice;
                    p.CostPrice = ReverseWeightedAverageCost(p.OnHandQty, p.CostPrice, baseQty, costPerBase);
                    PosStockRecording.RecordCostChangeIfChanged(
                        db, storeId, p.Id, null, p.OnHandQty - baseQty, oldCost, p.CostPrice, createdBy, receipt.BranchId);
                }
                p.OnHandQty -= baseQty;
                p.UpdatedAt = DateTime.UtcNow;
                p.UpdatedBy = createdBy;
                qtyAfter = p.OnHandQty;
                txQtyChange = baseQty;
            }

            // Lô của dòng: trừ phần còn lại trong lô phiếu này; phần đã bán đi (lô thiếu) trừ sang lô khác cùng hàng
            // ở bước sau — trước đây lô về 0 mà tồn hàng trừ đủ SL nhập → tổng lô < tồn kho.
            var parts = new List<LotAllocation>();
            decimal shortfall = 0;
            var ownLots = receiptLots.Where(l => l.LineId == line.Id).ToList();
            if (ownLots.Count == 0)
                ownLots = receiptLots.Where(l => l.LineId == null && l.ProductId == line.ProductId &&
                                                 l.VariantId == line.VariantId).ToList();
            if (ownLots.Count > 0)
            {
                var need = txQtyChange;
                foreach (var lot in ownLots)
                {
                    if (need <= 0) break;
                    var take = Math.Min(lotLeft[lot.Id], need);
                    if (take <= 0) continue;
                    parts.Add(new LotAllocation(lot.Id, take, costPerBase));
                    lotLeft[lot.Id] -= take;
                    need -= take;
                }
                shortfall = need;
            }
            pending.Add((line, p, variant, txQtyChange, qtyAfter, costPerBase, parts, shortfall));
        }

        // Phiếu nhập của chi nhánh: hủy phiếu chỉ trừ được tồn của chính chi nhánh đó — trước đây chỉ so với tổng cửa
        // hàng → hàng đã chuyển / bán ở chi nhánh khác vẫn hủy phiếu được (tồn chi nhánh âm).
        await EnsureDocBranchStockAsync(db, storeId, receipt.BranchId,
            // BaseQty của biến thể chỉ-ĐVT đã là đơn vị cơ bản → không truyền biến thể (tránh quy đổi lần hai).
            pending.Select(r => (r.P,
                r.Variant != null && !PosVariantStockHelper.IsUnitOnlyVariant(r.Variant.AttributeJson) ? r.Variant : null,
                r.BaseQty)), "hủy phiếu nhập");

        // Trừ / hủy lô của phiếu (lô về 0 → Voided), rồi mới lấy phần thiếu theo FEFO ở lô khác (đọc số đã trừ).
        foreach (var lot in receiptLots)
        {
            var taken = lot.QtyOnHand - lotLeft[lot.Id];
            await PosStockLotHelper.DeductReceiptLotAsync(db, storeId, lot.Id, taken, createdBy);
        }

        foreach (var row in pending)
        {
            var parts = row.Parts;
            if (row.Shortfall > 0)
            {
                // Cùng cách bán hàng xử lý phần thiếu lô: không đủ lô thì phần còn lại ghi «không lô».
                var (allocs, lotErr) = await PosStockLotHelper.AllocateFefoAsync(
                    db, storeId, row.P.Id, row.Line.VariantId, row.Shortfall, row.P, createdBy,
                    allowShortfall: true, branchId: receipt.BranchId);
                if (lotErr != null) throw new InvalidOperationException(lotErr);
                parts = [.. parts, .. allocs!.Select(a => a with { UnitCost = row.CostPerBase })];
            }
            if (parts.Count == 0) parts = [new LotAllocation(null, row.BaseQty, row.CostPerBase)];

            foreach (var part in parts)
            {
                db.PosStockTransactions.Add(new PosStockTransaction
                {
                    Id = Guid.NewGuid(),
                    StoreId = storeId,
                    ProductId = row.P.Id,
                    VariantId = row.Variant?.Id,
                    LotId = part.LotId,
                    TransactionType = PosStockTransactionType.StockOut,
                    QtyChange = -part.Qty,
                    QtyAfter = row.QtyAfter,
                    UnitCost = row.CostPerBase,
                    LineAmount = row.CostPerBase * part.Qty,
                    ReferenceNo = receipt.ReceiptNo,
                    StockReceiptId = receipt.Id,
                    Note = $"Hủy phiếu nhập: {receipt.ReceiptNo}",
                    IsActive = true,
                    CreatedBy = createdBy,
                });
            }
        }

        foreach (var pid in touchedProducts)
            await PosVariantStockHelper.SyncParentStockFromVariantsAsync(db, products[pid]);
    }

    /// <summary>
    /// Cửa hàng có chi nhánh: phiếu của chi nhánh chỉ trừ được tồn của chi nhánh đó (như phiếu xuất kho).
    /// <paramref name="needs"/>: Qty theo ĐVT biến thể khi có biến thể, không có thì theo đơn vị cơ bản.
    /// </summary>
    static async Task EnsureDocBranchStockAsync(
        ZKTecoDbContext db, Guid storeId, Guid? branchId,
        IEnumerable<(PosProduct P, PosProductVariant? Variant, decimal Qty)> needs, string action)
    {
        if (!branchId.HasValue) return;
        var baseNeed = new Dictionary<Guid, decimal>();
        var variantNeed = new Dictionary<Guid, (PosProductVariant V, decimal Qty)>();
        var names = new Dictionary<Guid, string>();
        foreach (var (p, v, qty) in needs)
        {
            names[p.Id] = p.Name;
            baseNeed[p.Id] = baseNeed.GetValueOrDefault(p.Id) + PosVariantStockHelper.StockDeltaInBase(v, qty);
            if (v != null && !PosVariantStockHelper.IsUnitOnlyVariant(v.AttributeJson))
                variantNeed[v.Id] = (v, (variantNeed.TryGetValue(v.Id, out var cur) ? cur.Qty : 0) + qty);
        }
        if (baseNeed.Count == 0) return;
        var hq = await PosStockLotHelper.ResolveHqAsync(db, storeId);
        if (hq == null) return;
        var bq = await ZKTecoADMS.Infrastructure.Services.BranchStockService.GetBranchQtyAsync(
            db, storeId, branchId.Value, hq, baseNeed.Keys.ToList());
        foreach (var (pid, need) in baseNeed)
        {
            var have = bq.GetValueOrDefault((pid, (Guid?)null));
            if (need > have + 0.0001m)
                throw new InvalidOperationException(
                    $"Chi nhánh của phiếu chỉ còn {Math.Max(0, have):0.##} «{names[pid]}» (cần {action} {need:0.##}) — " +
                    "chuyển kho về chi nhánh này hoặc lập phiếu ở chi nhánh đang giữ hàng.");
        }
        foreach (var (vid, (v, need)) in variantNeed)
        {
            var have = bq.GetValueOrDefault((v.ProductId, (Guid?)vid));
            if (need > have + 0.0001m)
                throw new InvalidOperationException(
                    $"Chi nhánh của phiếu chỉ còn {Math.Max(0, have):0.##} «{v.Name}» (cần {action} {need:0.##}).");
        }
    }

    // Công nợ NCC được ÂM (NCC còn nợ lại cửa hàng — trả dư, trả hàng sau khi đã trả đủ, hủy phiếu đã trả một phần
    // sau khi nợ đã giảm). Trước đây kẹp về 0: phần NCC phải hoàn biến mất khỏi sổ, lần nhập sau cộng nợ đủ như chưa
    // từng trả dư.
    public static async Task ReverseSupplierOnReceiptCancelAsync(
        ZKTecoDbContext db, PosStockReceipt receipt)
    {
        if (!receipt.SupplierId.HasValue) return;
        var supplier = await db.PosSuppliers.AsTracking()
            .FirstOrDefaultAsync(s => s.Id == receipt.SupplierId && s.Deleted == null);
        if (supplier == null) return;
        var grand = receipt.GrandTotal;
        supplier.TotalPurchase = Math.Max(0, supplier.TotalPurchase - grand);
        var before = supplier.CurrentDebt;
        supplier.CurrentDebt -= receipt.BalanceDue;
        PosDebtLedger.Add(db, supplier.StoreId, PosDebtLedger.Supplier, supplier.Id, before, supplier.CurrentDebt,
            "ReceiptCancel", receipt.Id, receipt.ReceiptNo, "Hủy phiếu nhập", branchId: receipt.BranchId);
        supplier.UpdatedAt = DateTime.UtcNow;
    }

    /// <summary>Hoàn tồn khi hủy phiếu kiểm kê đã cân bằng.</summary>
    public static async Task ReverseStockCountAdjustmentsAsync(
        ZKTecoDbContext db,
        Guid storeId,
        PosStockCount count,
        string? createdBy)
    {
        var txs = await db.PosStockTransactions
            .AsNoTracking()
            .Where(t => t.StockCountId == count.Id && t.StoreId == storeId &&
                        t.Deleted == null && t.IsActive && t.QtyChange != 0)
            .ToListAsync();
        if (txs.Count == 0) return;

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

        // Phiếu kiểm kê của chi nhánh đã CỘNG tồn → hủy là trừ lại tồn của chính chi nhánh đó. Trước đây chỉ kiểm tồn
        // tổng: chi nhánh đã bán hết số tăng thì hủy vẫn trừ được, tồn chi nhánh âm (như phiếu nhập / trả hàng đã chặn).
        var branchNeeds = new List<(PosProduct P, PosProductVariant? Variant, decimal Qty)>();
        foreach (var t in txs.Where(t => t.QtyChange > 0))
        {
            if (!products.TryGetValue(t.ProductId, out var bp)) continue;
            PosProductVariant? bv = null;
            if (t.VariantId.HasValue && variants.TryGetValue(t.VariantId.Value, out var found)
                && !PosVariantStockHelper.IsUnitOnlyVariant(found.AttributeJson))
                bv = found;
            branchNeeds.Add((bp, bv, t.QtyChange));
        }
        await EnsureDocBranchStockAsync(db, storeId, count.BranchId, branchNeeds, "hủy kiểm kê");

        var touchedProducts = new HashSet<Guid>();
        foreach (var tx in txs)
        {
            if (!products.TryGetValue(tx.ProductId, out var p)) continue;
            var reverse = -tx.QtyChange;
            PosProductVariant? variant = null;
            if (tx.VariantId.HasValue)
                variants.TryGetValue(tx.VariantId.Value, out variant);

            decimal qtyAfter;
            if (variant != null)
            {
                if (PosVariantStockHelper.IsUnitOnlyVariant(variant.AttributeJson))
                {
                    if (reverse < 0 && p.OnHandQty < Math.Abs(reverse))
                        throw new InvalidOperationException("Không đủ tồn để hủy phiếu kiểm kê");
                    p.OnHandQty += reverse;
                    qtyAfter = p.OnHandQty;
                    p.UpdatedAt = DateTime.UtcNow;
                    p.UpdatedBy = createdBy;
                }
                else
                {
                    if (reverse < 0 && variant.OnHandQty < Math.Abs(reverse))
                        throw new InvalidOperationException("Không đủ tồn để hủy phiếu kiểm kê");
                    variant.OnHandQty += reverse;
                    qtyAfter = variant.OnHandQty;
                    variant.UpdatedAt = DateTime.UtcNow;
                    variant.UpdatedBy = createdBy;
                    touchedProducts.Add(p.Id);
                }
            }
            else
            {
                if (reverse < 0 && p.OnHandQty < Math.Abs(reverse))
                    throw new InvalidOperationException("Không đủ tồn để hủy phiếu kiểm kê");
                p.OnHandQty += reverse;
                qtyAfter = p.OnHandQty;
                p.UpdatedAt = DateTime.UtcNow;
                p.UpdatedBy = createdBy;
            }

            if (tx.LotId.HasValue)
            {
                var lotQty = Math.Abs(tx.QtyChange);
                if (tx.QtyChange > 0)
                {
                    // Đảo lô tạo khi kiểm thừa
                    var (ok, err) = await PosStockLotHelper.DeductLotQtyAsync(
                        db, storeId, tx.LotId.Value, lotQty, createdBy);
                    if (!ok) throw new InvalidOperationException(err ?? "Không đảo được lô kiểm kê");
                }
                else
                {
                    await PosStockLotHelper.RestoreLotQtyAsync(
                        db, storeId, tx.LotId.Value, lotQty, createdBy);
                }
            }

            db.PosStockTransactions.Add(new PosStockTransaction
            {
                Id = Guid.NewGuid(),
                StoreId = storeId,
                ProductId = p.Id,
                VariantId = variant?.Id,
                LotId = tx.LotId,
                TransactionType = PosStockTransactionType.Adjust,
                QtyChange = reverse,
                UnitCost = tx.UnitCost,
                LineAmount = tx.UnitCost.HasValue ? reverse * tx.UnitCost.Value : null,
                QtyAfter = qtyAfter,
                ReferenceNo = count.CountNo,
                StockCountId = count.Id,
                Note = $"Hủy kiểm kê: {count.CountNo}",
                IsActive = true,
                CreatedBy = createdBy,
            });
        }

        foreach (var pid in touchedProducts)
            await PosVariantStockHelper.SyncParentStockFromVariantsAsync(db, products[pid]);
    }

    public static async Task ApplyReturnStockAsync(
        ZKTecoDbContext db,
        Guid storeId,
        PosPurchaseReturn ret,
        List<PosPurchaseReturnLine> lines,
        string? createdBy)
    {
        var productIds = lines.Select(l => l.ProductId).Distinct().ToList();
        var products = await db.PosProducts
            .AsTracking()
            .Where(p => productIds.Contains(p.Id) && p.StoreId == storeId && p.Deleted == null)
            .ToDictionaryAsync(p => p.Id);
        await RequireVariantOnLinesAsync(db, storeId, lines.Where(l => l.VariantId == null).Select(l => l.ProductId));

        var variantIds = lines.Where(l => l.VariantId.HasValue).Select(l => l.VariantId!.Value).Distinct().ToList();
        var variants = variantIds.Count == 0
            ? new Dictionary<Guid, PosProductVariant>()
            : await db.PosProductVariants
                .AsTracking()
                .Where(v => variantIds.Contains(v.Id) && v.StoreId == storeId && v.Deleted == null)
                .ToDictionaryAsync(v => v.Id);

        var unitRates = await LoadUnitRatesByNameAsync(db, productIds);
        // Phiếu trả NCC của chi nhánh chỉ trả được tồn của chi nhánh đó (cùng cách phiếu xuất kho) — trước đây chỉ so
        // với tổng cửa hàng → chi nhánh hết hàng vẫn trả NCC được (tồn chi nhánh âm, hàng nơi khác bị «mất»).
        var branchNeeds = new List<(PosProduct P, PosProductVariant? Variant, decimal Qty)>();
        foreach (var line in lines)
        {
            if (!products.TryGetValue(line.ProductId, out var bp)) continue;
            PosProductVariant? bv = null;
            if (line.VariantId.HasValue) variants.TryGetValue(line.VariantId.Value, out bv);
            branchNeeds.Add((bp, bv, bv != null ? line.Qty : line.Qty * UnitRate(unitRates, bp.Id, line.UnitName)));
        }
        await EnsureDocBranchStockAsync(db, storeId, ret.BranchId, branchNeeds, "trả hàng nhập");

        // Chiết khấu phiếu trả chia theo giá trị dòng (như phiếu nhập — NetUnitCosts): NCC chỉ hoàn số đã trừ chiết khấu.
        // Trước đây hạ giá vốn theo giá chưa trừ: nhập 10×100 CK phiếu 100 (vốn 90), trả 5 CK 50 → kho giảm 500, NCC
        // hoàn 450, 5 cái còn lại vốn 80 thay vì 90.
        var retLineSum = lines.Sum(l => Math.Max(0, l.LineTotal));
        var retDiscount = Math.Clamp(ret.DiscountAmount, 0, retLineSum);
        decimal NetOf(PosPurchaseReturnLine l) => l.LineTotal <= 0 || retLineSum <= 0
            ? l.LineTotal
            : Math.Max(0, l.LineTotal - retDiscount * l.LineTotal / retLineSum);

        var touchedProducts = new HashSet<Guid>();
        foreach (var line in lines)
        {
            if (!products.TryGetValue(line.ProductId, out var p)) continue;
            PosProductVariant? variant = null;
            if (line.VariantId.HasValue)
                variants.TryGetValue(line.VariantId.Value, out variant);

            var baseDeduct = variant != null
                ? PosVariantStockHelper.StockDeltaInBase(variant, line.Qty)
                : line.Qty * UnitRate(unitRates, p.Id, line.UnitName);
            // Lưu tỷ lệ / SL tồn đã trừ — tính «còn trả được» của phiếu nhập gốc không phụ thuộc ĐVT bị sửa sau này.
            line.ConversionRate = line.Qty != 0 ? baseDeduct / line.Qty : 1m;
            line.BaseQty = baseDeduct;

            if (p.TrackExpiry)
            {
                var lotQty = await PosStockLotHelper.GetAvailableLotQtyAsync(
                    db, storeId, p.Id, variant?.Id);
                if (lotQty < baseDeduct)
                    throw new InvalidOperationException(
                        $"Không đủ tồn lô/HSD: {line.ProductName} (cần {baseDeduct:0.###}, còn {lotQty:0.###})");
            }

            decimal qtyAfter;
            if (variant != null)
            {
                if (PosVariantStockHelper.IsUnitOnlyVariant(variant.AttributeJson))
                {
                    if (p.OnHandQty < baseDeduct)
                        throw new InvalidOperationException($"Không đủ tồn: {line.ProductName}");
                }
                else if (variant.OnHandQty < line.Qty)
                {
                    throw new InvalidOperationException($"Không đủ tồn: {line.ProductName}");
                }
                qtyAfter = PosVariantStockHelper.ApplyStockDelta(p, variant, line.Qty, add: false);
                variant.UpdatedAt = DateTime.UtcNow;
                variant.UpdatedBy = createdBy;
                p.UpdatedAt = DateTime.UtcNow;
                p.UpdatedBy = createdBy;
                touchedProducts.Add(p.Id);
            }
            else
            {
                if (p.OnHandQty < baseDeduct)
                    throw new InvalidOperationException($"Không đủ tồn: {line.ProductName}");
                p.OnHandQty -= baseDeduct;
                p.UpdatedAt = DateTime.UtcNow;
                p.UpdatedBy = createdBy;
                qtyAfter = p.OnHandQty;
            }

            var (allocations, lotErr) = await PosStockLotHelper.AllocateFefoAsync(
                db, storeId, p.Id, variant?.Id, baseDeduct, p, createdBy, branchId: ret.BranchId);
            if (lotErr != null)
                throw new InvalidOperationException(lotErr);

            // Hàng không theo lô: trả NCC giảm kho theo GIÁ TRẢ (NCC hoàn đúng số đó) và tính ngược giá vốn bình quân.
            // Trước đây xuất theo giá bình quân: tồn 10×100 + 10×200 (bq 150), trả 10 cái giá 200 → kho giảm 1.500,
            // NCC hoàn 2.000, 10 cái còn lại vẫn 150 (đúng 100), chênh 500 không vào đâu.
            decimal? returnUnitCost = null;
            var netLineTotal = NetOf(line);
            if (!p.TrackExpiry && allocations!.All(a => a.LotId == null) && netLineTotal > 0 && baseDeduct > 0)
            {
                returnUnitCost = netLineTotal / baseDeduct;
                if (variant != null && !PosVariantStockHelper.IsUnitOnlyVariant(variant.AttributeJson))
                {
                    if (line.Qty > 0)
                        variant.CostPrice = ReverseWeightedAverageCost(
                            variant.OnHandQty + line.Qty, variant.CostPrice, line.Qty, netLineTotal / line.Qty);
                }
                else
                {
                    p.CostPrice = ReverseWeightedAverageCost(
                        p.OnHandQty + baseDeduct, p.CostPrice, baseDeduct, returnUnitCost.Value);
                }
            }

            foreach (var alloc in allocations!)
            {
                var allocCost = returnUnitCost ?? alloc.UnitCost;
                db.PosStockTransactions.Add(new PosStockTransaction
                {
                    Id = Guid.NewGuid(),
                    StoreId = storeId,
                    ProductId = p.Id,
                    VariantId = variant?.Id,
                    LotId = alloc.LotId,
                    TransactionType = PosStockTransactionType.PurchaseReturn,
                    QtyChange = -alloc.Qty,
                    QtyAfter = qtyAfter,
                    UnitCost = allocCost,
                    LineAmount = alloc.Qty * allocCost,
                    ReferenceNo = ret.ReturnNo,
                    PurchaseReturnId = ret.Id,
                    Note = ret.Note?.Trim() ?? "Trả hàng nhập",
                    IsActive = true,
                    CreatedBy = createdBy,
                });
            }
        }

        foreach (var pid in touchedProducts)
            await PosVariantStockHelper.SyncParentStockFromVariantsAsync(db, products[pid]);

        await PosSerialRegistry.ReturnToSupplierAsync(db, storeId, ret, lines, products, createdBy);
    }

    /// <summary>Hoàn tồn khi hủy phiếu trả hàng đã hoàn thành.</summary>
    public static async Task ReverseReturnStockAsync(
        ZKTecoDbContext db,
        Guid storeId,
        PosPurchaseReturn ret,
        List<PosPurchaseReturnLine> lines,
        string? createdBy)
    {
        await PosSerialRegistry.RestoreFromSupplierReturnAsync(db, storeId, ret.Id);
        var outTxs = await db.PosStockTransactions
            .AsNoTracking()
            .Where(t => t.PurchaseReturnId == ret.Id && t.StoreId == storeId &&
                        t.Deleted == null && t.IsActive &&
                        t.TransactionType == PosStockTransactionType.PurchaseReturn)
            .ToListAsync();

        if (outTxs.Count > 0)
        {
            var productIds = outTxs.Select(t => t.ProductId).Distinct().ToList();
            var products = await db.PosProducts
                .AsTracking()
                .Where(p => productIds.Contains(p.Id) && p.StoreId == storeId && p.Deleted == null)
                .ToDictionaryAsync(p => p.Id);

            var variantIds = outTxs.Where(t => t.VariantId.HasValue)
                .Select(t => t.VariantId!.Value).Distinct().ToList();
            var variants = variantIds.Count == 0
                ? new Dictionary<Guid, PosProductVariant>()
                : await db.PosProductVariants
                    .AsTracking()
                    .Where(v => variantIds.Contains(v.Id) && v.StoreId == storeId && v.Deleted == null)
                    .ToDictionaryAsync(v => v.Id);

            var touchedProducts = new HashSet<Guid>();
            foreach (var tx in outTxs)
            {
                if (!products.TryGetValue(tx.ProductId, out var p)) continue;
                var restore = Math.Abs(tx.QtyChange);
                PosProductVariant? variant = null;
                if (tx.VariantId.HasValue)
                    variants.TryGetValue(tx.VariantId.Value, out variant);

                decimal qtyAfter;
                if (variant != null && !PosVariantStockHelper.IsUnitOnlyVariant(variant.AttributeJson))
                {
                    // QtyChange trên tx đã là base qty khi FEFO; variant OnHand theo đơn vị bán.
                    // Restore theo cùng quy ước ApplyStockDelta với qty đơn vị nếu không unit-only.
                    // Các tx FEFO lưu QtyChange theo base — cộng trực tiếp vào product/variant tương ứng.
                    if (PosVariantStockHelper.IsUnitOnlyVariant(variant.AttributeJson))
                    {
                        p.OnHandQty += restore;
                        qtyAfter = p.OnHandQty;
                    }
                    else
                    {
                        // Hủy trả NCC = nhập lại theo giá đã trả → tính lại bình quân (hàng không theo lô).
                        if (!tx.LotId.HasValue && tx.UnitCost is > 0)
                            variant.CostPrice = Math.Round(WeightedAverageCost(
                                variant.OnHandQty, variant.CostPrice, restore, tx.UnitCost.Value), 4);
                        variant.OnHandQty += restore;
                        qtyAfter = variant.OnHandQty;
                        touchedProducts.Add(p.Id);
                    }
                    variant.UpdatedAt = DateTime.UtcNow;
                    variant.UpdatedBy = createdBy;
                    p.UpdatedAt = DateTime.UtcNow;
                    p.UpdatedBy = createdBy;
                }
                else if (variant != null)
                {
                    if (!tx.LotId.HasValue && tx.UnitCost is > 0)
                        p.CostPrice = Math.Round(WeightedAverageCost(p.OnHandQty, p.CostPrice, restore, tx.UnitCost.Value), 4);
                    p.OnHandQty += restore;
                    qtyAfter = p.OnHandQty;
                    p.UpdatedAt = DateTime.UtcNow;
                    p.UpdatedBy = createdBy;
                }
                else
                {
                    if (!tx.LotId.HasValue && tx.UnitCost is > 0)
                        p.CostPrice = Math.Round(WeightedAverageCost(p.OnHandQty, p.CostPrice, restore, tx.UnitCost.Value), 4);
                    p.OnHandQty += restore;
                    qtyAfter = p.OnHandQty;
                    p.UpdatedAt = DateTime.UtcNow;
                    p.UpdatedBy = createdBy;
                }

                if (tx.LotId.HasValue)
                    await PosStockLotHelper.RestoreLotQtyAsync(db, storeId, tx.LotId.Value, restore, createdBy);

                db.PosStockTransactions.Add(new PosStockTransaction
                {
                    Id = Guid.NewGuid(),
                    StoreId = storeId,
                    ProductId = p.Id,
                    VariantId = variant?.Id,
                    LotId = tx.LotId,
                    TransactionType = PosStockTransactionType.StockIn,
                    QtyChange = restore,
                    QtyAfter = qtyAfter,
                    ReferenceNo = ret.ReturnNo,
                    PurchaseReturnId = ret.Id,
                    Note = $"Hủy trả hàng: {ret.ReturnNo}",
                    IsActive = true,
                    CreatedBy = createdBy,
                });
            }

            foreach (var pid in touchedProducts)
                await PosVariantStockHelper.SyncParentStockFromVariantsAsync(db, products[pid]);
            return;
        }

        // Fallback cũ nếu chưa có tx PurchaseReturn (phiếu cũ).
        var productIds2 = lines.Select(l => l.ProductId).Distinct().ToList();
        var products2 = await db.PosProducts
            .AsTracking()
            .Where(p => productIds2.Contains(p.Id) && p.StoreId == storeId && p.Deleted == null)
            .ToDictionaryAsync(p => p.Id);

        var variantIds2 = lines.Where(l => l.VariantId.HasValue).Select(l => l.VariantId!.Value).Distinct().ToList();
        var variants2 = variantIds2.Count == 0
            ? new Dictionary<Guid, PosProductVariant>()
            : await db.PosProductVariants
                .AsTracking()
                .Where(v => variantIds2.Contains(v.Id) && v.StoreId == storeId && v.Deleted == null)
                .ToDictionaryAsync(v => v.Id);

        var touched2 = new HashSet<Guid>();
        foreach (var line in lines)
        {
            if (!products2.TryGetValue(line.ProductId, out var p)) continue;
            PosProductVariant? variant = null;
            if (line.VariantId.HasValue)
                variants2.TryGetValue(line.VariantId.Value, out variant);

            decimal qtyAfter;
            decimal txQtyChange;
            if (variant != null)
            {
                txQtyChange = PosVariantStockHelper.StockDeltaInBase(variant, line.Qty);
                qtyAfter = PosVariantStockHelper.ApplyStockDelta(p, variant, line.Qty, add: true);
                variant.UpdatedAt = DateTime.UtcNow;
                variant.UpdatedBy = createdBy;
                p.UpdatedAt = DateTime.UtcNow;
                p.UpdatedBy = createdBy;
                touched2.Add(p.Id);
            }
            else
            {
                p.OnHandQty += line.Qty;
                p.UpdatedAt = DateTime.UtcNow;
                p.UpdatedBy = createdBy;
                qtyAfter = p.OnHandQty;
                txQtyChange = line.Qty;
            }

            db.PosStockTransactions.Add(new PosStockTransaction
            {
                Id = Guid.NewGuid(),
                StoreId = storeId,
                ProductId = p.Id,
                VariantId = variant?.Id,
                TransactionType = PosStockTransactionType.StockIn,
                QtyChange = txQtyChange,
                QtyAfter = qtyAfter,
                ReferenceNo = ret.ReturnNo,
                PurchaseReturnId = ret.Id,
                Note = $"Hủy trả hàng: {ret.ReturnNo}",
                IsActive = true,
                CreatedBy = createdBy,
            });
        }

        foreach (var pid in touched2)
            await PosVariantStockHelper.SyncParentStockFromVariantsAsync(db, products2[pid]);
    }

    /// <summary>
    /// Trả tiền cho 1 phiếu nhập: phiếu chi NCC, cộng đã trả của phiếu, trừ công nợ NCC, ghi sổ công nợ, sinh phiếu chi quỹ.
    /// Không SaveChanges — nơi gọi lưu một lần (trả gộp nhiều phiếu trong một giao dịch).
    /// </summary>
    public static async Task<PosSupplierPayment> PayReceiptAsync(
        ZKTecoDbContext db, Guid storeId, PosStockReceipt receipt, PosSupplier? supplier, decimal amount,
        string? method, DateTime? paidAt, string? note, string? by, Guid userId)
    {
        var pay = new PosSupplierPayment
        {
            Id = Guid.NewGuid(),
            StoreId = storeId,
            SupplierId = receipt.SupplierId!.Value,
            StockReceiptId = receipt.Id,
            PaymentNo = PosStockDocumentNo.NewSupplierPayment(),
            Amount = amount,
            PaymentMethod = ZKTecoADMS.Infrastructure.Services.PosFinanceSyncHelper.FitPaymentMethodLabel(method),
            PaidAt = paidAt ?? DateTime.UtcNow,
            Note = note?.Trim(),
            IsActive = true,
            CreatedBy = by,
        };
        receipt.PaidAmount += amount;
        if (supplier != null)
        {
            var before = supplier.CurrentDebt;
            supplier.CurrentDebt -= amount;
            supplier.UpdatedAt = DateTime.UtcNow;
            PosDebtLedger.Add(db, storeId, PosDebtLedger.Supplier, supplier.Id, before, supplier.CurrentDebt,
                "Payment", pay.Id, pay.PaymentNo, $"Trả tiền phiếu {receipt.ReceiptNo} ({pay.PaymentMethod})", pay.PaidAt, by,
                branchId: receipt.BranchId);
        }
        db.PosSupplierPayments.Add(pay);
        await ZKTecoADMS.Infrastructure.Services.PosFinanceSyncHelper.SyncSupplierPaymentAsync(db, pay, receipt, userId);
        return pay;
    }

    /// <summary>Trả phần nợ NCC không gắn phiếu nhập (nợ đầu kỳ / điều chỉnh).</summary>
    public static async Task<PosSupplierPayment> PayOpeningDebtAsync(
        ZKTecoDbContext db, Guid storeId, PosSupplier supplier, decimal amount,
        string? method, DateTime? paidAt, string? note, string? by, Guid userId)
    {
        var pay = new PosSupplierPayment
        {
            Id = Guid.NewGuid(),
            StoreId = storeId,
            SupplierId = supplier.Id,
            StockReceiptId = null,
            PaymentNo = PosStockDocumentNo.NewSupplierPayment(),
            Amount = amount,
            PaymentMethod = ZKTecoADMS.Infrastructure.Services.PosFinanceSyncHelper.FitPaymentMethodLabel(method),
            PaidAt = paidAt ?? DateTime.UtcNow,
            Note = note?.Trim(),
            IsActive = true,
            CreatedBy = by,
        };
        var before = supplier.CurrentDebt;
        supplier.CurrentDebt -= amount;
        supplier.UpdatedAt = DateTime.UtcNow;
        PosDebtLedger.Add(db, storeId, PosDebtLedger.Supplier, supplier.Id, before, supplier.CurrentDebt,
            "Payment", pay.Id, pay.PaymentNo, $"Trả nợ ngoài phiếu ({pay.PaymentMethod})", pay.PaidAt, by);
        db.PosSupplierPayments.Add(pay);
        await ZKTecoADMS.Infrastructure.Services.PosFinanceSyncHelper.SyncSupplierPaymentAsync(db, pay, null, userId);
        return pay;
    }

    public static async Task UpdateSupplierOnReceiptCompleteAsync(
        ZKTecoDbContext db, PosStockReceipt receipt)
    {
        if (!receipt.SupplierId.HasValue) return;
        var supplier = await db.PosSuppliers.AsTracking()
            .FirstOrDefaultAsync(s => s.Id == receipt.SupplierId && s.Deleted == null);
        if (supplier == null) return;
        var grand = receipt.GrandTotal;
        supplier.TotalPurchase += grand;
        var before = supplier.CurrentDebt;
        supplier.CurrentDebt += receipt.BalanceDue;
        PosDebtLedger.Add(db, supplier.StoreId, PosDebtLedger.Supplier, supplier.Id, before, supplier.CurrentDebt,
            "Receipt", receipt.Id, receipt.ReceiptNo, $"Nhập hàng — còn nợ {receipt.BalanceDue:N0}đ", receipt.ImportDate ?? DateTime.UtcNow,
            branchId: receipt.BranchId);
        supplier.UpdatedAt = DateTime.UtcNow;
    }

    public static async Task UpdateSupplierOnReturnCompleteAsync(
        ZKTecoDbContext db, PosPurchaseReturn ret)
    {
        if (!ret.SupplierId.HasValue) return;
        var supplier = await db.PosSuppliers.AsTracking()
            .FirstOrDefaultAsync(s => s.Id == ret.SupplierId && s.Deleted == null);
        if (supplier == null) return;
        // Gồm VAT đầu vào trả lại — phiếu nhập cộng nợ theo tổng gồm VAT nên trả hàng cũng giảm cả phần VAT.
        var net = ret.TotalAmount + ret.TotalVat - ret.DiscountAmount;
        supplier.TotalPurchase = Math.Max(0, supplier.TotalPurchase - net);
        var before = supplier.CurrentDebt;
        supplier.CurrentDebt -= (net - ret.RefundReceived);
        PosDebtLedger.Add(db, supplier.StoreId, PosDebtLedger.Supplier, supplier.Id, before, supplier.CurrentDebt,
            "PurchaseReturn", ret.Id, ret.ReturnNo, "Trả hàng nhà cung cấp", ret.ReturnDate ?? DateTime.UtcNow,
            keepZero: true, branchId: ret.BranchId);
        supplier.UpdatedAt = DateTime.UtcNow;
    }

    public static async Task ReverseSupplierOnReturnCancelAsync(
        ZKTecoDbContext db, PosPurchaseReturn ret)
    {
        if (!ret.SupplierId.HasValue) return;
        var supplier = await db.PosSuppliers.AsTracking()
            .FirstOrDefaultAsync(s => s.Id == ret.SupplierId && s.Deleted == null);
        if (supplier == null) return;
        var net = ret.TotalAmount + ret.TotalVat - ret.DiscountAmount;
        supplier.TotalPurchase += net;
        var before = supplier.CurrentDebt;
        // Cộng lại đúng số đã thực giảm lúc hoàn thành (sổ công nợ ghi Delta). Lúc hoàn thành công nợ bị
        // chặn ở 0 — trả hàng khi đã hết nợ NCC thì không giảm gì; trước đây hủy phiếu lại cộng đủ
        // (net − tiền hoàn) → NCC «bị nợ» khoản không có thật. Dữ liệu cũ không có sổ → cách tính cũ.
        var completedDelta = await db.PosDebtLedgerEntries.AsNoTracking()
            .Where(e => e.StoreId == supplier.StoreId && e.PartyType == PosDebtLedger.Supplier
                        && e.PartyId == supplier.Id && e.DocType == "PurchaseReturn" && e.DocId == ret.Id)
            .Select(e => (decimal?)e.Delta)
            .FirstOrDefaultAsync();
        supplier.CurrentDebt += completedDelta is decimal d
            ? Math.Max(0, -d)
            : Math.Max(0, net - ret.RefundReceived);
        PosDebtLedger.Add(db, supplier.StoreId, PosDebtLedger.Supplier, supplier.Id, before, supplier.CurrentDebt,
            "PurchaseReturnCancel", ret.Id, ret.ReturnNo, "Hủy phiếu trả hàng NCC", branchId: ret.BranchId);
        supplier.UpdatedAt = DateTime.UtcNow;
    }

    public static async Task ApplyIssueStockAsync(
        ZKTecoDbContext db,
        Guid storeId,
        PosStockIssue issue,
        List<PosStockIssueLine> lines,
        string? createdBy,
        string noteFallback)
    {
        var productIds = lines.Select(l => l.ProductId).Distinct().ToList();
        var products = await db.PosProducts
            .AsTracking()
            .Where(p => productIds.Contains(p.Id) && p.StoreId == storeId && p.Deleted == null)
            .ToDictionaryAsync(p => p.Id);
        await RequireVariantOnLinesAsync(db, storeId, lines.Where(l => l.VariantId == null).Select(l => l.ProductId));
        // Phiếu xuất kiểu Kiot sửa SL từng dòng không qua kiểm tra: SL lẻ của hàng seri (2,5 → bỏ 3 seri) / hàng không bán lẻ.
        foreach (var l in lines.Where(l => l.Qty > 0))
            if (products.TryGetValue(l.ProductId, out var lp) && PosQtyRules.ValidateLineQty(lp, l.Qty, "Xuất kho") is { } qtyErr)
                throw new InvalidOperationException(qtyErr);

        var variantIds = lines.Where(l => l.VariantId.HasValue).Select(l => l.VariantId!.Value).Distinct().ToList();
        var variants = variantIds.Count == 0
            ? new Dictionary<Guid, PosProductVariant>()
            : await db.PosProductVariants
                .AsTracking()
                .Where(v => variantIds.Contains(v.Id) && v.StoreId == storeId && v.Deleted == null && v.IsActive)
                .ToDictionaryAsync(v => v.Id);

        var unitRates = await LoadUnitRatesByNameAsync(db, products.Keys);
        var touchedProducts = new HashSet<Guid>();
        var note = issue.Note?.Trim() ?? noteFallback;
        var allowNegative = await db.PosStoreSellSettings.AsNoTracking()
            .Where(s => s.StoreId == storeId && s.Deleted == null)
            .Select(s => s.AllowNegativeStock)
            .FirstOrDefaultAsync();

        // Combo / món chế biến (có định lượng): xuất hủy / dùng nội bộ trừ THÀNH PHẦN / NVL đúng như lúc bán —
        // trước đây trừ chính món (món làm theo đơn tồn 0 → báo thiếu, hoặc tồn món âm mà NVL vẫn nguyên).
        var comboIds = products.Values.Where(p => p.ProductType == PosProductType.Combo).Select(p => p.Id).ToList();
        var comboLinesMap = comboIds.Count == 0
            ? new Dictionary<Guid, List<PosProductComboLine>>()
            : await db.PosProductComboLines.AsNoTracking()
                .Where(c => comboIds.Contains(c.ComboProductId) && c.StoreId == storeId && c.Deleted == null)
                .GroupBy(c => c.ComboProductId)
                .ToDictionaryAsync(g => g.Key, g => g.ToList());
        var recipeParentIds = products.Values.Where(p => p.ProductType != PosProductType.Combo).Select(p => p.Id)
            .Concat(comboLinesMap.Values.SelectMany(v => v.Select(x => x.ComponentProductId)))
            .Distinct().ToList();
        var recipeLinesMap = recipeParentIds.Count == 0
            ? new Dictionary<Guid, List<PosProductRecipeLine>>()
            : await db.PosProductRecipeLines.AsNoTracking()
                .Where(c => recipeParentIds.Contains(c.ParentProductId) && c.StoreId == storeId && c.Deleted == null)
                .GroupBy(c => c.ParentProductId)
                .ToDictionaryAsync(g => g.Key, g => g.ToList());
        var missingComponentIds = comboLinesMap.Values.SelectMany(v => v.Select(x => x.ComponentProductId))
            .Concat(recipeLinesMap.Values.SelectMany(v => v.Select(x => x.ComponentProductId)))
            .Where(id => !products.ContainsKey(id)).Distinct().ToList();
        if (missingComponentIds.Count > 0)
        {
            var extra = await db.PosProducts.AsTracking()
                .Where(p => missingComponentIds.Contains(p.Id) && p.StoreId == storeId && p.Deleted == null)
                .ToListAsync();
            foreach (var p in extra) products[p.Id] = p;
        }
        // Định lượng khai riêng theo ĐVT bán (size «L» khai bằng đơn vị): dòng phiếu chỉ có tên ĐVT → tra Id.
        var recipeUnitIds = recipeLinesMap.Values.SelectMany(v => v).Where(r => r.UnitId.HasValue)
            .Select(r => r.UnitId!.Value).Distinct().ToList();
        var unitNameById = recipeUnitIds.Count == 0
            ? new Dictionary<Guid, (Guid ProductId, string Name)>()
            : await db.PosProductUnits.AsNoTracking()
                .Where(u => recipeUnitIds.Contains(u.Id))
                .ToDictionaryAsync(u => u.Id, u => (ProductId: u.ProductId, Name: u.UnitName));

        var deductions = new List<IssueDeduction>();
        foreach (var line in lines)
        {
            if (!products.TryGetValue(line.ProductId, out var p)) continue;
            PosProductVariant? variant = null;
            if (line.VariantId.HasValue)
                variants.TryGetValue(line.VariantId.Value, out variant);

            // Dòng xuất theo ĐVT quy đổi (bảng đơn vị, không phải biến thể) → đổi ra đơn vị cơ bản.
            var lineQty = variant != null ? line.Qty : line.Qty * UnitRate(unitRates, p.Id, line.UnitName);
            Guid? unitId = null;
            if (variant == null && !string.IsNullOrWhiteSpace(line.UnitName))
            {
                var un = line.UnitName.Trim();
                unitId = unitNameById.Where(kv => kv.Value.ProductId == p.Id &&
                                                  string.Equals(kv.Value.Name.Trim(), un, StringComparison.OrdinalIgnoreCase))
                    .Select(kv => (Guid?)kv.Key).FirstOrDefault();
            }
            var recipe = PosSaleStockHelper.RecipeFor(recipeLinesMap, p.Id, variant?.Id, unitId);

            if (variant != null && recipe.Count == 0 && PosProductTypeRules.TracksInventory(p.ProductType))
            {
                deductions.Add(new IssueDeduction(p, variant, lineQty, line.ProductName, note));
            }
            else if (recipe.Count > 0)
            {
                foreach (var cl in recipe)
                {
                    if (!products.TryGetValue(cl.ComponentProductId, out var comp))
                        throw new InvalidOperationException($"NVL của «{p.Name}» không hợp lệ (đã xóa?) — sửa định lượng trước khi xuất");
                    if (!PosProductTypeRules.TracksInventory(comp.ProductType)) continue;
                    var need = cl.Qty * (cl.UnitId != null ? line.Qty : lineQty);
                    if (need <= 0) continue;
                    deductions.Add(new IssueDeduction(comp, null, need, comp.Name, $"{note} — Định lượng: {p.Name}"));
                }
            }
            else if (p.ProductType == PosProductType.Combo)
            {
                if (!comboLinesMap.TryGetValue(p.Id, out var comboLines) || comboLines.Count == 0)
                    throw new InvalidOperationException($"Combo «{p.Name}» chưa có thành phần — không xuất được");
                foreach (var cl in comboLines)
                {
                    if (!products.TryGetValue(cl.ComponentProductId, out var comp))
                        throw new InvalidOperationException($"Thành phần combo «{p.Name}» không hợp lệ (đã xóa?)");
                    // Thành phần có định lượng → trừ NVL như lúc bán combo.
                    var compRecipe = PosSaleStockHelper.ComboComponentRecipe(recipeLinesMap, comp);
                    if (compRecipe.Count > 0)
                    {
                        foreach (var rl in compRecipe)
                        {
                            if (!products.TryGetValue(rl.ComponentProductId, out var nvl)
                                || !PosProductTypeRules.TracksInventory(nvl.ProductType)) continue;
                            var nvlNeed = rl.Qty * cl.Qty * lineQty;
                            if (nvlNeed <= 0) continue;
                            deductions.Add(new IssueDeduction(nvl, null, nvlNeed, nvl.Name,
                                $"{note} — Combo: {p.Name} — Định lượng: {comp.Name}"));
                        }
                        continue;
                    }
                    if (!comp.TracksOwnStock()) continue;
                    var need = cl.Qty * lineQty;
                    if (need <= 0) continue;
                    deductions.Add(new IssueDeduction(comp, null, need, comp.Name, $"{note} — Combo: {p.Name}"));
                }
                if (p.ComboTrackStock)
                    deductions.Add(new IssueDeduction(p, null, lineQty, line.ProductName, note));
            }
            else if (!PosProductTypeRules.TracksInventory(p.ProductType))
            {
                throw new InvalidOperationException(
                    $"«{p.Name}» là {PosProductTypeRules.DisplayName(p.ProductType).ToLowerInvariant()} — không quản lý tồn kho " +
                    "nên không xuất được. Bỏ dòng này khỏi phiếu.");
            }
            else
            {
                deductions.Add(new IssueDeduction(p, null, lineQty, line.ProductName, note));
            }
        }

        // Nhu cầu theo đơn vị cơ bản của từng hàng (gộp mọi dòng / thành phần cùng hàng).
        var baseNeed = new Dictionary<Guid, decimal>();
        var variantNeed = new Dictionary<Guid, decimal>();
        foreach (var d in deductions)
        {
            var b = d.Variant != null ? PosVariantStockHelper.StockDeltaInBase(d.Variant, d.Qty) : d.Qty;
            baseNeed[d.Product.Id] = baseNeed.GetValueOrDefault(d.Product.Id) + b;
            if (d.Variant != null && !PosVariantStockHelper.IsUnitOnlyVariant(d.Variant.AttributeJson))
                variantNeed[d.Variant.Id] = variantNeed.GetValueOrDefault(d.Variant.Id) + d.Qty;
        }

        // Không bán âm: phiếu xuất không được lấy phần tồn đang giữ chỗ cho bàn / đơn tạm
        // (nếu không, lúc bàn đó thanh toán mới báo thiếu hàng).
        if (!allowNegative)
        {
            foreach (var (pid, need) in baseNeed)
            {
                var p = products[pid];
                if (p.ReservedQty <= 0) continue;
                var available = p.OnHandQty - p.ReservedQty;
                if (available < need)
                    throw new InvalidOperationException(
                        $"Không đủ tồn khả dụng: {p.Name} (tồn {p.OnHandQty:0.##}, đang giữ chỗ " +
                        $"{p.ReservedQty:0.##} cho bàn / đơn tạm, còn xuất được {Math.Max(0, available):0.##}). " +
                        "Hủy món ở bàn / đơn tạm trước hoặc bật «Cho phép bán khi hết hàng / tồn âm».");
            }
        }

        // Cửa hàng có chi nhánh: phiếu của chi nhánh nào chỉ xuất được tồn của chi nhánh đó — trước đây chỉ so với
        // tổng cửa hàng nên chi nhánh hết hàng vẫn xuất hủy được (tồn chi nhánh âm, hàng nơi khác bị «mất»).
        if (issue.BranchId.HasValue && baseNeed.Count > 0)
        {
            var hq = await PosStockLotHelper.ResolveHqAsync(db, storeId);
            if (hq != null)
            {
                var bq = await ZKTecoADMS.Infrastructure.Services.BranchStockService.GetBranchQtyAsync(
                    db, storeId, issue.BranchId.Value, hq, baseNeed.Keys.ToList());
                foreach (var (pid, need) in baseNeed)
                {
                    var have = bq.GetValueOrDefault((pid, (Guid?)null));
                    if (need > have)
                        throw new InvalidOperationException(
                            $"Chi nhánh của phiếu chỉ còn {Math.Max(0, have):0.##} «{products[pid].Name}» (cần xuất {need:0.##}) — " +
                            "chuyển kho về chi nhánh này hoặc lập phiếu ở chi nhánh đang giữ hàng.");
                }
                foreach (var (vid, need) in variantNeed)
                {
                    var v = variants[vid];
                    var have = bq.GetValueOrDefault((v.ProductId, (Guid?)vid));
                    if (need > have)
                        throw new InvalidOperationException(
                            $"Chi nhánh của phiếu chỉ còn {Math.Max(0, have):0.##} «{v.Name}» (cần xuất {need:0.##}).");
                }
            }
        }

        foreach (var d in deductions)
            await ApplyFefoIssueLineAsync(
                db, storeId, issue, d.Product, d.Variant, d.Qty, d.DisplayName, d.Note, createdBy, touchedProducts);

        foreach (var pid in touchedProducts)
            await PosVariantStockHelper.SyncParentStockFromVariantsAsync(db, products[pid]);

        // HQ: seri nhập trước khi bật chi nhánh có BranchId null — vẫn thuộc kho tổng.
        await PosSerialRegistry.IssueAsync(db, storeId, issue, lines, products, createdBy,
            issue.BranchId.HasValue ? await PosStockLotHelper.ResolveHqAsync(db, storeId) : null);
    }

    /// <summary>Một lượt trừ kho của phiếu xuất: chính hàng trên dòng, hoặc thành phần combo / NVL định lượng.</summary>
    private sealed record IssueDeduction(
        PosProduct Product, PosProductVariant? Variant, decimal Qty, string DisplayName, string Note);

    private static async Task ApplyFefoIssueLineAsync(
        ZKTecoDbContext db,
        Guid storeId,
        PosStockIssue issue,
        PosProduct product,
        PosProductVariant? variant,
        decimal lineQty,
        string displayName,
        string note,
        string? createdBy,
        HashSet<Guid> touchedProducts)
    {
        var baseDeduct = variant != null
            ? PosVariantStockHelper.StockDeltaInBase(variant, lineQty)
            : lineQty;

        if (product.TrackExpiry)
        {
            // Chi nhánh đã có lô riêng → chỉ tính lô của chi nhánh phiếu (lô chưa gắn chi nhánh thuộc trụ sở).
            var lotQty = await PosStockLotHelper.GetAvailableLotQtyAsync(
                db, storeId, product.Id, variant?.Id, issue.BranchId);
            if (lotQty < baseDeduct)
                throw new InvalidOperationException(
                    $"Không đủ tồn lô/HSD: {displayName} (cần {baseDeduct:0.###}, còn {lotQty:0.###})");
        }

        decimal qtyAfter;
        if (variant != null)
        {
            if (PosVariantStockHelper.IsUnitOnlyVariant(variant.AttributeJson))
            {
                if (product.OnHandQty < baseDeduct)
                    throw new InvalidOperationException($"Không đủ tồn: {displayName}");
            }
            else if (variant.OnHandQty < lineQty)
            {
                throw new InvalidOperationException($"Không đủ tồn: {displayName}");
            }
            qtyAfter = PosVariantStockHelper.ApplyStockDelta(product, variant, lineQty, add: false);
            variant.UpdatedAt = DateTime.UtcNow;
            variant.UpdatedBy = createdBy;
            product.UpdatedAt = DateTime.UtcNow;
            product.UpdatedBy = createdBy;
            touchedProducts.Add(product.Id);
        }
        else
        {
            if (product.OnHandQty < lineQty)
                throw new InvalidOperationException($"Không đủ tồn: {displayName}");
            product.OnHandQty -= lineQty;
            product.UpdatedAt = DateTime.UtcNow;
            product.UpdatedBy = createdBy;
            qtyAfter = product.OnHandQty;
        }

        var (allocations, lotErr) = await PosStockLotHelper.AllocateFefoAsync(
            db, storeId, product.Id, variant?.Id, baseDeduct, product, createdBy, branchId: issue.BranchId,
            strictIfBranchHasLots: true);
        if (lotErr != null)
            throw new InvalidOperationException(lotErr);

        foreach (var alloc in allocations!)
        {
            db.PosStockTransactions.Add(new PosStockTransaction
            {
                Id = Guid.NewGuid(),
                StoreId = storeId,
                ProductId = product.Id,
                VariantId = variant?.Id,
                LotId = alloc.LotId,
                TransactionType = PosStockTransactionType.StockOut,
                QtyChange = -alloc.Qty,
                QtyAfter = qtyAfter,
                UnitCost = alloc.UnitCost,
                LineAmount = alloc.Qty * alloc.UnitCost,
                ReferenceNo = issue.IssueNo,
                StockIssueId = issue.Id,
                Note = note,
                IsActive = true,
                CreatedBy = createdBy,
            });
        }
    }

    public static async Task ReverseIssueStockAsync(
        ZKTecoDbContext db,
        Guid storeId,
        PosStockIssue issue,
        List<PosStockIssueLine> lines,
        string? createdBy,
        string noteFallback)
    {
        await PosSerialRegistry.RestoreIssueAsync(db, storeId, issue, lines);
        var outTxs = await db.PosStockTransactions
            .AsNoTracking()
            .Where(t => t.StockIssueId == issue.Id && t.StoreId == storeId &&
                        t.Deleted == null && t.IsActive &&
                        t.TransactionType == PosStockTransactionType.StockOut)
            .ToListAsync();

        if (outTxs.Count > 0)
        {
            var productIds = outTxs.Select(t => t.ProductId).Distinct().ToList();
            var products = await db.PosProducts
                .AsTracking()
                .Where(p => productIds.Contains(p.Id) && p.StoreId == storeId && p.Deleted == null)
                .ToDictionaryAsync(p => p.Id);

            var variantIds = outTxs.Where(t => t.VariantId.HasValue)
                .Select(t => t.VariantId!.Value).Distinct().ToList();
            var variants = variantIds.Count == 0
                ? new Dictionary<Guid, PosProductVariant>()
                : await db.PosProductVariants
                    .AsTracking()
                    .Where(v => variantIds.Contains(v.Id) && v.StoreId == storeId && v.Deleted == null)
                    .ToDictionaryAsync(v => v.Id);

            var touchedProducts = new HashSet<Guid>();
            foreach (var tx in outTxs)
            {
                if (!products.TryGetValue(tx.ProductId, out var p)) continue;
                var restore = -tx.QtyChange;
                PosProductVariant? variant = null;
                if (tx.VariantId.HasValue)
                    variants.TryGetValue(tx.VariantId.Value, out variant);

                decimal qtyAfter;
                if (variant != null)
                {
                    if (PosVariantStockHelper.IsUnitOnlyVariant(variant.AttributeJson))
                    {
                        p.CostPrice = Math.Round(WeightedAverageCost(p.OnHandQty, p.CostPrice, restore, tx.UnitCost is > 0 ? tx.UnitCost.Value : p.CostPrice), 4);
                    p.OnHandQty += restore;
                        qtyAfter = p.OnHandQty;
                        p.UpdatedAt = DateTime.UtcNow;
                        p.UpdatedBy = createdBy;
                    }
                    else
                    {
                        variant.CostPrice = Math.Round(WeightedAverageCost(variant.OnHandQty, variant.CostPrice, restore, tx.UnitCost is > 0 ? tx.UnitCost.Value : variant.CostPrice), 4);
                    variant.OnHandQty += restore;
                        qtyAfter = variant.OnHandQty;
                        variant.UpdatedAt = DateTime.UtcNow;
                        variant.UpdatedBy = createdBy;
                        touchedProducts.Add(p.Id);
                    }
                }
                else
                {
                    p.CostPrice = Math.Round(WeightedAverageCost(p.OnHandQty, p.CostPrice, restore, tx.UnitCost is > 0 ? tx.UnitCost.Value : p.CostPrice), 4);
                    p.OnHandQty += restore;
                    qtyAfter = p.OnHandQty;
                    p.UpdatedAt = DateTime.UtcNow;
                    p.UpdatedBy = createdBy;
                }

                if (tx.LotId.HasValue)
                    await PosStockLotHelper.RestoreLotQtyAsync(db, storeId, tx.LotId.Value, restore, createdBy);

                db.PosStockTransactions.Add(new PosStockTransaction
                {
                    Id = Guid.NewGuid(),
                    StoreId = storeId,
                    ProductId = p.Id,
                    VariantId = variant?.Id,
                    LotId = tx.LotId,
                    TransactionType = PosStockTransactionType.StockIn,
                    QtyChange = restore,
                    QtyAfter = qtyAfter,
                    UnitCost = tx.UnitCost,
                    LineAmount = tx.LineAmount,
                    ReferenceNo = issue.IssueNo,
                    StockIssueId = issue.Id,
                    Note = $"Hủy phiếu: {noteFallback} {issue.IssueNo}",
                    IsActive = true,
                    CreatedBy = createdBy,
                });
            }

            foreach (var pid in touchedProducts)
                await PosVariantStockHelper.SyncParentStockFromVariantsAsync(db, products[pid]);
            return;
        }

        var lineProductIds = lines.Select(l => l.ProductId).Distinct().ToList();
        var lineProducts = await db.PosProducts
            .AsTracking()
            .Where(p => lineProductIds.Contains(p.Id) && p.StoreId == storeId && p.Deleted == null)
            .ToDictionaryAsync(p => p.Id);

        var lineVariantIds = lines.Where(l => l.VariantId.HasValue).Select(l => l.VariantId!.Value).Distinct().ToList();
        var lineVariants = lineVariantIds.Count == 0
            ? new Dictionary<Guid, PosProductVariant>()
            : await db.PosProductVariants
                .AsTracking()
                .Where(v => lineVariantIds.Contains(v.Id) && v.StoreId == storeId && v.Deleted == null)
                .ToDictionaryAsync(v => v.Id);

        var legacyTouched = new HashSet<Guid>();
        foreach (var line in lines)
        {
            if (!lineProducts.TryGetValue(line.ProductId, out var p)) continue;
            PosProductVariant? variant = null;
            if (line.VariantId.HasValue)
                lineVariants.TryGetValue(line.VariantId.Value, out variant);

            decimal qtyAfter;
            decimal txQtyChange;
            if (variant != null)
            {
                txQtyChange = PosVariantStockHelper.StockDeltaInBase(variant, line.Qty);
                qtyAfter = PosVariantStockHelper.ApplyStockDelta(p, variant, line.Qty, add: true);
                variant.UpdatedAt = DateTime.UtcNow;
                variant.UpdatedBy = createdBy;
                p.UpdatedAt = DateTime.UtcNow;
                p.UpdatedBy = createdBy;
                legacyTouched.Add(p.Id);
            }
            else
            {
                p.OnHandQty += line.Qty;
                p.UpdatedAt = DateTime.UtcNow;
                p.UpdatedBy = createdBy;
                qtyAfter = p.OnHandQty;
                txQtyChange = line.Qty;
            }

            db.PosStockTransactions.Add(new PosStockTransaction
            {
                Id = Guid.NewGuid(),
                StoreId = storeId,
                ProductId = p.Id,
                VariantId = variant?.Id,
                TransactionType = PosStockTransactionType.StockIn,
                QtyChange = txQtyChange,
                QtyAfter = qtyAfter,
                // Giá vốn theo dòng phiếu (quy về đơn vị cơ bản) — để báo cáo trừ lại giá trị hàng xuất.
                UnitCost = txQtyChange != 0 ? line.CostPrice * line.Qty / txQtyChange : line.CostPrice,
                LineAmount = line.CostPrice * line.Qty,
                ReferenceNo = issue.IssueNo,
                StockIssueId = issue.Id,
                Note = $"Hủy phiếu: {noteFallback} {issue.IssueNo}",
                IsActive = true,
                CreatedBy = createdBy,
            });
        }

        foreach (var pid in legacyTouched)
            await PosVariantStockHelper.SyncParentStockFromVariantsAsync(db, lineProducts[pid]);
    }

    public static async Task<string> NextSupplierCodeAsync(ZKTecoDbContext db, Guid storeId)
    {
        var codes = await db.PosSuppliers.AsNoTracking()
            .Where(s => s.StoreId == storeId && s.Deleted == null && s.SupplierCode.StartsWith("NCC"))
            .Select(s => s.SupplierCode)
            .ToListAsync();
        var max = 0;
        foreach (var c in codes)
        {
            var numPart = c.Length > 3 ? c[3..] : "";
            if (int.TryParse(numPart, out var n) && n > max) max = n;
        }
        return "NCC" + (max + 1).ToString("D4");
    }

    public static async Task<string> NextReceiptNoAsync(ZKTecoDbContext db, Guid storeId)
    {
        var prefix = "PN";
        // Gồm cả phiếu soft-delete — unique index (StoreId, ReceiptNo) không bỏ qua Deleted.
        var existing = await db.PosStockReceipts.IgnoreQueryFilters()
            .AsNoTracking()
            .Where(r => r.StoreId == storeId && r.ReceiptNo.StartsWith(prefix))
            .Select(r => r.ReceiptNo)
            .ToListAsync();
        var max = 0;
        foreach (var no in existing)
        {
            var numPart = no.Length > 2 ? no[2..] : "";
            if (int.TryParse(numPart, out var n) && n > max) max = n;
        }
        return prefix + (max + 1).ToString("D6");
    }

    public static async Task<string> NextReturnNoAsync(ZKTecoDbContext db, Guid storeId)
    {
        var prefix = "THN";
        // Tính cả phiếu đã xóa — không cấp lại số của phiếu đã xóa (lịch sử đối soát có hai phiếu cùng số).
        var existing = await db.PosPurchaseReturns.IgnoreQueryFilters().AsNoTracking()
            .Where(r => r.StoreId == storeId && r.ReturnNo.StartsWith(prefix))
            .Select(r => r.ReturnNo)
            .ToListAsync();
        var max = 0;
        foreach (var no in existing)
        {
            var numPart = no.Length > 3 ? no[3..] : "";
            if (int.TryParse(numPart, out var n) && n > max) max = n;
        }
        return prefix + (max + 1).ToString("D6");
    }

    public static string? ParseUnitName(string? attributeJson)
    {
        if (string.IsNullOrWhiteSpace(attributeJson)) return null;
        try
        {
            using var doc = System.Text.Json.JsonDocument.Parse(attributeJson);
            if (doc.RootElement.TryGetProperty("_unit", out var unit))
                return unit.GetString();
        }
        catch { /* ignore */ }
        return null;
    }
}
