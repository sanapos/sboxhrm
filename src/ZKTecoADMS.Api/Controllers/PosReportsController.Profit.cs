using Microsoft.AspNetCore.Mvc;
using Microsoft.EntityFrameworkCore;
using ZKTecoADMS.Api.Authorization;
using ZKTecoADMS.Api.Controllers.Base;
using ZKTecoADMS.Api.Controllers.Reports;
using ZKTecoADMS.Application.Constants;
using ZKTecoADMS.Application.Models;
using ZKTecoADMS.Domain.Enums;

namespace ZKTecoADMS.Api.Controllers;

public partial class PosReportsController
{
    /// <summary>LN theo hàng — DT dòng bán, COGS kho (combo ước từ định lượng × giá vốn).</summary>
    [HttpGet("profit/by-product")]
    [RequireModulePermission("PosReportProfit", ModulePermissionAction.View)]
    public async Task<ActionResult<AppResponse<object>>> GetProfitByProduct(
        [FromQuery] DateTime? from,
        [FromQuery] DateTime? to,
        [FromQuery] int limit = 100,
        [FromQuery] Guid? categoryId = null,
        [FromQuery] bool includeGoods = true,
        [FromQuery] bool includeService = true,
        [FromQuery] bool includeCombo = true,
        [FromQuery] int? dayStartHour = null)
    {
        var storeId = RequiredStoreId;
        limit = Math.Clamp(limit, 1, 1000);
        var hour = await ResolveReportDayStartHourAsync(storeId, dayStartHour);
        var (fromDt, toDt, fromVn, toVnEx) = ResolvePosRange(from, to, hour, defaultLookbackDays: 30);

        // Gồm hàng đã xóa (như goods/summary): hàng bán trong kỳ rồi xóa trước đây biến mất khỏi doanh thu / giá vốn /
        // lãi — tổng lệch báo cáo doanh thu và lãi lỗ cùng kỳ.
        var productScope = ApplyGoodsProductScope(
            dbContext.PosProducts.AsNoTracking().IgnoreQueryFilters()
                .Where(p => p.StoreId == storeId),
            includeGoods, includeService, includeCombo, activeOnly: false, inactiveOnly: false);
        if (categoryId.HasValue)
            productScope = productScope.Where(p => p.CategoryId == categoryId);

        var orderIds = ScopeOrdersForViewer(dbContext.PosSaleOrders.AsNoTracking()
            .Where(o => o.StoreId == storeId && o.Deleted == null && o.IsActive &&
                        o.Status == PosSaleOrderStatus.Completed &&
                        (o.SaleDate ?? o.CreatedAt) >= fromDt &&
                        (o.SaleDate ?? o.CreatedAt) < toDt))
            .Select(o => o.Id);

        // Dòng bán thuần (trừ hàng trả, phân bổ giảm giá đơn, SL đơn vị cơ bản) — tổng khớp doanh thu đơn.
        var expanded = await PosReportMoney.ProductSalesAsync(dbContext, storeId, orderIds);
        var allowedIds = (await productScope.Select(p => p.Id).ToListAsync()).ToHashSet();
        // Giá vốn thuần theo món bán (thành phần combo / NVL định lượng quy về món, đã trừ hàng trả).
        var cogsByProduct = await PosReportMoney.CogsByProductAsync(dbContext, storeId, orderIds);

        var metaIds = expanded.Select(x => x.ProductId).Concat(cogsByProduct.Keys).Distinct().ToList();
        var productMeta = metaIds.Count == 0
            ? []
            : await dbContext.PosProducts.AsNoTracking().IgnoreQueryFilters()
                .Where(p => p.StoreId == storeId && metaIds.Contains(p.Id))
                .Select(p => new
                {
                    p.Id,
                    p.ProductCode,
                    p.ProductType,
                    p.CategoryId,
                    p.OnHandQty,
                    p.CostPrice,
                    p.Name,
                })
                .ToListAsync();
        var metaMap = productMeta.ToDictionary(p => p.Id);
        expanded = expanded.Where(x => allowedIds.Contains(x.ProductId)).ToList();

        var categoryIds = productMeta.Where(x => x.CategoryId.HasValue).Select(x => x.CategoryId!.Value).Distinct().ToList();
        var categoryNames = categoryIds.Count == 0
            ? new Dictionary<Guid, string>()
            : await dbContext.PosProductCategories.AsNoTracking()
                .Where(c => categoryIds.Contains(c.Id))
                .ToDictionaryAsync(c => c.Id, c => c.Name);

        var items = expanded
            .Select(x =>
            {
                metaMap.TryGetValue(x.ProductId, out var first);
                var revenue = x.Revenue;
                var qty = x.Qty;
                var type = first?.ProductType ?? PosProductType.Goods;
                var cogs = cogsByProduct.GetValueOrDefault(x.ProductId);
                var profit = revenue - cogs;
                return new
                {
                    productId = x.ProductId,
                    productCode = first?.ProductCode ?? "",
                    productName = string.IsNullOrWhiteSpace(first?.Name) ? x.ProductName : first!.Name,
                    productType = type.ToString(),
                    categoryName = first?.CategoryId is Guid catId
                        ? categoryNames.GetValueOrDefault(catId, "Khác")
                        : "Khác",
                    qty,
                    revenue,
                    cogs,
                    profit,
                    marginPct = revenue > 0 ? Math.Round(profit / revenue * 100, 1) : 0m,
                    onHandQty = first?.OnHandQty ?? 0,
                    orderCount = x.OrderCount,
                };
            })
            .OrderByDescending(x => x.profit)
            .ToList();

        // Hàng có giá vốn nhưng không có doanh thu riêng (vd topping tặng) — vẫn hiện giá vốn / cộng vào tổng.
        var listedIds = items.Select(x => x.productId).ToHashSet();
        var extraIds = cogsByProduct
            .Where(kv => kv.Value != 0 && !listedIds.Contains(kv.Key) && allowedIds.Contains(kv.Key))
            .Select(kv => kv.Key).ToList();
        if (extraIds.Count > 0)
        {
            var extraProducts = await dbContext.PosProducts.AsNoTracking().IgnoreQueryFilters()
                .Where(p => p.StoreId == storeId && extraIds.Contains(p.Id))
                .Select(p => new { p.Id, p.Name, p.ProductCode, p.ProductType, p.OnHandQty })
                .ToListAsync();
            var extraQty = await dbContext.PosStockTransactions.AsNoTracking()
                .Where(t => t.StoreId == storeId && t.Deleted == null &&
                            t.TransactionType == PosStockTransactionType.Sale &&
                            t.SaleOrderId != null && orderIds.Contains(t.SaleOrderId.Value) &&
                            extraIds.Contains(t.ProductId))
                .GroupBy(t => t.ProductId)
                .Select(g => new { ProductId = g.Key, Qty = g.Sum(x => -x.QtyChange) })
                .ToDictionaryAsync(x => x.ProductId, x => x.Qty);
            foreach (var p in extraProducts)
            {
                var extraCogs = cogsByProduct.GetValueOrDefault(p.Id);
                var qty = extraQty.GetValueOrDefault(p.Id);
                items.Add(new
                {
                    productId = p.Id,
                    productCode = p.ProductCode,
                    productName = p.Name,
                    productType = p.ProductType.ToString(),
                    categoryName = "Topping",
                    qty,
                    revenue = 0m,
                    cogs = extraCogs,
                    profit = -extraCogs,
                    marginPct = 0m,
                    onHandQty = p.OnHandQty,
                    orderCount = 0,
                });
            }
            items = items.OrderByDescending(x => x.profit).ToList();
        }

        // Tổng trên mọi mặt hàng TRƯỚC khi cắt danh sách — trước đây cộng sau Take(limit) theo lãi giảm dần
        // → cửa hàng nhiều mặt hàng hơn giới hạn bị bỏ các mặt hàng lỗ ở cuối, tổng lãi cao hơn thực tế.
        var totalRevenue = items.Sum(x => x.revenue);
        var totalCogs = items.Sum(x => x.cogs);
        var totalProfit = totalRevenue - totalCogs;
        var skuCount = items.Count;
        var truncated = items.Count > limit;
        if (truncated)
        {
            // Giữ cả mặt hàng lãi cao nhất và lỗ nhiều nhất (đáng xem nhất), bỏ phần giữa.
            var lossCount = Math.Min(items.Count(x => x.profit < 0), limit / 5);
            items = items.Take(limit - lossCount).Concat(items.TakeLast(lossCount)).ToList();
        }

        return Ok(AppResponse<object>.Success(new
        {
            from = fromVn.Date,
            to = toVnEx.AddDays(-1).Date,
            totalRevenue,
            totalCogs,
            totalProfit,
            marginPct = totalRevenue > 0 ? Math.Round(totalProfit / totalRevenue * 100, 1) : 0m,
            skuCount,
            truncated,
            items,
        }));
    }

