using ClosedXML.Excel;
using Microsoft.AspNetCore.Authorization;
using Microsoft.AspNetCore.Mvc;
using Microsoft.EntityFrameworkCore;
using ZKTecoADMS.Api.Authorization;
using ZKTecoADMS.Api.Controllers.Base;
using ZKTecoADMS.Api.Controllers.Reports;
using ZKTecoADMS.Application.Constants;
using ZKTecoADMS.Application.Helpers;
using ZKTecoADMS.Application.Interfaces;
using ZKTecoADMS.Application.Models;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Domain.Enums;
using ZKTecoADMS.Infrastructure;
using ZKTecoADMS.Infrastructure.Services;

namespace ZKTecoADMS.Api.Controllers;

[ApiController]
[Route("api/pos/reports")]
[Authorize]
public partial class PosReportsController(
    ZKTecoDbContext dbContext,
    IModulePermissionService modulePermissionService) : AuthenticatedControllerBase
{
    [HttpGet("sales/summary")]
    [RequireModulePermission("PosSalesReport", ModulePermissionAction.View)]
    // Thu ngân / NV không có quyền «Xem giá vốn & lợi nhuận»: bỏ giá vốn, lãi (Tổng quan, báo cáo bán hàng).
    [MaskCostData("totalCogs", "totalProfit", "profitMarginPct")]
    public async Task<ActionResult<AppResponse<object>>> GetSalesSummary(
        [FromQuery] DateTime? from,
        [FromQuery] DateTime? to,
        [FromQuery] int? dayStartHour = null)
    {
        var storeId = RequiredStoreId;
        var hour = await ResolveReportDayStartHourAsync(storeId, dayStartHour);
        var (fromDt, toDt, fromVn, toVnEx) = ResolvePosRange(from, to, hour, defaultLookbackDays: 30);

        // Ngày doanh thu = SaleDate ?? CreatedAt; cửa sổ UTC+7 (+ ngày qua đêm nếu hour>0).
        var orders = ScopeOrdersForViewer(dbContext.PosSaleOrders.AsNoTracking()
            .Where(o => o.StoreId == storeId && o.Deleted == null && o.IsActive &&
                        o.Status == PosSaleOrderStatus.Completed &&
                        (o.SaleDate ?? o.CreatedAt) >= fromDt &&
                        (o.SaleDate ?? o.CreatedAt) < toDt));

        // Mã đơn của kỳ là truy vấn con (IN (SELECT …)) — kỳ 1 năm không nạp ~100 nghìn mã rồi gửi lại thành mảng.
        var orderIds = orders.Select(o => o.Id);
        var totals = await OrderTotalsAsync(orders);
        var totalRevenue = totals.Revenue;
        var totalVat = totals.Vat;
        var totalPaid = totals.Paid;
        // Giảm giá = giảm từng dòng + giảm cả đơn + voucher + đổi điểm (doanh thu đã trừ đủ các khoản này).
        var totalDiscount = totals.Discount
            + await dbContext.PosSaleOrderLines.AsNoTracking()
                .Where(l => orderIds.Contains(l.SaleOrderId) && l.Deleted == null)
                .SumAsync(l => l.DiscountAmount);
        var orderCount = totals.Count;
        // Nhân viên: hàng trả TRONG KỲ của MỌI đơn mình bán (kể cả đơn bán kỳ trước / đã xóa) — như tổng kết cuối ngày.
        // Trước đây chỉ đơn bán trong kỳ: bán 18/12, khách trả 20/12 → báo cáo 20/12 của nhân viên không có tiền trả.
        var staffAllOrderIds = IsManager ? null : ScopeOrdersForViewer(
            dbContext.PosSaleOrders.AsNoTracking().IgnoreQueryFilters().Where(o => o.StoreId == storeId)).Select(o => o.Id);
        var totalRefund = await PosSaleReturnLedger.SumRefundsByReturnDateAsync(
            dbContext, storeId, fromDt, toDt, IsManager ? BranchRefundOrderIds(storeId) : staffAllOrderIds);
        var totalRevenueInclVat = totalRevenue + totalVat;

        var byPaymentRaw = await dbContext.CashTransactions.AsNoTracking().ApplyBranchScope(HttpContext.BranchContext())
            .Where(c => c.StoreId == storeId && c.Deleted == null && c.IsActive
                && c.Status == CashTransactionStatus.Completed
                && c.Type == CashTransactionType.Income
                && c.InternalNote != null
                && c.InternalNote.StartsWith(PosFinanceSyncHelper.SaleMarker)
                && c.TransactionDate >= fromDt.AddHours(7) && c.TransactionDate < toDt.AddHours(7) /* phiếu thu chi lưu giờ VN */)
            .GroupBy(c => c.PaymentMethod)
            .Select(g => new { Method = g.Key, total = g.Sum(x => x.Amount), count = g.Count() })
            .ToListAsync();

        static string PayLabel(PaymentMethodType method) => method switch
        {
            PaymentMethodType.Cash => "Tiền mặt",
            PaymentMethodType.BankTransfer => "Chuyển khoản",
            PaymentMethodType.VietQR => "VietQR",
            PaymentMethodType.Card => "Thẻ",
            PaymentMethodType.EWallet => "Ví điện tử",
            _ => "Khác",
        };

        if (!IsManager && byPaymentRaw.Count > 0)
        {
            // Nhân viên: cùng nguồn phiếu thu như quản lý, giới hạn đơn mình bán. Trước đây nhóm theo chữ trên đơn +
            // PaidAmount: «Tiền mặt + Chuyển khoản», «Cash», «BIDV 0123» thành các mảng riêng, đơn nhiều hình thức
            // không tách, PaidAmount lẫn tiền trả nợ về sau.
            var mine = (await orderIds.ToListAsync()).ToHashSet();
            byPaymentRaw = (await dbContext.CashTransactions.AsNoTracking().ApplyBranchScope(HttpContext.BranchContext())
                    .Where(c => c.StoreId == storeId && c.Deleted == null && c.IsActive
                        && c.Status == CashTransactionStatus.Completed
                        && c.Type == CashTransactionType.Income
                        && c.InternalNote != null
                        && c.InternalNote.StartsWith(PosFinanceSyncHelper.SaleMarker)
                        && c.TransactionDate >= fromDt.AddHours(7) && c.TransactionDate < toDt.AddHours(7))
                    .Select(c => new { c.PaymentMethod, c.Amount, c.InternalNote })
                    .ToListAsync())
                .Where(c => ParseSaleOrderIdFromMarker(c.InternalNote) is Guid oid && mine.Contains(oid))
                .GroupBy(c => c.PaymentMethod)
                .Select(g => new { Method = g.Key, total = g.Sum(x => x.Amount), count = g.Count() })
                .ToList();
        }

        object byPayment;
        if (byPaymentRaw.Count > 0)
        {
            byPayment = byPaymentRaw
                .Select(g => new { paymentMethod = PayLabel(g.Method), g.total, g.count })
                .OrderByDescending(x => x.total)
                .ToList();
            // «Đã thu» = tiền thu khi bán trong kỳ — cùng nguồn với biểu đồ PTTT.
            // PaidAmount của đơn cộng dồn cả tiền khách trả nợ về sau (kể cả ngày khác) và giảm khi
            // trả hàng → trước đây thẻ «Đã thu» lệch tổng các phương thức và tự đổi khi khách trả nợ.
            totalPaid = byPaymentRaw.Sum(g => g.total);
        }
        else
        {
            var byPaymentRows = await orders
                .GroupBy(o => o.PaymentMethod)
                .Select(g => new { paymentMethod = g.Key ?? "Khác", total = g.Sum(x => x.PaidAmount), count = g.Count() })
                .OrderByDescending(x => x.total)
                .ToListAsync();
            byPayment = byPaymentRows;
            totalPaid = byPaymentRows.Sum(x => x.total);
        }

        // Đối chiếu sổ quỹ: «Đã thu» chỉ tính tiền thu khi bán, nên phải cộng thu nợ và trừ hoàn trả mới ra số trong quỹ.
        var debtCollected = !IsManager ? 0m : await dbContext.CashTransactions.AsNoTracking().ApplyBranchScope(HttpContext.BranchContext())
            .Where(c => c.StoreId == storeId && c.Deleted == null && c.IsActive
                && c.Status == CashTransactionStatus.Completed
                && c.InternalNote != null
                && c.InternalNote.StartsWith(PosFinanceSyncHelper.CustomerPaymentMarker)
                && c.TransactionDate >= fromDt.AddHours(7) && c.TransactionDate < toDt.AddHours(7))
            // Phiếu chi «hủy thu nợ» (hủy phiếu thu của ngày đã chốt) cùng tiền tố → trừ, như báo cáo cuối ngày. Trước
            // đây chỉ cộng phiếu thu: «Thực nhận» thừa đúng số đã hủy, hai báo cáo lệch nhau.
            .SumAsync(c => (decimal?)(c.Type == CashTransactionType.Income ? c.Amount : -c.Amount)) ?? 0m;

        var codCollected = !IsManager ? 0m : await SumCodRemittedAsync(storeId, fromDt, toDt, null);

        // «Thực nhận» trừ TIỀN ĐÃ TRẢ LẠI KHÁCH (phiếu chi trả hàng / hủy đơn trong kỳ) — cùng nguồn phiếu với «Đã thu».
        // totalRefund là giá trị hàng trả: gồm phần cấn trừ nợ (khách không nhận tiền), thiếu VAT, thiếu hoàn khi hủy
        // đơn → «Thực nhận» lệch sổ quỹ (vd đơn nợ 100k trả lại toàn bộ: không ai trả tiền mà vẫn trừ 100k).
        // Nhân viên: tiền thật đã trả lại khách của các đơn mình bán (phiếu gắn đơn qua SourceId) — trước đây lấy giá trị
        // hàng trả: đơn nợ 100k trả hết (không ai nhận tiền) vẫn trừ 100k khỏi «Thực nhận».
        var refundCash = dbContext.CashTransactions.AsNoTracking().ApplyBranchScope(HttpContext.BranchContext())
            .Where(c => c.StoreId == storeId && c.Deleted == null && c.IsActive
                && c.Status == CashTransactionStatus.Completed
                && c.InternalNote != null
                && c.InternalNote.StartsWith(PosFinanceSyncHelper.CustomerReturnMarker)
                && c.TransactionDate >= fromDt.AddHours(7) && c.TransactionDate < toDt.AddHours(7));
        if (staffAllOrderIds != null)
            refundCash = refundCash.Where(c => c.SourceId != null && staffAllOrderIds.Contains(c.SourceId.Value));
        var refundPaid = await refundCash
            // Phiếu thu lại khi hủy phiếu trả của ngày đã chốt (cùng tiền tố) trừ vào tiền hoàn của ngày lập.
            .SumAsync(c => (decimal?)(c.Type == CashTransactionType.Expense ? c.Amount : -c.Amount)) ?? 0m;

        var topProducts = (await PosReportMoney.ProductSalesAsync(dbContext, storeId, orderIds))
            .Take(20)
            .Select(x => new
            {
                productId = x.ProductId,
                productName = x.ProductName,
                qty = x.Qty,
                revenue = x.Revenue,
            })
            .ToList();

        // Giá vốn thuần: đã trừ hàng khách trả, gồm giá vốn món dịch vụ.
        var cogsByOrder = await PosReportMoney.CogsByOrderAsync(dbContext, storeId, orderIds);
        var totalCogs = cogsByOrder.Values.Sum();

        // Cột ngày = NGÀY KINH DOANH VN: giờ bán (UTC trong DB) → giờ VN → lùi theo giờ cắt qua đêm.
        // Trước đây gom theo ngày UTC → đơn 00:00–06:59 sáng (và phần qua đêm) rơi sang cột ngày hôm trước.
        var orderRows = (await orders
                .Select(o => new { o.Id, BizAt = o.SaleDate ?? o.CreatedAt, o.Total })
                .ToListAsync())
            .Select(o => new { o.Id, o.BizAt, o.Total, BizDate = VnTimeHelper.ResolveBusinessDate(VnTimeHelper.UtcToVn(o.BizAt), hour) })
            .ToList();

        var byDay = orderRows
            .GroupBy(o => o.BizDate)
            .Select(g => new { date = g.Key, total = g.Sum(x => x.Total), count = g.Count() })
            .OrderBy(x => x.date)
            .ToList();

        var profitByDay = orderRows
            .GroupBy(o => o.BizDate)
            .Select(g =>
            {
                var revenue = g.Sum(x => x.Total);
                var cogs = g.Sum(x => cogsByOrder.GetValueOrDefault(x.Id));
                return new
                {
                    date = g.Key,
                    revenue,
                    cogs,
                    profit = revenue - cogs,
                    count = g.Count(),
                };
            })
            .OrderBy(x => x.date)
            .ToList();

        var topEmployeesRaw = await orders
            .GroupBy(o => new { o.SoldBy, o.SoldByEmployeeId })
            .Select(g => new
            {
                soldBy = g.Key.SoldBy,
                employeeId = g.Key.SoldByEmployeeId,
                revenue = g.Sum(x => x.Total),
                orderCount = g.Count(),
            })
            .OrderByDescending(x => x.revenue)
            .Take(200)
            .ToListAsync();
        var sellerNames = await SellerDisplayNamesAsync(
            topEmployeesRaw.Select(x => x.employeeId), topEmployeesRaw.Select(x => x.soldBy));
        // displayName: tên nhân viên / họ tên tài khoản cho đơn ghi SoldBy = email (chủ cửa hàng…).
        var topEmployees = topEmployeesRaw.Select(x => new
        {
            x.soldBy,
            x.employeeId,
            displayName = SellerDisplayName(sellerNames, x.employeeId, x.soldBy),
            x.revenue,
            x.orderCount,
        }).ToList();

        var storeName = await dbContext.Stores.AsNoTracking()
            .Where(s => s.Id == storeId)
            .Select(s => s.Name)
            .FirstOrDefaultAsync();

        // Lọc chi nhánh theo bàn / phòng của lịch đặt — trước đây không lọc → xem một chi nhánh vẫn ra cọc cả cửa hàng.
        var reservations = await ScopeReservationsByBranch(dbContext.PosResourceReservations.AsNoTracking()
            .Where(x => x.StoreId == storeId
                && x.ReservedAt >= fromDt && x.ReservedAt < toDt))
            .Select(x => new { x.Status, x.DepositPaid, x.DepositStatus, x.Deleted })
            .ToListAsync();
        var reservationBookedCount = reservations.Count(x =>
            x.Deleted == null && x.Status == PosResourceReservationStatus.Booked);
        var reservationDepositHeld = reservations
            .Where(x => x.Deleted == null && x.DepositStatus == PosReservationDepositStatus.Held)
            .Sum(x => x.DepositPaid);
        var reservationDepositApplied = reservations
            .Where(x => x.DepositStatus == PosReservationDepositStatus.Applied)
            .Sum(x => x.DepositPaid);
        var reservationDepositForfeited = reservations
            .Where(x => x.DepositStatus == PosReservationDepositStatus.Forfeited)
            .Sum(x => x.DepositPaid);
        var reservationDepositRefunded = reservations
            .Where(x => x.DepositStatus == PosReservationDepositStatus.Refunded)
            .Sum(x => x.DepositPaid);

        var depositCash = await dbContext.CashTransactions.AsNoTracking().ApplyBranchScope(HttpContext.BranchContext())
            .Where(c => c.StoreId == storeId && c.Deleted == null && c.IsActive
                && c.Status == CashTransactionStatus.Completed
                && c.InternalNote != null
                && c.TransactionDate >= fromDt.AddHours(7) && c.TransactionDate < toDt.AddHours(7) /* phiếu thu chi lưu giờ VN */
                && (c.InternalNote.StartsWith(PosFinanceSyncHelper.ReservationDepositMarker)
                    || c.InternalNote.StartsWith(PosFinanceSyncHelper.ReservationDepositRefundMarker)))
            .Select(c => new { c.Type, c.Amount, c.PaymentMethod, c.InternalNote })
            .ToListAsync();
        var reservationDepositCollected = depositCash
            .Where(c => c.Type == CashTransactionType.Income
                && (c.InternalNote ?? "").StartsWith(PosFinanceSyncHelper.ReservationDepositMarker))
            .Sum(c => c.Amount);
        var reservationDepositRefundedCash = depositCash
            .Where(c => c.Type == CashTransactionType.Expense
                && (c.InternalNote ?? "").StartsWith(PosFinanceSyncHelper.ReservationDepositRefundMarker))
            .Sum(c => c.Amount);
        var reservationDepositByPayment = depositCash
            .Where(c => c.Type == CashTransactionType.Income
                && (c.InternalNote ?? "").StartsWith(PosFinanceSyncHelper.ReservationDepositMarker))
            .GroupBy(c => c.PaymentMethod)
            .Select(g => new { paymentMethod = PayLabel(g.Key), total = g.Sum(x => x.Amount), count = g.Count() })
            .OrderByDescending(x => x.total)
            .ToList();

        return Ok(AppResponse<object>.Success(new
        {
            from = fromVn.Date,
            to = toVnEx.AddDays(-1).Date,
            dayStartHour = hour,
            overnight = hour > 0,
            storeName,
            totalRevenue,
            totalVat,
            totalRevenueInclVat,
            totalRefund,
            totalPaid,
            debtCollected,
            codCollected,
            refundPaid,
            netReceived = totalPaid + debtCollected + codCollected - refundPaid,
            totalDiscount,
            totalCogs,
            totalProfit = totalRevenue - totalCogs,
            profitMarginPct = totalRevenue > 0
                ? Math.Round((totalRevenue - totalCogs) / totalRevenue * 100, 1)
                : 0m,
            orderCount,
            reservationBookedCount,
            reservationDepositHeld,
            reservationDepositApplied,
            reservationDepositForfeited,
            reservationDepositRefunded,
            reservationDepositCollected,
            reservationDepositRefundedCash,
            reservationDepositByPayment,
            byPayment,
            byDay,
            profitByDay,
            topProducts,
            topEmployees,
        }));
    }

    [HttpGet("sales/orders")]
    [RequireModulePermission("PosSalesReport", ModulePermissionAction.View)]
    public async Task<ActionResult<AppResponse<object>>> GetSalesOrders(
        [FromQuery] DateTime? from,
        [FromQuery] DateTime? to,
        [FromQuery] int page = 1,
        [FromQuery] int pageSize = 50,
        [FromQuery] int? dayStartHour = null,
        [FromQuery] Guid? productId = null,
        [FromQuery] string? soldBy = null,
        [FromQuery] string? paymentMethod = null,
        [FromQuery] Guid? customerId = null,
        [FromQuery] string? voucherCode = null,
        [FromQuery] bool? hasVoucher = null,
        [FromQuery] string? staffKey = null)
    {
        var storeId = RequiredStoreId;
        page = Math.Max(page, 1);
        pageSize = Math.Clamp(pageSize, 1, 200);
        var hour = await ResolveReportDayStartHourAsync(storeId, dayStartHour);
        DateTime? fromDt = null;
        DateTime? toDt = null;
        if (from.HasValue || to.HasValue)
        {
            var range = ResolvePosRange(from, to, hour);
            fromDt = range.fromUtc;
            toDt = range.toUtcExclusive;
        }

        // Lọc theo nhóm PTTT (Tiền mặt / Chuyển khoản…): tổng nhóm ở cuối ngày gồm cả phiếu thu còn hiệu lực của đơn
        // bị hủy ở ngày sau (tiền thật đã vào két). Trước đây danh sách chỉ lấy đơn Hoàn thành → bấm «Tiền mặt» thiếu
        // các đơn đó, cộng không ra tổng → giờ lấy cả đơn đã hủy còn phiếu thu hoàn tất (lọc ở dưới).
        var bucketDrill = !string.Equals(paymentMethod?.Trim(), "Công nợ", StringComparison.OrdinalIgnoreCase)
                          && OrderListBucketMethods(paymentMethod) != null;
        var query = ScopeOrdersForViewer(dbContext.PosSaleOrders.AsNoTracking()
            .Where(o => o.StoreId == storeId && o.Deleted == null && o.IsActive
                        && (o.Status == PosSaleOrderStatus.Completed
                            || (bucketDrill && o.Status == PosSaleOrderStatus.Cancelled))));
        if (fromDt.HasValue) query = query.Where(o => (o.SaleDate ?? o.CreatedAt) >= fromDt);
        if (toDt.HasValue) query = query.Where(o => (o.SaleDate ?? o.CreatedAt) < toDt);
        if (productId.HasValue)
        {
            var saleIds = dbContext.PosSaleOrderLines.AsNoTracking()
                .Where(l => l.StoreId == storeId && l.Deleted == null &&
                            l.ProductId == productId.Value)
                .Select(l => l.SaleOrderId);
            query = query.Where(o => saleIds.Contains(o.Id));
        }
        if (!string.IsNullOrWhiteSpace(staffKey))
            query = ApplyStaffKey(query, staffKey);
        else if (!string.IsNullOrWhiteSpace(soldBy))
            query = query.Where(o => o.SoldBy != null && o.SoldBy.Contains(soldBy.Trim()));
        // «Công nợ» không phải phương thức lưu trên đơn — lọc đơn còn nợ (thu chưa đủ).
        if (string.Equals(paymentMethod?.Trim(), "Công nợ", StringComparison.OrdinalIgnoreCase))
            query = query.Where(o => o.Status == PosSaleOrderStatus.Completed &&
                                     o.PaidAmount + 0.5m < o.Total + o.VatAmount + o.SurchargeAmount + o.DeliveryFee);
        else if (OrderListBucketMethods(paymentMethod) is { } bucket)
        {
            // Nhãn nhóm của báo cáo PTTT / cuối ngày («Tiền mặt», «Chuyển khoản», «Ví điện tử»…): tổng của nhóm tính
            // theo phiếu thu bán hàng → danh sách cũng lọc theo phiếu thu. Trước đây lọc chữ trên đơn: «Ví điện tử»
            // ra 0 đơn dù có đơn MoMo, «Chuyển khoản» thiếu đơn Tingee / «BIDV 0123…», «Tiền mặt» lẫn đơn
            // «Tiền mặt + Chuyển khoản». Đơn không có phiếu thu (dữ liệu cũ) vẫn lọc theo chữ như trước.
            var label = paymentMethod!.Trim();
            // Nối phiếu ↔ đơn bằng SourceId (có chỉ mục, phiếu cũ đã gắn bù). Trước đây so đầu chuỗi ghi chú ghép từ mã
            // đơn → không chỉ mục nào dùng được, mỗi đơn dò lại phiếu của cả cửa hàng (200.000 đơn: 3,4 giây).
            var income = dbContext.CashTransactions.AsNoTracking()
                .Where(c => c.StoreId == storeId && c.Deleted == null && c.IsActive
                            && c.Type == CashTransactionType.Income);
            var receipts = income.Where(c => c.SourceType == ZKTecoADMS.Application.Services.CashSources.PosSale);
            // Phiếu chưa gắn đơn gốc (bình thường không có): đọc mã đơn từ ghi chú như trước.
            var loose = (await income.Where(c => c.SourceId == null
                        && (c.SourceType == null || c.SourceType == ZKTecoADMS.Application.Services.CashSources.Manual)
                        && c.InternalNote != null && c.InternalNote.StartsWith(PosFinanceSyncHelper.SaleMarker))
                    .Select(c => new { c.InternalNote, c.PaymentMethod, c.Status }).ToListAsync())
                .Select(c => (Id: Guid.TryParse(c.InternalNote![PosFinanceSyncHelper.SaleMarker.Length..].Split('|')[0], out var g) ? g : Guid.Empty,
                    InBucket: bucket.Contains(c.PaymentMethod), Done: c.Status == CashTransactionStatus.Completed))
                .Where(c => c.Id != Guid.Empty)
                .ToList();
            var looseAll = loose.Select(c => c.Id).Distinct().ToList();
            var looseIn = loose.Where(c => c.InBucket).Select(c => c.Id).Distinct().ToList();
            var looseDone = loose.Where(c => c.InBucket && c.Done).Select(c => c.Id).Distinct().ToList();
            if (loose.Count == 0)
                query = query.Where(o =>
                    receipts.Any(c => c.SourceId == o.Id
                                      && bucket.Contains(c.PaymentMethod)
                                      // Đơn đã hủy: chỉ khi phiếu thu còn hoàn tất (hủy cùng ngày thì phiếu đã hủy theo).
                                      && (o.Status == PosSaleOrderStatus.Completed || c.Status == CashTransactionStatus.Completed))
                    || (o.Status == PosSaleOrderStatus.Completed
                        && !receipts.Any(c => c.SourceId == o.Id)
                        && o.PaymentMethod != null && o.PaymentMethod.Contains(label)));
            else query = query.Where(o =>
                receipts.Any(c => c.SourceId == o.Id
                                  && bucket.Contains(c.PaymentMethod)
                                  && (o.Status == PosSaleOrderStatus.Completed || c.Status == CashTransactionStatus.Completed))
                || looseDone.Contains(o.Id)
                || (o.Status == PosSaleOrderStatus.Completed && looseIn.Contains(o.Id))
                || (o.Status == PosSaleOrderStatus.Completed
                    && !receipts.Any(c => c.SourceId == o.Id) && !looseAll.Contains(o.Id)
                    && o.PaymentMethod != null && o.PaymentMethod.Contains(label)));
        }
        else if (!string.IsNullOrWhiteSpace(paymentMethod))
            query = query.Where(o => o.PaymentMethod != null &&
                                     o.PaymentMethod.Contains(paymentMethod.Trim()));
        if (customerId.HasValue)
            query = query.Where(o => o.CustomerId == customerId);
        if (!string.IsNullOrWhiteSpace(voucherCode))
            query = query.Where(o => o.VoucherCode != null &&
                                     o.VoucherCode.Contains(voucherCode.Trim()));
        if (hasVoucher == true)
            query = query.Where(o => o.VoucherCode != null && o.VoucherCode != "");

        var total = await query.CountAsync();
        var rawItems = await query
            .OrderByDescending(o => o.SaleDate ?? o.CreatedAt)
            .Skip((page - 1) * pageSize)
            .Take(pageSize)
            .Select(o => new
            {
                o.Id,
                o.OrderNo,
                Status = o.Status.ToString(),
                o.SubTotal,
                o.Discount,
                o.Total,
                o.VatAmount,
                o.PaidAmount,
                o.PaymentMethod,
                o.CustomerName,
                o.CreatedAt,
                o.SaleDate,
                o.CreatedBy,
                o.SoldBy,
                o.SoldByEmployeeId,
                o.VoucherCode,
                LineCount = o.Lines.Count,
            })
            .ToListAsync();
        // soldByName: tên hiển thị (họ tên tài khoản thay email); soldBy giữ nguyên.
        var sellerNames = await SellerDisplayNamesAsync(
            rawItems.Select(o => o.SoldByEmployeeId), rawItems.Select(o => o.SoldBy));

        var items = rawItems.Select(o =>
        {
            var saleAt = o.SaleDate ?? o.CreatedAt;
            var closedOff = o.Status == nameof(PosSaleOrderStatus.Completed)
                && PosSaleStockHelper.IsClosedOffDay(o.OrderNo, o.CreatedAt, saleAt);
            return new
            {
                o.Id,
                o.OrderNo,
                o.Status,
                o.SubTotal,
                o.Discount,
                o.Total,
                o.VatAmount,
                o.PaidAmount,
                o.PaymentMethod,
                o.CustomerName,
                o.CreatedAt,
                o.SaleDate,
                o.CreatedBy,
                o.SoldBy,
                soldByName = SellerDisplayName(sellerNames, o.SoldByEmployeeId, o.SoldBy),
                o.VoucherCode,
                o.LineCount,
                closedOffDay = closedOff,
            };
        }).ToList();

        return Ok(AppResponse<object>.Success(new { total, page, pageSize, items }));
    }

    /// <summary>Khóa cột file Excel doanh thu (tham số <c>columns</c>, theo thứ tự muốn xuất).</summary>
    internal static readonly string[] SalesExcelColumnKeys =
    [
        "stt", "orderNo", "date", "customer", "subTotal", "discount", "total", "vat", "grandTotal",
        "paid", "paymentMethod", "status", "soldBy", "createdBy", "voucher", "note",
    ];

    /// <summary>Khóa cột file Excel tồn kho (tham số <c>columns</c>).</summary>
    internal static readonly string[] StockExcelColumnKeys =
    [
        "stt", "productCode", "barcode", "name", "category", "unit", "onHand",
        "minStock", "maxStock", "costPrice", "stockValue", "status",
    ];

    /// <summary>
    /// Cột xuất theo yêu cầu: nhận «a,b,c» hoặc lặp tham số (columns=a&amp;columns=b), không phân biệt hoa thường,
    /// bỏ khóa lạ / trùng; trống hoặc không có khóa hợp lệ → đủ cột mặc định (như cũ).
    /// </summary>
    internal static List<string> ResolveExcelColumns(IEnumerable<string?>? requested, IReadOnlyList<string> known)
    {
        var map = known.ToDictionary(k => k, k => k, StringComparer.OrdinalIgnoreCase);
        var picked = new List<string>();
        foreach (var raw in requested ?? [])
            foreach (var part in (raw ?? "").Split(',', ';'))
                if (map.TryGetValue(part.Trim(), out var key) && !picked.Contains(key))
                    picked.Add(key);
        return picked.Count > 0 ? picked : known.ToList();
    }

    /// <summary>Một cột Excel: tiêu đề, giá trị từng dòng, giá trị dòng tổng (null = để trống).</summary>
    internal sealed record ExcelCol<T>(string Header, Func<T, XLCellValue> Value, Func<IReadOnlyList<T>, XLCellValue?>? Total = null);

    /// <summary>Ghi bảng theo danh sách cột đã chọn; có dòng TỔNG CỘNG khi có dòng và ít nhất một cột có tổng.</summary>
    internal static void WriteExcelTable<T>(
        IXLWorksheet ws, ReportExcelMeta meta, IReadOnlyList<ExcelCol<T>> cols, IReadOnlyList<T> rows)
    {
        var headers = cols.Select(c => c.Header).ToArray();
        var (headerRow, dataStartRow) = ReportExcelLayout.ApplyMeta(ws, meta, headers.Length);
        ReportExcelLayout.ApplyHeaderRow(ws, headerRow, headers);
        var row = dataStartRow;
        foreach (var r in rows)
        {
            for (var c = 0; c < cols.Count; c++)
                ws.Cell(row, c + 1).Value = cols[c].Value(r);
            row++;
        }
        if (rows.Count > 0 && cols.Any(c => c.Total != null))
        {
            var labelAt = -1;
            for (var c = 0; c < cols.Count; c++)
            {
                var t = cols[c].Total?.Invoke(rows);
                if (t is { } v) ws.Cell(row, c + 1).Value = v;
                else if (labelAt < 0) labelAt = c;
            }
            // Nhãn ở cột đầu tiên không có tổng (thường là STT / mã); mọi cột đều có tổng thì không ghi nhãn.
            if (labelAt >= 0) ws.Cell(row, labelAt + 1).Value = "TỔNG CỘNG";
            ws.Range(row, 1, row, cols.Count).Style.Font.Bold = true;
        }
        ReportExcelLayout.FinishSheet(ws, headerRow);
    }

    private sealed record SalesExcelRow(
        Guid Id, string OrderNo, DateTime SaleAt, DateTime CreatedAt, string? CustomerName,
        decimal SubTotal, decimal BillDiscount, decimal Total, decimal VatAmount, decimal Extra,
        decimal PaidAmount, string? PaymentMethod, PosSaleOrderStatus Status, string? SoldBy,
        Guid? SoldByEmployeeId, string? CreatedBy, string? VoucherCode);

    [HttpGet("sales/export/excel")]
    [RequireModulePermission("PosSalesReport", ModulePermissionAction.Export)]
    public async Task<IActionResult> ExportSalesExcel(
        [FromQuery] DateTime? from,
        [FromQuery] DateTime? to,
        [FromQuery] int? dayStartHour = null,
        [FromQuery] string[]? columns = null)
    {
        var storeId = RequiredStoreId;
        var hour = await ResolveReportDayStartHourAsync(storeId, dayStartHour);
        var (fromDt, toDt, fromVn, toVnEx) = ResolvePosRange(from, to, hour, defaultLookbackDays: 30);

        var orderQuery = ScopeOrdersForViewer(dbContext.PosSaleOrders.AsNoTracking()
            .Where(o => o.StoreId == storeId && o.Deleted == null && o.IsActive &&
                        o.Status == PosSaleOrderStatus.Completed &&
                        (o.SaleDate ?? o.CreatedAt) >= fromDt &&
                        (o.SaleDate ?? o.CreatedAt) < toDt));
        // Chỉ lấy cột cần cho file — kỳ dài không nạp nguyên thực thể đơn.
        var orders = await orderQuery
            .OrderByDescending(o => o.SaleDate ?? o.CreatedAt)
            .Select(o => new SalesExcelRow(
                o.Id, o.OrderNo, o.SaleDate ?? o.CreatedAt, o.CreatedAt, o.CustomerName,
                o.SubTotal, o.Discount + o.VoucherDiscount + o.PointsDiscount, o.Total, o.VatAmount,
                o.SurchargeAmount + o.DeliveryFee, o.PaidAmount, o.PaymentMethod, o.Status, o.SoldBy,
                o.SoldByEmployeeId, o.CreatedBy, o.VoucherCode))
            .ToListAsync();

        // Giảm giá = giảm từng dòng + giảm cả đơn + voucher + đổi điểm — như ô «Giảm giá» trên màn hình.
        // Trước đây cột này chỉ là giảm cả đơn → Tạm tính − Giảm giá ≠ Tổng, tổng cột lệch màn hình.
        var orderIdQuery = orderQuery.Select(o => o.Id);
        var lineDiscount = await dbContext.PosSaleOrderLines.AsNoTracking()
            .Where(l => orderIdQuery.Contains(l.SaleOrderId) && l.Deleted == null && l.DiscountAmount != 0)
            .GroupBy(l => l.SaleOrderId)
            .Select(g => new { g.Key, Sum = g.Sum(x => x.DiscountAmount) })
            .ToDictionaryAsync(x => x.Key, x => x.Sum);
        decimal Disc(SalesExcelRow o) => o.BillDiscount + lineDiscount.GetValueOrDefault(o.Id);
        static decimal Gross(SalesExcelRow o) => o.Total + o.VatAmount + o.Extra;

        // Người bán: tên hiển thị như màn hình (họ tên thay email).
        var sellerNames = await SellerDisplayNamesAsync(
            orders.Select(o => o.SoldByEmployeeId).Distinct(), orders.Select(o => o.SoldBy).Distinct());
        string Seller(SalesExcelRow o) => SellerDisplayName(sellerNames, o.SoldByEmployeeId, o.SoldBy) ?? "";

        var periodLabel = $"{fromVn:dd/MM/yyyy} - {toVnEx.AddDays(-1):dd/MM/yyyy}" +
                          (hour > 0 ? $" (qua đêm từ {hour:00}:00)" : " (UTC+7)");
        var idx = new Dictionary<Guid, int>();
        for (var i = 0; i < orders.Count; i++) idx[orders[i].Id] = i + 1;
        static XLCellValue? Sum(IReadOnlyList<SalesExcelRow> rs, Func<SalesExcelRow, decimal> f) => rs.Sum(f);
        var allCols = new Dictionary<string, ExcelCol<SalesExcelRow>>
        {
            ["stt"] = new("STT", o => idx[o.Id]),
            ["orderNo"] = new("Mã đơn", o => o.OrderNo),
            // DB lưu UTC → giờ VN.
            ["date"] = new("Ngày", o => VnTimeHelper.UtcToVn(o.SaleAt).ToString("dd/MM/yyyy HH:mm")),
            ["customer"] = new("Khách hàng", o => o.CustomerName ?? ""),
            ["subTotal"] = new("Tạm tính", o => o.SubTotal, rs => Sum(rs, o => o.SubTotal)),
            ["discount"] = new("Giảm giá", o => Disc(o), rs => Sum(rs, Disc)),
            ["total"] = new("Tổng tiền hàng", o => o.Total, rs => Sum(rs, o => o.Total)),
            ["vat"] = new("VAT", o => o.VatAmount, rs => Sum(rs, o => o.VatAmount)),
            ["grandTotal"] = new("Khách phải trả (gồm VAT, phụ thu, phí GH)", o => Gross(o), rs => Sum(rs, Gross)),
            // Số khách đã trả trên đơn (gồm trả nợ về sau) — khác «Đã thu khi bán» ở sheet «Theo PTTT».
            ["paid"] = new("Khách đã trả", o => o.PaidAmount, rs => Sum(rs, o => o.PaidAmount)),
            ["paymentMethod"] = new("Thanh toán", o => o.PaymentMethod ?? ""),
            ["status"] = new("Trạng thái", o => SaleStatusLabel(o.Status)),
            ["soldBy"] = new("Người bán", o => Seller(o)),
            ["createdBy"] = new("Người tạo", o => o.CreatedBy ?? ""),
            ["voucher"] = new("Voucher", o => o.VoucherCode ?? ""),
            ["note"] = new("Ghi chú", o => o.Status == PosSaleOrderStatus.Completed
                && PosSaleStockHelper.IsClosedOffDay(o.OrderNo, o.CreatedAt, o.SaleAt)
                    ? "Chốt ngày khác"
                    : ""),
        };
        var cols = ResolveExcelColumns(columns, SalesExcelColumnKeys).Select(k => allCols[k]).ToList();

        using var workbook = new XLWorkbook();
        var ws = workbook.Worksheets.Add("Doanh thu POS");
        var meta = ReportExcelMeta.FromUser(
            User, "BÁO CÁO DOANH THU POS", periodLabel, null,
            new[]
            {
                $"Tổng đơn: {orders.Count}",
                // Cửa hàng «giá đã gồm thuế» lưu VAT = 0, tiền hàng đã gồm thuế — không ghi «chưa VAT».
                $"Doanh thu (tiền hàng): {orders.Sum(o => o.Total):#,##0} · VAT tách riêng: {orders.Sum(o => o.VatAmount):#,##0}",
                $"Giảm giá: {orders.Sum(Disc):#,##0}",
            }, orders.Count);
        WriteExcelTable(ws, meta, cols, orders);

        // Theo PTTT: theo phiếu thu khi bán (cùng nguồn với biểu đồ trên màn hình). Trước đây nhóm theo chữ
        // «phương thức» ghi trên đơn + PaidAmount → tiền khách trả nợ bằng tiền mặt bị cộng vào «Chuyển khoản».
        var orderIdSet = orders.Select(o => o.Id).ToHashSet();
        var saleCash = (await dbContext.CashTransactions.AsNoTracking().ApplyBranchScope(HttpContext.BranchContext())
                .Where(c => c.StoreId == storeId && c.Deleted == null && c.IsActive
                    && c.Status == CashTransactionStatus.Completed
                    && c.Type == CashTransactionType.Income
                    && c.InternalNote != null
                    && c.InternalNote.StartsWith(PosFinanceSyncHelper.SaleMarker)
                    && c.TransactionDate >= fromDt.AddHours(7) && c.TransactionDate < toDt.AddHours(7))
                .Select(c => new { c.PaymentMethod, c.Amount, c.InternalNote })
                .ToListAsync())
            // Quản lý: như màn hình (sales/summary) — mọi phiếu thu bán hàng trong kỳ, kể cả của đơn đã hủy ở ngày
            // sau (phiếu chi hoàn nằm ở ngày hủy). Nhân viên: chỉ đơn mình bán.
            .Where(c => IsManager
                        || (ParseSaleOrderIdFromMarker(c.InternalNote) is Guid oid && orderIdSet.Contains(oid)))
            .ToList();

        var payWs = workbook.Worksheets.Add("Theo PTTT");
        var payHeaders = new[] { "Phương thức", "Số phiếu thu", "Đã thu khi bán" };
        var payMeta = ReportExcelMeta.FromUser(
            User, "DOANH THU THEO PHƯƠNG THỨC", periodLabel,
            null, Array.Empty<string>(), saleCash.Count);
        var (payHeaderRow, payDataStart) = ReportExcelLayout.ApplyMeta(payWs, payMeta, payHeaders.Length);
        ReportExcelLayout.ApplyHeaderRow(payWs, payHeaderRow, payHeaders);
        var payRow = payDataStart;
        foreach (var g in saleCash.GroupBy(c => c.PaymentMethod).OrderByDescending(g => g.Sum(x => x.Amount)))
        {
            payWs.Cell(payRow, 1).Value = PaymentMethodLabel(g.Key);
            payWs.Cell(payRow, 2).Value = g.Count();
            payWs.Cell(payRow, 3).Value = g.Sum(x => x.Amount);
            payRow++;
        }
        if (saleCash.Count > 0)
        {
            payWs.Cell(payRow, 1).Value = "TỔNG CỘNG";
            payWs.Cell(payRow, 2).Value = saleCash.Count;
            payWs.Cell(payRow, 3).Value = saleCash.Sum(x => x.Amount);
            payWs.Range(payRow, 1, payRow, payHeaders.Length).Style.Font.Bold = true;
        }
        ReportExcelLayout.FinishSheet(payWs, payHeaderRow);

        // Theo NV: gom theo nhân viên (mã NV, không thì chữ người bán) và hiện họ tên — như «Top nhân viên»
        // trên màn hình. Trước đây gom theo chữ SoldBy: một người ghi email / tên khác nhau thành nhiều dòng.
        var staffRows = orders
            .GroupBy(o => o.SoldByEmployeeId is Guid g ? "e:" + g : "n:" + (o.SoldBy ?? "").Trim().ToLowerInvariant())
            .Select(g => (
                Name: g.Select(Seller).FirstOrDefault(n => n.Length > 0) ?? "(trống)",
                Count: g.Count(),
                Revenue: g.Sum(x => x.Total),
                Paid: g.Sum(x => x.PaidAmount)))
            .OrderByDescending(x => x.Revenue)
            .ToList();
        var staffWs = workbook.Worksheets.Add("Theo NV");
        var staffCols = new List<ExcelCol<(string Name, int Count, decimal Revenue, decimal Paid)>>
        {
            new("Người bán", x => x.Name),
            new("Số HĐ", x => x.Count, rs => rs.Sum(x => x.Count)),
            new("Doanh thu", x => x.Revenue, rs => rs.Sum(x => x.Revenue)),
            new("Khách đã trả", x => x.Paid, rs => rs.Sum(x => x.Paid)),
        };
        var staffMeta = ReportExcelMeta.FromUser(
            User, "DOANH THU THEO NHÂN VIÊN", periodLabel,
            null, Array.Empty<string>(), staffRows.Count);
        WriteExcelTable(staffWs, staffMeta, staffCols, staffRows);

        using var stream = new MemoryStream();
        workbook.SaveAs(stream);
        return File(stream.ToArray(),
            "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet",
            $"BaoCaoDoanhThuPOS_{DateTime.Now:yyyyMMdd_HHmm}.xlsx");
    }

    private static string SaleStatusLabel(PosSaleOrderStatus status) => status switch
    {
        PosSaleOrderStatus.Completed => "Hoàn thành",
        PosSaleOrderStatus.Cancelled => "Đã hủy",
        PosSaleOrderStatus.Draft => "Phiếu tạm",
        _ => status.ToString(),
    };

    /// <summary>Nhãn nhóm PTTT (đúng chữ báo cáo hiển thị) → loại phiếu thu; chuỗi khác → null (lọc chữ trên đơn).</summary>
    static PaymentMethodType[]? OrderListBucketMethods(string? label) => (label ?? "").Trim() switch
    {
        "Tiền mặt" => [PaymentMethodType.Cash],
        "Chuyển khoản" => [PaymentMethodType.BankTransfer],
        "VietQR" => [PaymentMethodType.VietQR],
        "Thẻ" => [PaymentMethodType.Card],
        "Ví điện tử" => [PaymentMethodType.EWallet],
        _ => null,
    };

    private static string PaymentMethodLabel(PaymentMethodType method) => method switch
    {
        PaymentMethodType.Cash => "Tiền mặt",
        PaymentMethodType.BankTransfer => "Chuyển khoản",
        PaymentMethodType.VietQR => "VietQR",
        PaymentMethodType.Card => "Thẻ",
        PaymentMethodType.EWallet => "Ví điện tử",
        _ => "Khác",
    };

    /// <summary>Báo cáo hàng hóa: top doanh thu + top giá trị tồn.</summary>
    [HttpGet("goods/summary")]
    [RequireModulePermission("PosReportSoldGoods", ModulePermissionAction.View)]
    public async Task<ActionResult<AppResponse<object>>> GetGoodsSummary(
        [FromQuery] DateTime? from,
        [FromQuery] DateTime? to,
        [FromQuery] int limit = 20,
        [FromQuery] int? dayStartHour = null,
        [FromQuery] bool includeGoods = true,
        [FromQuery] bool includeService = true,
        [FromQuery] bool includeCombo = true,
        // Mặc định tất cả hàng (cả hàng đã ngừng kinh doanh / đã xóa) để doanh thu khớp các báo cáo khác.
        [FromQuery] bool activeOnly = false,
        [FromQuery] bool inactiveOnly = false,
        [FromQuery] string? inventoryStatus = null,
        [FromQuery] string? staffKey = null)
    {
        var storeId = RequiredStoreId;
        limit = Math.Clamp(limit, 1, 1000);
        var hour = await ResolveReportDayStartHourAsync(storeId, dayStartHour);
        var (fromDt, toDt, _, _) = ResolvePosRange(from, to, hour, defaultLookbackDays: 30);

        var productScope = ApplyGoodsProductScope(
            dbContext.PosProducts.AsNoTracking()
                .Where(p => p.StoreId == storeId && p.Deleted == null),
            includeGoods, includeService, includeCombo, activeOnly, inactiveOnly);

        // staffKey: «Hàng bán theo nhân viên» — chỉ đơn của người bán đó.
        var goodsOrderIds = ApplyStaffKey(ScopeOrdersForViewer(dbContext.PosSaleOrders.AsNoTracking()
            .Where(o => o.StoreId == storeId && o.Deleted == null && o.IsActive &&
                        o.Status == PosSaleOrderStatus.Completed &&
                        (o.SaleDate ?? o.CreatedAt) >= fromDt &&
                        (o.SaleDate ?? o.CreatedAt) < toDt)), staffKey)
            .Select(o => o.Id);
        // Hàng đã bán rồi bị xóa (xóa mềm, kèm ngừng kinh doanh) vẫn phải có trong «Hàng hóa bán ra» khi bộ lọc gồm hàng
        // ngừng kinh doanh — trước đây bộ lọc xóa mềm chung loại hẳn chúng → doanh thu của hàng đã xóa mất khỏi báo cáo.
        var soldScope = ApplyGoodsProductScope(
            dbContext.PosProducts.AsNoTracking().IgnoreQueryFilters().Where(p => p.StoreId == storeId),
            includeGoods, includeService, includeCombo, activeOnly, inactiveOnly);
        var allowedProducts = await soldScope.Select(p => new { p.Id, p.ProductCode }).ToListAsync();
        var codeById = allowedProducts.ToDictionary(p => p.Id, p => p.ProductCode);
        var topByRevenue = (await PosReportMoney.ProductSalesAsync(dbContext, storeId, goodsOrderIds))
            .Where(x => codeById.ContainsKey(x.ProductId))
            .Take(limit)
            .Select(x => new
            {
                productId = x.ProductId,
                // Excel «Hàng hóa bán ra» cần mã hàng (trước đây rơi về GUID) và giảm giá dòng (trước đây 0).
                productCode = codeById.GetValueOrDefault(x.ProductId) ?? "",
                productName = x.ProductName,
                qty = x.Qty,
                revenue = x.Revenue,
                lineDiscount = x.LineDiscount,
                orderCount = x.OrderCount,
            })
            .ToList();

        var stockScope = StockTracked(ApplyGoodsInventoryFilter(productScope, inventoryStatus));
        var topByStockValue = await stockScope
            .OrderByDescending(p => p.OnHandQty * p.CostPrice)
            .Take(limit)
            .Select(p => new
            {
                p.Id,
                p.ProductCode,
                p.Name,
                p.OnHandQty,
                p.MinStockQty,
                p.MaxStockQty,
                p.CostPrice,
                stockValue = p.OnHandQty * p.CostPrice,
                p.BaseUnitName,
                productType = p.ProductType.ToString(),
            })
            .ToListAsync();

        var stockRows = await stockScope
            .Select(p => new { p.Id, p.OnHandQty, p.CostPrice, p.MinStockQty })
            .ToListAsync();
        var inventoryValue = await InventoryValueAsync(dbContext, storeId,
            stockRows.Select(p => (p.Id, p.OnHandQty, p.CostPrice)).ToList());
        var productCount = stockRows.Count;
        var totalOnHandQty = stockRows.Sum(p => p.OnHandQty);
        var outOfStockCount = stockRows.Count(p => p.OnHandQty <= 0);
        var belowMinCount = stockRows.Count(p => p.MinStockQty > 0 && p.OnHandQty < p.MinStockQty && p.OnHandQty > 0);
        object topStock = topByStockValue;
        // Xem theo chi nhánh: tồn / giá trị theo kho chi nhánh (cùng nguồn với báo cáo tồn kho, biến thể tính theo giá vốn
        // từng biến thể). Trước đây lấy tồn cả cửa hàng: chi nhánh B 0 cái vẫn báo 10 × giá vốn, không đếm «hết hàng».
        if (await BranchQtyFullScopeAsync(storeId) != null)
        {
            var idSet = stockRows.Select(p => p.Id).ToHashSet();
            var br = (await LoadStockRowsAsync(storeId)).Where(r => idSet.Contains(r.Id)).ToList();
            inventoryValue = br.Sum(r => r.StockValue);
            productCount = br.Count;
            totalOnHandQty = br.Sum(r => r.OnHandQty);
            outOfStockCount = br.Count(r => r.OnHandQty <= 0);
            belowMinCount = br.Count(r => r.MinStockQty > 0 && r.OnHandQty < r.MinStockQty && r.OnHandQty > 0);
            topStock = br.OrderByDescending(r => r.StockValue).Take(limit).Select(r => new
            {
                r.Id,
                r.ProductCode,
                r.Name,
                r.OnHandQty,
                r.MinStockQty,
                r.MaxStockQty,
                r.CostPrice,
                stockValue = r.StockValue,
                r.BaseUnitName,
                productType = r.ProductType,
            }).ToList();
        }

        return Ok(AppResponse<object>.Success(new
        {
            from = fromDt,
            to = toDt.AddDays(-1),
            inventoryValue,
            productCount,
            totalOnHandQty,
            outOfStockCount,
            belowMinCount,
            topByRevenue,
            topByStockValue = topStock,
        }));
    }

    /// <summary>Phân tích tình hình kinh doanh — so sánh kỳ trước.</summary>
    [HttpGet("analysis/overview")]
    [RequireModulePermission("PosSalesReport", ModulePermissionAction.View)]
    public async Task<ActionResult<AppResponse<object>>> GetBusinessAnalysis(
        [FromQuery] DateTime? from,
        [FromQuery] DateTime? to,
        [FromQuery] int? dayStartHour = null)
    {
        var storeId = RequiredStoreId;
        var hour = await ResolveReportDayStartHourAsync(storeId, dayStartHour);
        var (fromDt, toDt, fromVn, toVnEx) = ResolvePosRange(from, to, hour, defaultLookbackDays: 30);
        var spanDays = Math.Max(1, (toVnEx.Date - fromVn.Date).Days);
        var prevRange = ResolvePosRange(
            fromVn.Date.AddDays(-spanDays), fromVn.Date.AddDays(-1), hour);
        var prevFrom = prevRange.fromUtc;
        var prevTo = prevRange.toUtcExclusive;

        var refundBranchOrderIds = IsManager ? BranchRefundOrderIds(storeId) : null;

        async Task<(decimal revenue, decimal vat, decimal cogs, int orders, decimal discount, decimal refund)> PeriodAsync(
            DateTime start, DateTime end)
        {
            var q = ScopeOrdersForViewer(dbContext.PosSaleOrders.AsNoTracking()
                .Where(o => o.StoreId == storeId && o.Deleted == null && o.IsActive &&
                            o.Status == PosSaleOrderStatus.Completed &&
                            (o.SaleDate ?? o.CreatedAt) >= start &&
                            (o.SaleDate ?? o.CreatedAt) < end));
            var totals = await OrderTotalsAsync(q);
            var revenue = totals.Revenue;
            var vat = totals.Vat;
            var count = totals.Count;
            var ids = q.Select(o => o.Id);
            // Cùng cách tính với báo cáo bán hàng: giảm đơn + voucher + đổi điểm + giảm từng dòng.
            var discount = totals.Discount
                + (await dbContext.PosSaleOrderLines.AsNoTracking()
                    .Where(l => ids.Contains(l.SaleOrderId) && l.Deleted == null)
                    .SumAsync(l => (decimal?)l.DiscountAmount) ?? 0);
            var cogs = await PosReportMoney.CogsTotalAsync(dbContext, storeId, ids);
            var refund = await PosSaleReturnLedger.SumRefundsByReturnDateAsync(
                dbContext, storeId, start, end, IsManager ? refundBranchOrderIds : ids);
            // Total = tiền hàng đã trừ giảm giá và hàng trả, CHƯA gồm VAT (VAT lưu riêng ở VatAmount).
            // Tiền hoàn chỉ để xem — Total đã giảm khi trả hàng, không trừ thêm.
            return (revenue, vat, cogs, count, discount, refund);
        }

        var current = await PeriodAsync(fromDt, toDt);
        var previous = await PeriodAsync(prevFrom, prevTo);
        var yoyRange = ResolvePosRange(
            fromVn.Date.AddYears(-1), toVnEx.Date.AddYears(-1).AddDays(-1), hour);
        var yearAgo = await PeriodAsync(yoyRange.fromUtc, yoyRange.toUtcExclusive);

        var byChannel = await ScopeOrdersForViewer(dbContext.PosSaleOrders.AsNoTracking()
            .Where(o => o.StoreId == storeId && o.Deleted == null && o.IsActive &&
                        o.Status == PosSaleOrderStatus.Completed &&
                        (o.SaleDate ?? o.CreatedAt) >= fromDt &&
                        (o.SaleDate ?? o.CreatedAt) < toDt))
            .GroupBy(o => o.SalesChannel ?? "Khác")
            .Select(g => new { channel = g.Key, revenue = g.Sum(x => x.Total), count = g.Count() })
            .OrderByDescending(x => x.revenue)
            .ToListAsync();

        var analysisOrderIds = ScopeOrdersForViewer(dbContext.PosSaleOrders.AsNoTracking()
            .Where(o => o.StoreId == storeId && o.Deleted == null && o.IsActive &&
                        o.Status == PosSaleOrderStatus.Completed &&
                        (o.SaleDate ?? o.CreatedAt) >= fromDt &&
                        (o.SaleDate ?? o.CreatedAt) < toDt))
            .Select(o => o.Id);
        var analysisAgg = await PosReportMoney.ProductSalesAsync(dbContext, storeId, analysisOrderIds);
        var analysisProductIds = analysisAgg.Select(x => x.ProductId).Distinct().ToList();
        var analysisCatOf = analysisProductIds.Count == 0
            ? new Dictionary<Guid, Guid?>()
            : await dbContext.PosProducts.AsNoTracking()
                .Where(p => analysisProductIds.Contains(p.Id))
                .ToDictionaryAsync(p => p.Id, p => p.CategoryId);
        var byCategory = analysisAgg
            .GroupBy(x => analysisCatOf.GetValueOrDefault(x.ProductId))
            .Select(g => new
            {
                categoryId = g.Key,
                revenue = g.Sum(x => x.Revenue),
            })
            .OrderByDescending(x => x.revenue)
            .Take(10)
            .ToList();

        var categoryIds = byCategory.Where(c => c.categoryId.HasValue).Select(c => c.categoryId!.Value).ToList();
        var categoryNames = await dbContext.PosProductCategories.AsNoTracking()
            .Where(c => categoryIds.Contains(c.Id))
            .ToDictionaryAsync(c => c.Id, c => c.Name);

        var topCategories = byCategory.Select(c => new
        {
            categoryId = c.categoryId,
            categoryName = c.categoryId.HasValue
                ? categoryNames.GetValueOrDefault(c.categoryId.Value, "Khác")
                : "Khác",
            revenue = c.revenue,
        }).ToList();

        // Chia cho |kỳ trước|: lợi nhuận kỳ trước âm (−1 triệu) lên +500 nghìn trước đây báo −150% (giảm) thay vì +150%.
        decimal PctChange(decimal cur, decimal prev) =>
            prev == 0 ? (cur > 0 ? 100 : cur < 0 ? -100 : 0) : Math.Round((cur - prev) / Math.Abs(prev) * 100, 1);

        var storeName = await dbContext.Stores.AsNoTracking()
            .Where(s => s.Id == storeId)
            .Select(s => s.Name)
            .FirstOrDefaultAsync();

        return Ok(AppResponse<object>.Success(new
        {
            from = fromVn.Date,
            to = toVnEx.AddDays(-1).Date,
            dayStartHour = hour,
            overnight = hour > 0,
            storeName,
            current = new
            {
                revenue = current.revenue,
                vat = current.vat,
                revenueInclVat = current.revenue + current.vat,
                refund = current.refund,
                cogs = current.cogs,
                profit = current.revenue - current.cogs,
                marginPct = current.revenue > 0
                    ? Math.Round((current.revenue - current.cogs) / current.revenue * 100, 1)
                    : 0m,
                orderCount = current.orders,
                avgOrderValue = current.orders > 0
                    ? Math.Round(current.revenue / current.orders, 0)
                    : 0m,
                discount = current.discount,
            },
            previous = new
            {
                revenue = previous.revenue,
                vat = previous.vat,
                revenueInclVat = previous.revenue + previous.vat,
                refund = previous.refund,
                cogs = previous.cogs,
                profit = previous.revenue - previous.cogs,
                orderCount = previous.orders,
                avgOrderValue = previous.orders > 0
                    ? Math.Round(previous.revenue / previous.orders, 0)
                    : 0m,
            },
            yearAgo = new
            {
                revenue = yearAgo.revenue,
                profit = yearAgo.revenue - yearAgo.cogs,
                orderCount = yearAgo.orders,
            },
            changePct = new
            {
                revenue = PctChange(current.revenue, previous.revenue),
                profit = PctChange(current.revenue - current.cogs, previous.revenue - previous.cogs),
                orders = PctChange(current.orders, previous.orders),
            },
            changePctYoy = new
            {
                revenue = PctChange(current.revenue, yearAgo.revenue),
                profit = PctChange(current.revenue - current.cogs, yearAgo.revenue - yearAgo.cogs),
                orders = PctChange(current.orders, yearAgo.orders),
            },
            byChannel,
            topCategories,
        }));
    }

    /// <summary>Hàng có theo dõi tồn: hàng hóa, NVL, topping, combo bật quản lý tồn gói (dịch vụ / combo theo
    /// thành phần không có tồn riêng → không tính «hết hàng»).</summary>
    static IQueryable<PosProduct> StockTracked(IQueryable<PosProduct> q) =>
        q.Where(p => p.ProductType == PosProductType.Goods || p.ProductType == PosProductType.Material ||
                     p.ProductType == PosProductType.Topping ||
                     (p.ProductType == PosProductType.Combo && p.ComboTrackStock));

    /// <summary>Giá trị tồn: hàng có biến thể riêng tính theo tồn × giá vốn từng biến thể (giống báo cáo tồn kho).</summary>
    static async Task<decimal> InventoryValueAsync(ZKTecoDbContext db, Guid storeId,
        IReadOnlyCollection<(Guid Id, decimal OnHandQty, decimal CostPrice)> products)
    {
        if (products.Count == 0) return 0;
        var ids = products.Select(p => p.Id).ToList();
        var variants = await db.PosProductVariants.AsNoTracking()
            .Where(v => v.StoreId == storeId && v.Deleted == null && v.IsActive && ids.Contains(v.ProductId))
            .Select(v => new { v.ProductId, v.AttributeJson, v.OnHandQty, v.CostPrice })
            .ToListAsync();
        var distinct = variants.Where(v => !PosVariantStockHelper.IsUnitOnlyVariant(v.AttributeJson))
            .Select(v => v.ProductId).ToHashSet();
        return products.Where(p => !distinct.Contains(p.Id)).Sum(p => p.OnHandQty * p.CostPrice) +
               variants.Where(v => distinct.Contains(v.ProductId)).Sum(v => v.OnHandQty * v.CostPrice);
    }

    [HttpGet("stock/summary")]
    [RequireModulePermission("PosReportStock", ModulePermissionAction.View)]
    public async Task<ActionResult<AppResponse<object>>> GetStockSummary()
    {
        var rows = await LoadStockRowsAsync(RequiredStoreId);
        var totalQty = rows.Sum(r => r.OnHandQty);
        var value = rows.Sum(r => r.StockValue);
        var outOfStock = rows.Count(r => r.Status == "OutOfStock");
        return Ok(AppResponse<object>.Success(new
        {
            totalSkus = rows.Count,
            totalQty,
            inventoryValue = value,
            outOfStock,
            belowMin = rows.Count(r => r.Status == "BelowMin"),
            aboveMax = rows.Count(r => r.Status == "AboveMax"),
            okCount = rows.Count(r => r.Status == "Ok"),
            // Tồn âm (bán quá tồn) — giá trị âm kéo tổng xuống, cần kiểm kho.
            negativeCount = rows.Count(r => r.OnHandQty < 0),
            productCount = rows.Count,
            totalStockValue = value,
            totalOnHandQty = totalQty,
            outOfStockCount = outOfStock,
        }));
    }

    [HttpGet("stock/products")]
    [RequireModulePermission("PosReportStock", ModulePermissionAction.View)]
    public async Task<ActionResult<AppResponse<object>>> GetStockProducts(
        [FromQuery] string? search,
        [FromQuery] string? filter,
        [FromQuery] int page = 1,
        [FromQuery] int pageSize = 50,
        [FromQuery] string? sort = null)
    {
        page = Math.Max(page, 1);
        pageSize = Math.Clamp(pageSize, 1, 200);
        var rows = FilterStockRows(await LoadStockRowsAsync(RequiredStoreId, search), filter).ToList();
        // Sắp xếp trên toàn bộ danh sách (trước đây chỉ sắp trong trang đang xem).
        var ordered = SortStockRows(rows, sort);
        var items = ordered.Skip((page - 1) * pageSize).Take(pageSize).Select(r => new
        {
            r.Id, r.ProductCode, r.Barcode, r.Name, r.BaseUnitName, r.CategoryName, r.OnHandQty, r.MinStockQty,
            r.MaxStockQty, r.CostPrice, stockValue = r.StockValue, r.ProductType, status = r.Status,
        }).ToList();
        return Ok(AppResponse<object>.Success(new
        {
            total = rows.Count, page, pageSize, totalValue = rows.Sum(r => r.StockValue), items,
        }));
    }

    /// <summary>
    /// Hàng cần nhập thêm: tồn ≤ tồn tối thiểu. Gợi ý nhập = tồn tối đa − tồn (chưa đặt tồn tối đa → 2 × tối thiểu − tồn),
    /// kèm nhà cung cấp mặc định + giá vốn để tạo phiếu nhập nháp theo từng NCC.
    /// </summary>
    [HttpGet("stock/reorder-suggestions")]
    [RequireModulePermission("PosReportStock", ModulePermissionAction.View)]
    public async Task<ActionResult<AppResponse<object>>> GetReorderSuggestions()
    {
        var storeId = RequiredStoreId;
        // Cùng truy vấn với trợ lý ảo (find_reorder_suggestions).
        // Đang chọn chi nhánh → tồn chi nhánh đó; bị giới hạn chi nhánh → cộng tồn các chi nhánh được phép.
        var bctx = HttpContext.BranchContext();
        IReadOnlyCollection<Guid>? branches = bctx is not { StoreUsesBranches: true } ? null
            : bctx.FilterBranchId is Guid fb ? [fb] : bctx.AllowedBranchIds;
        var rows = await PosReorderSuggestionHelper.LoadAsync(dbContext, storeId, branchIds: branches);
        var items = rows.Select(p => new
        {
            productId = p.ProductId, productCode = p.ProductCode, name = p.Name, unitName = p.UnitName,
            onHand = p.OnHand, minStock = p.MinStock, maxStock = p.MaxStock,
            suggestQty = p.SuggestQty, costPrice = p.CostPrice, amount = p.Amount,
            supplierId = p.SupplierId, supplierName = p.SupplierName,
            outOfStock = p.OutOfStock,
        }).ToList();
        return Ok(AppResponse<object>.Success(new
        {
            count = items.Count,
            outOfStock = items.Count(i => i.outOfStock),
            totalAmount = items.Sum(i => i.amount),
            items,
        }));
    }

    /// <summary>Lô còn hàng của cửa hàng (bỏ lô của hàng đã xóa) kèm ngưỡng cảnh báo đã chuẩn hóa.</summary>
    private IQueryable<PosStockLot> ActiveLotsQuery(Guid storeId) =>
        dbContext.PosStockLots.AsNoTracking()
            .Where(l => l.StoreId == storeId && l.Deleted == null && l.IsActive &&
                        l.Status == PosStockLotStatus.Active && l.QtyOnHand > 0 &&
                        l.Product != null && l.Product.Deleted == null)
            .ApplyBranchScope(HttpContext.BranchContext());

    static string LotStatus(DateTime? expiry, int warnDays, DateTime today)
    {
        if (!expiry.HasValue) return "noexpiry";
        var days = (expiry.Value.Date - today).Days;
        return days < 0 ? "expired" : days <= warnDays ? "expiring" : "ok";
    }

    [HttpGet("stock/lots/summary")]
    [RequireModulePermission("PosReportExpiry", ModulePermissionAction.View)]
    public async Task<ActionResult<AppResponse<object>>> GetStockLotsSummary()
    {
        var storeId = RequiredStoreId;
        var today = VnToday;
        var lots = (await ActiveLotsQuery(storeId)
                .Select(l => new { l.QtyOnHand, l.ExpiryDate, l.UnitCost, Warn = l.Product!.ExpiryWarningDays })
                .ToListAsync())
            .Select(l => (l.QtyOnHand, Value: l.QtyOnHand * l.UnitCost, Status: LotStatus(l.ExpiryDate, ExpiryWarnDays(l.Warn), today)))
            .ToList();
        var expired = lots.Where(l => l.Status == "expired").ToList();
        var expiring = lots.Where(l => l.Status == "expiring").ToList();
        return Ok(AppResponse<object>.Success(new
        {
            activeLotCount = lots.Count,
            totalLotQty = lots.Sum(l => l.QtyOnHand),
            lotInventoryValue = lots.Sum(l => l.Value),
            expiredLotCount = expired.Count,
            expiredQty = expired.Sum(l => l.QtyOnHand),
            expiredValue = expired.Sum(l => l.Value),
            expiringSoonLotCount = expiring.Count,
            expiringSoonQty = expiring.Sum(l => l.QtyOnHand),
            expiringSoonValue = expiring.Sum(l => l.Value),
            okLotCount = lots.Count(l => l.Status == "ok"),
            noExpiryLotCount = lots.Count(l => l.Status == "noexpiry"),
        }));
    }

    /// <summary>
    /// Lô theo hạn dùng. filter: attention (đã hết + sắp hết — mặc định của màn «Hàng sắp hết hạn»), expiring,
    /// expired, ok (còn hạn xa), noexpiry (lô không ghi HSD), trống = tất cả.
    /// </summary>
    /// <param name="branchId">Chỉ lô của chi nhánh này (lô chưa gắn chi nhánh tính cho trụ sở) — phiếu xuất hủy
    /// «Thêm hàng hết hạn» lấy đúng kho của phiếu. Trống = cả cửa hàng (màn báo cáo).</param>
    /// <remarks>Quyền: xem báo cáo hạn dùng, hoặc soạn phiếu xuất hủy (thủ kho cần chọn lô hết hạn để hủy).</remarks>
    [HttpGet("stock/lots")]
    public async Task<ActionResult<AppResponse<object>>> GetStockLotsReport(
        [FromQuery] string? search,
        [FromQuery] string? filter,
        [FromQuery] int page = 1,
        [FromQuery] int pageSize = 50,
        [FromQuery] Guid? branchId = null)
    {
        if (!await HasModuleActionAsync("PosReportExpiry", ModulePermissionAction.View)
            && !await HasModuleActionAsync("PosDamageIssues", ModulePermissionAction.Create)
            && !await HasModuleActionAsync("PosDamageIssues", ModulePermissionAction.Edit))
            return StatusCode(403, AppResponse<object>.Fail("Tài khoản không có quyền xem báo cáo hạn dùng"));
        var storeId = RequiredStoreId;
        page = Math.Max(page, 1);
        pageSize = Math.Clamp(pageSize, 1, 500);
        var today = VnToday;

        var query = ActiveLotsQuery(storeId);
        if (branchId is Guid b)
        {
            var ctx = HttpContext.BranchContext();
            if (ctx != null && !ctx.CanAccess(b))
                return StatusCode(403, AppResponse<object>.Fail("Bạn không có quyền xem kho chi nhánh này"));
            var hq = await PosStockLotHelper.ResolveHqAsync(dbContext, storeId);
            var isHq = hq == null || b == hq;
            query = query.Where(l => l.BranchId == b || (isHq && l.BranchId == null));
        }
        if (!string.IsNullOrWhiteSpace(search))
        {
            var s = search.Trim().ToLower();
            query = query.Where(l =>
                l.Product!.Name.ToLower().Contains(s) ||
                l.Product.ProductCode.ToLower().Contains(s) ||
                (l.Product.Barcode != null && l.Product.Barcode.ToLower().Contains(s)) ||
                (l.LotNo != null && l.LotNo.ToLower().Contains(s)));
        }

        // Lọc trong bộ nhớ: ngưỡng cảnh báo theo từng hàng (0 → 30) — trước đây bộ lọc và nhãn dùng 2 ngưỡng khác nhau.
        var all = (await query
                .Select(l => new
                {
                    l.Id, l.ProductId, l.VariantId,
                    ProductCode = l.Product!.ProductCode,
                    ProductName = l.Product.Name,
                    UnitName = l.Product.BaseUnitName,
                    l.LotNo, l.ManufactureDate, l.ExpiryDate, l.QtyOnHand, l.UnitCost,
                    Warn = l.Product.ExpiryWarningDays,
                })
                .ToListAsync())
            .Select(r =>
            {
                var warn = ExpiryWarnDays(r.Warn);
                int? days = r.ExpiryDate.HasValue ? (r.ExpiryDate.Value.Date - today).Days : null;
                return new
                {
                    r.Id, r.ProductId, r.VariantId, r.ProductCode, r.ProductName, r.UnitName, r.LotNo,
                    r.ManufactureDate, r.ExpiryDate, r.QtyOnHand, r.UnitCost,
                    stockValue = r.QtyOnHand * r.UnitCost,
                    daysUntilExpiry = days,
                    warningDays = warn,
                    status = LotStatus(r.ExpiryDate, warn, today),
                };
            });

        var f = (filter ?? "").Trim().ToLowerInvariant();
        var rows = (f switch
            {
                "attention" => all.Where(r => r.status is "expired" or "expiring"),
                "expired" or "expiring" or "ok" or "noexpiry" => all.Where(r => r.status == f),
                _ => all,
            })
            .OrderBy(r => r.ExpiryDate ?? DateTime.MaxValue)
            .ThenBy(r => r.ProductName)
            .ToList();

        return Ok(AppResponse<object>.Success(new
        {
            total = rows.Count,
            page,
            pageSize,
            totalQty = rows.Sum(r => r.QtyOnHand),
            totalValue = rows.Sum(r => r.stockValue),
            items = rows.Skip((page - 1) * pageSize).Take(pageSize).ToList(),
        }));
    }

    /// <summary>Thứ tự dòng tồn kho — một quy tắc cho danh sách (stock/products) và file Excel.</summary>
    internal static IEnumerable<PosStockRow> SortStockRows(IEnumerable<PosStockRow> rows, string? sort) =>
        (sort ?? "").ToLowerInvariant() switch
        {
            "value" => rows.OrderByDescending(r => r.StockValue),
            "qty" => rows.OrderByDescending(r => r.OnHandQty),
            "qtyasc" => rows.OrderBy(r => r.OnHandQty),
            "name" => rows.OrderBy(r => r.Name),
            _ => rows.OrderBy(r => r.Status switch { "OutOfStock" => 0, "BelowMin" => 1, "AboveMax" => 2, _ => 3 })
                .ThenBy(r => r.Name),
        };

    [HttpGet("stock/export/excel")]
    [RequireModulePermission("PosReportStock", ModulePermissionAction.Export)]
    public async Task<IActionResult> ExportStockExcel(
        [FromQuery] string? search,
        [FromQuery] string? filter,
        [FromQuery] string? sort = null,
        [FromQuery] string[]? columns = null)
    {
        // Cùng dữ liệu với màn hình: bộ lọc tình trạng, tồn theo chi nhánh đang xem, giá trị theo biến thể.
        // Không truyền sort → xếp theo tên (như cũ); có sort → cùng thứ tự với danh sách trên màn.
        var products = (string.IsNullOrWhiteSpace(sort)
                ? FilterStockRows(await LoadStockRowsAsync(RequiredStoreId, search), filter).OrderBy(r => r.Name)
                : SortStockRows(FilterStockRows(await LoadStockRowsAsync(RequiredStoreId, search), filter), sort))
            .ToList();

        var idx = 0;
        var allCols = new Dictionary<string, ExcelCol<PosStockRow>>
        {
            // STT theo thứ tự ghi (danh sách đã sắp sẵn).
            ["stt"] = new("STT", _ => ++idx),
            ["productCode"] = new("Mã hàng", p => p.ProductCode),
            ["barcode"] = new("Mã vạch", p => p.Barcode ?? ""),
            ["name"] = new("Tên hàng", p => p.Name),
            ["category"] = new("Nhóm hàng", p => p.CategoryName ?? ""),
            ["unit"] = new("ĐVT", p => p.BaseUnitName ?? ""),
            ["onHand"] = new("Tồn kho", p => p.OnHandQty, rs => rs.Sum(p => p.OnHandQty)),
            ["minStock"] = new("Tồn tối thiểu", p => p.MinStockQty),
            // 999.999.999 = chưa đặt mức tối đa (mặc định khi tạo hàng) → để trống như trên màn hình.
            ["maxStock"] = new("Tồn tối đa", p => p.MaxStockQty >= 999_999_999m ? Blank.Value : (XLCellValue)p.MaxStockQty),
            ["costPrice"] = new("Giá vốn", p => p.CostPrice),
            ["stockValue"] = new("Giá trị tồn", p => p.StockValue, rs => rs.Sum(p => p.StockValue)),
            ["status"] = new("Tình trạng", p => StockStatusVi(p.Status)),
        };
        var cols = ResolveExcelColumns(columns, StockExcelColumnKeys).Select(k => allCols[k]).ToList();

        var filterParts = new List<string>();
        if (Enum.TryParse<PosStockFilter>(filter, true, out var sf) && sf != PosStockFilter.All)
            filterParts.Add($"Tình trạng: {StockStatusVi(sf.ToString())}");
        if (!string.IsNullOrWhiteSpace(search)) filterParts.Add($"Tìm: {search.Trim()}");

        using var workbook = new XLWorkbook();
        var ws = workbook.Worksheets.Add("Ton kho POS");
        var meta = ReportExcelMeta.FromUser(
            User, "BÁO CÁO TỒN KHO POS", $"Tại thời điểm {VnTimeHelper.UtcToVn(DateTime.UtcNow):dd/MM/yyyy HH:mm}",
            filterParts.Count > 0 ? string.Join(" · ", filterParts) : null,
            new[] { $"Tổng mặt hàng: {products.Count}", $"Giá trị tồn: {products.Sum(p => p.StockValue):#,##0}" },
            products.Count);
        WriteExcelTable(ws, meta, cols, products);

        using var stream = new MemoryStream();
        workbook.SaveAs(stream);
        return File(stream.ToArray(),
            "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet",
            $"BaoCaoTonKhoPOS_{DateTime.Now:yyyyMMdd_HHmm}.xlsx");
    }

    static string StockStatusVi(string status) => status switch
    {
        "OutOfStock" => "Hết hàng",
        "BelowMin" => "Dưới tối thiểu",
        "AboveMax" => "Vượt tối đa",
        _ => "Đủ hàng",
    };

    /// <summary>Tổng kết cuối ngày theo nhân viên (người bán / người tạo).</summary>
    [HttpGet("end-of-day")]
    [RequireModulePermission("PosReportEndOfDay", ModulePermissionAction.View)]
    public async Task<ActionResult<AppResponse<object>>> GetEndOfDay(
        [FromQuery] DateTime? from,
        [FromQuery] DateTime? to,
        [FromQuery] string? staffEmail,
        [FromQuery] Guid? soldByEmployeeId,
        [FromQuery] string filterBy = "soldByEmployee",
        [FromQuery] bool includeProductDetail = true,
        [FromQuery] bool includeTransactions = false,
        [FromQuery] int? dayStartHour = null)
    {
        var storeId = RequiredStoreId;
        var hour = await ResolveReportDayStartHourAsync(storeId, dayStartHour);
        var (fromDt, toDt, fromVn, toVnEx) = ResolvePosRange(from, to, hour);
        var filter = filterBy.Equals("createdBy", StringComparison.OrdinalIgnoreCase)
            ? "createdBy"
            : filterBy.Equals("soldByEmployee", StringComparison.OrdinalIgnoreCase)
                ? "soldByEmployee"
                : "soldBy";

        string? effectiveStaff = staffEmail?.Trim();
        Guid? effectiveEmployeeId = soldByEmployeeId;
        var canViewAllStaff = await CanViewAllEndOfDayStaffAsync();
        if (!canViewAllStaff)
        {
            effectiveStaff = CurrentUserEmail;
            effectiveEmployeeId = EmployeeId;
            // Ưu tiên hồ sơ NV — SoldBy thường là tên, không phải email đăng nhập.
            if (effectiveEmployeeId.HasValue)
                filter = "soldByEmployee";
            if (string.IsNullOrWhiteSpace(effectiveStaff) && !effectiveEmployeeId.HasValue)
                return BadRequest(AppResponse<object>.Fail("Không xác định được tài khoản nhân viên"));
        }

        var baseQuery = dbContext.PosSaleOrders.AsNoTracking()
            .Where(o => o.StoreId == storeId && o.Deleted == null && o.IsActive &&
                        (o.SaleDate ?? o.CreatedAt) >= fromDt &&
                        (o.SaleDate ?? o.CreatedAt) < toDt)
            .ApplyBranchScope(HttpContext.BranchContext());
        baseQuery = ApplyStaffFilter(baseQuery, effectiveStaff, effectiveEmployeeId, filter);

        var completedQuery = baseQuery.Where(o => o.Status == PosSaleOrderStatus.Completed);
        var canceledQuery = baseQuery.Where(o => o.Status == PosSaleOrderStatus.Cancelled);

        // Kỳ dài (cả năm) từng vượt 60 giây của nginx: ~15 truy vấn tuần tự, nạp danh sách mã đơn về máy chủ rồi gửi
        // lại thành mảng Contains, nạp nguyên phiếu thu bán hàng (cả cột) từ đơn sớm nhất của kỳ. Nay tổng đơn gộp một
        // truy vấn, lọc theo đơn bằng truy vấn con (IN (SELECT …)), phiếu thu lọc theo đơn ngay trong SQL, chỉ lấy cột cần.
        var agg = await completedQuery.GroupBy(o => 1).Select(g => new
        {
            Count = g.Count(),
            SubTotal = g.Sum(o => o.SubTotal),
            Discount = g.Sum(o => o.Discount),
            Voucher = g.Sum(o => o.VoucherDiscount),
            Points = g.Sum(o => o.PointsDiscount),
            Total = g.Sum(o => o.Total),
            Vat = g.Sum(o => o.VatAmount),
            Surcharge = g.Sum(o => o.SurchargeAmount),
            Delivery = g.Sum(o => o.DeliveryFee),
        }).FirstOrDefaultAsync();
        var orderCount = agg?.Count ?? 0;
        var subTotal = agg?.SubTotal ?? 0;
        var orderDiscount = agg?.Discount ?? 0;
        var voucherDiscount = agg?.Voucher ?? 0;
        var pointsDiscount = agg?.Points ?? 0;
        var netSales = agg?.Total ?? 0;
        var vat = agg?.Vat ?? 0;
        var surchargeTotal = agg?.Surcharge ?? 0;
        var deliveryFeeTotal = agg?.Delivery ?? 0;
        // Phải thu = Total + VAT + phụ thu + phí GH (Total không gồm VAT khi giá chưa thuế).
        var payableTotal = netSales + vat + surchargeTotal + deliveryFeeTotal;

        var canc = await canceledQuery.GroupBy(o => 1)
            .Select(g => new { Count = g.Count(), Total = g.Sum(o => o.Total) })
            .FirstOrDefaultAsync();
        var canceledCount = canc?.Count ?? 0;
        var canceledTotal = canc?.Total ?? 0;

        // Một lần đọc đơn hoàn thành (tiền thu / nợ, chốt ngày khác) — trước đây 3 lần quét đơn.
        var orderRows = await completedQuery
            .Select(o => new
            {
                o.Id,
                Payable = o.Total + o.VatAmount + o.SurchargeAmount + o.DeliveryFee,
                o.PaidAmount,
                o.OrderNo,
                o.CreatedAt,
                SaleAt = o.SaleDate ?? o.CreatedAt,
                o.Total,
            })
            .ToListAsync();
        var orderIds = orderRows.Select(o => o.Id).ToList();
        var completedIds = completedQuery.Select(o => o.Id);
        // Tiền hoàn trả khách trong ngày (theo ngày trả, mọi đơn của người xem) — chỉ để đối chiếu két;
        // doanh thu (netSales = Total) đã giảm khi trả hàng nên không trừ thêm.
        // Truy vấn con (mọi đơn của người xem / chi nhánh, mọi kỳ) — trước đây nạp hết mã đơn về máy chủ.
        var viewerOrderIds = string.IsNullOrWhiteSpace(effectiveStaff) && !effectiveEmployeeId.HasValue
            // Người xem không phải quản lý nhưng được xem cả cửa hàng mà chỉ thuộc chi nhánh A: trước đây null → «Trả
            // hàng» cộng cả chi nhánh khác. BranchRefundOrderIds tự trả null khi không giới hạn chi nhánh.
            ? BranchRefundOrderIds(storeId)
            // Gồm cả đơn đã xóa (trả hết rồi «Xóa khỏi danh sách»): phiếu thu / phiếu chi hoàn của chúng là tiền thật
            // trong két — trước đây xem theo nhân viên bỏ đơn xóa ở bên hoàn nhưng xem cả cửa hàng thì vẫn trừ.
            : ApplyStaffFilter(
                    dbContext.PosSaleOrders.AsNoTracking().IgnoreQueryFilters().Where(o => o.StoreId == storeId)
                        .ApplyBranchScope(HttpContext.BranchContext()),
                    effectiveStaff, effectiveEmployeeId, filter)
                .Select(o => o.Id);
        var refundTotal = await PosSaleReturnLedger.SumRefundsByReturnDateAsync(dbContext, storeId, fromDt, toDt, viewerOrderIds);

        var lineDiscountTotal = orderIds.Count == 0
            ? 0m
            : await dbContext.PosSaleOrderLines.AsNoTracking()
                .Where(l => l.StoreId == storeId && l.Deleted == null &&
                            completedIds.Contains(l.SaleOrderId))
                .SumAsync(l => (decimal?)l.DiscountAmount) ?? 0;

        // Đơn đã trả hàng: SubTotal / Total cùng trừ TIỀN HOÀN (đã chia giảm giá) còn giảm giá đơn / dòng giữ nguyên →
        // «Doanh thu» cộng ngược phần giảm giá của hàng đã trả (130.000 − 48.077 = 81.923 thay vì 80.000; trả hết còn
        // 5.000). Bỏ phần giảm giá của hàng trả khỏi cả doanh thu lẫn chiết khấu: Doanh thu − CK dòng − CK đơn − voucher
        // − điểm vẫn = DT ròng, nhưng từng dòng là số của hàng còn lại.
        if (orderIds.Count > 0)
        {
            var retShare = await PosSaleReturnLedger.ReturnedDiscountShareAsync(dbContext, storeId, completedIds);
            if (retShare.Count > 0)
            {
                var retIds = retShare.Keys.ToList();
                var retOrders = await completedQuery.Where(o => retIds.Contains(o.Id))
                    .Select(o => new { o.Id, o.Discount, o.VoucherDiscount, o.PointsDiscount })
                    .ToListAsync();
                foreach (var o in retOrders)
                {
                    var (lineDisc, orderDisc) = retShare[o.Id];
                    var (d, v, p) = PosSaleReturnLedger.SplitReturnedOrderDiscount(
                        orderDisc, o.Discount, o.VoucherDiscount, o.PointsDiscount);
                    orderDiscount -= d;
                    voucherDiscount -= v;
                    pointsDiscount -= p;
                    lineDiscountTotal -= lineDisc;
                    subTotal -= lineDisc + d + v + p;
                }
            }
        }

        string paymentLabel(PaymentMethodType method) => method switch
        {
            PaymentMethodType.Cash => "Tiền mặt",
            PaymentMethodType.BankTransfer => "Chuyển khoản",
            PaymentMethodType.VietQR => "VietQR",
            PaymentMethodType.Card => "Thẻ",
            PaymentMethodType.EWallet => "Ví điện tử",
            _ => "Khác",
        };

        // Phân tách theo từng dòng thu quỹ (marker sale), không theo chuỗi PaymentMethod gộp.
        var payments = new List<object>();
        var cashTotal = 0m;
        var saleFundIn = 0m;
        var saleInByOrder = new Dictionary<Guid, decimal>();
        // Đơn bán trong kỳ rồi bị hủy ở NGÀY SAU: phiếu thu gốc vẫn hiệu lực, ngày hủy có phiếu chi hoàn (trừ ở
        // LoadEodDebtAndRefundAsync). Bỏ phiếu thu đó (chỉ lấy đơn còn Hoàn thành) thì mở lại ngày bán mất tiền,
        // ngày hủy vẫn trừ → két âm. Hủy cùng ngày: phiếu thu đã vô hiệu nên không bị cộng.
        // Đơn đã XÓA trong kỳ (trả hết rồi «Xóa khỏi danh sách», đơn hủy ngày sau rồi xóa) vẫn có phiếu thu thật ngày bán,
        // còn phiếu chi hoàn của chúng luôn trừ theo ngày trả → trước đây bỏ phiếu thu (đơn Deleted) mà vẫn trừ phiếu chi
        // → «Tiền mặt két» âm. Tiền là tiền: phiếu thu của đơn đã xóa cũng cộng (doanh thu / số đơn vẫn bỏ đơn xóa).
        var cashOrders = ApplyStaffFilter(
            dbContext.PosSaleOrders.AsNoTracking().IgnoreQueryFilters()
                .Where(o => o.StoreId == storeId && o.IsActive &&
                            (o.SaleDate ?? o.CreatedAt) >= fromDt &&
                            (o.SaleDate ?? o.CreatedAt) < toDt &&
                            (o.Status == PosSaleOrderStatus.Completed || o.Status == PosSaleOrderStatus.Cancelled))
                .ApplyBranchScope(HttpContext.BranchContext()),
            effectiveStaff, effectiveEmployeeId, filter);
        // Dòng thu của đơn luôn ghi SAU khi tạo đơn → chặn dưới bằng đơn tạo sớm nhất trong kỳ.
        var earliestOrder = await cashOrders.MinAsync(o => (DateTime?)o.CreatedAt);
        // COD giao nội bộ: phiếu thu lập lúc shipper thu tiền (ngày phiếu = ngày thu). Trước đây gộp theo ngày BÁN và
        // không chặn trên → cuối ngày hôm bán (đã chốt) tự tăng 300.000đ tiền mặt khi hôm sau shipper nộp, còn cuối
        // ngày hôm thu (ca, sổ quỹ đều có) lại thiếu. Nay: phiếu của đơn trong kỳ chỉ tính tới hết kỳ; phiếu thu trong
        // kỳ của đơn bán trước kỳ (COD thu sau) tính vào kỳ thu.
        var cashVnStart = fromDt.AddHours(7);
        var cashVnEnd = toDt.AddHours(7);
        var lateCodOrderIdText = ApplyStaffFilter(
                dbContext.PosSaleOrders.AsNoTracking().IgnoreQueryFilters()
                    .Where(o => o.StoreId == storeId && o.IsActive &&
                                (o.SaleDate ?? o.CreatedAt) < fromDt &&
                                (o.Status == PosSaleOrderStatus.Completed || o.Status == PosSaleOrderStatus.Cancelled))
                    .ApplyBranchScope(HttpContext.BranchContext()),
                effectiveStaff, effectiveEmployeeId, filter)
            .Select(o => o.Id.ToString());
        var saleMarkerLen = PosFinanceSyncHelper.SaleMarker.Length;
        var lateCod = (await dbContext.CashTransactions.AsNoTracking().ApplyBranchScope(HttpContext.BranchContext())
                .Where(c => c.StoreId == storeId && c.Deleted == null && c.IsActive
                    && c.Status == CashTransactionStatus.Completed
                    && c.Type == CashTransactionType.Income
                    && c.TransactionDate >= cashVnStart && c.TransactionDate < cashVnEnd
                    && c.InternalNote != null
                    && c.InternalNote.StartsWith(PosFinanceSyncHelper.SaleMarker)
                    && lateCodOrderIdText.Contains(c.InternalNote.Substring(saleMarkerLen, 36)))
                .Select(c => new { c.InternalNote, c.PaymentMethod, c.Amount })
                .ToListAsync())
            .Where(c => ParseSaleOrderIdFromMarker(c.InternalNote).HasValue)
            .ToList();
        if (earliestOrder != null || lateCod.Count > 0)
        {
            var cashFrom = (earliestOrder ?? fromDt).AddDays(-1); // dư 1 ngày phòng lệch múi giờ giữa 2 bảng
            // Lọc phiếu theo đơn ngay trong SQL: mã đơn nằm sau «pos bán hàng #» (36 ký tự) ∈ đơn của kỳ — trước đây nạp
            // MỌI phiếu thu bán hàng từ đơn sớm nhất (cả cột) về máy chủ rồi mới lọc.
            var cashOrderIdText = cashOrders.Select(o => o.Id.ToString());
            var markerLen = PosFinanceSyncHelper.SaleMarker.Length;
            var matched = (await dbContext.CashTransactions.AsNoTracking().ApplyBranchScope(HttpContext.BranchContext())
                .Where(c => c.StoreId == storeId && c.Deleted == null && c.IsActive
                    && c.Status == CashTransactionStatus.Completed
                    && c.Type == CashTransactionType.Income
                    && c.CreatedAt >= cashFrom
                    && c.TransactionDate < cashVnEnd
                    && c.InternalNote != null
                    && c.InternalNote.StartsWith(PosFinanceSyncHelper.SaleMarker)
                    && cashOrderIdText.Contains(c.InternalNote.Substring(markerLen, 36)))
                .Select(c => new { c.InternalNote, c.PaymentMethod, c.Amount })
                .ToListAsync())
                .Where(c => ParseSaleOrderIdFromMarker(c.InternalNote).HasValue)
                .Concat(lateCod)
                .ToList();

            var paymentRows = matched
                .GroupBy(c => c.PaymentMethod)
                .Select(g => new
                {
                    paymentMethod = paymentLabel(g.Key),
                    total = g.Sum(x => x.Amount),
                    count = g.Count(),
                })
                .OrderByDescending(x => x.total)
                .ToList();
            payments = paymentRows.Cast<object>().ToList();
            saleInByOrder = matched
                .GroupBy(c => ParseSaleOrderIdFromMarker(c.InternalNote)!.Value)
                .ToDictionary(g => g.Key, g => g.Sum(x => x.Amount));
            cashTotal = paymentRows
                .FirstOrDefault(p => p.paymentMethod.Equals("Tiền mặt", StringComparison.OrdinalIgnoreCase))
                ?.total ?? 0m;
            saleFundIn = matched.Sum(x => x.Amount);
        }

        // Thực thu / công nợ của NGÀY BÁN = tiền thu lúc bán (phiếu thu bán hàng), không lấy PaidAmount: PaidAmount cộng dồn
        // cả tiền khách trả nợ về sau → xem lại ngày cũ «Thực thu» tăng, «Công nợ» về 0, lệch phiếu đã in / đã đối chiếu.
        // Cửa hàng chưa có phiếu thu bán hàng (dữ liệu cũ) → giữ PaidAmount.
        var orderMoney = orderRows;
        var useSaleTx = saleInByOrder.Count > 0;
        // Cọc đặt bàn đã trừ vào đơn: thu lúc đặt (phiếu thu cọc), không có phiếu thu bán hàng →
        // trước đây đơn trả hết bằng cọc bị tính «Ghi nợ», dù «Thực thu HĐ» ghi là gồm cọc trừ.
        var depositByOrder = orderIds.Count == 0
            ? new Dictionary<Guid, decimal>()
            : await dbContext.PosResourceReservations.AsNoTracking()
                .Where(x => x.StoreId == storeId
                    && x.DepositStatus == PosReservationDepositStatus.Applied
                    && x.DepositAppliedOrderId != null
                    && completedIds.Contains(x.DepositAppliedOrderId.Value))
                .GroupBy(x => x.DepositAppliedOrderId!.Value)
                .Select(g => new { g.Key, Sum = g.Sum(x => x.DepositPaid) })
                .ToDictionaryAsync(x => x.Key, x => x.Sum);
        decimal ReceivedOf(Guid id, decimal paid) => useSaleTx
            ? saleInByOrder.GetValueOrDefault(id) + depositByOrder.GetValueOrDefault(id)
            : paid;
        var actualReceived = orderMoney.Sum(o => ReceivedOf(o.Id, o.PaidAmount));
        var debtTotal = orderMoney.Sum(o => Math.Max(0, o.Payable - ReceivedOf(o.Id, o.PaidAmount)));

        object? products = null;
        if (includeProductDetail && orderIds.Count > 0)
        {
            products = PosReportLineExpand
                .Aggregate(await LoadSaleLinesForExpandAsync(storeId, orderIds))
                .Select(x => new
                {
                    productId = x.ProductId,
                    productName = x.ProductName,
                    qty = x.Qty,
                    revenue = x.Revenue,
                    lineDiscount = x.LineDiscount,
                })
                .ToList();
        }

        var offDaySrc = orderRows;
        var closedOffDayOrders = offDaySrc
            .Where(o => PosSaleStockHelper.IsClosedOffDay(o.OrderNo, o.CreatedAt, o.SaleAt))
            .Select(o =>
            {
                PosSaleStockHelper.TryParseHdOrderNoDate(o.OrderNo, out var noDate);
                return new
                {
                    orderNo = o.OrderNo,
                    draftedOn = VnTimeHelper.UtcToVn(o.CreatedAt).Date,
                    orderNoDate = noDate == default ? (DateTime?)null : noDate.Date,
                    saleDate = VnTimeHelper.UtcToVn(o.SaleAt).Date,
                    total = o.Total,
                };
            })
            .ToList();

        object? transactions = null;
        if (includeTransactions)
        {
            var txRows = await completedQuery
                .OrderBy(o => o.SaleDate ?? o.CreatedAt)
                .Select(o => new
                {
                    o.Id,
                    o.OrderNo,
                    DraftedAt = o.CreatedAt,
                    CreatedAt = o.SaleDate ?? o.CreatedAt,
                    qty = o.Lines.Sum(l => l.Qty),
                    revenue = o.SubTotal,
                    // Giảm giá = giảm cả đơn + voucher + đổi điểm (trước đây chỉ giảm cả đơn).
                    discount = o.Discount + o.VoucherDiscount + o.PointsDiscount,
                    vat = o.VatAmount,
                    rounding = 0m,
                    returnFee = 0m,
                    actualReceived = o.PaidAmount,
                    o.PaymentMethod,
                    o.SoldBy,
                    o.CreatedBy,
                })
                .ToListAsync();

            // Tiền đã hoàn của đơn (sổ trả hàng; phiếu cũ không cộng trùng combo, bỏ phiếu đã hủy).
            var returnedMap = (await PosSaleReturnLedger.ReturnedByOrderAsync(dbContext, storeId, orderIds))
                .ToDictionary(x => x.Key, x => x.Value.Refund);

            transactions = txRows.Select(t =>
            {
                var closedOff = PosSaleStockHelper.IsClosedOffDay(t.OrderNo, t.DraftedAt, t.CreatedAt);
                PosSaleStockHelper.TryParseHdOrderNoDate(t.OrderNo, out var noDate);
                return new
                {
                    t.OrderNo,
                    t.CreatedAt,
                    draftedAt = t.DraftedAt,
                    closedOffDay = closedOff,
                    note = closedOff
                        ? $"Chốt ngày khác · nháp {(noDate == default ? VnTimeHelper.UtcToVn(t.DraftedAt) : noDate):dd/MM}"
                        : (string?)null,
                    t.qty,
                    t.revenue,
                    otherIncome = 0m,
                    t.vat,
                    t.rounding,
                    returnFee = returnedMap.GetValueOrDefault(t.Id),
                    actualReceived = ReceivedOf(t.Id, t.actualReceived),
                    t.PaymentMethod,
                    t.SoldBy,
                    t.CreatedBy,
                };
            }).ToList();
        }

        var storeName = await dbContext.Stores.AsNoTracking()
            .Where(s => s.Id == storeId)
            .Select(s => s.Name)
            .FirstOrDefaultAsync();

        string? staffName = null;
        if (effectiveEmployeeId.HasValue)
            staffName = await ResolveEmployeeDisplayNameAsync(storeId, effectiveEmployeeId.Value);
        else if (!string.IsNullOrWhiteSpace(effectiveStaff))
            staffName = await ResolveStaffDisplayNameAsync(storeId, effectiveStaff);

        var depositEod = await LoadDepositEndOfDayAsync(
            storeId, fromDt, toDt, effectiveStaff, effectiveEmployeeId, filter);

        // Két / quỹ trong ngày còn có: tiền khách trả nợ (+) và tiền hoàn khách trả hàng (−).
        // Trước đây bỏ sót → «Tiền mặt két» lệch tiền thực trong két.
        var staffUser = await ResolveEodStaffUserAsync(effectiveStaff, effectiveEmployeeId, filter);
        var cashFlow = await LoadEodDebtAndRefundAsync(storeId, fromDt, toDt, viewerOrderIds,
            staffUser.StaffScoped, staffUser.UserId);
        // Phiếu thu / chi tiền mặt khác trong ngày (mua đá, chủ rút tiền, trả NCC tiền mặt…) — cùng cách tính tiền két
        // của ca thu ngân. Trước đây «Tiền mặt két» cuối ngày bỏ qua → lệch với tổng tiền các ca và tiền thật trong két.
        var otherCash = await LoadEodOtherCashAsync(storeId, fromDt, toDt, staffUser.StaffScoped, staffUser.UserId);
        var drawerCash = cashTotal + depositEod.CollectedCash - depositEod.RefundedCash
                         + cashFlow.DebtCash - cashFlow.RefundCash
                         + otherCash.In - otherCash.Out;
        // COD hãng trả là tiền vào quỹ ngân hàng (không vào két) — cộng vào «Quỹ vào», không cộng «Tiền mặt két».
        var codCollected = await SumCodRemittedAsync(storeId, fromDt, toDt, viewerOrderIds);
        var fundInToday = saleFundIn + depositEod.Collected - depositEod.Refunded
                          + cashFlow.Debt - cashFlow.Refund + codCollected;
        var otherIncome = depositEod.Forfeited;

        return Ok(AppResponse<object>.Success(new
        {
            from = fromVn,
            to = toVnEx.AddTicks(-1),
            dayStartHour = hour,
            overnight = hour > 0,
            filterBy = filter,
            canViewAllStaff,
            staffEmail = effectiveStaff,
            soldByEmployeeId = effectiveEmployeeId,
            staffName,
            storeName,
            generatedAt = DateTime.UtcNow,
            orderCount,
            orderDiscount,
            voucherDiscount,
            pointsDiscount,
            totalSales = subTotal,
            vat,
            surchargeTotal,
            deliveryFeeTotal,
            payableTotal,
            netSales,
            refundTotal,
            // Total đã trừ hàng trả → «sau hoàn trả» chính là doanh thu thuần (trước đây trừ hai lần).
            totalAfterRefund = netSales,
            canceledCount,
            canceledTotal,
            cashTotal,
            debtTotal,
            actualReceived,
            lineDiscountTotal,
            closedOffDayCount = closedOffDayOrders.Count,
            closedOffDayOrders,
            payments,
            products,
            transactions,
            depositCollected = depositEod.Collected,
            depositRefunded = depositEod.Refunded,
            depositForfeited = depositEod.Forfeited,
            depositHeld = depositEod.HeldOutstanding,
            depositApplied = depositEod.AppliedInPeriod,
            depositCollectedCash = depositEod.CollectedCash,
            depositRefundedCash = depositEod.RefundedCash,
            depositByPayment = depositEod.CollectedByPayment,
            drawerCash,
            fundInToday,
            codCollected,
            otherIncome,
            debtCollected = cashFlow.Debt,
            debtCollectedCash = cashFlow.DebtCash,
            refundPaid = cashFlow.Refund,
            refundPaidCash = cashFlow.RefundCash,
            // Thu / chi tiền mặt ngoài bán hàng (đã gồm trong drawerCash), kèm từng danh mục để hiện «Thu khác / Chi khác».
            otherCashIn = otherCash.In,
            otherCashOut = otherCash.Out,
            otherCashItems = otherCash.Items,
        }));
    }

    /// <summary>
    /// Phiếu thu / chi TIỀN MẶT trong kỳ (theo ngày phiếu, giờ VN) không thuộc bán hàng / thu nợ / trả khách / cọc — các
    /// khoản đó đã tính riêng ở «Tiền mặt két». Xem theo nhân viên: chỉ phiếu họ lập (như ca thu ngân).
    /// </summary>
    private async Task<(decimal In, decimal Out, List<object> Items)> LoadEodOtherCashAsync(
        Guid storeId, DateTime fromDt, DateTime toDt, bool staffScoped, Guid? staffUserId)
    {
        if (staffScoped && staffUserId == null) return (0, 0, []);
        var q = dbContext.CashTransactions.AsNoTracking().ApplyBranchScope(HttpContext.BranchContext())
            .Where(c => c.StoreId == storeId && c.Deleted == null && c.IsActive
                && c.Status == CashTransactionStatus.Completed
                && c.PaymentMethod == PaymentMethodType.Cash
                && c.TransactionDate >= fromDt.AddHours(7) && c.TransactionDate < toDt.AddHours(7)
                && (c.InternalNote == null
                    || (!c.InternalNote.StartsWith(PosFinanceSyncHelper.SaleMarker)
                        && !c.InternalNote.StartsWith(PosFinanceSyncHelper.CustomerPaymentMarker)
                        && !c.InternalNote.StartsWith(PosFinanceSyncHelper.CustomerReturnMarker)
                        && !c.InternalNote.StartsWith(PosFinanceSyncHelper.ReservationDepositMarker)
                        && !c.InternalNote.StartsWith(PosFinanceSyncHelper.ReservationDepositRefundMarker))));
        if (staffScoped)
            q = q.Where(c => c.CreatedByUserId == staffUserId);
        var rows = await q
            .GroupBy(c => new { c.Type, c.CategoryId })
            .Select(g => new { g.Key.Type, g.Key.CategoryId, Total = g.Sum(x => x.Amount), Count = g.Count() })
            .ToListAsync();
        var catIds = rows.Select(r => r.CategoryId).Distinct().ToList();
        // Danh mục đã xóa vẫn lấy tên (phiếu cũ vẫn tính tiền).
        var catNames = catIds.Count == 0
            ? new Dictionary<Guid, string>()
            : await dbContext.TransactionCategories.AsNoTracking().IgnoreQueryFilters()
                .Where(c => catIds.Contains(c.Id))
                .ToDictionaryAsync(c => c.Id, c => c.Name);
        var items = rows
            .OrderBy(r => r.Type).ThenByDescending(r => r.Total)
            .Select(r => (object)new
            {
                type = r.Type == CashTransactionType.Income ? "in" : "out",
                category = catNames.TryGetValue(r.CategoryId, out var cn) && !string.IsNullOrWhiteSpace(cn) ? cn : "Khác",
                total = r.Total,
                count = r.Count,
            })
            .ToList();
        return (rows.Where(r => r.Type == CashTransactionType.Income).Sum(r => r.Total),
            rows.Where(r => r.Type == CashTransactionType.Expense).Sum(r => r.Total),
            items);
    }

    /// <summary>Danh sách nhân viên có phát sinh bán hàng (admin/manager).</summary>
    [HttpGet("end-of-day/staff")]
    [RequireModulePermission("PosReportEndOfDay", ModulePermissionAction.View)]
    public async Task<ActionResult<AppResponse<object>>> GetEndOfDayStaff(
        [FromQuery] DateTime? from,
        [FromQuery] DateTime? to,
        [FromQuery] string filterBy = "soldByEmployee",
        [FromQuery] int? dayStartHour = null)
    {
        var storeId = RequiredStoreId;
        var hour = await ResolveReportDayStartHourAsync(storeId, dayStartHour);
        var (fromDt, toDt, _, _) = ResolvePosRange(from, to, hour);
        var filter = filterBy.Equals("createdBy", StringComparison.OrdinalIgnoreCase)
            ? "createdBy"
            : filterBy.Equals("soldBy", StringComparison.OrdinalIgnoreCase)
                ? "soldBy"
                : "soldByEmployee";

        if (!await CanViewAllEndOfDayStaffAsync())
        {
            var email = CurrentUserEmail ?? "";
            var selfId = EmployeeId;
            var selfName = selfId.HasValue
                ? await ResolveEmployeeDisplayNameAsync(storeId, selfId.Value)
                : (string.IsNullOrWhiteSpace(email)
                    ? null
                    : await ResolveStaffDisplayNameAsync(storeId, email));
            return Ok(AppResponse<object>.Success(new[]
            {
                new
                {
                    email,
                    employeeId = selfId,
                    displayName = selfName ?? email,
                    isSelf = true,
                },
            }));
        }

        var orderQuery = dbContext.PosSaleOrders.AsNoTracking()
            .Where(o => o.StoreId == storeId && o.Deleted == null && o.IsActive &&
                        o.Status == PosSaleOrderStatus.Completed &&
                        (o.SaleDate ?? o.CreatedAt) >= fromDt &&
                        (o.SaleDate ?? o.CreatedAt) < toDt)
            .ApplyBranchScope(HttpContext.BranchContext());

        if (filter == "soldByEmployee")
        {
            var employeeIds = await orderQuery.Where(o => o.SoldByEmployeeId != null)
                .Select(o => o.SoldByEmployeeId!.Value)
                .Distinct()
                .ToListAsync();
            // Gồm nhân viên đã xóa / nghỉ mà có bán trong kỳ — trước đây biến mất: tổng từng người ≠ tổng cửa hàng.
            var employees = await dbContext.Employees.AsNoTracking().IgnoreQueryFilters()
                .Where(e => employeeIds.Contains(e.Id) && e.StoreId == storeId)
                .Select(e => new
                {
                    e.Id,
                    Name = (e.LastName + " " + e.FirstName).Trim(),
                    e.CompanyEmail,
                })
                .OrderBy(e => e.Name)
                .ToListAsync();
            var employeeItems = employees.Select(e => new
            {
                email = e.CompanyEmail,
                employeeId = (Guid?)e.Id,
                displayName = string.IsNullOrWhiteSpace(e.Name) ? e.CompanyEmail ?? e.Id.ToString() : e.Name,
                isSelf = EmployeeId.HasValue && e.Id == EmployeeId.Value,
            }).ToList();
            if (await orderQuery.AnyAsync(o => o.SoldByEmployeeId == null))
                employeeItems.Add(new
                {
                    email = (string?)null,
                    employeeId = (Guid?)Guid.Empty,
                    displayName = "Chưa gắn nhân viên",
                    isSelf = false,
                });
            return Ok(AppResponse<object>.Success(employeeItems));
        }

        var emails = filter == "createdBy"
            ? await orderQuery.Where(o => o.CreatedBy != null)
                .Select(o => o.CreatedBy!)
                .Distinct()
                .OrderBy(e => e)
                .ToListAsync()
            : await orderQuery.Where(o => o.SoldBy != null)
                .Select(o => o.SoldBy!)
                .Distinct()
                .OrderBy(e => e)
                .ToListAsync();

        var nameMap = await ResolveStaffDisplayNamesAsync(storeId, emails);
        var items = emails.Select(e => new
        {
            email = e,
            employeeId = (Guid?)null,
            displayName = nameMap.GetValueOrDefault(e) ?? e,
            isSelf = e.Equals(CurrentUserEmail, StringComparison.OrdinalIgnoreCase),
        }).ToList();

        return Ok(AppResponse<object>.Success(items));
    }

    [HttpGet("customer-debt")]
    [RequireModulePermission("PosReportDebt", ModulePermissionAction.View)]
    public async Task<ActionResult<AppResponse<object>>> CustomerDebtReport(
        [FromQuery] string? search,
        [FromQuery] decimal? debtFrom,
        [FromQuery] decimal? debtTo,
        [FromQuery] bool includeZeroDebt = false,
        [FromQuery] int? page = null,
        [FromQuery] int? pageSize = null)
    {
        var storeId = RequiredStoreId;
        // Xem theo chi nhánh: công nợ = phần còn nợ của các đơn thuộc chi nhánh đó (khách mua ở nhiều chi nhánh có nợ riêng từng nơi).
        var bctx = HttpContext.BranchContext();
        var branchScoped = bctx is { StoreUsesBranches: true } && (bctx.FilterBranchId != null || bctx.AllowedBranchIds != null);
        // Cửa hàng chỉ có một chi nhánh: nợ của chi nhánh chính là nợ khách. Cộng theo đơn thì bỏ sót nợ đầu kỳ, điều chỉnh,
        // nên lệch với số ở màn Khách hàng.
        if (branchScoped && (await BranchStockService.GetStoreBranchesAsync(dbContext, storeId)).Count <= 1) branchScoped = false;
        var custQ = dbContext.PosCustomers.AsNoTracking()
            .Where(c => c.StoreId == storeId && c.Deleted == null && c.IsActive);
        if (branchScoped)
        {
            var branchCustomerIds = dbContext.PosSaleOrders.AsNoTracking()
                .Where(o => o.StoreId == storeId && o.Deleted == null && o.Status == PosSaleOrderStatus.Completed &&
                            o.CustomerId != null &&
                            o.Total + o.VatAmount + o.SurchargeAmount + o.DeliveryFee > o.PaidAmount)
                .ApplyBranchScope(bctx).Select(o => o.CustomerId!.Value);
            custQ = custQ.Where(c => branchCustomerIds.Contains(c.Id));
        }
        else if (!includeZeroDebt) custQ = custQ.Where(c => c.CurrentDebt > 0);
        if (!string.IsNullOrWhiteSpace(search))
        {
            var s = search.Trim().ToLower();
            custQ = custQ.Where(c =>
                c.Name.ToLower().Contains(s) ||
                c.CustomerCode.ToLower().Contains(s) ||
                (c.Phone != null && c.Phone.Contains(s)));
        }
        if (!branchScoped)
        {
            if (debtFrom.HasValue) custQ = custQ.Where(c => c.CurrentDebt >= debtFrom);
            if (debtTo.HasValue) custQ = custQ.Where(c => c.CurrentDebt <= debtTo);
        }

        var customers = await custQ
            .OrderByDescending(c => c.CurrentDebt)
            .ThenBy(c => c.Name)
            .Select(c => new
            {
                c.Id,
                c.CustomerCode,
                c.Name,
                c.Phone,
                c.TotalPurchase,
                c.CurrentDebt,
                c.PointBalance,
            })
            .ToListAsync();

        // Đơn còn nợ của các khách trong danh sách (truy vấn con, không gửi lại mảng mã khách); tra theo khách một lần
        // — trước đây mỗi khách lọc lại toàn bộ đơn nợ (N khách × M đơn).
        var customerIds = custQ.Select(c => c.Id);
        var unpaidOrders = customers.Count == 0
            ? []
            : await dbContext.PosSaleOrders.AsNoTracking()
                .Where(o => o.StoreId == storeId && o.Deleted == null &&
                            o.Status == PosSaleOrderStatus.Completed &&
                            o.CustomerId != null && customerIds.Contains(o.CustomerId.Value) &&
                            o.Total + o.VatAmount + o.SurchargeAmount + o.DeliveryFee > o.PaidAmount)
                .ApplyBranchScope(bctx)
                .Select(o => new
                {
                    CustomerId = o.CustomerId!.Value,
                    Due = o.Total + o.VatAmount + o.SurchargeAmount + o.DeliveryFee - o.PaidAmount,
                    BizAt = o.SaleDate ?? o.CreatedAt,
                })
                .ToListAsync();
        var unpaidByCustomer = unpaidOrders.ToLookup(x => x.CustomerId);

        // Tuổi nợ theo ngày Việt Nam (trước đây ngày UTC: đơn bán 0h–7h sáng bị tính lùi một ngày).
        var today = DateTime.UtcNow;
        static int AgingBucket(DateTime bizAt, DateTime _)
        {
            var days = PosDebtPolicy.AgeDaysVn(bizAt);
            if (days <= 30) return 0;
            if (days <= 60) return 1;
            if (days <= 90) return 2;
            return 3;
        }

        var items = customers.Select(c =>
        {
            var rows = unpaidByCustomer[c.Id].ToList();
            // Nợ khách đã giảm ngoài đơn (điều chỉnh giảm, cấn trừ… không ghi vào PaidAmount của đơn) → tổng còn nợ của
            // các đơn lớn hơn nợ hiện tại. Trước đây tuổi nợ vẫn cộng đủ các đơn → biểu đồ tuổi nợ > «Tổng nợ phải thu»,
            // khách nợ 0 vẫn có nợ quá hạn. Phần đã giảm coi như trả cho đơn CŨ nhất (như thu nợ FIFO): chỉ giữ phần
            // mới nhất, tổng tuổi nợ = nợ hiện tại.
            var aged = rows.Select(x => (x.BizAt, x.Due)).ToList();
            if (!branchScoped && aged.Sum(x => x.Due) > c.CurrentDebt)
            {
                var left = Math.Max(0m, c.CurrentDebt);
                aged = rows.OrderByDescending(x => x.BizAt)
                    .Select(x =>
                    {
                        var take = Math.Min(x.Due, left);
                        left -= take;
                        return (x.BizAt, Due: take);
                    })
                    .Where(x => x.Due > 0)
                    .ToList();
            }
            decimal BucketSum(int bucket) =>
                aged.Where(x => AgingBucket(x.BizAt, today) == bucket).Sum(x => x.Due);
            var d0 = BucketSum(0);
            var d31 = BucketSum(1);
            var d61 = BucketSum(2);
            var d90 = BucketSum(3);
            return new
            {
                c.Id,
                c.CustomerCode,
                c.Name,
                c.Phone,
                c.TotalPurchase,
                CurrentDebt = branchScoped ? rows.Sum(x => x.Due) : c.CurrentDebt,
                totalDebtAllBranches = c.CurrentDebt,
                c.PointBalance,
                openOrderCount = aged.Count,
                openOrderDebt = aged.Sum(x => x.Due),
                // Nợ không gắn đơn (nhập nợ đầu kỳ / điều chỉnh) — không có tuổi nợ.
                debtOther = Math.Max(0, (branchScoped ? rows.Sum(x => x.Due) : c.CurrentDebt) - aged.Sum(x => x.Due)),
                debt0To30 = d0,
                debt31To60 = d31,
                debt61To90 = d61,
                debtOver90 = d90,
            };
        }).ToList();
        if (branchScoped)
            items = items.Where(x => (includeZeroDebt || x.CurrentDebt > 0)
                                     && (!debtFrom.HasValue || x.CurrentDebt >= debtFrom)
                                     && (!debtTo.HasValue || x.CurrentDebt <= debtTo))
                .OrderByDescending(x => x.CurrentDebt).ThenBy(x => x.Name).ToList();

        // Tổng trên mọi khách; ?page=&pageSize= chỉ cắt danh sách trả về (cửa hàng nhiều khách nợ: trước đây trả hết
        // hàng chục nghìn dòng — vài MB — mỗi lần mở báo cáo). Không truyền → như cũ, trả đủ (xuất Excel).
        var paged = page.HasValue || pageSize.HasValue;
        var size = Math.Clamp(pageSize ?? 100, 1, 500);
        var pageNo = Math.Max(1, page ?? 1);
        return Ok(AppResponse<object>.Success(new
        {
            totalCustomers = items.Count,
            // «Gồm khách nợ 0»: khách trả dư (nợ âm) không làm giảm «Tổng nợ phải thu», không đếm là «khách còn nợ» —
            // trước đây bật / tắt tùy chọn này làm đổi tổng nợ.
            debtorCount = items.Count(x => x.CurrentDebt > 0),
            sumDebt = items.Sum(x => Math.Max(0, x.CurrentDebt)),
            sumCredit = items.Sum(x => Math.Max(0, -x.CurrentDebt)),
            sumOpenOrderDebt = items.Sum(x => x.openOrderDebt),
            sumDebt0To30 = items.Sum(x => x.debt0To30),
            sumDebt31To60 = items.Sum(x => x.debt31To60),
            sumDebt61To90 = items.Sum(x => x.debt61To90),
            sumDebtOver90 = items.Sum(x => x.debtOver90),
            // Nợ không gắn đơn (nhập nợ đầu kỳ / điều chỉnh) — không có tuổi nợ; trước đây biểu đồ tuổi nợ bỏ sót phần này.
            sumDebtOther = items.Sum(x => x.debtOther),
            page = paged ? pageNo : (int?)null,
            pageSize = paged ? size : (int?)null,
            items = paged ? items.Skip((pageNo - 1) * size).Take(size).ToList() : items,
        }));
    }

    async Task<int> ResolveReportDayStartHourAsync(Guid storeId, int? overrideHour)
    {
        if (overrideHour.HasValue) return Math.Clamp(overrideHour.Value, 0, 23);
        var h = await dbContext.PosStoreSellSettings.AsNoTracking()
            .Where(s => s.StoreId == storeId && s.Deleted == null)
            .Select(s => (int?)s.ReportDayStartHour)
            .FirstOrDefaultAsync();
        return Math.Clamp(h ?? 0, 0, 23);
    }

    static IQueryable<PosProduct> ApplyGoodsProductScope(
        IQueryable<PosProduct> query,
        bool includeGoods,
        bool includeService,
        bool includeCombo,
        bool activeOnly,
        bool inactiveOnly)
    {
        if (!includeGoods || !includeService || !includeCombo)
        {
            query = query.Where(p =>
                (includeGoods && (p.ProductType == PosProductType.Goods ||
                                  p.ProductType == PosProductType.Material ||
                                  p.ProductType == PosProductType.Topping)) ||
                (includeService && p.ProductType == PosProductType.Service) ||
                (includeCombo && p.ProductType == PosProductType.Combo));
        }

        if (activeOnly && !inactiveOnly)
            query = query.Where(p => p.IsActive);
        else if (inactiveOnly && !activeOnly)
            query = query.Where(p => !p.IsActive);

        return query;
    }

    static IQueryable<PosProduct> ApplyGoodsInventoryFilter(
        IQueryable<PosProduct> query,
        string? inventoryStatus)
    {
        if (string.IsNullOrWhiteSpace(inventoryStatus)) return query;
        return inventoryStatus.Trim().ToLowerInvariant() switch
        {
            "belowmin" => query.Where(p => p.MinStockQty > 0 && p.OnHandQty < p.MinStockQty),
            "abovemin" => query.Where(p => p.MaxStockQty > 0 && p.OnHandQty > p.MaxStockQty),
            "instock" => query.Where(p => p.OnHandQty > 0),
            "outofstock" => query.Where(p => p.OnHandQty <= 0),
            _ => query,
        };
    }

    static (DateTime fromUtc, DateTime toUtcExclusive, DateTime fromVn, DateTime toVnExclusive)
        ResolvePosRange(DateTime? from, DateTime? to, int dayStartHour, int? defaultLookbackDays = null)
    {
        DateTime? defFrom = null;
        DateTime? defTo = null;
        if (defaultLookbackDays is int days)
        {
            var biz = VnTimeHelper.ResolveBusinessDate(VnTimeHelper.NowVn(), dayStartHour);
            defTo = biz;
            defFrom = biz.AddDays(-Math.Max(0, days));
        }
        var r = ReportHelpers.PosBusinessRange(from, to, dayStartHour, defFrom, defTo);
        // Chặn khoảng thời gian quá dài (vd. từ năm 2000): mọi báo cáo POS đều gom dữ liệu trong khoảng này.
        const int maxDays = 1100;
        if ((r.toUtcExclusive - r.fromUtc).TotalDays > maxDays)
            r = (r.toUtcExclusive.AddDays(-maxDays), r.toUtcExclusive, r.toVnExclusive.AddDays(-maxDays), r.toVnExclusive);
        return r;
    }

    /// <summary>
    /// Xem tổng kết mọi nhân viên: quản lý/admin, hoặc quyền Sửa/Duyệt module cuối ngày / hub báo cáo.
    /// Thu ngân / nhân viên bán (chỉ Xem/Xuất) bị khóa theo tài khoản đang đăng nhập.
    /// </summary>
    private async Task<bool> CanViewAllEndOfDayStaffAsync(CancellationToken ct = default)
    {
        if (IsManager) return true;
        var uid = CurrentUserId;
        var role = CurrentUserRole;
        var storeId = CurrentStoreId;
        if (await modulePermissionService.HasPermissionAsync(
                uid, role, storeId, "PosReportEndOfDay", ModulePermissionAction.Edit, ct))
            return true;
        if (await modulePermissionService.HasPermissionAsync(
                uid, role, storeId, "PosReportEndOfDay", ModulePermissionAction.Approve, ct))
            return true;
        if (await modulePermissionService.HasPermissionAsync(
                uid, role, storeId, "PosSalesReport", ModulePermissionAction.Edit, ct))
            return true;
        return false;
    }

    /// <summary>
    /// Tiền hoàn trả tính theo ngày trả nên cần đơn của chi nhánh đang lọc (mọi kỳ). Không lọc chi nhánh → null (cả cửa hàng).
    /// </summary>
    private IQueryable<Guid>? BranchRefundOrderIds(Guid storeId)
    {
        var ctx = HttpContext.BranchContext();
        if (ctx is not { StoreUsesBranches: true } || (ctx.FilterBranchId == null && ctx.AllowedBranchIds == null)) return null;
        // Truy vấn con — trước đây nạp MỌI đơn của chi nhánh (mọi kỳ) về máy chủ ở mỗi lần xem báo cáo.
        // Gồm đơn đã xóa (trả hết rồi xóa): xem cả cửa hàng (null) vẫn tính tiền hoàn của chúng → lọc chi nhánh cũng vậy,
        // không thì cùng một ngày, lọc chi nhánh và không lọc ra tiền hoàn khác nhau.
        return dbContext.PosSaleOrders.AsNoTracking().IgnoreQueryFilters()
            .Where(o => o.StoreId == storeId)
            .ApplyBranchScope(ctx).Select(o => o.Id);
    }

    internal sealed record OrderTotals(decimal Revenue, decimal Vat, decimal Paid, decimal Discount, int Count);

    /// <summary>Tổng tiền / VAT / đã trả / giảm giá đơn + số đơn trong một truy vấn (trước đây 4–5 lần quét đơn).</summary>
    static async Task<OrderTotals> OrderTotalsAsync(IQueryable<PosSaleOrder> orders) =>
        await orders.GroupBy(o => 1)
            .Select(g => new OrderTotals(
                g.Sum(o => o.Total), g.Sum(o => o.VatAmount), g.Sum(o => o.PaidAmount),
                g.Sum(o => o.Discount + o.VoucherDiscount + o.PointsDiscount), g.Count()))
            .FirstOrDefaultAsync()
        ?? new OrderTotals(0, 0, 0, 0, 0);

    /// <summary>Tồn theo chi nhánh đang lọc / được phép xem (cộng các chi nhánh). null = báo cáo tồn cả cửa hàng.</summary>
    private IQueryable<PosSaleOrder> ScopeOrdersForViewer(IQueryable<PosSaleOrder> query)
    {
        // Chi nhánh: ?branchId= hoặc giới hạn theo chi nhánh được phép xem.
        query = query.ApplyBranchScope(HttpContext.BranchContext());
        if (IsManager) return query;
        var filter = EmployeeId.HasValue ? "soldByEmployee" : "soldBy";
        return ApplyStaffFilter(query, CurrentUserEmail, EmployeeId, filter);
    }

    /// <summary>Dòng bán thuần: trừ hàng khách trả, phân bổ giảm giá đơn / voucher / điểm, SL theo đơn vị cơ bản.</summary>
    private Task<List<PosReportLineExpand.LineIn>> LoadSaleLinesForExpandAsync(
        Guid storeId, IReadOnlyCollection<Guid> orderIds) =>
        PosReportMoney.NetLinesAsync(dbContext, storeId, orderIds);

    /// <summary>
    /// Thu nợ khách và hoàn tiền trả hàng trong kỳ (theo ngày phiếu thu chi — giờ VN).
    /// <paramref name="viewerOrderIds"/> ≠ null: chỉ phiếu gắn đơn của nhân viên đang xem.
    /// </summary>
    /// <summary>
    /// Tiền COD hãng vận chuyển chuyển về trong kỳ (phiếu «pos cod #{đơn}»). Đơn COD không có phiếu thu lúc bán —
    /// tiền chỉ về khi hãng trả, nên trước đây «Thực nhận» / «Quỹ vào hôm nay» không bao giờ có khoản này.
    /// <paramref name="orderScope"/> null = mọi đơn (quản lý).
    /// </summary>
    private async Task<decimal> SumCodRemittedAsync(
        Guid storeId, DateTime fromDt, DateTime toDt, IQueryable<Guid>? orderScope)
    {
        var q = dbContext.CashTransactions.AsNoTracking().ApplyBranchScope(HttpContext.BranchContext())
            .Where(c => c.StoreId == storeId && c.Deleted == null && c.IsActive
                && c.Status == CashTransactionStatus.Completed
                && c.Type == CashTransactionType.Income
                && c.InternalNote != null
                && c.InternalNote.StartsWith(PosFinanceSyncHelper.CodReceiptMarker)
                && c.TransactionDate >= fromDt.AddHours(7) && c.TransactionDate < toDt.AddHours(7));
        if (orderScope != null)
            q = q.Where(c => orderScope.Any(id => c.InternalNote == PosFinanceSyncHelper.CodReceiptMarker + id.ToString()));
        return await q.SumAsync(c => (decimal?)c.Amount) ?? 0m;
    }

    private async Task<(decimal Debt, decimal DebtCash, decimal Refund, decimal RefundCash)> LoadEodDebtAndRefundAsync(
        Guid storeId, DateTime fromDt, DateTime toDt, IQueryable<Guid>? viewerOrderIds,
        bool staffScoped = false, Guid? staffUserId = null)
    {
        var rows = await dbContext.CashTransactions.AsNoTracking().ApplyBranchScope(HttpContext.BranchContext())
            .Where(c => c.StoreId == storeId && c.Deleted == null && c.IsActive
                && c.Status == CashTransactionStatus.Completed
                && c.TransactionDate >= fromDt.AddHours(7) && c.TransactionDate < toDt.AddHours(7)
                && c.InternalNote != null
                && (c.InternalNote.StartsWith(PosFinanceSyncHelper.CustomerPaymentMarker)
                    || c.InternalNote.StartsWith(PosFinanceSyncHelper.CustomerReturnMarker)))
            .Select(c => new { c.Type, c.Amount, c.PaymentMethod, Note = c.InternalNote!, c.CreatedByUserId })
            .ToListAsync();
        if (rows.Count == 0) return (0, 0, 0, 0);

        static Guid? IdAfter(string note, string prefix)
        {
            var rest = note[prefix.Length..];
            var pipe = rest.IndexOf('|');
            return Guid.TryParse(pipe >= 0 ? rest[..pipe] : rest, out var id) ? id : null;
        }

        var paymentOrder = new Dictionary<Guid, Guid?>();
        HashSet<Guid>? scope = null;
        if (viewerOrderIds != null)
        {
            var payIds = rows.Where(r => r.Note.StartsWith(PosFinanceSyncHelper.CustomerPaymentMarker))
                .Select(r => IdAfter(r.Note, PosFinanceSyncHelper.CustomerPaymentMarker))
                .Where(id => id.HasValue).Select(id => id!.Value).Distinct().ToList();
            // Gồm phiếu thu nợ đã hủy (phiếu chi hủy thu nợ vẫn cần biết đơn của phiếu gốc).
            paymentOrder = await dbContext.PosCustomerPayments.AsNoTracking().IgnoreQueryFilters()
                .Where(p => p.StoreId == storeId && payIds.Contains(p.Id))
                .ToDictionaryAsync(p => p.Id, p => p.SaleOrderId);
            // Chỉ hỏi các đơn có phiếu trong ngày có thuộc phạm vi người xem không.
            var candidates = rows.Where(r => r.Note.StartsWith(PosFinanceSyncHelper.CustomerReturnMarker))
                .Select(r => IdAfter(r.Note, PosFinanceSyncHelper.CustomerReturnMarker))
                .Concat(paymentOrder.Values)
                .Where(id => id.HasValue).Select(id => id!.Value).Distinct().ToList();
            scope = (await viewerOrderIds.Where(id => candidates.Contains(id)).ToListAsync()).ToHashSet();
        }

        bool InScope(string note, Guid createdBy)
        {
            if (scope == null) return true;
            var isPayment = !note.StartsWith(PosFinanceSyncHelper.CustomerReturnMarker);
            Guid? orderId = !isPayment
                ? IdAfter(note, PosFinanceSyncHelper.CustomerReturnMarker)
                : IdAfter(note, PosFinanceSyncHelper.CustomerPaymentMarker) is Guid pid
                    ? paymentOrder.GetValueOrDefault(pid)
                    : null;
            // Thu nợ chung (không gắn đơn): xem cả cửa hàng → tính; xem một nhân viên → tính nếu họ lập phiếu (như
            // báo cáo ca). Trước đây luôn bỏ → khoản thu nợ tiền mặt không có trong «Tiền mặt két» cuối ngày.
            if (isPayment && orderId == null)
                return !staffScoped || (staffUserId.HasValue && createdBy == staffUserId.Value);
            return orderId.HasValue && scope.Contains(orderId.Value);
        }

        // Phiếu chi «hủy thu nợ» (hủy phiếu thu nợ của ngày / ca đã chốt) mang cùng tiền tố → tính âm vào thu nợ của ngày lập.
        var debt = rows.Where(r => r.Note.StartsWith(PosFinanceSyncHelper.CustomerPaymentMarker)
                                   && InScope(r.Note, r.CreatedByUserId))
            .Select(r => new { r.PaymentMethod, Amount = r.Type == CashTransactionType.Income ? r.Amount : -r.Amount })
            .ToList();
        // Phiếu thu lại (hủy phiếu trả của ngày đã chốt) mang cùng tiền tố → tính âm vào tiền hoàn của ngày lập.
        var refund = rows.Where(r => r.Note.StartsWith(PosFinanceSyncHelper.CustomerReturnMarker)
                                     && InScope(r.Note, r.CreatedByUserId))
            .Select(r => new { r.PaymentMethod, Amount = r.Type == CashTransactionType.Expense ? r.Amount : -r.Amount })
            .ToList();
        return (debt.Sum(r => r.Amount),
            debt.Where(r => r.PaymentMethod == PaymentMethodType.Cash).Sum(r => r.Amount),
            refund.Sum(r => r.Amount),
            refund.Where(r => r.PaymentMethod == PaymentMethodType.Cash).Sum(r => r.Amount));
    }

    internal static Guid? ParseSaleOrderIdFromMarker(string? note)
    {
        if (string.IsNullOrEmpty(note)) return null;
        var prefix = PosFinanceSyncHelper.SaleMarker;
        if (!note.StartsWith(prefix, StringComparison.OrdinalIgnoreCase)) return null;
        var rest = note[prefix.Length..];
        var pipe = rest.IndexOf('|');
        var idPart = pipe >= 0 ? rest[..pipe] : rest;
        return Guid.TryParse(idPart, out var id) ? id : null;
    }

    private static IQueryable<PosSaleOrder> ApplyStaffFilter(
        IQueryable<PosSaleOrder> query,
        string? staffEmail,
        Guid? soldByEmployeeId,
        string filterBy)
    {
        // Guid.Empty = «Chưa gắn nhân viên»: đơn không gắn hồ sơ NV (chủ quán tự bán…) — trước đây không lọc ra được.
        if (soldByEmployeeId == Guid.Empty &&
            !filterBy.Equals("createdBy", StringComparison.OrdinalIgnoreCase))
            return query.Where(o => o.SoldByEmployeeId == null);
        // Ưu tiên SoldByEmployeeId khi có — khớp hồ sơ NV, không so tên với email.
        if (soldByEmployeeId.HasValue &&
            !filterBy.Equals("createdBy", StringComparison.OrdinalIgnoreCase))
            return query.Where(o => o.SoldByEmployeeId == soldByEmployeeId);

        if (string.IsNullOrWhiteSpace(staffEmail)) return query;
        if (filterBy.Equals("createdBy", StringComparison.OrdinalIgnoreCase))
            return query.Where(o => o.CreatedBy == staffEmail);

        // soldBy: tên NV hoặc email đăng nhập (CreatedBy)
        return query.Where(o => o.SoldBy == staffEmail || o.CreatedBy == staffEmail);
    }

    private async Task<string?> ResolveEmployeeDisplayNameAsync(Guid storeId, Guid employeeId)
    {
        var emp = await dbContext.Employees.AsNoTracking()
            .Where(e => e.Id == employeeId && e.StoreId == storeId && e.Deleted == null)
            .Select(e => new { Name = (e.LastName + " " + e.FirstName).Trim(), e.CompanyEmail })
            .FirstOrDefaultAsync();
        if (emp == null) return null;
        return !string.IsNullOrWhiteSpace(emp.Name) ? emp.Name : emp.CompanyEmail;
    }

    private async Task<string?> ResolveStaffDisplayNameAsync(Guid storeId, string email)
    {
        var map = await ResolveStaffDisplayNamesAsync(storeId, [email]);
        return map.GetValueOrDefault(email);
    }

    private async Task<Dictionary<string, string>> ResolveStaffDisplayNamesAsync(
        Guid storeId, IEnumerable<string> emails)
    {
        var list = emails.Where(e => !string.IsNullOrWhiteSpace(e)).Distinct().ToList();
        if (list.Count == 0) return new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);

        var employees = await dbContext.Employees.AsNoTracking()
            .Where(e => e.StoreId == storeId && e.Deleted == null &&
                        list.Contains(e.CompanyEmail))
            .Select(e => new { e.CompanyEmail, Name = (e.LastName + " " + e.FirstName).Trim() })
            .ToListAsync();

        var result = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
        foreach (var e in employees)
        {
            if (!string.IsNullOrWhiteSpace(e.CompanyEmail) && !string.IsNullOrWhiteSpace(e.Name))
                result[e.CompanyEmail] = e.Name;
        }
        return result;
    }

    private sealed record DepositEodBlock(
        decimal Collected,
        decimal Refunded,
        decimal Forfeited,
        decimal HeldOutstanding,
        decimal AppliedInPeriod,
        decimal CollectedCash,
        decimal RefundedCash,
        List<object> CollectedByPayment);

    private static string CashPayLabel(PaymentMethodType method) => method switch
    {
        PaymentMethodType.Cash => "Tiền mặt",
        PaymentMethodType.BankTransfer => "Chuyển khoản",
        PaymentMethodType.VietQR => "VietQR",
        PaymentMethodType.Card => "Thẻ",
        PaymentMethodType.EWallet => "Ví điện tử",
        _ => "Khác",
    };

    /// <summary>Tài khoản đăng nhập của nhân viên đang xem báo cáo cuối ngày (để lọc phiếu do họ lập).</summary>
    private async Task<(Guid? UserId, string? Email, bool StaffScoped)> ResolveEodStaffUserAsync(
        string? staffEmail, Guid? soldByEmployeeId, string filterBy)
    {
        Guid? userId = null;
        var email = staffEmail?.Trim();
        var byEmployee = soldByEmployeeId.HasValue && soldByEmployeeId != Guid.Empty
                         && !filterBy.Equals("createdBy", StringComparison.OrdinalIgnoreCase);
        if (byEmployee)
        {
            var emp = await dbContext.Employees.AsNoTracking()
                .Where(e => e.Id == soldByEmployeeId && e.Deleted == null)
                .Select(e => new { e.ApplicationUserId, e.CompanyEmail })
                .FirstOrDefaultAsync();
            userId = emp?.ApplicationUserId;
            if (string.IsNullOrWhiteSpace(email))
                email = emp?.CompanyEmail;
        }
        if (userId == null && !string.IsNullOrWhiteSpace(email))
        {
            userId = await dbContext.Users.AsNoTracking()
                .Where(u => u.Email == email)
                .Select(u => (Guid?)u.Id)
                .FirstOrDefaultAsync();
        }
        var scoped = byEmployee || !string.IsNullOrWhiteSpace(staffEmail);
        return (userId, email, scoped);
    }

    /// <summary>
    /// Lịch đặt không có cột chi nhánh → lọc theo chi nhánh của bàn / phòng (null = trụ sở), như bàn đang mở của BOSS.
    /// </summary>
    private IQueryable<PosResourceReservation> ScopeReservationsByBranch(IQueryable<PosResourceReservation> q)
    {
        var bctx = HttpContext.BranchContext();
        if (bctx is not { StoreUsesBranches: true }) return q;
        var hq = bctx.HeadquarterBranchId ?? Guid.Empty;
        if (bctx.FilterBranchId is Guid fb)
            return q.Where(x => (x.Resource!.BranchId ?? hq) == fb);
        if (bctx.AllowedBranchIds is { } allowed)
        {
            var list = allowed.ToList();
            return q.Where(x => list.Contains(x.Resource!.BranchId ?? hq));
        }
        return q;
    }

    private async Task<DepositEodBlock> LoadDepositEndOfDayAsync(
        Guid storeId,
        DateTime fromDt,
        DateTime toDt,
        string? staffEmail,
        Guid? soldByEmployeeId,
        string filterBy)
    {
        var (userId, email, staffScoped) = await ResolveEodStaffUserAsync(staffEmail, soldByEmployeeId, filterBy);

        var cashQ = dbContext.CashTransactions.AsNoTracking().ApplyBranchScope(HttpContext.BranchContext())
            .Where(c => c.StoreId == storeId && c.Deleted == null && c.IsActive
                && c.Status == CashTransactionStatus.Completed
                && c.InternalNote != null
                && c.TransactionDate >= fromDt.AddHours(7) && c.TransactionDate < toDt.AddHours(7) /* phiếu thu chi lưu giờ VN */
                && (c.InternalNote.StartsWith(PosFinanceSyncHelper.ReservationDepositMarker)
                    || c.InternalNote.StartsWith(PosFinanceSyncHelper.ReservationDepositRefundMarker)));
        if (userId.HasValue)
            cashQ = cashQ.Where(c => c.CreatedByUserId == userId);
        else if (staffScoped)
            // Xem báo cáo của MỘT nhân viên chưa có tài khoản đăng nhập: không ai lập phiếu cọc dưới tên họ.
            // Trước đây bỏ lọc → hiện cọc của mọi nhân viên.
            cashQ = cashQ.Where(c => false);

        var cashRows = await cashQ
            .Select(c => new { c.Type, c.Amount, c.PaymentMethod, c.InternalNote })
            .ToListAsync();

        var collectedRows = cashRows
            .Where(c => c.Type == CashTransactionType.Income
                && (c.InternalNote ?? "").StartsWith(PosFinanceSyncHelper.ReservationDepositMarker))
            .ToList();
        var refundRows = cashRows
            .Where(c => c.Type == CashTransactionType.Expense
                && (c.InternalNote ?? "").StartsWith(PosFinanceSyncHelper.ReservationDepositRefundMarker))
            .ToList();

        // Lọc chi nhánh (trước đây không lọc → cọc giữ / đã trừ của chi nhánh khác lọt vào cuối ngày).
        var bookQ = ScopeReservationsByBranch(dbContext.PosResourceReservations.AsNoTracking()
            .Where(x => x.StoreId == storeId));
        if (!string.IsNullOrWhiteSpace(email))
            bookQ = bookQ.Where(x => x.CreatedBy == email || x.UpdatedBy == email);

        var bookings = await bookQ
            .Select(x => new
            {
                x.DepositPaid,
                x.DepositStatus,
                x.Deleted,
                x.Status,
                x.UpdatedAt,
                x.DepositPaidAt,
            })
            .ToListAsync();

        var forfeited = bookings
            .Where(x => x.DepositStatus == PosReservationDepositStatus.Forfeited
                && x.UpdatedAt != null && x.UpdatedAt >= fromDt && x.UpdatedAt < toDt)
            .Sum(x => x.DepositPaid);
        var held = bookings
            .Where(x => x.Deleted == null
                && x.Status == PosResourceReservationStatus.Booked
                && x.DepositStatus == PosReservationDepositStatus.Held)
            .Sum(x => x.DepositPaid);
        var applied = bookings
            .Where(x => x.DepositStatus == PosReservationDepositStatus.Applied
                && x.UpdatedAt != null && x.UpdatedAt >= fromDt && x.UpdatedAt < toDt)
            .Sum(x => x.DepositPaid);

        var byPay = collectedRows
            .GroupBy(c => c.PaymentMethod)
            .Select(g => (object)new
            {
                paymentMethod = CashPayLabel(g.Key),
                total = g.Sum(x => x.Amount),
                count = g.Count(),
            })
            .ToList();

        static bool IsCash(PaymentMethodType m) => m == PaymentMethodType.Cash;

        return new DepositEodBlock(
            collectedRows.Sum(x => x.Amount),
            refundRows.Sum(x => x.Amount),
            forfeited,
            held,
            applied,
            collectedRows.Where(x => IsCash(x.PaymentMethod)).Sum(x => x.Amount),
            refundRows.Where(x => IsCash(x.PaymentMethod)).Sum(x => x.Amount),
            byPay);
    }
}
