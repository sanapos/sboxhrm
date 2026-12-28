using Microsoft.AspNetCore.Mvc;
using Microsoft.EntityFrameworkCore;
using ZKTecoADMS.Api.Authorization;
using ZKTecoADMS.Api.Controllers.Base;
using ZKTecoADMS.Api.Controllers.Reports;
using ZKTecoADMS.Api.Services;
using ZKTecoADMS.Application.Constants;
using ZKTecoADMS.Application.Helpers;
using ZKTecoADMS.Application.Models;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Domain.Enums;
using ZKTecoADMS.Infrastructure.Services;

namespace ZKTecoADMS.Api.Controllers;

/// <summary>
/// Số bán hàng của trang Tổng quan (SBOX HRM, SBOX POS) trong MỘT lần gọi: kỳ đang xem, kỳ so sánh, xu hướng theo ngày.
/// Trước đây app gọi báo cáo bán hàng đầy đủ 3 lần, tự chọn ngày theo đồng hồ máy và tự trừ ra tiền chưa thu.
/// </summary>
public partial class PosReportsController
{
    public sealed record PaymentRow(string PaymentMethod, decimal Total, int Count);

    static string PaymentLabel(PaymentMethodType method) => method switch
    {
        PaymentMethodType.Cash => "Tiền mặt",
        PaymentMethodType.BankTransfer => "Chuyển khoản",
        PaymentMethodType.VietQR => "VietQR",
        PaymentMethodType.Card => "Thẻ",
        PaymentMethodType.EWallet => "Ví điện tử",
        _ => "Khác",
    };

    /// <summary>
    /// Kỳ của trang Tổng quan theo ngày kinh doanh, kèm kỳ so sánh. Kỳ còn đang chạy (có hôm nay) thì kỳ so sánh dừng ở
    /// CÙNG GIỜ: 9 giờ sáng so với 9 giờ sáng hôm qua — trước đây so với trọn ngày hôm qua nên sáng nào cũng báo giảm.
    /// </summary>
    internal sealed record OverviewRange(DateTime From, DateTime To, DateTime PrevFrom, DateTime PrevTo, bool SameTime);

    internal static OverviewRange ResolveOverviewRange(string? period, DateTime businessToday)
    {
        var d = businessToday.Date;
        switch ((period ?? "").Trim().ToLowerInvariant())
        {
            case "yesterday":
                return new(d.AddDays(-1), d.AddDays(-1), d.AddDays(-2), d.AddDays(-2), false);
            case "last7":
                return new(d.AddDays(-6), d, d.AddDays(-13), d.AddDays(-7), true);
            case "last30":
                return new(d.AddDays(-29), d, d.AddDays(-59), d.AddDays(-30), true);
            case "thismonth":
            {
                var first = new DateTime(d.Year, d.Month, 1);
                var prevFirst = first.AddMonths(-1);
                var prevLast = first.AddDays(-1);
                // Tháng trước ngắn hơn (31/3 ↔ 28/2): lấy trọn tháng trước, không cắt giờ ngày cuối.
                return d.Day <= prevLast.Day
                    ? new(first, d, prevFirst, prevFirst.AddDays(d.Day - 1), true)
                    : new(first, d, prevFirst, prevLast, false);
            }
            case "lastmonth":
            {
                var first = new DateTime(d.Year, d.Month, 1);
                return new(first.AddMonths(-1), first.AddDays(-1), first.AddMonths(-2), first.AddMonths(-1).AddDays(-1), false);
            }
            default:
                return new(d, d, d.AddDays(-1), d.AddDays(-1), true);
        }
    }

    private IQueryable<PosSaleOrder> CompletedSales(Guid storeId, DateTime fromUtc, DateTime toUtc) =>
        ScopeOrdersForViewer(dbContext.PosSaleOrders.AsNoTracking()
            .Where(o => o.StoreId == storeId && o.Deleted == null && o.IsActive
                && o.Status == PosSaleOrderStatus.Completed
                && (o.SaleDate ?? o.CreatedAt) >= fromUtc
                && (o.SaleDate ?? o.CreatedAt) < toUtc));

