using Microsoft.AspNetCore.Authorization;
using Microsoft.AspNetCore.Mvc;
using ZKTecoADMS.Api.Controllers.Reports;
using Microsoft.EntityFrameworkCore;
using ZKTecoADMS.Api.Authorization;
using ZKTecoADMS.Api.Controllers.Base;
using ZKTecoADMS.Application.Constants;
using ZKTecoADMS.Application.Helpers;
using ZKTecoADMS.Application.Services;
using ZKTecoADMS.Application.Interfaces;
using ZKTecoADMS.Application.Models;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Domain.Enums;
using ZKTecoADMS.Infrastructure;
using ZKTecoADMS.Infrastructure.Services;

namespace ZKTecoADMS.Api.Controllers;

/// <summary>
/// Vận hành theo chi nhánh: ngữ cảnh chi nhánh, tồn kho từng chi nhánh, chuyển kho,
/// báo cáo so sánh doanh thu / lợi nhuận giữa các chi nhánh.
/// </summary>
[ApiController]
[Route("api/branch-ops")]
[Authorize]
public partial class BranchOperationsController(ZKTecoDbContext db, IBranchContext branchCtx) : AuthenticatedControllerBase
{
    // ═══════════════════════ Ngữ cảnh ═══════════════════════

    public record BranchItemDto(Guid Id, string Code, string Name, bool IsHeadquarter, bool IsActive, Guid? ParentBranchId);

    public record BranchContextDto(
        bool UsesBranches, Guid? CurrentBranchId, Guid? HeadquarterBranchId, bool CanSeeAllBranches,
        List<BranchItemDto> Branches);

    /// <summary>Chi nhánh người dùng được thao tác + chi nhánh hiện tại (app hiển thị bộ chuyển chi nhánh).</summary>
    [HttpGet("context")]
    public async Task<ActionResult<AppResponse<BranchContextDto>>> GetContext()
    {
        var storeId = CurrentStoreId;
        if (storeId == null || !branchCtx.StoreUsesBranches)
            return Ok(AppResponse<BranchContextDto>.Success(new BranchContextDto(false, null, null, true, [])));
        var all = await BranchStockService.GetStoreBranchesAsync(db, storeId.Value);
        var visible = all
            .Where(b => branchCtx.AllowedBranchIds == null || branchCtx.AllowedBranchIds.Contains(b.Id))
            .Select(b => new BranchItemDto(b.Id, b.Code, b.Name, b.IsHeadquarter, b.IsActive, b.ParentBranchId))
            .ToList();
        return Ok(AppResponse<BranchContextDto>.Success(new BranchContextDto(
            true, branchCtx.CurrentBranchId, branchCtx.HeadquarterBranchId, branchCtx.AllowedBranchIds == null, visible)));
    }

    // ═══════════════════════ Tồn kho theo chi nhánh ═══════════════════════

    public record BranchStockRowDto(
        Guid ProductId, Guid? VariantId, string ProductCode, string Name, string? VariantName, string Unit,
        decimal Qty, decimal TotalQty, decimal CostPrice, decimal StockValue, decimal MinStockQty, string? ImageUrl);

