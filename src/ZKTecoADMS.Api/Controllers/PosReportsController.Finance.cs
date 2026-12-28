using Microsoft.AspNetCore.Mvc;
using ZKTecoADMS.Api.Controllers.Reports;
using Microsoft.EntityFrameworkCore;
using ZKTecoADMS.Api.Authorization;
using ZKTecoADMS.Api.Controllers.Base;
using ZKTecoADMS.Application.Constants;
using ZKTecoADMS.Application.Models;
using ZKTecoADMS.Domain.Enums;
using ZKTecoADMS.Infrastructure.Services;

namespace ZKTecoADMS.Api.Controllers;

public partial class PosReportsController
{
    [HttpGet("cashbook/summary")]
    [RequireModulePermission("PosReportCashbook", ModulePermissionAction.View)]
    public async Task<ActionResult<AppResponse<object>>> GetCashbookSummary(
        [FromQuery] DateTime? from,
        [FromQuery] DateTime? to,
        [FromQuery] int? dayStartHour = null,
        [FromQuery] int? itemLimit = null)
    {
        var storeId = RequiredStoreId;
        // Màn chỉ cần 80 phiếu mới nhất; xuất Excel truyền itemLimit lớn để file đủ mọi phiếu của kỳ
        // (trước đây file chỉ có 80 phiếu dù tổng thu / chi tính trên toàn kỳ).
        var take = ReportItemLimit(itemLimit);
        var hour = await ResolveReportDayStartHourAsync(storeId, dayStartHour);
        var (fromDt, toDt, fromVn, toVnEx) = ResolvePosRange(from, to, hour, defaultLookbackDays: 30);

        var txs = dbContext.CashTransactions.AsNoTracking().ApplyBranchScope(HttpContext.BranchContext())
            .Where(c => c.StoreId == storeId && c.Deleted == null && c.IsActive
                        && c.Status == CashTransactionStatus.Completed
                        && c.TransactionDate >= fromDt.AddHours(7) && c.TransactionDate < toDt.AddHours(7) /* phiếu thu chi lưu giờ VN */);

        if (!IsManager)
        {
            var myOrderIds = (await ScopeOrdersForViewer(dbContext.PosSaleOrders.AsNoTracking()
                .Where(o => o.StoreId == storeId && o.Deleted == null && o.IsActive
                            && o.Status == PosSaleOrderStatus.Completed
                            && (o.SaleDate ?? o.CreatedAt) >= fromDt
                            && (o.SaleDate ?? o.CreatedAt) < toDt))
                .Select(o => o.Id)
                .ToListAsync()).ToHashSet();
            var email = CurrentUserEmail;
            var userId = CurrentUserId;
            var scoped = (await txs.ToListAsync())
                .Where(c =>
                {
                    if (c.Type == CashTransactionType.Income)
                    {
                        var oid = ParseSaleOrderIdFromMarker(c.InternalNote);
                        return oid.HasValue && myOrderIds.Contains(oid.Value);
                    }
                    return string.Equals(c.CreatedBy, email, StringComparison.OrdinalIgnoreCase)
                           || c.CreatedByUserId == userId;
                })
                .ToList();
            var scopedIncome = scoped.Where(c => c.Type == CashTransactionType.Income).ToList();
            var scopedExpense = scoped.Where(c => c.Type == CashTransactionType.Expense).ToList();
            return Ok(AppResponse<object>.Success(new
            {
                from = fromVn.Date,
                to = toVnEx.AddDays(-1).Date,
                income = scopedIncome.Sum(c => c.Amount),
                expense = scopedExpense.Sum(c => c.Amount),
                net = scopedIncome.Sum(c => c.Amount) - scopedExpense.Sum(c => c.Amount),
                incomeCount = scopedIncome.Count,
                expenseCount = scopedExpense.Count,
                byMethod = scoped
                    .GroupBy(c => new { c.Type, c.PaymentMethod })
                    .Select(g => new
                    {
                        type = g.Key.Type.ToString(),
                        paymentMethod = g.Key.PaymentMethod.ToString(),
                        total = g.Sum(x => x.Amount),
                        count = g.Count()
                    })
                    .ToList(),
                // Ngày kinh doanh theo giờ cắt ngày (như khoảng lọc) — trước đây nhóm theo ngày lịch → quán mở qua đêm
                // tách một ngày bán thành 2 cột.
                byDay = scoped
                    .GroupBy(c => c.TransactionDate.AddHours(-hour).Date)
                    .OrderBy(g => g.Key)
                    .Select(g => new
                    {
                        date = g.Key,
                        income = g.Where(x => x.Type == CashTransactionType.Income).Sum(x => x.Amount),
                        expense = g.Where(x => x.Type == CashTransactionType.Expense).Sum(x => x.Amount),
                    })
                    .ToList(),
                itemsTruncated = scoped.Count > take,
                items = scoped
                    .OrderByDescending(c => c.TransactionDate)
                    .Take(take)
                    .Select(c => new
                    {
                        c.Id,
                        c.TransactionCode,
                        c.TransactionDate,
                        type = c.Type.ToString(),
                        c.Amount,
                        paymentMethod = c.PaymentMethod.ToString(),
                        c.Description,
                        category = (string?)null,
                    })
                    .ToList()
            }));
        }

        var income = await txs.Where(c => c.Type == CashTransactionType.Income)
            .SumAsync(c => (decimal?)c.Amount) ?? 0;
        var expense = await txs.Where(c => c.Type == CashTransactionType.Expense)
            .SumAsync(c => (decimal?)c.Amount) ?? 0;

        var byMethod = await txs
            .GroupBy(c => new { c.Type, c.PaymentMethod })
            .Select(g => new
            {
                type = g.Key.Type.ToString(),
                paymentMethod = g.Key.PaymentMethod.ToString(),
                total = g.Sum(x => x.Amount),
                count = g.Count()
            })
            .ToListAsync();

        var items = await txs
            .OrderByDescending(c => c.TransactionDate)
            .Take(take)
            .Select(c => new
            {
                c.Id,
                c.TransactionCode,
                c.TransactionDate,
                type = c.Type.ToString(),
                c.Amount,
                paymentMethod = c.PaymentMethod.ToString(),
                c.Description,
                category = c.Category != null ? c.Category.Name : null,
            })
            .ToListAsync();

        // Tồn đầu kỳ = thu − chi mọi phiếu hoàn thành trước kỳ (cùng phạm vi chi nhánh). Chuyển quỹ chỉ đổi
        // tiền giữa các quỹ nên không làm đổi tổng.
        var opening = await dbContext.CashTransactions.AsNoTracking().ApplyBranchScope(HttpContext.BranchContext())
            .Where(c => c.StoreId == storeId && c.Deleted == null && c.IsActive
                        && c.Status == CashTransactionStatus.Completed
                        && c.TransactionDate < fromDt.AddHours(7))
            .SumAsync(c => (decimal?)(c.Type == CashTransactionType.Income ? c.Amount : -c.Amount)) ?? 0;

        // Thu – chi theo ngày trên toàn kỳ (biểu đồ trước đây cộng từ 80 phiếu gần nhất → thiếu khi kỳ nhiều phiếu).
        // Nhóm theo ngày kinh doanh (giờ cắt ngày) — trước đây theo ngày lịch → phiếu sau nửa đêm của ca đêm sang ngày sau.
        var byDay = (await txs
                .GroupBy(c => c.TransactionDate.AddHours(-hour).Date)
                .Select(g => new
                {
                    date = g.Key,
                    income = g.Sum(x => x.Type == CashTransactionType.Income ? x.Amount : 0),
                    expense = g.Sum(x => x.Type == CashTransactionType.Expense ? x.Amount : 0),
                })
                .ToListAsync())
            .OrderBy(d => d.date)
            .ToList();

        return Ok(AppResponse<object>.Success(new
        {
            from = fromVn.Date,
            to = toVnEx.AddDays(-1).Date,
            openingBalance = opening,
            income,
            expense,
            net = income - expense,
            closingBalance = opening + income - expense,
            incomeCount = await txs.CountAsync(c => c.Type == CashTransactionType.Income),
            expenseCount = await txs.CountAsync(c => c.Type == CashTransactionType.Expense),
            byMethod,
            byDay,
            items,
            itemsTruncated = items.Count >= take
                             && (await txs.CountAsync()) > items.Count,
            // Tồn quỹ tách theo hình thức (tiền mặt / chuyển khoản / thẻ…): tồn đầu, thu, chi, tồn cuối.
            balanceByMethod = await BuildBalanceByMethodAsync(txs, fromDt, toDt, storeId),
        }));
    }