    /// <summary>Tiền thu khi bán trong kỳ theo phương thức (phiếu thu bán hàng; đơn cũ chưa có phiếu → theo chữ ghi trên đơn).</summary>
    private async Task<List<PaymentRow>> SalePaymentsAsync(Guid storeId, DateTime fromDt, DateTime toDt, IQueryable<PosSaleOrder> orders)
    {
        var receipts = dbContext.CashTransactions.AsNoTracking().ApplyBranchScope(HttpContext.BranchContext())
            .Where(c => c.StoreId == storeId && c.Deleted == null && c.IsActive
                && c.Status == CashTransactionStatus.Completed
                && c.Type == CashTransactionType.Income
                && c.InternalNote != null
                && c.InternalNote.StartsWith(PosFinanceSyncHelper.SaleMarker)
                && c.TransactionDate >= fromDt.AddHours(7) && c.TransactionDate < toDt.AddHours(7) /* phiếu thu chi lưu giờ VN */);
        var raw = await receipts
            .GroupBy(c => c.PaymentMethod)
            .Select(g => new { Method = g.Key, Total = g.Sum(x => x.Amount), Count = g.Count() })
            .ToListAsync();
        if (!IsManager && raw.Count > 0)
        {
            // Nhân viên: cùng nguồn phiếu thu như quản lý, giới hạn đơn mình bán. Trước đây nhóm theo chữ trên đơn +
            // PaidAmount: «Tiền mặt + Chuyển khoản», «Cash», «BIDV 0123» thành các mảng riêng, đơn nhiều hình thức
            // không tách, PaidAmount lẫn tiền trả nợ về sau.
            var mine = (await orders.Select(o => o.Id).ToListAsync()).ToHashSet();
            raw = (await receipts.Select(c => new { c.PaymentMethod, c.Amount, c.InternalNote }).ToListAsync())
                .Where(c => ParseSaleOrderIdFromMarker(c.InternalNote) is Guid oid && mine.Contains(oid))
                .GroupBy(c => c.PaymentMethod)
                .Select(g => new { Method = g.Key, Total = g.Sum(x => x.Amount), Count = g.Count() })
                .ToList();
        }
        if (raw.Count > 0)
            return raw.Select(g => new PaymentRow(PaymentLabel(g.Method), g.Total, g.Count)).OrderByDescending(x => x.Total).ToList();
        return (await orders
                .GroupBy(o => o.PaymentMethod)
                .Select(g => new { Method = g.Key, Total = g.Sum(x => x.PaidAmount), Count = g.Count() })
                .ToListAsync())
            .Select(g => new PaymentRow(g.Method ?? "Khác", g.Total, g.Count))
            .OrderByDescending(x => x.Total)
            .ToList();
    }

    /// <summary>Tiền đã trả lại khách trong kỳ (phiếu chi trả hàng / hủy đơn). <paramref name="staffOrderIds"/> ≠ null: đơn mình bán.</summary>
    private async Task<decimal> SaleRefundPaidAsync(Guid storeId, DateTime fromDt, DateTime toDt, IQueryable<Guid>? staffOrderIds)
    {
        var refundCash = dbContext.CashTransactions.AsNoTracking().ApplyBranchScope(HttpContext.BranchContext())
            .Where(c => c.StoreId == storeId && c.Deleted == null && c.IsActive
                && c.Status == CashTransactionStatus.Completed
                && c.InternalNote != null
                && c.InternalNote.StartsWith(PosFinanceSyncHelper.CustomerReturnMarker)
                && c.TransactionDate >= fromDt.AddHours(7) && c.TransactionDate < toDt.AddHours(7));
        if (staffOrderIds != null)
            refundCash = refundCash.Where(c => c.SourceId != null && staffOrderIds.Contains(c.SourceId.Value));
        // Phiếu thu lại khi hủy phiếu trả của ngày đã chốt (cùng tiền tố) trừ vào tiền hoàn của ngày lập.
        return await refundCash.SumAsync(c => (decimal?)(c.Type == CashTransactionType.Expense ? c.Amount : -c.Amount)) ?? 0m;
    }