    /// <summary>Tồn kho của 1 chi nhánh (mặc định chi nhánh đang thao tác).</summary>
    [HttpGet("stock")]
    [MaskCostData("totalValue")]
    [RequireModulePermission("PosProducts", ModulePermissionAction.View)]
    public async Task<ActionResult<AppResponse<object>>> GetBranchStock(
        [FromQuery] Guid? branchId, [FromQuery] string? search, [FromQuery] string? filter,
        [FromQuery] int page = 1, [FromQuery] int pageSize = 50)
    {
        var storeId = RequiredStoreId;
        if (!branchCtx.StoreUsesBranches) return Ok(AppResponse<object>.Fail("Cửa hàng chưa tạo chi nhánh"));
        var bId = branchId ?? branchCtx.CurrentBranchId ?? branchCtx.HeadquarterBranchId;
        if (bId == null || !branchCtx.CanAccess(bId)) return Ok(AppResponse<object>.Fail("Bạn không có quyền xem kho chi nhánh này"));

        var pq = db.PosProducts.AsNoTracking()
            .Where(p => p.StoreId == storeId && p.Deleted == null && (p.ProductType == PosProductType.Goods || p.ProductType == PosProductType.Material || p.ProductType == PosProductType.Topping));
        if (!string.IsNullOrWhiteSpace(search))
        {
            var s = search.Trim().ToLower();
            pq = pq.Where(p => p.Name.ToLower().Contains(s) || p.ProductCode.ToLower().Contains(s) ||
                               (p.Barcode != null && p.Barcode.Contains(s)));
        }
        var products = await pq
            .Select(p => new { p.Id, p.ProductCode, p.Name, p.BaseUnitName, p.OnHandQty, p.CostPrice, p.MinStockQty, p.ImageUrl })
            .ToListAsync();
        // Không tìm → tồn chi nhánh của mọi hàng (không gửi mảng hàng chục nghìn mã hàng vào 4 truy vấn tồn).
        var ids = string.IsNullOrWhiteSpace(search) ? null : products.Select(p => p.Id).ToList();
        var qty = await BranchStockService.GetBranchQtyAsync(db, storeId, bId.Value, branchCtx.HeadquarterBranchId, ids);

        var rows = products.Select(p =>
        {
            var q = qty.GetValueOrDefault((p.Id, (Guid?)null));
            return new BranchStockRowDto(p.Id, null, p.ProductCode, p.Name, null, p.BaseUnitName, q, p.OnHandQty,
                p.CostPrice, q * p.CostPrice, p.MinStockQty, p.ImageUrl);
        }).ToList();

        rows = (filter ?? "").ToLowerInvariant() switch
        {
            "instock" => rows.Where(r => r.Qty > 0).ToList(),
            "out" => rows.Where(r => r.Qty <= 0).ToList(),
            "low" => rows.Where(r => PosStockAlertHelper.IsLowStock(r.Qty, r.MinStockQty)).ToList(),
            _ => rows,
        };
        rows = rows.OrderByDescending(r => r.StockValue).ThenBy(r => r.Name).ToList();
        page = Math.Max(1, page);
        pageSize = Math.Clamp(pageSize, 1, 500);
        return Ok(AppResponse<object>.Success(new
        {
            branchId = bId,
            totalCount = rows.Count,
            totalQty = rows.Sum(r => r.Qty),
            totalValue = rows.Sum(r => r.StockValue),
            outOfStock = rows.Count(r => r.Qty <= 0),
            lowStock = rows.Count(r => PosStockAlertHelper.IsLowStock(r.Qty, r.MinStockQty)),
            items = rows.Skip((page - 1) * pageSize).Take(pageSize).ToList(),
        }));
    }

    /// <summary>Tồn 1 sản phẩm / biến thể ở tất cả chi nhánh được xem.</summary>
    [HttpGet("stock/matrix/{productId:guid}")]
    [RequireModulePermission("PosProducts", ModulePermissionAction.View)]
    public async Task<ActionResult<AppResponse<object>>> GetStockMatrix(Guid productId, [FromQuery] Guid? variantId)
    {
        var storeId = RequiredStoreId;
        if (!branchCtx.StoreUsesBranches) return Ok(AppResponse<object>.Success(new { branches = Array.Empty<object>() }));
        var matrix = await BranchStockService.GetProductMatrixAsync(db, storeId, productId, variantId);
        var branches = await BranchStockService.GetStoreBranchesAsync(db, storeId);
        return Ok(AppResponse<object>.Success(new
        {
            branches = branches
                .Where(b => branchCtx.CanAccess(b.Id))
                .Select(b => new { b.Id, b.Code, b.Name, b.IsHeadquarter, qty = matrix.GetValueOrDefault(b.Id) })
                .ToList(),
        }));
    }

    // Chuyển kho: BranchOperationsController.Transfers.cs

    // ═══════════════════════ Báo cáo chi nhánh ═══════════════════════

    public record BranchKpiDto(
        Guid BranchId, string Code, string Name, bool IsHeadquarter,
        decimal Revenue, int Orders, decimal AvgOrder, decimal Refunds, decimal Cogs, decimal GrossProfit, decimal GrossMarginPct,
        decimal OtherIncome, decimal Expenses, decimal Payroll, decimal NetProfit,
        decimal StockValue, int Employees,
        decimal SurchargeIncome = 0, decimal DeliveryFeeIncome = 0, decimal CarrierCost = 0,
        decimal Depreciation = 0, decimal ForfeitedDeposits = 0);

