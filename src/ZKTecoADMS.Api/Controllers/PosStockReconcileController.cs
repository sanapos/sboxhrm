using System.Data;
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
using ZKTecoADMS.Infrastructure.Services;

namespace ZKTecoADMS.Api.Controllers;

/// <summary>
/// Đối soát kho: so tồn tổng với tổng các lô, số seri trong kho, tồn các chi nhánh, số giữ chỗ của đơn nháp,
/// thẻ kho cộng dồn, tồn hàng cha ↔ biến thể. Chỉ đọc, trừ các nút sửa: «Sửa giữ chỗ», «Chốt chênh lệch thẻ kho»,
/// «Tính lại tồn hàng cha theo biến thể».
/// Mọi phép kiểm chạy theo tập (GROUP BY một lần cho cả cửa hàng) — cửa hàng 17.000 mặt hàng vẫn vài truy vấn.
/// </summary>
[ApiController]
[Route("api/pos/stock/reconcile")]
[Authorize]
public class PosStockReconcileController(ZKTecoDbContext db) : AuthenticatedControllerBase
{
    private const decimal Eps = 0.0001m;

    /// <summary>Số dòng mỗi nhóm trả kèm báo cáo; xem tiếp bằng GET items?kind=.</summary>
    private const int ItemsPerKind = 200;

    /// <summary>Thẻ kho «chốt chênh lệch» / «đồng bộ hàng cha» — mã riêng để nhận ra trên thẻ kho.</summary>
    internal const string LedgerFixPrefix = "CL";

    public record Row(Guid ProductId, string ProductCode, string ProductName, string Kind,
        decimal OnHand, decimal Compared, decimal Diff, string Hint,
        Guid? VariantId = null, string? VariantName = null, Guid? BranchId = null, string? BranchName = null);

    /// <summary>Chọn hàng cần sửa: danh sách mã hàng, hoặc All = mọi hàng đang lệch.</summary>
    public record FixRequest(List<Guid>? ProductIds, bool All = false);

    private static readonly string[] AllKinds =
    [
        "lot", "lotbranch", "lotvariant", "serial", "branch", "branchneg", "branchvariant", "branchdup",
        "reserved", "ledger", "ledgervariant", "variantsum",
    ];

    /// <summary>Số giữ chỗ lẽ ra của từng hàng = tổng nhu cầu của các đơn nháp còn mở.</summary>
    private async Task<(Dictionary<Guid, decimal> needs, string? error)> ExpectedReservedAsync(Guid storeId)
    {
        var drafts = await db.PosSaleOrders.AsNoTracking()
            .Where(o => o.StoreId == storeId && o.Deleted == null && o.Status == PosSaleOrderStatus.Draft)
            .Select(o => o.Id).ToListAsync();
        if (drafts.Count == 0) return ([], null);
        var lines = await db.PosSaleOrderLines.AsNoTracking()
            .Where(l => drafts.Contains(l.SaleOrderId) && l.Deleted == null)
            .Select(l => new { l.ProductId, l.Qty, l.VariantId, l.UnitId, l.ToppingsJson })
            .ToListAsync();
        var inputs = PosSaleStockHelper.ExpandStockInputsWithToppings(
            lines.Select(l => (l.ProductId, l.Qty, l.VariantId, l.UnitId, l.ToppingsJson)).ToList());
        return await PosSaleStockHelper.ComputeDraftReserveNeedsAsync(db, storeId, inputs);
    }

    private sealed record Prod(Guid Id, string ProductCode, string Name, PosProductType ProductType, bool ComboTrackStock,
        decimal OnHandQty, decimal ReservedQty, bool TrackExpiry, bool RequiresSerial)
    {
        /// <summary>Hàng quản lý tồn (cùng định nghĩa báo cáo tồn kho).</summary>
        public bool Tracked => ProductType is PosProductType.Goods or PosProductType.Material or PosProductType.Topping
                               || (ProductType == PosProductType.Combo && ComboTrackStock);
    }

    private sealed record Var(Guid Id, Guid ProductId, string Name, string? AttributeJson, decimal OnHandQty)
    {
        public bool UnitOnly { get; } = PosVariantStockHelper.IsUnitOnlyVariant(AttributeJson);
    }

    /// <summary>
    /// Thẻ kho dùng để so với tồn tổng: dòng đang hiển thị trên thẻ kho, BỎ chuyển kho đi / đến — chuyển kho không đổi
    /// tồn tổng (OnHandQty) mà chỉ dời hàng giữa chi nhánh; hàng đang trên đường vẫn nằm trong tồn tổng.
    /// Phần mất khi nhận thiếu đã có dòng «Xuất kho — hao hụt» riêng nên vẫn khớp.
    /// </summary>
    private IQueryable<PosStockTransaction> StoreLedger(Guid storeId) =>
        PosStockLedgerBranch.Visible(db.PosStockTransactions.AsNoTracking(), storeId)
            .Where(t => t.TransactionType != PosStockTransactionType.TransferOut &&
                        t.TransactionType != PosStockTransactionType.TransferIn);