    /// <summary>Doanh thu, giá vốn, số đơn theo ngày kinh doanh; ngày không bán vẫn có dòng 0 để trục biểu đồ liên tục.</summary>
    private async Task<List<object>> SalesByBusinessDayAsync(Guid storeId, DateTime from, DateTime to, int hour)
    {
        var (fromUtc, toUtc, _, _) = ResolvePosRange(from, to, hour);
        var orders = CompletedSales(storeId, fromUtc, toUtc);
        var cogs = await PosReportMoney.CogsByOrderAsync(dbContext, storeId, orders.Select(o => o.Id));
        var byDay = (await orders.Select(o => new { o.Id, At = o.SaleDate ?? o.CreatedAt, o.Total }).ToListAsync())
            .GroupBy(o => VnTimeHelper.ResolveBusinessDate(VnTimeHelper.UtcToVn(o.At), hour).Date)
            .ToDictionary(g => g.Key, g => (Revenue: g.Sum(x => x.Total), Cogs: g.Sum(x => cogs.GetValueOrDefault(x.Id)), Count: g.Count()));
        var rows = new List<object>();
        for (var d = from.Date; d <= to.Date; d = d.AddDays(1))
        {
            var v = byDay.GetValueOrDefault(d);
            rows.Add(new { date = d.ToString("yyyy-MM-dd"), revenue = v.Revenue, cogs = v.Cogs, profit = v.Revenue - v.Cogs, count = v.Count });
        }
        return rows;
    }