    /// <summary>So sánh các chi nhánh: doanh thu, lợi nhuận gộp, chi phí, lương, lợi nhuận ròng, tồn kho, nhân sự.</summary>
    [HttpGet("reports/compare")]
    // Có lãi ròng, chi phí, quỹ lương từng chi nhánh → quyền «Lãi lỗ» (thu ngân chỉ có báo cáo bán hàng).
    [RequireModulePermission("PosReportPnl", ModulePermissionAction.View)]
    public async Task<ActionResult<AppResponse<object>>> Compare([FromQuery] DateTime? from, [FromQuery] DateTime? to)
    {
        var storeId = RequiredStoreId;
        if (!branchCtx.StoreUsesBranches) return Ok(AppResponse<object>.Fail("Cửa hàng chưa tạo chi nhánh"));
        var (fromUtc, toUtc, fromVn, toVn, hour) = await RangeAsync(storeId, from, to);
        var all = await BranchStockService.GetStoreBranchesAsync(db, storeId);
        var branches = all.Where(b => branchCtx.CanAccess(b.Id)).ToList();
        var kpis = await ComputeKpisAsync(storeId, branches, fromUtc, toUtc, fromVn, toVn);

        // Doanh thu theo ngày từng chi nhánh
        var hq = branchCtx.HeadquarterBranchId ?? Guid.Empty;
        var ids = branches.Select(b => b.Id).ToList();
        var daily = await db.PosSaleOrders.AsNoTracking()
            .Where(o => o.StoreId == storeId && o.Deleted == null && o.IsActive && o.Status == PosSaleOrderStatus.Completed &&
                        (o.SaleDate ?? o.CreatedAt) >= fromUtc && (o.SaleDate ?? o.CreatedAt) < toUtc &&
                        ids.Contains(o.BranchId ?? hq))
            .Select(o => new { B = o.BranchId ?? hq, At = o.SaleDate ?? o.CreatedAt, Net = o.Total })
            .ToListAsync();
        var days = new List<DateTime>();
        for (var d = fromVn.Date; d <= toVn.Date; d = d.AddDays(1)) days.Add(d);
        var series = branches.Select(b => new
        {
            branchId = b.Id,
            name = b.Name,
            values = days.Select(d => daily.Where(x => x.B == b.Id && BizDay(x.At, hour) == d).Sum(x => x.Net)).ToList(),
        }).ToList();

        return Ok(AppResponse<object>.Success(new
        {
            from = fromVn.Date,
            to = toVn.Date,
            branches = kpis,
            totals = Sum(kpis),
            daily = new { labels = days.Select(d => d.ToString("yyyy-MM-dd")).ToList(), series },
        }));
    }