    /// <summary>LN theo nhóm / kênh / nhân viên.</summary>
    [HttpGet("profit/by-dimension")]
    [RequireModulePermission("PosReportProfit", ModulePermissionAction.View)]
    public async Task<ActionResult<AppResponse<object>>> GetProfitByDimension(
        [FromQuery] DateTime? from,
        [FromQuery] DateTime? to,
        [FromQuery] string groupBy = "category",
        [FromQuery] int? dayStartHour = null)
    {
        var storeId = RequiredStoreId;
        var hour = await ResolveReportDayStartHourAsync(storeId, dayStartHour);
        var (fromDt, toDt, fromVn, toVnEx) = ResolvePosRange(from, to, hour, defaultLookbackDays: 30);
        var dim = (groupBy ?? "category").Trim().ToLowerInvariant();

        var orders = await ScopeOrdersForViewer(dbContext.PosSaleOrders.AsNoTracking()
            .Where(o => o.StoreId == storeId && o.Deleted == null && o.IsActive &&
                        o.Status == PosSaleOrderStatus.Completed &&
                        (o.SaleDate ?? o.CreatedAt) >= fromDt &&
                        (o.SaleDate ?? o.CreatedAt) < toDt))
            .Select(o => new
            {
                o.Id,
                o.Total,
                o.SalesChannel,
                o.SoldBy,
                o.SoldByEmployeeId,
            })
            .ToListAsync();

        var orderIds = ScopeOrdersForViewer(dbContext.PosSaleOrders.AsNoTracking()
            .Where(o => o.StoreId == storeId && o.Deleted == null && o.IsActive &&
                        o.Status == PosSaleOrderStatus.Completed &&
                        (o.SaleDate ?? o.CreatedAt) >= fromDt &&
                        (o.SaleDate ?? o.CreatedAt) < toDt))
            .Select(o => o.Id);
        var cogsByOrder = await PosReportMoney.CogsByOrderAsync(dbContext, storeId, orderIds);

        object items;
        if (dim == "channel")
        {
            items = orders
                .GroupBy(o => string.IsNullOrWhiteSpace(o.SalesChannel) ? "Khác" : o.SalesChannel!)
                .Select(g => MakeDimRow(g.Key, g.Count(), g.Sum(x => x.Total),
                    g.Sum(x => cogsByOrder.GetValueOrDefault(x.Id))))
                .OrderByDescending(x => x.profit)
                .ToList();
        }
        else if (dim is "staff" or "employee")
        {
            var sellerNames = await SellerDisplayNamesAsync(
                orders.Select(o => o.SoldByEmployeeId), orders.Select(o => o.SoldBy));
            // Theo mã nhân viên (như «Top nhân viên» / Excel «Theo NV»); chỉ đơn cũ chưa gắn mã mới theo chữ người bán.
            // Trước đây theo chữ: «Lan» và «lan@x.vn» thành 2 dòng, hai người cùng tên «Lan» gộp một.
            items = orders
                .GroupBy(o => o.SoldByEmployeeId.HasValue
                    ? "emp:" + o.SoldByEmployeeId.Value
                    : string.IsNullOrWhiteSpace(o.SoldBy) ? "Không gán NV" : o.SoldBy!.Trim().ToLowerInvariant())
                .Select(g =>
                {
                    var label = g.Select(x => x.SoldBy).FirstOrDefault(s => !string.IsNullOrWhiteSpace(s)) ?? "Không gán NV";
                    return MakeDimRow(label, g.Count(), g.Sum(x => x.Total),
                        g.Sum(x => cogsByOrder.GetValueOrDefault(x.Id))) with
                    {
                        displayName = SellerDisplayName(sellerNames,
                            g.Select(x => x.SoldByEmployeeId).FirstOrDefault(x => x.HasValue), label),
                    };
                })
                .OrderByDescending(x => x.profit)
                .ToList();
        }
        else
        {
            var catAgg = await PosReportMoney.ProductSalesAsync(dbContext, storeId, orderIds);
            var cogsByProduct = await PosReportMoney.CogsByProductAsync(dbContext, storeId, orderIds);
            // Hàng chỉ có giá vốn (topping tặng…) cũng vào nhóm của nó — trước đây rơi khỏi mọi dòng, tổng dòng ≠ tổng kỳ.
            var revByProduct = catAgg.GroupBy(x => x.ProductId).ToDictionary(g => g.Key, g => g.Sum(x => x.Revenue));
            var catProductIds = revByProduct.Keys.Union(cogsByProduct.Keys).ToList();
            // Hàng / nhóm đã xóa sau khi bán vẫn giữ nhóm cũ (như lãi theo hàng) — bộ lọc xóa mềm làm chúng rơi vào «Khác».
            var catOf = catProductIds.Count == 0
                ? new Dictionary<Guid, Guid?>()
                : await dbContext.PosProducts.AsNoTracking().IgnoreQueryFilters()
                    .Where(p => p.StoreId == storeId && catProductIds.Contains(p.Id))
                    .ToDictionaryAsync(p => p.Id, p => p.CategoryId);

            var catIds = catOf.Values.Where(x => x.HasValue).Select(x => x!.Value).Distinct().ToList();
            var names = catIds.Count == 0
                ? new Dictionary<Guid, string>()
                : await dbContext.PosProductCategories.AsNoTracking().IgnoreQueryFilters()
                    .Where(c => c.StoreId == storeId && catIds.Contains(c.Id))
                    .ToDictionaryAsync(c => c.Id, c => c.Name);

            var lineOrderMap = orders.Count == 0
                ? new Dictionary<Guid, List<Guid>>()
                : (await dbContext.PosSaleOrderLines.AsNoTracking()
                    .Where(l => l.StoreId == storeId && l.Deleted == null &&
                                orderIds.Contains(l.SaleOrderId))
                    .Select(l => new { l.ProductId, l.SaleOrderId, l.ToppingsJson })
                    .ToListAsync())
                    .SelectMany(l =>
                    {
                        var ids = new List<Guid> { l.ProductId };
                        ids.AddRange(PosSaleStockHelper.ParseToppingProductIds(l.ToppingsJson));
                        return ids.Distinct().Select(pid => (pid, l.SaleOrderId));
                    })
                    .GroupBy(x => x.pid)
                    .ToDictionary(g => g.Key, g => g.Select(x => x.SaleOrderId).Distinct().ToList());

            items = catProductIds
                .GroupBy(pid => catOf.GetValueOrDefault(pid))
                .Select(g =>
                {
                    var revenue = g.Sum(pid => revByProduct.GetValueOrDefault(pid));
                    var cogs = g.Sum(pid => cogsByProduct.GetValueOrDefault(pid));
                    var label = g.Key.HasValue ? names.GetValueOrDefault(g.Key.Value, "Khác") : "Khác";
                    var orderCount = g.SelectMany(pid =>
                            lineOrderMap.GetValueOrDefault(pid) ?? [])
                        .Distinct()
                        .Count();
                    return MakeDimRow(label, orderCount, revenue, cogs);
                })
                .OrderByDescending(x => x.profit)
                .ToList();
        }

        // Tổng của kỳ theo đơn (khớp Lãi lỗ) — trước đây không trả → app hiện Doanh thu / Giá vốn / Lợi nhuận = 0
        // ở các tab nhóm / kênh / nhân viên.
        var totalRevenue = orders.Sum(o => o.Total);
        var totalCogs = orders.Sum(o => cogsByOrder.GetValueOrDefault(o.Id));
        var totalProfit = totalRevenue - totalCogs;
        return Ok(AppResponse<object>.Success(new
        {
            from = fromVn.Date,
            to = toVnEx.AddDays(-1).Date,
            groupBy = dim,
            totalRevenue,
            totalCogs,
            totalProfit,
            marginPct = totalRevenue > 0 ? Math.Round(totalProfit / totalRevenue * 100, 1) : 0m,
            orderCount = orders.Count,
            items,
        }));
    }