    private async Task<(List<Prod> prods, List<Var> vars)> LoadAsync(Guid storeId, IReadOnlyCollection<Guid>? onlyIds = null)
    {
        var pq = db.PosProducts.AsNoTracking().Where(p => p.StoreId == storeId && p.Deleted == null);
        if (onlyIds != null) pq = pq.Where(p => onlyIds.Contains(p.Id));
        var prods = await pq
            .Select(p => new Prod(p.Id, p.ProductCode, p.Name, p.ProductType, p.ComboTrackStock,
                p.OnHandQty, p.ReservedQty, p.TrackExpiry, p.RequiresSerial))
            .ToListAsync();
        var vq = db.PosProductVariants.AsNoTracking().Where(v => v.StoreId == storeId && v.Deleted == null && v.IsActive);
        if (onlyIds != null) vq = vq.Where(v => onlyIds.Contains(v.ProductId));
        var vars = await vq.Select(v => new Var(v.Id, v.ProductId, v.Name, v.AttributeJson, v.OnHandQty)).ToListAsync();
        return (prods, vars);
    }

    /// <summary>
    /// Hàng có biến thể riêng (màu / size): tồn hàng cha = Σ biến thể đang bán (giống PosVariantStockHelper.SyncParentStockFromVariantsAsync).
    /// Hàng chỉ có biến thể ĐVT / size quy đổi dùng chung tồn hàng cha → không thuộc nhóm này.
    /// </summary>
    private static Dictionary<Guid, List<Var>> RealVariantGroups(IEnumerable<Var> vars) =>
        vars.GroupBy(v => v.ProductId)
            .Where(g => !g.All(v => v.UnitOnly))
            .ToDictionary(g => g.Key, g => g.ToList());