    /// <summary>Tổng quan 1 chi nhánh: KPI + so kỳ trước + doanh thu / lợi nhuận theo ngày + top hàng, NV + kho.</summary>
    [HttpGet("reports/overview/{branchId:guid}")]
    [RequireModulePermission("PosReportPnl", ModulePermissionAction.View)]
    public async Task<ActionResult<AppResponse<object>>> Overview(Guid branchId, [FromQuery] DateTime? from, [FromQuery] DateTime? to)
    {
        var storeId = RequiredStoreId;
        if (!branchCtx.StoreUsesBranches || !branchCtx.CanAccess(branchId))
            return Ok(AppResponse<object>.Fail("Bạn không có quyền xem chi nhánh này"));
        var all = await BranchStockService.GetStoreBranchesAsync(db, storeId);
        var b = all.FirstOrDefault(x => x.Id == branchId);
        if (b == null) return Ok(AppResponse<object>.Fail("Không tìm thấy chi nhánh"));

        var (fromUtc, toUtc, fromVn, toVn, hour) = await RangeAsync(storeId, from, to);
        var span = (toVn.Date - fromVn.Date).Days + 1;
        var cur = (await ComputeKpisAsync(storeId, [b], fromUtc, toUtc, fromVn, toVn)).First();
        var prev = (await ComputeKpisAsync(storeId, [b], fromUtc.AddDays(-span), fromUtc, fromVn.AddDays(-span), fromVn.AddDays(-1), includeStock: false)).First();

        var hq = branchCtx.HeadquarterBranchId ?? Guid.Empty;
        var orders = await db.PosSaleOrders.AsNoTracking()
            .Where(o => o.StoreId == storeId && o.Deleted == null && o.IsActive && o.Status == PosSaleOrderStatus.Completed &&
                        (o.SaleDate ?? o.CreatedAt) >= fromUtc && (o.SaleDate ?? o.CreatedAt) < toUtc &&
                        (o.BranchId ?? hq) == branchId)
            .Select(o => new { o.Id, At = o.SaleDate ?? o.CreatedAt, Net = o.Total, o.SoldBy })
            .ToListAsync();
        var orderIds = orders.Select(o => o.Id).ToList();
        var cogsByOrder = await PosReportMoney.CogsByOrderAsync(db, storeId, orderIds);
        var daily = new List<object>();
        for (var d = fromVn.Date; d <= toVn.Date; d = d.AddDays(1))
        {
            var dayOrders = orders.Where(o => BizDay(o.At, hour) == d).ToList();
            var rev = dayOrders.Sum(o => o.Net);
            var cogs = dayOrders.Sum(o => cogsByOrder.GetValueOrDefault(o.Id));
            daily.Add(new { date = d.ToString("yyyy-MM-dd"), revenue = rev, profit = rev - cogs, orders = dayOrders.Count });
        }
        var topProducts = orderIds.Count == 0
            ? []
            : await db.PosSaleOrderLines.AsNoTracking()
                .Where(l => l.StoreId == storeId && l.Deleted == null && orderIds.Contains(l.SaleOrderId))
                .GroupBy(l => new { l.ProductId, l.ProductName })
                .Select(g => new { g.Key.ProductId, g.Key.ProductName, qty = g.Sum(x => x.Qty), revenue = g.Sum(x => x.LineTotal) })
                .OrderByDescending(x => x.revenue).Take(10)
                .ToListAsync<object>();
        var topSellers = orders
            .GroupBy(o => string.IsNullOrWhiteSpace(o.SoldBy) ? "Không rõ" : o.SoldBy!)
            .Select(g => new { name = g.Key, revenue = g.Sum(x => x.Net), orders = g.Count() })
            .OrderByDescending(x => x.revenue).Take(10).ToList();

        var qty = await BranchStockService.GetBranchQtyAsync(db, storeId, branchId, branchCtx.HeadquarterBranchId);
        // Cùng danh sách hàng với ô «Giá trị tồn kho» và danh sách «mặt hàng hết» (drill/stock).
        var prods = StockValueRows(await StockCatalogAsync(storeId), qty);
        var lowStock = prods
            .Select(p => new { p.Id, p.Name, p.MinStockQty, qty = p.Qty })
            .Where(p => p.MinStockQty > 0 && p.qty < p.MinStockQty)
            .OrderBy(p => p.qty).Take(15).ToList();

        var isHq = await BranchQueryHelper.HeadquarterIdAsync(db, storeId) == branchId;
        var employees = await db.Employees.AsNoTracking()
            .Where(e => e.StoreId == storeId && e.Deleted == null && e.WorkStatus != EmployeeWorkStatus.Resigned
                && (e.BranchId == branchId || (isHq && e.BranchId == null))) // NV chưa gắn chi nhánh = trụ sở
            .Select(e => new { e.Id, name = (e.LastName + " " + e.FirstName).Trim(), e.Position, e.Department, e.PhotoUrl })
            .OrderBy(e => e.name).ToListAsync();
        var transfers = await db.PosStockTransfers.AsNoTracking().Include(t => t.Lines)
            .Where(t => t.StoreId == storeId && (t.FromBranchId == branchId || t.ToBranchId == branchId))
            .OrderByDescending(t => t.CreatedAt).Take(8).ToListAsync();
        var names = all.ToDictionary(x => x.Id, x => x.Name);

        return Ok(AppResponse<object>.Success(new
        {
            from = fromVn.Date,
            to = toVn.Date,
            branch = new { b.Id, b.Code, b.Name, b.IsHeadquarter },
            current = cur,
            previous = prev,
            daily,
            topProducts,
            topSellers,
            lowStock,
            outOfStock = prods.Count(p => p.Qty <= 0),
            employees,
            transfers = transfers.Select(t => TransferDto(t, names)).ToList(),
        }));
    }