    /// <summary>
    /// Sức khỏe kho theo tốc độ bán trong kỳ (mặc định 30 ngày gần nhất):
    /// <list type="bullet">
    /// <item>hot — có bán và hết hàng / dưới tối thiểu / chỉ đủ bán dưới <paramref name="hotDays"/> ngày;</item>
    /// <item>slow — còn hàng, có bán nhưng đủ bán ≥ <paramref name="idleDays"/> ngày hoặc lần bán cuối đã ≥ idleDays ngày;</item>
    /// <item>dead — còn hàng, không bán trong kỳ, nhập lần cuối đã quá idleDays ngày;</item>
    /// <item>new — còn hàng, chưa bán nhưng mới nhập trong idleDays ngày (chưa đủ dữ liệu, không tính chết tồn).</item>
    /// </list>
    /// Tốc độ bán tính theo số ngày hàng có mặt trong kho — xem <see cref="PosSalesPace"/>.
    /// Trước đây: kỳ «tháng này» → đầu tháng gần như mọi hàng là chết tồn; «chậm» chỉ xét lần bán cuối nên hầu như
    /// không bao giờ có; hàng vừa nhập hôm qua bị coi là chết tồn; không theo chi nhánh; giá trị biến thể sai.
    /// </summary>
    [HttpGet("stock/health")]
    [RequireModulePermission("PosReportStock", ModulePermissionAction.View)]
    public async Task<ActionResult<AppResponse<object>>> GetStockHealth(
        [FromQuery] DateTime? from,
        [FromQuery] DateTime? to,
        [FromQuery] string mode = "all",
        [FromQuery] int idleDays = 60,
        [FromQuery] int limit = 300,
        [FromQuery] int? dayStartHour = null,
        [FromQuery] int hotDays = 7,
        [FromQuery] string? search = null)
    {
        var storeId = RequiredStoreId;
        idleDays = Math.Clamp(idleDays, 7, 365);
        hotDays = Math.Clamp(hotDays, 1, 60);
        limit = Math.Clamp(limit, 1, 1000);
        var hour = await ResolveReportDayStartHourAsync(storeId, dayStartHour);
        var (fromDt, toDt, fromVn, toVnEx) = ResolvePosRange(from, to, hour, defaultLookbackDays: 30);
        var today = VnToday;
        // Kỳ đang diễn ra (vd «tháng này»): tốc độ bán chia cho số ngày đã qua, không chia cả tháng.
        var periodEnd = toVnEx > today.AddDays(1) ? today.AddDays(1) : toVnEx;
        var periodDays = Math.Max(1, (int)Math.Ceiling((periodEnd - fromVn).TotalDays));
        var filter = (mode ?? "all").Trim().ToLowerInvariant();
        var bctx = HttpContext.BranchContext();

        var stock = await LoadStockRowsAsync(storeId, search);
        var ids = stock.Select(r => r.Id).ToList();
        var createdAt = await dbContext.PosProducts.AsNoTracking()
            .Where(p => p.StoreId == storeId && ids.Contains(p.Id))
            .Select(p => new { p.Id, p.CreatedAt })
            .ToDictionaryAsync(p => p.Id, p => p.CreatedAt);

        var healthOrderIds = dbContext.PosSaleOrders.AsNoTracking()
            .ApplyBranchScope(bctx)
            .Where(o => o.StoreId == storeId && o.Deleted == null && o.IsActive &&
                        o.Status == PosSaleOrderStatus.Completed &&
                        (o.SaleDate ?? o.CreatedAt) >= fromDt &&
                        (o.SaleDate ?? o.CreatedAt) < toDt)
            .Select(o => o.Id);
        var sold = await PosReportMoney.ProductSalesAsync(dbContext, storeId, healthOrderIds);
        var soldMap = sold.ToDictionary(x => x.ProductId);
        // Lượng tiêu hao thực theo thẻ kho (đơn vị cơ bản): gồm NVL định lượng, thành phần combo, topping —
        // trước đây chỉ đếm dòng hóa đơn nên NVL / thành phần luôn bị xếp «tồn chết». Trừ hàng khách trả.
        var consumed = await dbContext.PosStockTransactions.AsNoTracking()
                .Where(t => t.StoreId == storeId && t.Deleted == null && t.IsActive &&
                            t.SaleOrderId != null && healthOrderIds.Contains(t.SaleOrderId.Value) &&
                            (t.TransactionType == PosStockTransactionType.Sale ||
                             (t.TransactionType == PosStockTransactionType.Return &&
                              (t.Note == null || (!t.Note.StartsWith("Hủy đơn") && !t.Note.StartsWith("Hủy trả hàng"))))))
                .GroupBy(t => t.ProductId)
                .Select(g => new
                {
                    ProductId = g.Key,
                    Qty = g.Sum(x => -x.QtyChange),
                    LastAt = g.Where(x => x.TransactionType == PosStockTransactionType.Sale).Max(x => (DateTime?)x.CreatedAt),
                })
                .ToListAsync();
        var consumedMap = consumed.ToDictionary(x => x.ProductId);

        // Lần hàng vào kho gần nhất (nhập NCC, nhập khác, chuyển đến) — đúng chi nhánh đang xem.
        var inboundTypes = new[]
        {
            PosStockTransactionType.StockIn, PosStockTransactionType.Purchase, PosStockTransactionType.TransferIn,
        };
        var lastInMap = await dbContext.PosStockTransactions.AsNoTracking()
            .ApplyBranchScope(bctx)
            .Where(t => t.StoreId == storeId && t.Deleted == null && t.IsActive && t.QtyChange > 0 &&
                        inboundTypes.Contains(t.TransactionType))
            .GroupBy(t => t.ProductId)
            .Select(g => new { ProductId = g.Key, At = g.Max(x => x.CreatedAt) })
            .ToDictionaryAsync(x => x.ProductId, x => (DateTime?)x.At);

        var firstIn = await PosSalesPace.FirstInAsync(dbContext.PosStockTransactions.AsNoTracking()
            .ApplyBranchScope(bctx)
            .Where(t => t.StoreId == storeId && t.Deleted == null && t.IsActive));

        var totalRevenue = sold.Sum(x => x.Revenue);

        var rows = stock.Select(p =>
        {
            soldMap.TryGetValue(p.Id, out var s);
            consumedMap.TryGetValue(p.Id, out var c);
            var qtySold = Math.Max(s?.Qty ?? 0, c?.Qty ?? 0);
            DateTime? lastSold = s?.LastSoldAt;
            if (c?.LastAt is { } lastTx && (lastSold == null || lastTx > lastSold)) lastSold = lastTx;
            var lastInbound = lastInMap.GetValueOrDefault(p.Id);
            var sinceIn = lastInbound ?? createdAt.GetValueOrDefault(p.Id);
            int? daysIdle = lastSold.HasValue ? (int)(today - lastSold.Value.AddHours(7).Date).TotalDays : null;
            // Hàng mới có giữa kỳ: chia cho số ngày có mặt, chưa đủ 7 ngày thì chưa kết luận «bán chậm».
            var availableAt = firstIn.TryGetValue(p.Id, out var fi) ? fi : createdAt.GetValueOrDefault(p.Id);
            var onShelf = PosSalesPace.DaysOnShelf(fromVn, periodEnd, availableAt == default ? null : availableAt.AddHours(7).Date);
            var avgDaily = qtySold > 0 ? qtySold / PosSalesPace.DivideBy(periodDays, onShelf) : 0m;
            decimal? coverDays = avgDaily > 0 ? Math.Round(Math.Max(p.OnHandQty, 0) / avgDaily, 1) : null;
            var isNew = sinceIn != default && (today - sinceIn.AddHours(7).Date).TotalDays < idleDays;

            string status;
            if (qtySold > 0 && (p.Status is "OutOfStock" or "BelowMin" || coverDays < hotDays)) status = "hot";
            else if (p.OnHandQty > 0 && qtySold <= 0) status = isNew ? "new" : "dead";
            else if (p.OnHandQty > 0 && onShelf >= PosSalesPace.MinDays && (coverDays >= idleDays || daysIdle >= idleDays))
                status = "slow";
            else status = "ok";

            return new
            {
                p.Id,
                p.ProductCode,
                p.Name,
                p.CategoryName,
                p.OnHandQty,
                p.MinStockQty,
                p.MaxStockQty,
                p.BaseUnitName,
                p.CostPrice,
                p.SupplierId,
                stockValue = p.StockValue,
                qtySold,
                avgDailyQty = Math.Round(avgDaily, 2),
                coverDays,
                revenue = s?.Revenue ?? 0,
                revenueSharePct = totalRevenue > 0
                    ? Math.Round((s?.Revenue ?? 0) / totalRevenue * 100, 1)
                    : 0m,
                lastSoldAt = lastSold,
                lastInboundAt = lastInbound,
                daysIdle,
                status,
            };
        }).ToList();

        var filtered = filter switch
        {
            "hot" or "slow" or "dead" or "new" => rows.Where(x => x.status == filter),
            _ => rows.Where(x => x.status is "hot" or "slow" or "dead"),
        };

        var ordered = filter switch
        {
            "hot" => filtered.OrderBy(x => x.coverDays ?? 0).ThenByDescending(x => x.qtySold),
            "all" => filtered.OrderBy(x => x.status == "hot" ? 0 : x.status == "dead" ? 1 : 2)
                .ThenByDescending(x => x.stockValue),
            _ => filtered.OrderByDescending(x => x.stockValue),
        };
        var list = ordered.ToList();

        decimal ValueOf(string st) => rows.Where(x => x.status == st).Sum(x => x.stockValue);
        return Ok(AppResponse<object>.Success(new
        {
            from = fromVn.Date,
            to = toVnEx.AddDays(-1).Date,
            periodDays,
            idleDays,
            hotDays,
            mode = filter,
            hotCount = rows.Count(x => x.status == "hot"),
            slowCount = rows.Count(x => x.status == "slow"),
            deadCount = rows.Count(x => x.status == "dead"),
            newCount = rows.Count(x => x.status == "new"),
            okCount = rows.Count(x => x.status == "ok"),
            hotValue = ValueOf("hot"),
            slowValue = ValueOf("slow"),
            deadValue = ValueOf("dead"),
            newValue = ValueOf("new"),
            total = list.Count,
            totalValue = list.Sum(x => x.stockValue),
            items = list.Take(limit).ToList(),
        }));
    }