    private async Task<object> BuildBalanceByMethodAsync(IQueryable<ZKTecoADMS.Domain.Entities.CashTransaction> period, DateTime fromDt, DateTime toDt, Guid storeId)
    {
        // Chuyển quỹ (nộp tiền mặt vào ngân hàng, rút về két) đổi số dư từng hình thức — như màn Số dư quỹ. Trước đây
        // bỏ qua: thu 50tr tiền mặt, nộp 40tr vào NH → báo cáo ghi tiền mặt tồn 50tr, màn Thu chi ghi 10tr.
        // Ngày chuyển quỹ lưu giờ VN như phiếu thu chi. Quỹ trống = tiền mặt, có tài khoản = chuyển khoản.
        var transferRows = await dbContext.FundTransfers.AsNoTracking().ApplyBranchScope(HttpContext.BranchContext())
            .Where(t => t.StoreId == storeId && t.IsActive && t.TransferDate < toDt.AddHours(7))
            .Select(t => new { t.FromBankAccountId, t.ToBankAccountId, t.Amount, t.TransferDate })
            .ToListAsync();
        var openFrom = fromDt.AddHours(7);
        PaymentMethodType FundMethod(Guid? acc) => acc == null ? PaymentMethodType.Cash : PaymentMethodType.BankTransfer;
        decimal TransferOpening(PaymentMethodType m) =>
            transferRows.Where(t => t.TransferDate < openFrom && FundMethod(t.ToBankAccountId) == m).Sum(t => t.Amount)
            - transferRows.Where(t => t.TransferDate < openFrom && FundMethod(t.FromBankAccountId) == m).Sum(t => t.Amount);
        decimal TransferIn(PaymentMethodType m) =>
            transferRows.Where(t => t.TransferDate >= openFrom && FundMethod(t.ToBankAccountId) == m
                                    && FundMethod(t.FromBankAccountId) != m).Sum(t => t.Amount);
        decimal TransferOut(PaymentMethodType m) =>
            transferRows.Where(t => t.TransferDate >= openFrom && FundMethod(t.FromBankAccountId) == m
                                    && FundMethod(t.ToBankAccountId) != m).Sum(t => t.Amount);

        var openingRows = await dbContext.CashTransactions.AsNoTracking().ApplyBranchScope(HttpContext.BranchContext())
            .Where(c => c.StoreId == storeId && c.Deleted == null && c.IsActive
                        && c.Status == CashTransactionStatus.Completed
                        && c.TransactionDate < fromDt.AddHours(7))
            .GroupBy(c => c.PaymentMethod)
            .Select(g => new { m = g.Key, v = g.Sum(c => c.Type == CashTransactionType.Income ? c.Amount : -c.Amount) })
            .ToListAsync();
        var periodRows = await period
            .GroupBy(c => c.PaymentMethod)
            .Select(g => new
            {
                m = g.Key,
                income = g.Sum(c => c.Type == CashTransactionType.Income ? c.Amount : 0),
                expense = g.Sum(c => c.Type == CashTransactionType.Expense ? c.Amount : 0),
            })
            .ToListAsync();
        var methods = openingRows.Select(o => o.m).Union(periodRows.Select(p => p.m)).ToList();
        if (transferRows.Count > 0)
            methods.AddRange([PaymentMethodType.Cash, PaymentMethodType.BankTransfer]);
        return methods.Distinct()
            .Select(m =>
            {
                var op = (openingRows.FirstOrDefault(o => o.m == m)?.v ?? 0m) + TransferOpening(m);
                var pr = periodRows.FirstOrDefault(p => p.m == m);
                var inc = (pr?.income ?? 0m) + TransferIn(m);
                var exp = (pr?.expense ?? 0m) + TransferOut(m);
                return new { paymentMethod = m.ToString(), opening = op, income = inc, expense = exp, closing = op + inc - exp };
            })
            .OrderByDescending(x => Math.Abs(x.closing))
            .ToList();
    }