    private async Task<(List<Row> rows, string? reservedNote, int checkedProducts)> ComputeAsync(Guid storeId, string? only)
    {
        bool Want(params string[] kinds) => only == null || kinds.Contains(only);

        var (allProds, vars) = await LoadAsync(storeId);
        var tracked = allProds.Where(p => p.Tracked).ToList();
        var prodById = allProds.ToDictionary(p => p.Id);
        // Các phép kiểm cũ (lô, seri, chi nhánh, giữ chỗ) giữ phạm vi «hàng hóa» như trước.
        var products = allProds.Where(p => p.ProductType == PosProductType.Goods).ToList();
        var variantProducts = vars.Select(v => v.ProductId).ToHashSet();
        var realGroups = RealVariantGroups(vars);
        var rows = new List<Row>();

        var branchList = await BranchStockService.GetStoreBranchesAsync(db, storeId);
        var hqId = BranchStockService.ResolveHeadquarter(branchList);
        var branchName = branchList.ToDictionary(b => b.Id, b => b.Name);

        // 1) Tồn tổng ↔ tổng các lô (hàng theo dõi hạn dùng, không biến thể)
        if (Want("lot"))
        {
            var lotSums = await db.PosStockLots.AsNoTracking()
                .Where(l => l.StoreId == storeId && l.Deleted == null && l.IsActive &&
                            l.Status == PosStockLotStatus.Active && l.VariantId == null)
                .GroupBy(l => l.ProductId).Select(g => new { g.Key, Qty = g.Sum(x => x.QtyOnHand) })
                .ToDictionaryAsync(x => x.Key, x => x.Qty);
            foreach (var p in products.Where(p => p.TrackExpiry && !variantProducts.Contains(p.Id)))
            {
                var lots = lotSums.GetValueOrDefault(p.Id);
                if (Math.Abs(p.OnHandQty - lots) > Eps)
                    rows.Add(new Row(p.Id, p.ProductCode, p.Name, "lot", p.OnHandQty, lots, p.OnHandQty - lots,
                        "Tồn tổng khác tổng các lô — kiểm kê để cân bằng lô"));
            }
        }

        // 1b) Từng chi nhánh: tồn chi nhánh ↔ tổng lô của chi nhánh (hàng theo dõi hạn dùng)
        var trackIds = products.Where(p => p.TrackExpiry && !variantProducts.Contains(p.Id)).Select(p => p.Id).ToList();
        if (Want("lotbranch") && branchList.Count > 1 && trackIds.Count > 0)
        {
            var trackSet = trackIds.ToHashSet();
            var lotRows = await db.PosStockLots.AsNoTracking()
                .Where(l => l.StoreId == storeId && l.Deleted == null && l.IsActive &&
                            l.Status == PosStockLotStatus.Active && l.VariantId == null && trackIds.Contains(l.ProductId))
                .Select(l => new { l.ProductId, l.BranchId, l.QtyOnHand }).ToListAsync();
            var byProdBranch = lotRows
                .GroupBy(l => (l.ProductId, Branch: l.BranchId ?? hqId))
                .ToDictionary(g => g.Key, g => g.Sum(x => x.QtyOnHand));
            foreach (var b in branchList)
            {
                var bq = await BranchStockService.GetBranchQtyAsync(db, storeId, b.Id, hqId, trackIds);
                foreach (var p in products.Where(p => trackSet.Contains(p.Id)))
                {
                    var have = bq.GetValueOrDefault((p.Id, (Guid?)null));
                    var lots = byProdBranch.GetValueOrDefault((p.Id, (Guid?)b.Id));
                    if (Math.Abs(have - lots) > Eps)
                        rows.Add(new Row(p.Id, p.ProductCode, p.Name, "lotbranch", have, lots, have - lots,
                            $"Chi nhánh «{b.Name}»: tồn khác tổng lô — kiểm kê tại chi nhánh để cân bằng lô",
                            BranchId: b.Id, BranchName: b.Name));
                }
            }
        }

        // 2) Tồn tổng ↔ số seri trong kho (hàng bắt buộc seri đã quản lý trong sổ)
        if (Want("serial"))
        {
            var serialCounts = await db.PosProductSerials.AsNoTracking()
                .Where(x => x.StoreId == storeId && x.Deleted == null && x.Status == PosSerialStatus.InStock)
                .GroupBy(x => x.ProductId).Select(g => new { g.Key, N = g.Count() })
                .ToDictionaryAsync(x => x.Key, x => (decimal)x.N);
            var trackedIds = (await db.PosProductSerials.AsNoTracking()
                .Where(x => x.StoreId == storeId && x.Deleted == null).Select(x => x.ProductId).Distinct().ToListAsync()).ToHashSet();
            foreach (var p in products.Where(p => p.RequiresSerial && trackedIds.Contains(p.Id) && !variantProducts.Contains(p.Id)))
            {
                var n = serialCounts.GetValueOrDefault(p.Id);
                if (Math.Abs(p.OnHandQty - n) > Eps)
                    rows.Add(new Row(p.Id, p.ProductCode, p.Name, "serial", p.OnHandQty, n, p.OnHandQty - n,
                        "Tồn khác số seri trong kho — dùng «Kiểm kho theo mã»"));
            }
        }

        // 3) Chi nhánh: tồn trụ sở tính ngược không được âm
        if (Want("branch"))
        {
            var branchRows = await db.PosBranchStocks.AsNoTracking()
                .Where(s => s.StoreId == storeId && s.VariantId == null)
                .GroupBy(s => s.ProductId).Select(g => new { g.Key, Sum = g.Sum(x => x.Qty) })
                .ToDictionaryAsync(x => x.Key, x => x.Sum);
            if (branchRows.Count > 0)
            {
                var transit = await BranchStockService.GetInTransitAsync(db, storeId, null);
                var transitByProduct = transit.GroupBy(kv => kv.Key.Item1).ToDictionary(g => g.Key, g => g.Sum(kv => kv.Value));
                foreach (var p in products.Where(p => branchRows.ContainsKey(p.Id)))
                {
                    var inTransit = transitByProduct.GetValueOrDefault(p.Id);
                    var hq = p.OnHandQty - branchRows[p.Id] - inTransit;
                    if (hq < -Eps)
                        rows.Add(new Row(p.Id, p.ProductCode, p.Name, "branch", p.OnHandQty, branchRows[p.Id] + inTransit, hq,
                            "Tồn các chi nhánh + hàng đang chuyển vượt tồn tổng — trụ sở bị âm"));
                }
            }
        }

        // 4) Giữ chỗ ↔ đơn nháp
        string? reservedNote = null;
        if (Want("reserved"))
        {
            var (needs, err) = await ExpectedReservedAsync(storeId);
            if (err != null) reservedNote = err;
            else
            {
                foreach (var p in products)
                {
                    var want = needs.GetValueOrDefault(p.Id);
                    if (Math.Abs(p.ReservedQty - want) > Eps)
                        rows.Add(new Row(p.Id, p.ProductCode, p.Name, "reserved", p.ReservedQty, want, p.ReservedQty - want,
                            p.ReservedQty > want ? "Đang giữ chỗ nhiều hơn nhu cầu đơn nháp (kẹt tồn khả dụng)" : "Giữ chỗ thiếu so với đơn nháp"));
                }
            }
        }

        // 5) Thẻ kho cộng dồn ↔ tồn (theo hàng, và theo biến thể riêng). Dữ liệu trước khi mọi đường sửa tồn ghi thẻ kho
        // sẽ lệch — chỉ để biết; «Chốt chênh lệch thẻ kho» thêm một dòng điều chỉnh, không đổi tồn.
        if (Want("ledger", "ledgervariant"))
        {
            var ledger = StoreLedger(storeId);
            if (Want("ledger"))
            {
                var byProduct = await ledger.GroupBy(t => t.ProductId)
                    .Select(g => new { g.Key, Qty = g.Sum(x => x.QtyChange) })
                    .ToDictionaryAsync(x => x.Key, x => x.Qty);
                foreach (var p in tracked)
                {
                    var sum = byProduct.GetValueOrDefault(p.Id);
                    if (Math.Abs(p.OnHandQty - sum) > Eps)
                        rows.Add(new Row(p.Id, p.ProductCode, p.Name, "ledger", p.OnHandQty, sum, p.OnHandQty - sum,
                            "Thẻ kho cộng dồn khác tồn — thường do dữ liệu cũ (nhập Excel, sửa tồn trước khi ghi đủ thẻ kho)"));
                }
            }
            if (Want("ledgervariant") && realGroups.Count > 0)
            {
                var byVariant = await ledger.Where(t => t.VariantId != null)
                    .GroupBy(t => t.VariantId)
                    .Select(g => new { g.Key, Qty = g.Sum(x => x.QtyChange) })
                    .ToDictionaryAsync(x => x.Key!.Value, x => x.Qty);
                foreach (var (pid, vs) in realGroups)
                {
                    if (!prodById.TryGetValue(pid, out var p) || !p.Tracked) continue;
                    foreach (var v in vs.Where(v => !v.UnitOnly))
                    {
                        var sum = byVariant.GetValueOrDefault(v.Id);
                        if (Math.Abs(v.OnHandQty - sum) > Eps)
                            rows.Add(new Row(p.Id, p.ProductCode, p.Name, "ledgervariant", v.OnHandQty, sum, v.OnHandQty - sum,
                                $"Biến thể «{v.Name}»: thẻ kho cộng dồn khác tồn biến thể",
                                VariantId: v.Id, VariantName: v.Name));
                    }
                }
            }
        }

        // 6) Hàng có biến thể riêng: tồn hàng cha ≠ tổng tồn các biến thể đang bán
        if (Want("variantsum"))
        {
            foreach (var (pid, vs) in realGroups)
            {
                if (!prodById.TryGetValue(pid, out var p) || !p.Tracked) continue;
                var sum = vs.Sum(v => v.OnHandQty);
                if (Math.Abs(p.OnHandQty - sum) > Eps)
                    rows.Add(new Row(p.Id, p.ProductCode, p.Name, "variantsum", p.OnHandQty, sum, p.OnHandQty - sum,
                        "Tồn hàng cha khác tổng tồn các biến thể — «Tính lại tồn hàng cha» để đồng bộ"));
            }
        }

        // 7) Chi nhánh: dòng tồn trùng, tồn âm (cả trụ sở tính ngầm, cấp biến thể), hàng cha ≠ tổng biến thể tại chi nhánh
        var branchDetail = branchList.Count > 0 && Want("branchneg", "branchvariant", "branchdup", "lotvariant");
        Dictionary<(Guid Branch, Guid Product, Guid? Variant), decimal> stored = [];
        Dictionary<(Guid, Guid?), decimal> othersSum = [];
        Dictionary<(Guid, Guid?), decimal> transitAll = [];
        var varById = vars.ToDictionary(v => v.Id);
        decimal HqQty(Guid productId, Guid? variantId)
        {
            if (variantId is Guid vid)
            {
                var v = varById.GetValueOrDefault(vid);
                return (v?.OnHandQty ?? 0) - othersSum.GetValueOrDefault((productId, vid)) - transitAll.GetValueOrDefault((productId, vid));
            }
            var total = prodById.TryGetValue(productId, out var p) ? p.OnHandQty : 0;
            return total - othersSum.GetValueOrDefault((productId, null))
                   - transitAll.Where(kv => kv.Key.Item1 == productId).Sum(kv => kv.Value);
        }
        decimal BranchQty(Guid branch, Guid productId, Guid? variantId) =>
            branch == hqId ? HqQty(productId, variantId) : stored.GetValueOrDefault((branch, productId, variantId));

        if (branchDetail)
        {
            var agg = await db.PosBranchStocks.AsNoTracking()
                .Where(s => s.StoreId == storeId)
                .GroupBy(s => new { s.BranchId, s.ProductId, s.VariantId })
                .Select(g => new { g.Key.BranchId, g.Key.ProductId, g.Key.VariantId, Qty = g.Sum(x => x.Qty), N = g.Count() })
                .ToListAsync();
            stored = agg.ToDictionary(a => (a.BranchId, a.ProductId, a.VariantId), a => a.Qty);
            foreach (var a in agg.Where(a => a.BranchId != hqId))
                othersSum[(a.ProductId, a.VariantId)] = othersSum.GetValueOrDefault((a.ProductId, a.VariantId)) + a.Qty;
            transitAll = await BranchStockService.GetInTransitAsync(db, storeId, null);
            string? VarName(Guid? id) => id is Guid g && varById.TryGetValue(g, out var v) ? v.Name : null;

            if (Want("branchdup"))
            {
                foreach (var a in agg.Where(a => a.N > 1))
                {
                    if (!prodById.TryGetValue(a.ProductId, out var p)) continue;
                    var bn = branchName.GetValueOrDefault(a.BranchId) ?? "—";
                    rows.Add(new Row(p.Id, p.ProductCode, p.Name, "branchdup", a.Qty, a.N, a.N - 1,
                        $"Chi nhánh «{bn}»: {a.N} dòng tồn trùng cho cùng một hàng{(a.VariantId != null ? " / biến thể" : "")} — tồn chi nhánh là tổng các dòng",
                        a.VariantId, VarName(a.VariantId), a.BranchId, bn));
                }
            }

            if (Want("branchneg"))
            {
                // Chi nhánh thường: dòng lưu âm.
                foreach (var a in agg.Where(a => a.BranchId != hqId && a.Qty < -Eps))
                {
                    if (!prodById.TryGetValue(a.ProductId, out var p)) continue;
                    var bn = branchName.GetValueOrDefault(a.BranchId) ?? "—";
                    rows.Add(new Row(p.Id, p.ProductCode, p.Name, "branchneg", a.Qty, 0, a.Qty,
                        $"Chi nhánh «{bn}» tồn âm — kiểm kê tại chi nhánh",
                        a.VariantId, VarName(a.VariantId), a.BranchId, bn));
                }
                // Trụ sở (tính ngầm) cấp biến thể; cấp hàng đã có ở nhóm «Chi nhánh».
                if (hqId is Guid hq && branchList.Count > 1)
                {
                    var hqName = branchName.GetValueOrDefault(hq) ?? "Trụ sở";
                    foreach (var (pid, vs) in realGroups)
                    {
                        if (!prodById.TryGetValue(pid, out var p) || !p.Tracked) continue;
                        foreach (var v in vs.Where(v => !v.UnitOnly))
                        {
                            var q = HqQty(pid, v.Id);
                            if (q < -Eps)
                                rows.Add(new Row(p.Id, p.ProductCode, p.Name, "branchneg", q, v.OnHandQty, q,
                                    $"Trụ sở «{hqName}», biến thể «{v.Name}»: tồn âm (tồn biến thể − các chi nhánh − đang chuyển)",
                                    v.Id, v.Name, hq, hqName));
                        }
                    }
                }
            }

            if (Want("branchvariant"))
            {
                // Chi nhánh thường: dòng cấp hàng phải bằng tổng các dòng biến thể (hàng có biến thể riêng).
                var nonHq = branchList.Where(b => b.Id != hqId).Select(b => b.Id).ToHashSet();
                var perBranchProduct = agg
                    .Where(a => nonHq.Contains(a.BranchId) && realGroups.ContainsKey(a.ProductId))
                    .GroupBy(a => (a.BranchId, a.ProductId));
                foreach (var g in perBranchProduct)
                {
                    if (!prodById.TryGetValue(g.Key.ProductId, out var p)) continue;
                    var productLevel = g.Where(a => a.VariantId == null).Sum(a => a.Qty);
                    var variantSum = g.Where(a => a.VariantId != null).Sum(a => a.Qty);
                    if (Math.Abs(productLevel - variantSum) > Eps)
                    {
                        var bn = branchName.GetValueOrDefault(g.Key.BranchId) ?? "—";
                        rows.Add(new Row(p.Id, p.ProductCode, p.Name, "branchvariant", productLevel, variantSum, productLevel - variantSum,
                            $"Chi nhánh «{bn}»: tồn hàng cha khác tổng tồn các biến thể tại chi nhánh",
                            BranchId: g.Key.BranchId, BranchName: bn));
                    }
                }
            }
        }

        // 8) Lô theo biến thể (hàng theo dõi hạn dùng có biến thể riêng): tổng lô ↔ tồn biến thể, toàn cửa hàng và từng chi nhánh.
        if (Want("lotvariant"))
        {
            var lotVarProducts = products.Where(p => p.TrackExpiry && realGroups.ContainsKey(p.Id)).Select(p => p.Id).ToList();
            if (lotVarProducts.Count > 0)
            {
                var lots = await db.PosStockLots.AsNoTracking()
                    .Where(l => l.StoreId == storeId && l.Deleted == null && l.IsActive &&
                                l.Status == PosStockLotStatus.Active && l.VariantId != null && lotVarProducts.Contains(l.ProductId))
                    .GroupBy(l => new { l.VariantId, l.BranchId })
                    .Select(g => new { g.Key.VariantId, g.Key.BranchId, Qty = g.Sum(x => x.QtyOnHand) })
                    .ToListAsync();
                var byVariant = lots.GroupBy(l => l.VariantId!.Value).ToDictionary(g => g.Key, g => g.Sum(x => x.Qty));
                var byVariantBranch = lots.GroupBy(l => (l.VariantId!.Value, Branch: l.BranchId ?? hqId))
                    .ToDictionary(g => g.Key, g => g.Sum(x => x.Qty));
                foreach (var pid in lotVarProducts)
                {
                    var p = prodById[pid];
                    foreach (var v in realGroups[pid].Where(v => !v.UnitOnly))
                    {
                        var sum = byVariant.GetValueOrDefault(v.Id);
                        if (Math.Abs(v.OnHandQty - sum) > Eps)
                            rows.Add(new Row(p.Id, p.ProductCode, p.Name, "lotvariant", v.OnHandQty, sum, v.OnHandQty - sum,
                                $"Biến thể «{v.Name}»: tồn khác tổng các lô — kiểm kê để cân bằng lô", v.Id, v.Name));
                        if (!branchDetail || branchList.Count < 2) continue;
                        foreach (var b in branchList)
                        {
                            var have = BranchQty(b.Id, pid, v.Id);
                            var lotQty = byVariantBranch.GetValueOrDefault((v.Id, (Guid?)b.Id));
                            if (Math.Abs(have - lotQty) > Eps)
                                rows.Add(new Row(p.Id, p.ProductCode, p.Name, "lotvariant", have, lotQty, have - lotQty,
                                    $"Chi nhánh «{b.Name}», biến thể «{v.Name}»: tồn khác tổng lô — kiểm kê tại chi nhánh",
                                    v.Id, v.Name, b.Id, b.Name));
                        }
                    }
                }
            }
        }

        return (rows, reservedNote, tracked.Count);
    }