    /// <summary>
    /// Kỳ báo cáo theo ngày kinh doanh — cùng giờ cắt ngày (Thiết lập bán hàng) với báo cáo doanh thu / lãi lỗ,
    /// để tổng các chi nhánh khớp báo cáo cửa hàng (trước đây luôn cắt lúc 0h).
    /// </summary>
    private async Task<(DateTime fromUtc, DateTime toUtc, DateTime fromVn, DateTime toVn, int hour)> RangeAsync(
        Guid storeId, DateTime? from, DateTime? to)
    {
        var hour = Math.Clamp(await db.PosStoreSellSettings.AsNoTracking()
            .Where(s => s.StoreId == storeId && s.Deleted == null)
            .Select(s => (int?)s.ReportDayStartHour)
            .FirstOrDefaultAsync() ?? 0, 0, 23);
        var todayBiz = VnTimeHelper.ResolveBusinessDate(VnTimeHelper.NowVn(), hour);
        var fromVn = (from ?? todayBiz.AddDays(-29)).Date;
        var toVn = (to ?? todayBiz).Date;
        if (toVn < fromVn) (fromVn, toVn) = (toVn, fromVn);
        if ((toVn - fromVn).Days > 366) fromVn = toVn.AddDays(-366);
        return (DateTime.SpecifyKind(fromVn.AddHours(hour - 7), DateTimeKind.Utc),
                DateTime.SpecifyKind(toVn.AddDays(1).AddHours(hour - 7), DateTimeKind.Utc), fromVn, toVn, hour);
    }

    /// <summary>Ngày kinh doanh của thời điểm UTC (giờ VN trừ giờ cắt ngày).</summary>
    private static DateTime BizDay(DateTime utc, int hour) => utc.AddHours(7 - hour).Date;

    private static readonly string[] PosMarkers =
    [
        PosFinanceSyncHelper.SaleMarker, PosFinanceSyncHelper.ReservationDepositMarker,
        PosFinanceSyncHelper.ReservationDepositRefundMarker, PosFinanceSyncHelper.PurchaseReceiptMarker,
        PosFinanceSyncHelper.SupplierPaymentMarker, PosFinanceSyncHelper.CustomerReturnMarker,
        PosFinanceSyncHelper.CustomerPaymentMarker, PosFinanceSyncHelper.PurchaseReturnRefundMarker,
        // Hãng vận chuyển chuyển trả tiền COD = tiền bán của đơn (đã nằm trong doanh thu) — trước đây bị cộng
        // thành «thu khác» → lãi ròng chi nhánh cao hơn báo cáo Lãi lỗ đúng bằng tiền COD.
        PosFinanceSyncHelper.CodReceiptMarker,
    ];