    [HttpGet("expenses/summary")]
    [RequireModulePermission("PosReportExpense", ModulePermissionAction.View)]
    public async Task<ActionResult<AppResponse<object>>> GetExpenseSummary(
        [FromQuery] DateTime? from,
        [FromQuery] DateTime? to,
        [FromQuery] int? dayStartHour = null,
        [FromQuery] int? itemLimit = null)
    {
        var storeId = RequiredStoreId;
        var take = ReportItemLimit(itemLimit);
        var hour = await ResolveReportDayStartHourAsync(storeId, dayStartHour);
        var (fromDt, toDt, fromVn, toVnEx) = ResolvePosRange(from, to, hour, defaultLookbackDays: 30);

        var txs = dbContext.CashTransactions.AsNoTracking().ApplyBranchScope(HttpContext.BranchContext())
            .Where(c => c.StoreId == storeId && c.Deleted == null && c.IsActive
                        && c.Status == CashTransactionStatus.Completed
                        && c.Type == CashTransactionType.Expense
                        && c.TransactionDate >= fromDt.AddHours(7) && c.TransactionDate < toDt.AddHours(7) /* phiếu thu chi lưu giờ VN */);
        if (!IsManager)
            txs = txs.Where(c => c.CreatedBy == CurrentUserEmail || c.CreatedByUserId == CurrentUserId);

        // Như KQKD: tiền nhập hàng (vào giá vốn), hoàn tiền trả hàng (giảm doanh thu), hoàn cọc
        // không phải chi phí hoạt động — tách riêng để hai báo cáo khớp nhau.
        // Ứng lương (trừ vào lương sau) và mua tài sản (vào khấu hao) cũng không phải chi phí lúc chi — như KQKD. Trước đây
        // còn lại ở đây: mua tài sản 8.000.000 + điện 60.000 → báo cáo chi phí 8.060.000, KQKD 60.000.
        var assetCat = PosPnlExtras.AssetPurchaseCategory;
        var nonCost = txs.Where(c => c.Category != null &&
            (c.Category.Name == "Nhập hàng" || c.Category.Name == "Trả hàng khách" || c.Category.Name == "Hoàn cọc đặt chỗ"
             || c.Category.Name == "Hoàn tiền hủy đơn" || c.Category.Name == "Hủy thu nợ khách"
             || c.Category.Name == "Ứng lương" || c.Category.Name == assetCat));
        var excludedTotal = await nonCost.SumAsync(c => (decimal?)c.Amount) ?? 0;
        txs = txs.Where(c => c.Category == null ||
            (c.Category.Name != "Nhập hàng" && c.Category.Name != "Trả hàng khách" && c.Category.Name != "Hoàn cọc đặt chỗ"
             && c.Category.Name != "Hoàn tiền hủy đơn" && c.Category.Name != "Hủy thu nợ khách"
             && c.Category.Name != "Ứng lương" && c.Category.Name != assetCat));

        var total = await txs.SumAsync(c => (decimal?)c.Amount) ?? 0;
        var byCategory = await txs
            .GroupBy(c => c.Category != null ? c.Category.Name : "Khác")
            .Select(g => new { category = g.Key, total = g.Sum(x => x.Amount), count = g.Count() })
            .OrderByDescending(x => x.total)
            .ToListAsync();
        var items = await txs
            .OrderByDescending(c => c.TransactionDate)
            .Take(take)
            .Select(c => new
            {
                c.Id,
                c.TransactionCode,
                c.TransactionDate,
                c.Amount,
                c.Description,
                category = c.Category != null ? c.Category.Name : null,
                paymentMethod = c.PaymentMethod.ToString(),
            })
            .ToListAsync();

        // Chi theo ngày (giờ VN như phiếu) × khoản mục trên toàn kỳ — biểu đồ «Chi theo ngày» trước đây cộng từ 80 phiếu
        // mới nhất nên thiếu ngày khi kỳ nhiều phiếu. Nhóm theo ngày kinh doanh (giờ cắt ngày), trước đây theo ngày lịch.
        var byDay = (await txs
                .GroupBy(c => new { Date = c.TransactionDate.AddHours(-hour).Date, Category = c.Category != null ? c.Category.Name : "Khác" })
                .Select(g => new { date = g.Key.Date, category = g.Key.Category, total = g.Sum(x => x.Amount), count = g.Count() })
                .ToListAsync())
            .OrderBy(x => x.date)
            .ToList();
        var count = await txs.CountAsync();

        return Ok(AppResponse<object>.Success(new
        {
            from = fromVn.Date,
            to = toVnEx.AddDays(-1).Date,
            total,
            count,
            excludedTotal,
            byCategory,
            byDay,
            itemsTruncated = count > items.Count,
            items
        }));
    }