    private static IEnumerable<Row> Ordered(IEnumerable<Row> rows) =>
        rows.OrderByDescending(r => Math.Abs(r.Diff)).ThenBy(r => r.ProductName).ThenBy(r => r.VariantName).ThenBy(r => r.BranchName);

    /// <summary>Đối soát / sửa tồn chạy trên cả cửa hàng → chỉ người xem được mọi chi nhánh (nhân viên kho một chi nhánh không sửa sổ kho chi nhánh khác).</summary>
    private ActionResult? BranchLimitedDenied() =>
        HttpContext.BranchContext() is { StoreUsesBranches: true, AllowedBranchIds: not null }
            ? StatusCode(StatusCodes.Status403Forbidden, AppResponse<object>.Fail(
                "Công cụ đối soát tồn kho áp dụng cho toàn cửa hàng — cần quyền xem mọi chi nhánh."))
            : null;

    [HttpGet]
    [RequireModulePermission("PosStockCounts", ModulePermissionAction.View)]
    public async Task<ActionResult<AppResponse<object>>> Report()
    {
        if (BranchLimitedDenied() is { } denied) return denied;
        var storeId = RequiredStoreId;
        var (rows, reservedNote, checkedProducts) = await ComputeAsync(storeId, null);
        var byKind = rows.GroupBy(r => r.Kind).ToDictionary(g => g.Key, g => g.ToList());
        // Mỗi nhóm tối đa ItemsPerKind dòng (lệch nhiều nhất trước) — nhóm «thẻ kho» có thể hàng nghìn dòng,
        // không được lấn mất các nhóm khác. Xem tiếp: GET items?kind=.
        var items = AllKinds.SelectMany(k => byKind.TryGetValue(k, out var l) ? Ordered(l).Take(ItemsPerKind) : []).ToList();
        int C(string k) => byKind.TryGetValue(k, out var l) ? l.Count : 0;
        return Ok(AppResponse<object>.Success(new
        {
            items,
            counts = new
            {
                lot = C("lot"),
                lotbranch = C("lotbranch"),
                lotvariant = C("lotvariant"),
                serial = C("serial"),
                branch = C("branch"),
                branchneg = C("branchneg"),
                branchvariant = C("branchvariant"),
                branchdup = C("branchdup"),
                reserved = C("reserved"),
                ledger = C("ledger"),
                ledgervariant = C("ledgervariant"),
                variantsum = C("variantsum"),
            },
            itemsPerKind = ItemsPerKind,
            reservedNote,
            checkedProducts,
        }));
    }