    /// <summary>
    /// KPI từng chi nhánh trong kỳ.
    ///  Doanh thu = Σ (tổng đơn − VAT) đơn hoàn tất; giá vốn = thẻ kho bán; lãi gộp = doanh thu − trả hàng − giá vốn.
    ///  Thu khác / chi phí = phiếu thu chi hoàn tất KHÔNG do POS tự sinh (bán, nhập, trả…) và không phải phiếu lương.
    ///  Lương = tổng lương gộp các phiếu lương (không hủy) của NV thuộc chi nhánh, tháng nằm trong kỳ.
    ///  Phụ thu, phí giao hàng thu khách − cước hãng; khấu hao tài sản; cọc khách bỏ — như Kết quả kinh doanh (PosPnlExtras).
    ///  Lãi ròng = lãi gộp + phụ thu, phí GH − cước hãng − khấu hao + cọc khách bỏ + thu khác − chi phí − lương.
    /// </summary>
    private async Task<List<BranchKpiDto>> ComputeKpisAsync(
        Guid storeId, List<BranchStockService.BranchInfo> branches,
        DateTime fromUtc, DateTime toUtc, DateTime fromVn, DateTime toVn, bool includeStock = true)
    {
        var hq = branchCtx.HeadquarterBranchId ?? Guid.Empty;
        var ids = branches.Select(b => b.Id).ToList();

        var orders = await db.PosSaleOrders.AsNoTracking()
            .Where(o => o.StoreId == storeId && o.Deleted == null && o.IsActive && o.Status == PosSaleOrderStatus.Completed &&
                        (o.SaleDate ?? o.CreatedAt) >= fromUtc && (o.SaleDate ?? o.CreatedAt) < toUtc &&
                        ids.Contains(o.BranchId ?? hq))
            .Select(o => new { o.Id, B = o.BranchId ?? hq, Net = o.Total })
            .ToListAsync();
        var orderIds = orders.Select(o => o.Id).ToList();
        var cogs = await PosReportMoney.CogsByOrderAsync(db, storeId, orderIds);
        var orderBranch = orders.ToDictionary(o => o.Id, o => o.B);

        // Phụ thu / phí giao hàng / cước hãng: đơn trong kỳ mọi trạng thái (đơn hoàn vẫn mất cước).
        var ship = await PosPnlExtras.ShippingRowsAsync(db.PosSaleOrders.AsNoTracking()
            .Where(o => o.StoreId == storeId && o.Deleted == null &&
                        (o.SaleDate ?? o.CreatedAt) >= fromUtc && (o.SaleDate ?? o.CreatedAt) < toUtc &&
                        ids.Contains(o.BranchId ?? hq)), hq);
        var depreciation = await PosPnlExtras.DepreciationByBranchAsync(db, storeId, fromUtc, toUtc, hq);

        // Phiếu thu chi lưu giờ VN (TransactionDate) → khung giờ VN cùng giờ cắt ngày.
        var cashFrom = fromUtc.AddHours(7);
        var cashTo = toUtc.AddHours(7);
        var cash = await db.CashTransactions.AsNoTracking()
            .Where(c => c.StoreId == storeId && c.Deleted == null && c.IsActive && c.Status == CashTransactionStatus.Completed &&
                        c.TransactionDate >= cashFrom && c.TransactionDate < cashTo && ids.Contains(c.BranchId ?? hq))
            .Select(c => new
            {
                B = c.BranchId ?? hq, c.Type, c.Amount, Note = c.InternalNote ?? "", Source = c.SourceType ?? "",
                Category = c.Category != null ? c.Category.Name : null,
            })
            .ToListAsync();
        // Hàng khách trả của các đơn trong kỳ (thông tin — Total của đơn đã trừ sẵn, không trừ lần nữa).
        var returned = await PosSaleReturnLedger.ReturnedByOrderAsync(db, storeId, orderIds);

        // Lương theo chi nhánh của NV — phân bổ theo số ngày của tháng nằm trong kỳ
        // (trước đây kỳ 30 ngày vắt 2 tháng cộng trọn lương 2 tháng).
        var monthShare = new Dictionary<(int, int), decimal>();
        for (var d = new DateTime(fromVn.Year, fromVn.Month, 1); d <= toVn; d = d.AddMonths(1))
        {
            var mStart = d < fromVn.Date ? fromVn.Date : d;
            var mEndEx = d.AddMonths(1) > toVn.Date.AddDays(1) ? toVn.Date.AddDays(1) : d.AddMonths(1);
            monthShare[(d.Year, d.Month)] = (decimal)(mEndEx - mStart).Days / DateTime.DaysInMonth(d.Year, d.Month);
        }
        var months = monthShare.Keys.ToHashSet();
        var years = months.Select(m => m.Item1).Distinct().ToList();
        var payslips = await db.Payslips.AsNoTracking()
            .Where(p => p.StoreId == storeId && p.Deleted == null && p.Status != PayslipStatus.Cancelled && years.Contains(p.Year))
            .Select(p => new { p.Year, p.Month, p.GrossSalary, EmpBranch = p.Employee.BranchId })
            .ToListAsync();

        var empCounts = await db.Employees.AsNoTracking()
            .Where(e => e.StoreId == storeId && e.Deleted == null && e.WorkStatus != EmployeeWorkStatus.Resigned)
            .GroupBy(e => e.BranchId ?? hq)
            .Select(g => new { B = g.Key, N = g.Count() })
            .ToDictionaryAsync(x => x.B, x => x.N);

        // Giá trị tồn chi nhánh — cùng định nghĩa với báo cáo Tồn kho (xem StockCatalogAsync).
        var stockValue = new Dictionary<Guid, decimal>();
        if (includeStock)
        {
            var catalog = await StockCatalogAsync(storeId);
            foreach (var b in branches)
            {
                var q = await BranchStockService.GetBranchQtyAsync(db, storeId, b.Id, branchCtx.HeadquarterBranchId);
                stockValue[b.Id] = StockValueRows(catalog, q).Sum(r => r.StockValue);
            }
        }

        var result = new List<BranchKpiDto>();
        foreach (var b in branches)
        {
            var bo = orders.Where(o => o.B == b.Id).ToList();
            var revenue = bo.Sum(o => o.Net);
            var cg = bo.Sum(o => cogs.GetValueOrDefault(o.Id));
            var bc = cash.Where(c => c.B == b.Id).ToList();
            // Không phải lãi / lỗ: tiền bán, thu nợ, nhập hàng, trả hàng, cọc (đã nằm trong doanh thu / giá vốn)
            // — nhận theo nguồn phiếu, phiếu cũ theo ghi chú / danh mục như báo cáo Lãi lỗ.
            bool IsPos(string note, string source, string? category) =>
                (source.StartsWith("pos_", StringComparison.OrdinalIgnoreCase))
                || PosMarkers.Any(m => note.StartsWith(m, StringComparison.OrdinalIgnoreCase))
                || category is "Bán hàng" or "Thu nợ khách" or "Cọc đặt chỗ" or "Thu trả hàng NCC" or "Thu hộ COD"
                    or "Nhập hàng" or "Trả hàng khách" or "Hoàn cọc đặt chỗ";
            // Chi lương / chi ứng lương: đã nằm trong «Lương» (phiếu lương) — không cộng hai lần.
            bool IsPayroll(string note, string source) =>
                source is CashSources.Payslip or CashSources.Advance
                || note.StartsWith("phiếu lương #", StringComparison.OrdinalIgnoreCase);
            var refunds = bo.Sum(o => returned.TryGetValue(o.Id, out var r) ? r.Refund : 0);
            // Cọc khách bỏ: phiếu thu cọc (ghi chú POS) chuyển sang «Mất cọc đặt chỗ» — trước đây bị bỏ vì coi là tiền giữ hộ.
            var forfeited = bc.Where(c => c.Type == CashTransactionType.Income && c.Category == PosPnlExtras.ForfeitedDepositCategory)
                .Sum(c => c.Amount);
            var tripRefund = bc.Where(c => c.Type == CashTransactionType.Income && c.Source == CashSources.TripRefund).Sum(c => c.Amount);
            var otherIncome = bc.Where(c => c.Type == CashTransactionType.Income && c.Source != CashSources.TripRefund
                                            && c.Category != PosPnlExtras.ForfeitedDepositCategory
                                            && !IsPos(c.Note, c.Source, c.Category) && !IsPayroll(c.Note, c.Source)).Sum(c => c.Amount);
            // Mua tài sản không tính chi phí trong kỳ (đã vào khấu hao).
            var expenses = bc.Where(c => c.Type == CashTransactionType.Expense && c.Category != PosPnlExtras.AssetPurchaseCategory
                                         && !IsPos(c.Note, c.Source, c.Category) && !IsPayroll(c.Note, c.Source)).Sum(c => c.Amount)
                           - tripRefund;
            var bs = ship.Where(x => x.Branch == b.Id).ToList();
            var surcharge = bs.Sum(x => x.Surcharge);
            var deliveryFee = bs.Sum(x => x.DeliveryFee);
            var carrier = bs.Sum(x => x.CarrierCost);
            var dep = depreciation.GetValueOrDefault(b.Id);
            var payroll = Math.Round(payslips.Where(p => (p.EmpBranch ?? hq) == b.Id && months.Contains((p.Year, p.Month)))
                .Sum(p => p.GrossSalary * monthShare[(p.Year, p.Month)]), 0);
            // Lãi gộp = doanh thu thuần − giá vốn thuần (như báo cáo Lãi lỗ; trước đây trừ thêm tiền hoàn → trừ 2 lần).
            var gross = revenue - cg;
            result.Add(new BranchKpiDto(
                b.Id, b.Code, b.Name, b.IsHeadquarter,
                revenue, bo.Count, bo.Count == 0 ? 0 : Math.Round(revenue / bo.Count, 0), refunds, cg, gross,
                revenue > 0 ? Math.Round(gross / revenue * 100, 1) : 0,
                otherIncome, expenses, payroll,
                gross + surcharge + deliveryFee - carrier - dep + forfeited + otherIncome - expenses - payroll,
                stockValue.GetValueOrDefault(b.Id), empCounts.GetValueOrDefault(b.Id),
                surcharge, deliveryFee, carrier, dep, forfeited));
        }
        return result;
    }