    /// <summary>Số phiếu trả kèm báo cáo quỹ / chi phí: mặc định 80 (màn), tối đa 20.000 (xuất Excel).</summary>
    static int ReportItemLimit(int? itemLimit) => Math.Clamp(itemLimit ?? 80, 1, 20000);

    [HttpGet("vouchers/summary")]
    [RequireModulePermission("PosReportVoucher", ModulePermissionAction.View)]
    public async Task<ActionResult<AppResponse<object>>> GetVoucherReport(
        [FromQuery] DateTime? from,
        [FromQuery] DateTime? to,
        [FromQuery] int? dayStartHour = null)
    {
        var storeId = RequiredStoreId;
        var hour = await ResolveReportDayStartHourAsync(storeId, dayStartHour);
        var (fromDt, toDt, fromVn, toVnEx) = ResolvePosRange(from, to, hour, defaultLookbackDays: 30);

        var used = ScopeOrdersForViewer(dbContext.PosSaleOrders.AsNoTracking()
            .Where(o => o.StoreId == storeId && o.Deleted == null
                        && o.Status == PosSaleOrderStatus.Completed
                        && o.VoucherCode != null && o.VoucherCode != ""
                        && (o.SaleDate ?? o.CreatedAt) >= fromDt
                        && (o.SaleDate ?? o.CreatedAt) < toDt));

        var items = await used
            .GroupBy(o => o.VoucherCode!)
            .Select(g => new
            {
                voucherCode = g.Key,
                uses = g.Count(),
                discount = g.Sum(x => x.VoucherDiscount),
                revenue = g.Sum(x => x.Total + x.VatAmount + x.SurchargeAmount + x.DeliveryFee),
            })
            .OrderByDescending(x => x.discount)
            .ToListAsync();

        return Ok(AppResponse<object>.Success(new
        {
            from = fromVn.Date,
            to = toVnEx.AddDays(-1).Date,
            voucherCount = items.Count,
            uses = items.Sum(x => x.uses),
            totalDiscount = items.Sum(x => x.discount),
            revenueWithVoucher = items.Sum(x => x.revenue),
            items
        }));
    }