    /// <summary>Xem từng trang một nhóm chênh lệch (nhóm có hơn ItemsPerKind dòng).</summary>
    [HttpGet("items")]
    [RequireModulePermission("PosStockCounts", ModulePermissionAction.View)]
    public async Task<ActionResult<AppResponse<object>>> Items(
        [FromQuery] string kind, [FromQuery] int page = 1, [FromQuery] int pageSize = 100)
    {
        if (BranchLimitedDenied() is { } denied) return denied;
        var storeId = RequiredStoreId;
        kind = (kind ?? "").Trim().ToLowerInvariant();
        if (!AllKinds.Contains(kind)) return BadRequest(AppResponse<object>.Fail("Nhóm đối soát không hợp lệ"));
        page = Math.Max(page, 1);
        pageSize = Math.Clamp(pageSize, 1, 500);
        var (rows, _, _) = await ComputeAsync(storeId, kind);
        var list = Ordered(rows.Where(r => r.Kind == kind)).ToList();
        return Ok(AppResponse<object>.Success(new
        {
            kind,
            total = list.Count,
            page,
            pageSize,
            items = list.Skip((page - 1) * pageSize).Take(pageSize).ToList(),
        }));
    }

    /// <summary>Đặt lại số giữ chỗ về đúng nhu cầu của các đơn nháp còn mở (xả giữ chỗ bị kẹt).</summary>
    [HttpPost("fix-reserved")]
    [RequireModulePermission("PosStockCounts", ModulePermissionAction.Edit)]
    public async Task<ActionResult<AppResponse<object>>> FixReserved()
    {
        if (BranchLimitedDenied() is { } denied) return denied;
        var storeId = RequiredStoreId;
        var (needs, err) = await ExpectedReservedAsync(storeId);
        if (err != null) return BadRequest(AppResponse<object>.Fail("Không tính được nhu cầu đơn nháp: " + err));
        db.ChangeTracker.Clear();
        var needIds = needs.Keys.ToList();
        var products = await db.PosProducts.AsTracking()
            .Where(p => p.StoreId == storeId && p.Deleted == null && (p.ReservedQty != 0 || needIds.Contains(p.Id)))
            .ToListAsync();
        var fixedCount = 0;
        foreach (var p in products)
        {
            var want = needs.GetValueOrDefault(p.Id);
            if (Math.Abs(p.ReservedQty - want) <= Eps) continue;
            p.ReservedQty = want;
            p.UpdatedAt = DateTime.UtcNow;
            p.UpdatedBy = CurrentUserEmail;
            fixedCount++;
        }
        await db.SaveChangesAsync();
        return Ok(AppResponse<object>.Success(new { fixedCount }));
    }