    internal sealed record StockCatalogVariant(Guid Id, decimal CostPrice);

    internal sealed record StockCatalogItem(
        Guid Id, string Name, string ProductCode, string? Unit, decimal CostPrice, decimal MinStockQty,
        List<StockCatalogVariant>? Variants);

    internal sealed record BranchStockValueRow(
        Guid Id, string Name, string ProductCode, string? Unit, decimal Qty, decimal CostPrice, decimal MinStockQty,
        decimal StockValue);

    /// <summary>
    /// Hàng có tồn để tính giá trị kho chi nhánh — CÙNG định nghĩa với báo cáo Tồn kho (PosReportsController.LoadStockRowsAsync):
    /// hàng hóa, NVL, topping, combo bật quản lý tồn; đang kinh doanh; hàng có biến thể riêng (màu / size) tính theo
    /// tồn × giá vốn từng biến thể. Trước đây chỉ lấy «Hàng hóa» và giá vốn cấp sản phẩm → quán F&amp;B (kho chủ yếu là
    /// NVL) thấy «Giá trị tồn kho» chi nhánh gần như 0, tổng các chi nhánh lệch báo cáo Tồn kho.
    /// </summary>
    internal async Task<Dictionary<Guid, StockCatalogItem>> StockCatalogAsync(Guid storeId)
    {
        var products = await db.PosProducts.AsNoTracking()
            .Where(p => p.StoreId == storeId && p.Deleted == null && p.IsActive &&
                        (p.ProductType == PosProductType.Goods || p.ProductType == PosProductType.Material ||
                         p.ProductType == PosProductType.Topping ||
                         (p.ProductType == PosProductType.Combo && p.ComboTrackStock)))
            .Select(p => new { p.Id, p.Name, p.ProductCode, p.BaseUnitName, p.CostPrice, p.MinStockQty })
            .ToListAsync();
        var variants = (await db.PosProductVariants.AsNoTracking()
                .Where(v => v.StoreId == storeId && v.Deleted == null && v.IsActive)
                .Select(v => new { v.Id, v.ProductId, v.AttributeJson, v.CostPrice })
                .ToListAsync())
            .Where(v => !PosVariantStockHelper.IsUnitOnlyVariant(v.AttributeJson))
            .GroupBy(v => v.ProductId)
            .ToDictionary(g => g.Key, g => g.Select(v => new StockCatalogVariant(v.Id, v.CostPrice)).ToList());
        return products.ToDictionary(p => p.Id, p => new StockCatalogItem(
            p.Id, p.Name, p.ProductCode, p.BaseUnitName, p.CostPrice, p.MinStockQty, variants.GetValueOrDefault(p.Id)));
    }