    [HttpGet("pnl/summary")]
    [RequireModulePermission("PosReportPnl", ModulePermissionAction.View)]
    public async Task<ActionResult<AppResponse<object>>> GetPnlSummary(
        [FromQuery] DateTime? from,
        [FromQuery] DateTime? to,
        [FromQuery] int? dayStartHour = null)
    {
        var storeId = RequiredStoreId;
        var hour = await ResolveReportDayStartHourAsync(storeId, dayStartHour);
        var (fromDt, toDt, fromVn, toVnEx) = ResolvePosRange(from, to, hour, defaultLookbackDays: 30);

        var orders = ScopeOrdersForViewer(dbContext.PosSaleOrders.AsNoTracking()
            .Where(o => o.StoreId == storeId && o.Deleted == null
                        && o.Status == PosSaleOrderStatus.Completed
                        && (o.SaleDate ?? o.CreatedAt) >= fromDt
                        && (o.SaleDate ?? o.CreatedAt) < toDt));

        // ── Doanh thu thuần = Σ Total đơn hoàn thành trong kỳ. Total đã trừ giảm giá / voucher / điểm và
        // hàng khách trả (trả hàng giảm Total của đơn gốc), CHƯA gồm VAT (VAT lưu riêng) → không trừ thêm
        // hoàn trả hay VAT (trước đây trừ cả hai → doanh thu thuần thấp hơn thực tế).
        var revenue = await orders.SumAsync(o => (decimal?)o.Total) ?? 0;
        var vat = await orders.SumAsync(o => (decimal?)o.VatAmount) ?? 0;
        // Gồm cả giảm giá từng dòng (trước đây thiếu → KQKD ghi giảm giá thấp hơn báo cáo bán hàng).
        var discount = (await orders.SumAsync(o => (decimal?)(o.Discount + o.VoucherDiscount + o.PointsDiscount)) ?? 0)
            + (await dbContext.PosSaleOrderLines.AsNoTracking()
                .Where(l => orders.Select(o => o.Id).Contains(l.SaleOrderId) && l.Deleted == null)
                .SumAsync(l => (decimal?)l.DiscountAmount) ?? 0)
            // Bỏ phần giảm giá của hàng khách đã trả — cùng số với tổng kết cuối ngày.
            - (await PosSaleReturnLedger.ReturnedDiscountByOrderAsync(dbContext, storeId, orders)).Values.Sum();
        var orderCount = await orders.CountAsync();
        var orderIds = orders.Select(o => o.Id);
        var returnedByOrder = await PosSaleReturnLedger.ReturnedByOrderAsync(dbContext, storeId, orderIds);
        // Hàng trả của các đơn trong kỳ (trình bày: tiền hàng trước trả − hàng trả = doanh thu thuần).
        var refunds = returnedByOrder.Values.Sum(x => x.Refund);
        var grossSales = revenue + refunds;

        // ── Giá vốn thuần của các đơn: giá vốn khi bán (gồm dịch vụ, topping) − giá vốn hàng khách trả.
        var returnedCost = returnedByOrder.Values.Sum(x => x.Cost);
        var saleCost = await PosReportMoney.SaleCogsTotalAsync(dbContext, storeId, orderIds);
        var cogs = saleCost - returnedCost;
        var gross = revenue - cogs;

        // ── Hao hụt kho trong kỳ: xuất hủy, xuất dùng nội bộ, xuất khác, chênh lệch kiểm kê (thiếu − thừa)
        // — trước đây không vào kết quả kinh doanh. Chỉ quản lý xem (không gắn với đơn của nhân viên).
        decimal damageCost = 0, internalUseCost = 0, otherIssueCost = 0, countLossCost = 0, manualAdjustCost = 0;
        decimal contractGoodsCost = 0;
        if (IsManager)
        {
            var issueRows = await dbContext.PosStockTransactions.AsNoTracking()
                .ApplyBranchScope(HttpContext.BranchContext())
                .Where(t => t.StoreId == storeId && t.Deleted == null && t.IsActive &&
                            t.StockIssueId != null &&
                            t.CreatedAt >= fromDt && t.CreatedAt < toDt)
                .Select(t => new
                {
                    t.StockIssue!.Kind,
                    t.StockIssue.QuoteId,
                    // Xuất (SL âm) = chi phí; hủy phiếu xuất (SL dương) = trừ lại.
                    Amount = -t.QtyChange * (t.UnitCost ?? 0),
                })
                .ToListAsync();
            // Phiếu xuất theo báo giá thương mại là bán ngoài hóa đơn — không tính hao hụt.
            damageCost = issueRows.Where(r => r.Kind == PosStockIssueKind.Damage).Sum(r => r.Amount);
            internalUseCost = issueRows.Where(r => r.Kind == PosStockIssueKind.InternalUse).Sum(r => r.Amount);
            otherIssueCost = issueRows.Where(r => r.Kind == PosStockIssueKind.Generic && r.QuoteId == null).Sum(r => r.Amount);
            // Hàng giao theo hợp đồng / báo giá: tiền thu («Thu tiền hợp đồng») vào thu nhập khác nên giá vốn phải trừ cùng
            // báo cáo. Trước đây bỏ hẳn: hàng vốn 70 triệu, khách trả 100 triệu → lãi 100 triệu thay vì 30 triệu.
            contractGoodsCost = issueRows.Where(r => r.Kind == PosStockIssueKind.Generic && r.QuoteId != null).Sum(r => r.Amount);
            countLossCost = await dbContext.PosStockTransactions.AsNoTracking()
                .ApplyBranchScope(HttpContext.BranchContext())
                .Where(t => t.StoreId == storeId && t.Deleted == null && t.IsActive &&
                            t.StockCountId != null && t.TransactionType == PosStockTransactionType.Adjust &&
                            t.CreatedAt >= fromDt && t.CreatedAt < toDt)
                .SumAsync(t => (decimal?)(-t.QtyChange * (t.UnitCost ?? 0))) ?? 0;
            // Sửa tồn tay (form hàng hóa / sửa nhanh / xóa biến thể / đổi loại hàng — chứng từ DC, có giá vốn): giảm = chi
            // phí, tăng = trừ lại, cùng quy ước kiểm kê. Tồn đầu kỳ (mã TDK) và dòng cũ chưa có giá vốn không tính.
            var adjustPrefix = PosStockDocumentNo.AdjustPrefix;
            manualAdjustCost = await dbContext.PosStockTransactions.AsNoTracking()
                .ApplyBranchScope(HttpContext.BranchContext())
                .Where(t => t.StoreId == storeId && t.Deleted == null && t.IsActive &&
                            t.TransactionType == PosStockTransactionType.Adjust && t.UnitCost != null &&
                            t.StockCountId == null && t.StockIssueId == null && t.SaleOrderId == null &&
                            t.StockReceiptId == null && t.PurchaseReturnId == null &&
                            t.ReferenceNo != null && t.ReferenceNo.StartsWith(adjustPrefix) &&
                            t.CreatedAt >= fromDt && t.CreatedAt < toDt)
                .SumAsync(t => (decimal?)(-t.QtyChange * t.UnitCost!.Value)) ?? 0;
        }
        var inventoryLoss = damageCost + internalUseCost + otherIssueCost + countLossCost + manualAdjustCost;

        // ── Phụ thu, phí giao hàng thu khách − cước hãng tính (đơn trong kỳ theo ngày bán, mọi trạng thái: đơn hoàn /
        // giao thất bại vẫn mất cước). Doanh thu thuần giữ nguyên = Σ Total.
        var bctx = HttpContext.BranchContext();
        var hq = bctx?.HeadquarterBranchId ?? Guid.Empty;
        var periodOrders = ScopeOrdersForViewer(dbContext.PosSaleOrders.AsNoTracking()
            .Where(o => o.StoreId == storeId && o.Deleted == null
                        && (o.SaleDate ?? o.CreatedAt) >= fromDt
                        && (o.SaleDate ?? o.CreatedAt) < toDt));
        var ship = await PosPnlExtras.ShippingRowsAsync(periodOrders, hq);
        var surchargeIncome = ship.Sum(x => x.Surcharge);
        var deliveryFeeIncome = ship.Sum(x => x.DeliveryFee);
        var carrierCost = ship.Sum(x => x.CarrierCost);

        // ── Khấu hao tài sản trong kỳ (chỉ quản lý xem; người bị giới hạn chi nhánh chỉ thấy chi nhánh được phép).
        decimal depreciation = 0;
        if (IsManager)
        {
            var depByBranch = await PosPnlExtras.DepreciationByBranchAsync(dbContext, storeId, fromDt, toDt, hq);
            depreciation = depByBranch
                .Where(kv => bctx is not { StoreUsesBranches: true }
                             || (bctx.FilterBranchId is Guid f ? kv.Key == f
                                 : bctx.AllowedBranchIds is not { } allowed || allowed.Contains(kv.Key)))
                .Sum(kv => kv.Value);
        }

        // ── Thu / chi khác từ sổ quỹ (phiếu đã hoàn thành). Loại các khoản không phải lãi / lỗ:
        // tiền bán hàng & thu nợ khách (đã nằm trong doanh thu), nhập hàng (đã nằm trong giá vốn),
        // trả hàng khách (đã trừ doanh thu), cọc đặt chỗ nhận / hoàn (tiền giữ hộ),
        // thu trả hàng NCC (giảm tồn kho). Hoàn ứng công tác → giảm chi phí.
        var cashQ = dbContext.CashTransactions.AsNoTracking().ApplyBranchScope(HttpContext.BranchContext())
            .Where(c => c.StoreId == storeId && c.Deleted == null && c.IsActive
                        && c.Status == CashTransactionStatus.Completed
                        && c.TransactionDate >= fromDt.AddHours(7) && c.TransactionDate < toDt.AddHours(7) /* phiếu thu chi lưu giờ VN */);
        if (!IsManager)
            cashQ = cashQ.Where(c => c.CreatedBy == CurrentUserEmail || c.CreatedByUserId == CurrentUserId);
        var cashRows = await cashQ
            .GroupBy(c => new { c.Type, Category = c.Category.Name })
            .Select(g => new { g.Key.Type, g.Key.Category, Amount = g.Sum(c => c.Amount), Count = g.Count() })
            .ToListAsync();

        // Mua tài sản: không tính chi phí trong kỳ — đã vào khấu hao từng tháng.
        // Ứng lương: khoản trả trước, trừ vào lương sau — không phải chi phí lúc chi (xem «Lương — phần đã ứng» bên dưới).
        static bool IsNonPnlExpense(string? c) =>
            // Hoàn tiền hủy đơn / hủy thu nợ: đảo khoản thu (doanh thu đã gỡ khi hủy) — không phải chi phí.
            c is "Nhập hàng" or "Trả hàng khách" or "Hoàn cọc đặt chỗ" or "Ứng lương" or PosPnlExtras.AssetPurchaseCategory
                or "Hoàn tiền hủy đơn" or "Hủy thu nợ khách";
        static bool IsNonPnlIncome(string? c) =>
            c is "Bán hàng" or "Thu nợ khách" or "Cọc đặt chỗ" or "Thu trả hàng NCC" or "Thu hộ COD"
                or "Thu lại tiền hoàn trả hàng"
                // NCC hoàn tiền khi hủy phiếu nhập đã trả ở ngày / ca đã chốt: đảo tiền nhập hàng (không vào chi phí,
                // giá vốn đã gỡ theo tồn) — không phải thu nhập. Trước đây cộng vào «Thu nhập khác».
                or "NCC hoàn tiền";
        const string tripRefund = "Thu hoàn ứng công tác";

        var expenseByCategory = cashRows
            .Where(r => r.Type == CashTransactionType.Expense && !IsNonPnlExpense(r.Category))
            .Select(r => new { category = r.Category ?? "Khác", amount = r.Amount, count = r.Count })
            .OrderByDescending(r => r.amount)
            .ToList();
        // Phiếu chi lương chỉ ghi số thực nhận (đã trừ ứng) → khi kỳ lương được chi lần đầu trong kỳ báo cáo, cộng phần
        // ứng đã trừ vào kỳ đó để chi phí lương đủ (ứng không tính lúc chi, mà tính khi thành lương).
        if (IsManager)
        {
            var advancePart = await AdvancePartOfSalaryPaidAsync(storeId, fromDt.AddHours(7), toDt.AddHours(7));
            if (advancePart > 0)
                expenseByCategory = expenseByCategory
                    .Append(new { category = "Lương — phần đã ứng trước", amount = advancePart, count = 0 })
                    .OrderByDescending(r => r.amount)
                    .ToList();
        }
        if (contractGoodsCost != 0)
            expenseByCategory = expenseByCategory
                .Append(new { category = "Giá vốn hàng giao hợp đồng", amount = contractGoodsCost, count = 0 })
                .OrderByDescending(r => r.amount)
                .ToList();
        var tripRefundAmount = cashRows
            .Where(r => r.Type == CashTransactionType.Income && r.Category == tripRefund)
            .Sum(r => r.Amount);
        var expense = expenseByCategory.Sum(r => r.amount) - tripRefundAmount;
        // Cọc khách bỏ (hủy / không đến, phiếu thu cọc chuyển sang «Mất cọc đặt chỗ») — dòng riêng, không lẫn thu khác.
        var forfeitedDeposits = cashRows
            .Where(r => r.Type == CashTransactionType.Income && r.Category == PosPnlExtras.ForfeitedDepositCategory)
            .Sum(r => r.Amount);
        var otherIncomeByCategory = cashRows
            .Where(r => r.Type == CashTransactionType.Income && !IsNonPnlIncome(r.Category) && r.Category != tripRefund
                        && r.Category != PosPnlExtras.ForfeitedDepositCategory)
            .Select(r => new { category = r.Category ?? "Khác", amount = r.Amount, count = r.Count })
            .OrderByDescending(r => r.amount)
            .ToList();
        var otherIncome = otherIncomeByCategory.Sum(r => r.amount);
        var excludedCash = cashRows
            .Where(r => r.Type == CashTransactionType.Expense ? IsNonPnlExpense(r.Category) : IsNonPnlIncome(r.Category))
            .Select(r => new { type = r.Type.ToString(), category = r.Category ?? "", amount = r.Amount, count = r.Count })
            .ToList();

        var shippingNet = surchargeIncome + deliveryFeeIncome - carrierCost;
        var net = gross - inventoryLoss + shippingNet - depreciation - expense + forfeitedDeposits + otherIncome;
        return Ok(AppResponse<object>.Success(new
        {
            from = fromVn.Date,
            to = toVnEx.AddDays(-1).Date,
            orderCount,
            grossSales,
            refunds,
            vat,
            discount,
            revenue,
            saleCost,
            returnedCost,
            cogs,
            grossProfit = gross,
            damageCost,
            internalUseCost,
            otherIssueCost,
            countLossCost,
            manualAdjustCost,
            inventoryLoss,
            surchargeIncome,
            deliveryFeeIncome,
            carrierCost,
            shippingNet,
            depreciation,
            forfeitedDeposits,
            expenses = expense,
            tripAdvanceRefunds = tripRefundAmount,
            otherIncome,
            netProfit = net,
            marginPct = revenue > 0 ? Math.Round(gross * 100 / revenue, 1) : 0,
            netMarginPct = revenue > 0 ? Math.Round(net * 100 / revenue, 1) : 0,
            expenseByCategory,
            otherIncomeByCategory,
            excludedCash,
            // Dòng báo cáo KQKD theo thứ tự trình bày.
            lines = new object[]
            {
                new { code = "01", label = "Tiền hàng bán (đã trừ giảm giá, chưa VAT)", amount = grossSales },
                new { code = "02", label = "Hàng khách trả lại", amount = -refunds },
                new { code = "10", label = "Doanh thu thuần", amount = revenue },
                new { code = "11", label = "Giá vốn hàng bán", amount = -cogs },
                new { code = "20", label = "Lợi nhuận gộp", amount = gross },
                new { code = "15", label = "Xuất hủy hàng", amount = -damageCost },
                new { code = "16", label = "Xuất dùng nội bộ", amount = -internalUseCost },
                new { code = "17", label = "Xuất kho khác", amount = -otherIssueCost },
                new { code = "18", label = "Chênh lệch kiểm kê (thừa − thiếu)", amount = -countLossCost },
                new { code = "19", label = "Điều chỉnh tồn tay (tăng − giảm)", amount = -manualAdjustCost },
                new { code = "23", label = "Phụ thu, phí giao hàng thu khách", amount = surchargeIncome + deliveryFeeIncome },
                new { code = "24", label = "Cước hãng vận chuyển tính", amount = -carrierCost },
                new { code = "25", label = "Khấu hao tài sản", amount = -depreciation },
                new { code = "21", label = "Chi phí hoạt động (sổ quỹ)", amount = -expense },
                new { code = "26", label = "Cọc khách bỏ", amount = forfeitedDeposits },
                new { code = "22", label = "Thu nhập khác", amount = otherIncome },
                new { code = "50", label = "Lợi nhuận thuần", amount = net },
            },
        }));
    }