    private static string NewFixNo() =>
        LedgerFixPrefix + DateTime.UtcNow.ToString("yyMMdd") + Random.Shared.Next(1000, 9999);

    /// <summary>
    /// Dòng thẻ kho chỉ để ghi sổ (không đổi tồn). Gắn THẲNG trụ sở: BranchStockInterceptor chỉ cộng tồn chi nhánh khi
    /// OnHandQty của hàng / biến thể đổi trong lượt lưu (ở đây không nạp hàng nào) và chỉ tự gán chi nhánh cho dòng
    /// chưa có chi nhánh (để trống sẽ nhận chi nhánh đang thao tác của người bấm). Giá trị 0đ, không gắn phiếu kiểm /
    /// phiếu xuất → không vào hao hụt / giá vốn của báo cáo kết quả kinh doanh.
    /// </summary>
    private PosStockTransaction NoteRow(Guid storeId, Guid? hq, Guid productId, Guid? variantId,
        decimal qtyChange, decimal qtyAfter, string refNo, string note) => new()
    {
        Id = Guid.NewGuid(),
        StoreId = storeId,
        BranchId = hq,
        ProductId = productId,
        VariantId = variantId,
        TransactionType = PosStockTransactionType.Adjust,
        QtyChange = qtyChange,
        QtyAfter = qtyAfter,
        UnitCost = 0,
        LineAmount = 0,
        ReferenceNo = refNo,
        Note = note,
        IsActive = true,
        CreatedAt = DateTime.UtcNow,
        CreatedBy = CurrentUserEmail,
    };