    /// <summary>Tồn + giá trị từng mặt hàng của một chi nhánh (tồn âm giữ nguyên — như báo cáo Tồn kho, cần kiểm kho).</summary>
    internal static List<BranchStockValueRow> StockValueRows(
        Dictionary<Guid, StockCatalogItem> catalog, IReadOnlyDictionary<(Guid, Guid?), decimal> qty) =>
        catalog.Values.Select(p =>
        {
            var q = qty.GetValueOrDefault((p.Id, (Guid?)null));
            var value = p.Variants is { Count: > 0 } vs
                ? vs.Sum(v => qty.GetValueOrDefault((p.Id, (Guid?)v.Id)) * v.CostPrice)
                : q * p.CostPrice;
            return new BranchStockValueRow(p.Id, p.Name, p.ProductCode, p.Unit, q, p.CostPrice, p.MinStockQty, value);
        }).ToList();

    private static object Sum(List<BranchKpiDto> k)
    {
        var revenue = k.Sum(x => x.Revenue);
        var orders = k.Sum(x => x.Orders);
        var gross = k.Sum(x => x.GrossProfit);
        return new
        {
            revenue,
            orders,
            avgOrder = orders == 0 ? 0 : Math.Round(revenue / orders, 0),
            refunds = k.Sum(x => x.Refunds),
            cogs = k.Sum(x => x.Cogs),
            grossProfit = gross,
            grossMarginPct = revenue > 0 ? Math.Round(gross / revenue * 100, 1) : 0,
            otherIncome = k.Sum(x => x.OtherIncome),
            expenses = k.Sum(x => x.Expenses),
            payroll = k.Sum(x => x.Payroll),
            surchargeIncome = k.Sum(x => x.SurchargeIncome),
            deliveryFeeIncome = k.Sum(x => x.DeliveryFeeIncome),
            carrierCost = k.Sum(x => x.CarrierCost),
            depreciation = k.Sum(x => x.Depreciation),
            forfeitedDeposits = k.Sum(x => x.ForfeitedDeposits),
            netProfit = k.Sum(x => x.NetProfit),
            stockValue = k.Sum(x => x.StockValue),
            employees = k.Sum(x => x.Employees),
        };
    }
}