    /// <summary>
    /// Tiền ứng đã trừ vào các kỳ lương có lần chi lương đầu tiên nằm trong [fromVn, toVn) (giờ VN như phiếu quỹ).
    /// Cùng công thức trừ ứng của bảng lương (<see cref="HrFinanceSettingsHelper.AdvanceDeductionForPeriod"/>).
    /// </summary>
    private async Task<decimal> AdvancePartOfSalaryPaidAsync(Guid storeId, DateTime fromVn, DateTime toVn)
    {
        var firstPaid = await dbContext.CashTransactions.AsNoTracking().ApplyBranchScope(HttpContext.BranchContext())
            .Where(c => c.StoreId == storeId && c.Deleted == null && c.IsActive
                        && c.Status == CashTransactionStatus.Completed
                        && c.SourceType == PayslipPayments.SourceType && c.SourceId != null)
            .GroupBy(c => c.SourceId!.Value)
            .Select(g => new { PayslipId = g.Key, First = g.Min(c => c.TransactionDate) })
            .Where(x => x.First >= fromVn && x.First < toVn)
            .Select(x => x.PayslipId)
            .ToListAsync();
        if (firstPaid.Count == 0) return 0;
        var slips = await dbContext.Payslips.AsNoTracking()
            .Where(p => firstPaid.Contains(p.Id) && p.StoreId == storeId)
            .Select(p => new { p.EmployeeId, p.EmployeeUserId, p.Year, p.Month })
            .ToListAsync();
        var empIds = slips.Select(p => p.EmployeeId).Distinct().ToList();
        var userIds = slips.Where(p => p.EmployeeUserId.HasValue).Select(p => p.EmployeeUserId!.Value).Distinct().ToList();
        var advances = await dbContext.AdvanceRequests.AsNoTracking()
            .Where(a => a.StoreId == storeId && a.IsPaid
                        && ((a.EmployeeId.HasValue && empIds.Contains(a.EmployeeId.Value))
                            || (a.EmployeeUserId.HasValue && userIds.Contains(a.EmployeeUserId.Value))))
            .ToListAsync();
        decimal total = 0;
        foreach (var p in slips)
            total += advances
                .Where(a => a.EmployeeId == p.EmployeeId || (p.EmployeeUserId.HasValue && a.EmployeeUserId == p.EmployeeUserId))
                .Sum(a => HrFinanceSettingsHelper.AdvanceDeductionForPeriod(a, p.Year, p.Month));
        return total;
    }
}