    /// <summary>
    /// «Chốt chênh lệch thẻ kho»: thêm MỘT dòng điều chỉnh cho mỗi hàng (và mỗi biến thể riêng) đang lệch, bằng đúng phần
    /// chênh (tồn − thẻ kho cộng dồn) → từ nay thẻ kho cộng dồn khớp tồn. KHÔNG đổi tồn hàng, tồn biến thể, tồn chi nhánh.
    /// Hàng có biến thể mà tồn hàng cha ≠ tổng biến thể: chỉ chốt các biến thể, bỏ phần hàng cha (sửa nhóm «hàng cha»
    /// trước rồi chốt lại).
    /// </summary>
    [HttpPost("fix-ledger")]
    [RequireModulePermission("PosStockCounts", ModulePermissionAction.Edit)]
    public async Task<ActionResult<AppResponse<object>>> FixLedger([FromBody] FixRequest req)
    {
        if (BranchLimitedDenied() is { } denied) return denied;
        var storeId = RequiredStoreId;
        var ids = req.ProductIds?.Distinct().ToList();
        if (!req.All && (ids == null || ids.Count == 0))
            return BadRequest(AppResponse<object>.Fail("Chọn hàng cần chốt chênh lệch thẻ kho"));
        var hq = BranchStockService.ResolveHeadquarter(await BranchStockService.GetStoreBranchesAsync(db, storeId));

        db.ChangeTracker.Clear();
        // Ảnh chụp nhất quán: tồn và tổng thẻ kho đọc cùng một thời điểm (đơn bán xen giữa không làm lệch phần chốt).
        await using var tx = await db.Database.BeginTransactionAsync(IsolationLevel.RepeatableRead);
        var (prods, vars) = await LoadAsync(storeId, req.All ? null : ids);
        prods = prods.Where(p => p.Tracked).ToList();
        var ledger = StoreLedger(storeId);
        if (!req.All) ledger = ledger.Where(t => ids!.Contains(t.ProductId));
        var byProduct = await ledger.GroupBy(t => t.ProductId)
            .Select(g => new { g.Key, Qty = g.Sum(x => x.QtyChange) })
            .ToDictionaryAsync(x => x.Key, x => x.Qty);
        var byVariant = await ledger.Where(t => t.VariantId != null).GroupBy(t => t.VariantId)
            .Select(g => new { g.Key, Qty = g.Sum(x => x.QtyChange) })
            .ToDictionaryAsync(x => x.Key!.Value, x => x.Qty);
        var realGroups = RealVariantGroups(vars);

        var refNo = NewFixNo();
        const string note = "Chốt chênh lệch thẻ kho (đối soát) — ghi sổ cho khớp tồn, không đổi tồn kho";
        var added = new List<PosStockTransaction>();
        var fixedProducts = 0;
        var skippedParent = 0;
        foreach (var p in prods)
        {
            var addedQty = 0m;
            var touched = false;
            if (realGroups.TryGetValue(p.Id, out var vs))
            {
                foreach (var v in vs.Where(v => !v.UnitOnly))
                {
                    var diff = v.OnHandQty - byVariant.GetValueOrDefault(v.Id);
                    if (Math.Abs(diff) <= Eps) continue;
                    added.Add(NoteRow(storeId, hq, p.Id, v.Id, diff, v.OnHandQty, refNo, note));
                    addedQty += diff;
                    touched = true;
                }
                if (Math.Abs(p.OnHandQty - vs.Sum(v => v.OnHandQty)) > Eps)
                {
                    skippedParent++;
                    if (touched) fixedProducts++;
                    continue;
                }
            }
            var rem = p.OnHandQty - (byProduct.GetValueOrDefault(p.Id) + addedQty);
            if (Math.Abs(rem) > Eps)
            {
                added.Add(NoteRow(storeId, hq, p.Id, null, rem, p.OnHandQty, refNo, note));
                touched = true;
            }
            if (touched) fixedProducts++;
        }
        if (added.Count > 0)
        {
            db.PosStockTransactions.AddRange(added);
            await db.SaveChangesAsync();
        }
        await tx.CommitAsync();
        db.ChangeTracker.Clear();
        return Ok(AppResponse<object>.Success(new { fixedProducts, insertedRows = added.Count, skippedParent, referenceNo = refNo }));
    }