    /// <summary>Tổng quan bán hàng. <paramref name="period"/>: today | yesterday | last7 | last30 | thisMonth | lastMonth.</summary>
    [HttpGet("sales/overview")]
    [RequireModulePermission("PosSalesReport", ModulePermissionAction.View)]
    [MaskCostData("totalCogs", "totalProfit")]
    public async Task<ActionResult<AppResponse<object>>> GetSalesOverview([FromQuery] string? period = null)
    {
        var storeId = RequiredStoreId;
        var hour = await ResolveReportDayStartHourAsync(storeId, null);
        var nowUtc = DateTime.UtcNow;
        var bizToday = VnTimeHelper.ResolveBusinessDate(VnTimeHelper.UtcToVn(nowUtc), hour).Date;
        var range = ResolveOverviewRange(period, bizToday);
        var (fromUtc, toUtc, _, _) = ResolvePosRange(range.From, range.To, hour);
        var (prevFromUtc, prevToUtc, _, _) = ResolvePosRange(range.PrevFrom, range.PrevTo, hour);
        if (range.SameTime)
        {
            var (todayFromUtc, _, _, _) = ResolvePosRange(bizToday, bizToday, hour);
            var (lastDayFromUtc, _, _, _) = ResolvePosRange(range.PrevTo, range.PrevTo, hour);
            var cut = lastDayFromUtc + (nowUtc - todayFromUtc);
            if (cut < prevToUtc) prevToUtc = cut;
        }

        var orders = CompletedSales(storeId, fromUtc, toUtc);
        var orderIds = orders.Select(o => o.Id);
        var totals = await OrderTotalsAsync(orders);
        var cogs = await PosReportMoney.CogsTotalAsync(dbContext, storeId, orderIds);
        var byPayment = await SalePaymentsAsync(storeId, fromUtc, toUtc, orders);
        var staffAllOrderIds = IsManager ? null : ScopeOrdersForViewer(
            dbContext.PosSaleOrders.AsNoTracking().IgnoreQueryFilters().Where(o => o.StoreId == storeId)).Select(o => o.Id);
        var refundPaid = await SaleRefundPaidAsync(storeId, fromUtc, toUtc, staffAllOrderIds);
        // Khách còn nợ tính TỪNG đơn (hàng + VAT + phụ thu + phí giao − đã trả), như SBOX BOSS. Trước đây app lấy tổng doanh
        // thu − tổng đã thu: đơn trả hàng (thu 300k, còn 200k) che mất đơn nợ 100k, phí giao và phụ thu không được tính.
        var unpaidOrders = orders.Select(o => o.Total + (o.VatAmount > 0 ? o.VatAmount : 0) + (o.SurchargeAmount > 0 ? o.SurchargeAmount : 0)
                + (o.DeliveryFee > 0 ? o.DeliveryFee : 0) - o.PaidAmount)
            .Where(x => x > 0);
        var unpaid = await unpaidOrders.SumAsync(x => (decimal?)x) ?? 0m;
        var unpaidCount = await unpaidOrders.CountAsync();

        var prev = CompletedSales(storeId, prevFromUtc, prevToUtc);
        var prevTotals = await OrderTotalsAsync(prev);
        var prevCogs = await PosReportMoney.CogsTotalAsync(dbContext, storeId, prev.Select(o => o.Id));
        var prevPaid = (await SalePaymentsAsync(storeId, prevFromUtc, prevToUtc, prev)).Sum(x => x.Total);

        var topProducts = (await PosReportMoney.ProductSalesAsync(dbContext, storeId, orderIds))
            .Take(20)
            .Select(x => new { productId = x.ProductId, productName = x.ProductName, qty = x.Qty, revenue = x.Revenue })
            .ToList();
        var sellers = await orders
            .GroupBy(o => new { o.SoldBy, o.SoldByEmployeeId })
            .Select(g => new
            {
                soldBy = g.Key.SoldBy, employeeId = g.Key.SoldByEmployeeId, revenue = g.Sum(x => x.Total), orderCount = g.Count(),
            })
            .OrderByDescending(x => x.revenue)
            .Take(200)
            .ToListAsync();
        var names = await SellerDisplayNamesAsync(sellers.Select(x => x.employeeId), sellers.Select(x => x.soldBy));

        // Kỳ một ngày: vẽ 7 ngày gần nhất cho có hình so sánh.
        var oneDay = range.From == range.To;
        var days = oneDay
            ? await SalesByBusinessDayAsync(storeId, bizToday.AddDays(-6), bizToday, hour)
            : await SalesByBusinessDayAsync(storeId, range.From, range.To, hour);

        return Ok(AppResponse<object>.Success(new
        {
            businessDate = bizToday.ToString("yyyy-MM-dd"),
            dayStartHour = hour,
            from = range.From.ToString("yyyy-MM-dd"),
            to = range.To.ToString("yyyy-MM-dd"),
            prevFrom = range.PrevFrom.ToString("yyyy-MM-dd"),
            prevTo = range.PrevTo.ToString("yyyy-MM-dd"),
            sameTime = range.SameTime,
            generatedAt = DateTime.SpecifyKind(nowUtc, DateTimeKind.Utc),
            current = new
            {
                totalRevenue = totals.Revenue,
                totalVat = totals.Vat,
                totalPaid = byPayment.Sum(x => x.Total),
                totalCogs = cogs,
                totalProfit = totals.Revenue - cogs,
                orderCount = totals.Count,
                refundPaid,
                unpaid,
                unpaidCount,
                byPayment,
                topProducts,
                topEmployees = sellers.Select(x => new
                {
                    x.soldBy, x.employeeId, displayName = SellerDisplayName(names, x.employeeId, x.soldBy), x.revenue, x.orderCount,
                }).ToList(),
            },
            previous = new
            {
                totalRevenue = prevTotals.Revenue,
                totalPaid = prevPaid,
                totalCogs = prevCogs,
                totalProfit = prevTotals.Revenue - prevCogs,
                orderCount = prevTotals.Count,
            },
            days,
        }));
    }
}