    /// <summary>Bán hàng theo khách trong kỳ.</summary>
    [HttpGet("customers/sales")]
    [RequireModulePermission("PosSalesReport", ModulePermissionAction.View)]
    public async Task<ActionResult<AppResponse<object>>> GetCustomerSales(
        [FromQuery] DateTime? from,
        [FromQuery] DateTime? to,
        [FromQuery] string? search,
        [FromQuery] int limit = 100,
        [FromQuery] int? dayStartHour = null)
    {
        var storeId = RequiredStoreId;
        // Màn hình / Excel lấy đủ danh sách (tới 5000 khách) — trước đây cắt 200: file Excel mất dòng, biểu đồ
        // khách mới / cũ cộng trên danh sách bị cắt nên lệch tổng doanh thu. Trợ lý AI vẫn mặc định 100.
        limit = Math.Clamp(limit, 1, 5000);
        var hour = await ResolveReportDayStartHourAsync(storeId, dayStartHour);
        var (fromDt, toDt, fromVn, toVnEx) = ResolvePosRange(from, to, hour, defaultLookbackDays: 30);

        var orders = await ScopeOrdersForViewer(dbContext.PosSaleOrders.AsNoTracking()
            .Where(o => o.StoreId == storeId && o.Deleted == null && o.IsActive &&
                        o.Status == PosSaleOrderStatus.Completed &&
                        (o.SaleDate ?? o.CreatedAt) >= fromDt &&
                        (o.SaleDate ?? o.CreatedAt) < toDt))
            .Select(o => new
            {
                o.Id,
                o.CustomerId,
                o.CustomerName,
                o.Total,
                BizAt = o.SaleDate ?? o.CreatedAt,
            })
            .ToListAsync();

        var cogsByOrder = await PosReportMoney.CogsByOrderAsync(dbContext, storeId, ScopeOrdersForViewer(
                dbContext.PosSaleOrders.AsNoTracking()
                    .Where(o => o.StoreId == storeId && o.Deleted == null && o.IsActive &&
                                o.Status == PosSaleOrderStatus.Completed &&
                                (o.SaleDate ?? o.CreatedAt) >= fromDt &&
                                (o.SaleDate ?? o.CreatedAt) < toDt))
            .Select(o => o.Id));

        var customerIds = orders.Where(o => o.CustomerId.HasValue).Select(o => o.CustomerId!.Value).Distinct().ToList();
        var customers = customerIds.Count == 0
            ? []
            : await dbContext.PosCustomers.AsNoTracking()
                .Where(c => c.StoreId == storeId && customerIds.Contains(c.Id))
                .Select(c => new
                {
                    c.Id,
                    c.CustomerCode,
                    c.Name,
                    c.Phone,
                    c.CurrentDebt,
                    c.CreatedAt,
                })
                .ToListAsync();
        var custMap = customers.ToDictionary(c => c.Id);

        IEnumerable<CustSaleRow> grouped = orders
            .GroupBy(o => o.CustomerId)
            .Select(g =>
            {
                var cid = g.Key;
                custMap.TryGetValue(cid ?? Guid.Empty, out var c);
                var revenue = g.Sum(x => x.Total);
                var cogs = g.Sum(x => cogsByOrder.GetValueOrDefault(x.Id));
                var isNew = c != null && c.CreatedAt >= fromDt && c.CreatedAt < toDt;
                return new CustSaleRow(
                    cid,
                    c?.CustomerCode ?? "",
                    // Nhóm đơn không gắn khách: luôn «Khách lẻ» — trước đây lấy tên gõ tay của một đơn bất kỳ trong nhóm
                    // (vd «Anh Tuấn») làm tên cho cả nhóm khách lẻ.
                    cid == null ? "Khách lẻ" : c?.Name ?? g.First().CustomerName ?? "Khách lẻ",
                    c?.Phone,
                    g.Count(),
                    revenue,
                    cogs,
                    revenue - cogs,
                    g.Max(x => x.BizAt),
                    isNew,
                    c?.CurrentDebt ?? 0m);
            });

        if (!string.IsNullOrWhiteSpace(search))
        {
            var s = search.Trim().ToLowerInvariant();
            grouped = grouped.Where(x =>
                x.name.ToLowerInvariant().Contains(s) ||
                (x.phone ?? "").Contains(s) ||
                x.customerCode.ToLowerInvariant().Contains(s));
        }

        var all = grouped.ToList();
        var items = all
            .OrderByDescending(x => x.revenue)
            .Take(limit)
            .ToList();
        // Khách lẻ (đơn không gắn khách) không phải «một khách» — không đếm vào số khách / khách cũ.
        var walkIn = all.Where(x => x.customerId == null).ToList();

        return Ok(AppResponse<object>.Success(new
        {
            from = fromVn.Date,
            to = toVnEx.AddDays(-1).Date,
            customerCount = all.Count(x => x.customerId != null),
            newCustomerCount = all.Count(x => x.customerId != null && x.isNew),
            totalRevenue = all.Sum(x => x.revenue),
            totalProfit = all.Sum(x => x.profit),
            walkInRevenue = walkIn.Sum(x => x.revenue),
            walkInOrders = walkIn.Sum(x => x.orderCount),
            // Doanh thu khách mới / khách cũ tính trên TOÀN BỘ khách (không phụ thuộc limit) — biểu đồ cộng lại = tổng.
            newCustomerRevenue = all.Where(x => x.customerId != null && x.isNew).Sum(x => x.revenue),
            returningCustomerRevenue = all.Where(x => x.customerId != null && !x.isNew).Sum(x => x.revenue),
            rowCount = all.Count,
            truncated = all.Count > items.Count,
            items,
        }));
    }

    /// <summary>displayName: chỉ có khi theo nhân viên (họ tên thay email); label vẫn là khóa lọc.</summary>
    sealed record DimRow(
        string label, int orderCount, decimal revenue, decimal cogs,
        decimal profit, decimal marginPct, decimal avgOrder, string? displayName = null);

    static DimRow MakeDimRow(string label, int orderCount, decimal revenue, decimal cogs)
    {
        var profit = revenue - cogs;
        return new DimRow(
            label,
            orderCount,
            revenue,
            cogs,
            profit,
            revenue > 0 ? Math.Round(profit / revenue * 100, 1) : 0m,
            orderCount > 0 ? Math.Round(revenue / orderCount, 0) : 0m);
    }

    sealed record CustSaleRow(
        Guid? customerId,
        string customerCode,
        string name,
        string? phone,
        int orderCount,
        decimal revenue,
        decimal cogs,
        decimal profit,
        DateTime lastPurchaseAt,
        bool isNew,
        decimal currentDebt);
}