    /// <summary>
    /// «Tính lại tồn hàng cha»: hàng có biến thể riêng → tồn hàng cha = Σ tồn các biến thể đang bán (cách app vẫn tính
    /// sau mỗi lần bán / nhập). Ghi bằng UPDATE trực tiếp: không qua interceptor nên tồn các chi nhánh thường không đổi;
    /// trụ sở (tính ngầm = tồn tổng − chi nhánh − đang chuyển) tự theo. Kèm một dòng thẻ kho SL 0 ghi «cũ → mới»
    /// (không đổi tổng thẻ kho: thẻ kho hàng có biến thể đã ghi theo từng biến thể).
    /// </summary>
    [HttpPost("fix-variant-parent")]
    [RequireModulePermission("PosStockCounts", ModulePermissionAction.Edit)]
    public async Task<ActionResult<AppResponse<object>>> FixVariantParent([FromBody] FixRequest req)
    {
        if (BranchLimitedDenied() is { } denied) return denied;
        var storeId = RequiredStoreId;
        var ids = req.ProductIds?.Distinct().ToList();
        if (!req.All && (ids == null || ids.Count == 0))
            return BadRequest(AppResponse<object>.Fail("Chọn hàng cần tính lại tồn hàng cha"));
        var hq = BranchStockService.ResolveHeadquarter(await BranchStockService.GetStoreBranchesAsync(db, storeId));

        db.ChangeTracker.Clear();
        await using var tx = await db.Database.BeginTransactionAsync();
        var (prods, vars) = await LoadAsync(storeId, req.All ? null : ids);
        var realGroups = RealVariantGroups(vars);
        var targets = prods
            .Where(p => p.Tracked && realGroups.ContainsKey(p.Id))
            .Select(p => (p, sum: realGroups[p.Id].Sum(v => v.OnHandQty)))
            .Where(x => Math.Abs(x.p.OnHandQty - x.sum) > Eps)
            .ToList();
        var now = DateTime.UtcNow;
        var by = CurrentUserEmail;
        foreach (var chunk in targets.Select(x => x.p.Id).Chunk(500))
        {
            var chunkIds = chunk.ToList();
            await db.PosProducts
                .Where(p => p.StoreId == storeId && chunkIds.Contains(p.Id))
                .ExecuteUpdateAsync(s => s
                    .SetProperty(p => p.OnHandQty, p => db.PosProductVariants
                        .Where(v => v.ProductId == p.Id && v.Deleted == null && v.IsActive)
                        .Sum(v => v.OnHandQty))
                    .SetProperty(p => p.UpdatedAt, now)
                    .SetProperty(p => p.UpdatedBy, by));
        }
        if (targets.Count > 0)
        {
            var refNo = NewFixNo();
            db.PosStockTransactions.AddRange(targets.Select(x => NoteRow(storeId, hq, x.p.Id, null, 0, x.sum, refNo,
                $"Tính lại tồn hàng cha theo tổng biến thể: {x.p.OnHandQty:0.##} → {x.sum:0.##} (đối soát, thẻ kho không đổi)")));
            await db.SaveChangesAsync();
        }
        await tx.CommitAsync();
        db.ChangeTracker.Clear();
        return Ok(AppResponse<object>.Success(new { fixedCount = targets.Count }));
    }
}
