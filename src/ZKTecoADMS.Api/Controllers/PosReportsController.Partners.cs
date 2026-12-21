using Microsoft.AspNetCore.Mvc;
using ZKTecoADMS.Api.Controllers.Base;
using Microsoft.EntityFrameworkCore;
using ZKTecoADMS.Api.Authorization;
using ZKTecoADMS.Application.Constants;
using ZKTecoADMS.Application.Models;
using ZKTecoADMS.Domain.Enums;
using ZKTecoADMS.Infrastructure.Services;

namespace ZKTecoADMS.Api.Controllers;

public partial class PosReportsController
{
    /// <summary>Công nợ NCC + aging theo phiếu nhập chưa trả đủ.</summary>
    [HttpGet("supplier-debt")]
    [RequireModulePermission("PosReportDebt", ModulePermissionAction.View)]
    public async Task<ActionResult<AppResponse<object>>> SupplierDebtReport(
        [FromQuery] string? search,
        [FromQuery] decimal? debtFrom,
        [FromQuery] decimal? debtTo,
        [FromQuery] bool includeZeroDebt = false)
    {
        var storeId = RequiredStoreId;
        // Xem theo chi nhánh: công nợ = phần còn nợ của các phiếu nhập thuộc chi nhánh đó.
        var bctx = HttpContext.BranchContext();
        var branchScoped = bctx is { StoreUsesBranches: true } && (bctx.FilterBranchId != null || bctx.AllowedBranchIds != null);
        // Cửa hàng chỉ có một chi nhánh: nợ của chi nhánh chính là nợ NCC. Cộng theo phiếu nhập thì bỏ sót khoản trả hàng,
        // trả nợ chung, nên lệch với số ở màn Nhà cung cấp.
        if (branchScoped && (await BranchStockService.GetStoreBranchesAsync(dbContext, storeId)).Count <= 1) branchScoped = false;
        var q = dbContext.PosSuppliers.AsNoTracking()
            .Where(s => s.StoreId == storeId && s.Deleted == null && s.IsActive);
        if (branchScoped)
        {
            var branchSupplierIds = await dbContext.PosStockReceipts.AsNoTracking()
                .Where(r => r.StoreId == storeId && r.Deleted == null && r.Status == PosPurchaseReceiptStatus.Completed &&
                            r.SupplierId != null && r.TotalCost + r.TotalVat - r.DiscountAmount > r.PaidAmount)
                .ApplyBranchScope(bctx).Select(r => r.SupplierId!.Value).Distinct().ToListAsync();
            q = q.Where(s => branchSupplierIds.Contains(s.Id));
        }
        else if (!includeZeroDebt) q = q.Where(s => s.CurrentDebt > 0);
        if (!string.IsNullOrWhiteSpace(search))
        {
            var s = search.Trim().ToLower();
            q = q.Where(x =>
                x.Name.ToLower().Contains(s) ||
                x.SupplierCode.ToLower().Contains(s) ||
                (x.Phone != null && x.Phone.Contains(s)));
        }
        if (!branchScoped)
        {
            if (debtFrom.HasValue) q = q.Where(x => x.CurrentDebt >= debtFrom);
            if (debtTo.HasValue) q = q.Where(x => x.CurrentDebt <= debtTo);
        }

        var suppliers = await q
            .OrderByDescending(x => x.CurrentDebt)
            .ThenBy(x => x.Name)
            .Select(x => new
            {
                x.Id,
                x.SupplierCode,
                x.Name,
                x.Phone,
                x.TotalPurchase,
                x.CurrentDebt,
                groupName = x.Group != null ? x.Group.Name : null,
            })
            .ToListAsync();

        var supplierIds = suppliers.Select(x => x.Id).ToList();
        var unpaid = supplierIds.Count == 0
            ? []
            : await dbContext.PosStockReceipts.AsNoTracking()
                .Where(r => r.StoreId == storeId && r.Deleted == null &&
                            r.Status == PosPurchaseReceiptStatus.Completed &&
                            r.SupplierId != null && supplierIds.Contains(r.SupplierId.Value) &&
                            r.TotalCost + r.TotalVat - r.DiscountAmount > r.PaidAmount)
                .ApplyBranchScope(bctx)
                .Select(r => new
                {
                    SupplierId = r.SupplierId!.Value,
                    Due = r.TotalCost + r.TotalVat - r.DiscountAmount - r.PaidAmount,
                    BizAt = r.ImportDate ?? r.CreatedAt,
                })
                .ToListAsync();

        var today = DateTime.UtcNow;
        static int Bucket(DateTime bizAt, DateTime _)
        {
            var days = PosDebtPolicy.AgeDaysVn(bizAt);
            if (days <= 30) return 0;
            if (days <= 60) return 1;
            if (days <= 90) return 2;
            return 3;
        }

        var items = suppliers.Select(s =>
        {
            var all = unpaid.Where(x => x.SupplierId == s.Id).ToList();
            // Nợ phiếu chưa trừ phiếu trả hàng NCC / điều chỉnh giảm → tổng tuổi nợ có thể lớn hơn nợ hiện tại. Phần đã
            // giảm coi như trừ vào phiếu CŨ nhất (FIFO) — như tuổi nợ khách hàng.
            var rows = all;
            if (!branchScoped && all.Sum(x => x.Due) > s.CurrentDebt)
            {
                var left = Math.Max(0m, s.CurrentDebt);
                rows = all.OrderByDescending(x => x.BizAt)
                    .Select(x =>
                    {
                        var take = Math.Min(x.Due, left);
                        left -= take;
                        return new { x.SupplierId, Due = take, x.BizAt };
                    })
                    .Where(x => x.Due > 0)
                    .ToList();
            }
            decimal SumB(int b) => rows.Where(x => Bucket(x.BizAt, today) == b).Sum(x => x.Due);
            return new
            {
                s.Id,
                s.SupplierCode,
                s.Name,
                s.Phone,
                s.TotalPurchase,
                CurrentDebt = branchScoped ? rows.Sum(x => x.Due) : s.CurrentDebt,
                totalDebtAllBranches = s.CurrentDebt,
                s.groupName,
                openReceiptCount = rows.Count,
                openReceiptDebt = rows.Sum(x => x.Due),
                debtOther = Math.Max(0, (branchScoped ? rows.Sum(x => x.Due) : s.CurrentDebt) - rows.Sum(x => x.Due)),
                debt0To30 = SumB(0),
                debt31To60 = SumB(1),
                debt61To90 = SumB(2),
                debtOver90 = SumB(3),
            };
        }).ToList();
        if (branchScoped)
            items = items.Where(x => (includeZeroDebt || x.CurrentDebt > 0)
                                     && (!debtFrom.HasValue || x.CurrentDebt >= debtFrom)
                                     && (!debtTo.HasValue || x.CurrentDebt <= debtTo))
                .OrderByDescending(x => x.CurrentDebt).ThenBy(x => x.Name).ToList();

        return Ok(AppResponse<object>.Success(new
        {
            totalSuppliers = items.Count,
            // Nợ NCC được âm (NCC còn nợ lại cửa hàng): không làm giảm «Phải trả NCC» khi bật «gồm nợ 0» — tách sumCredit.
            sumDebt = items.Sum(x => Math.Max(0, x.CurrentDebt)),
            sumCredit = items.Sum(x => Math.Max(0, -x.CurrentDebt)),
            sumOpenReceiptDebt = items.Sum(x => x.openReceiptDebt),
            sumDebt0To30 = items.Sum(x => x.debt0To30),
            sumDebt31To60 = items.Sum(x => x.debt31To60),
            sumDebt61To90 = items.Sum(x => x.debt61To90),
            sumDebtOver90 = items.Sum(x => x.debtOver90),
            sumDebtOther = items.Sum(x => x.debtOther),
            items,
        }));
    }

    /// <summary>
    /// Nhập / trả NCC theo kỳ. Trả NCC tính theo giá trị NCC phải hoàn (sau chiết khấu phiếu trả); tiền đã trả / còn nợ
    /// tính trên chính các phiếu nhập trong kỳ; «chi trả NCC trong kỳ» (gồm trả nợ phiếu kỳ trước) để riêng.
    /// </summary>
    [HttpGet("purchases/summary")]
    [RequireModulePermission("PosReportPurchases", ModulePermissionAction.View)]
    public async Task<ActionResult<AppResponse<object>>> GetPurchasesSummary(
        [FromQuery] DateTime? from,
        [FromQuery] DateTime? to,
        [FromQuery] Guid? supplierId = null,
        [FromQuery] int? dayStartHour = null)
    {
        var storeId = RequiredStoreId;
        var hour = await ResolveReportDayStartHourAsync(storeId, dayStartHour);
        var (fromDt, toDt, fromVn, toVnEx) = ResolvePosRange(from, to, hour, defaultLookbackDays: 30);

        var bctx = HttpContext.BranchContext();
        var branchScoped = bctx is { StoreUsesBranches: true } && (bctx.FilterBranchId != null || bctx.AllowedBranchIds != null);
        var receiptQ = dbContext.PosStockReceipts.AsNoTracking()
            .Where(r => r.StoreId == storeId && r.Deleted == null &&
                        r.Status == PosPurchaseReceiptStatus.Completed &&
                        (r.ImportDate ?? r.CreatedAt) >= fromDt &&
                        (r.ImportDate ?? r.CreatedAt) < toDt)
            .ApplyBranchScope(bctx);
        if (supplierId.HasValue) receiptQ = receiptQ.Where(r => r.SupplierId == supplierId);

        var receipts = await receiptQ
            .OrderByDescending(r => r.ImportDate ?? r.CreatedAt)
            .Select(r => new
            {
                r.Id,
                r.ReceiptNo,
                date = r.ImportDate ?? r.CreatedAt,
                supplierId = r.SupplierId,
                supplierName = r.Supplier != null ? r.Supplier.Name : null,
                r.TotalQty,
                r.TotalCost,
                r.TotalVat,
                r.DiscountAmount,
                r.PaidAmount,
                grandTotal = r.TotalCost + r.TotalVat - r.DiscountAmount,
                balanceDue = r.TotalCost + r.TotalVat - r.DiscountAmount - r.PaidAmount,
                r.PurchaseOrderNo,
                r.InputInvoiceNo,
                status = r.Status.ToString(),
            })
            .ToListAsync();

        var returnQ = dbContext.PosPurchaseReturns.AsNoTracking()
            .Where(r => r.StoreId == storeId && r.Deleted == null &&
                        r.Status == PosPurchaseReturnStatus.Completed &&
                        (r.ReturnDate ?? r.CreatedAt) >= fromDt &&
                        (r.ReturnDate ?? r.CreatedAt) < toDt)
            .ApplyBranchScope(bctx);
        if (supplierId.HasValue) returnQ = returnQ.Where(r => r.SupplierId == supplierId);

        var returns = await returnQ
            .OrderByDescending(r => r.ReturnDate ?? r.CreatedAt)
            .Select(r => new
            {
                r.Id,
                r.ReturnNo,
                date = r.ReturnDate ?? r.CreatedAt,
                supplierId = r.SupplierId,
                supplierName = r.Supplier != null ? r.Supplier.Name : null,
                r.TotalQty,
                r.TotalAmount,
                r.DiscountAmount,
                r.TotalVat,
                netAmount = r.TotalAmount + r.TotalVat - r.DiscountAmount,
                r.RefundDue,
                r.RefundReceived,
                status = r.Status.ToString(),
            })
            .ToListAsync();

        // Mặt hàng nhập nhiều nhất trong kỳ (theo giá trị dòng).
        var receiptIds = receipts.Select(r => r.Id).ToList();
        var topProducts = (await dbContext.PosStockReceiptLines.AsNoTracking()
                    .Where(l => l.StoreId == storeId && l.Deleted == null && receiptIds.Contains(l.ReceiptId))
                    .GroupBy(l => new { l.ProductId, l.ProductName, l.ProductCode, l.UnitName })
                    .Select(g => new
                    {
                        productId = g.Key.ProductId,
                        productName = g.Key.ProductName,
                        productCode = g.Key.ProductCode,
                        unitName = g.Key.UnitName,
                        qty = g.Sum(x => x.Qty),
                        amount = g.Sum(x => x.LineTotal),
                        receiptCount = g.Select(x => x.ReceiptId).Distinct().Count(),
                    })
                    .ToListAsync())
                .OrderByDescending(x => x.amount)
                .Take(30)
                .ToList();

        var bySupplier = receipts
            .GroupBy(r => new { r.supplierId, name = r.supplierName ?? "" })
            .Select(g =>
            {
                var ret = returns.Where(x => x.supplierId == g.Key.supplierId).Sum(x => x.netAmount);
                return new
                {
                    supplierId = g.Key.supplierId,
                    supplierName = string.IsNullOrWhiteSpace(g.Key.name) ? "Không chọn NCC" : g.Key.name,
                    receiptCount = g.Count(),
                    amount = g.Sum(x => x.grandTotal),
                    returnAmount = ret,
                    paid = g.Sum(x => x.PaidAmount),
                    balanceDue = g.Sum(x => x.balanceDue),
                };
            })
            // NCC chỉ có phiếu trả trong kỳ (không có phiếu nhập) — trước đây không có dòng nào → không lọc được NCC đó,
            // và tổng trả NCC theo nhà cung cấp thiếu so với ô «Trả nhà cung cấp».
            .Concat(returns
                .Where(x => !receipts.Any(r => r.supplierId == x.supplierId))
                .GroupBy(x => new { x.supplierId, name = x.supplierName ?? "" })
                .Select(g => new
                {
                    supplierId = g.Key.supplierId,
                    supplierName = string.IsNullOrWhiteSpace(g.Key.name) ? "Không chọn NCC" : g.Key.name,
                    receiptCount = 0,
                    amount = 0m,
                    returnAmount = g.Sum(x => x.netAmount),
                    paid = 0m,
                    balanceDue = 0m,
                }))
            .OrderByDescending(x => x.amount)
            .ThenByDescending(x => x.returnAmount)
            .ToList();

        var paidInPeriod =await dbContext.PosSupplierPayments.AsNoTracking()
            .Where(p => p.StoreId == storeId && p.Deleted == null &&
                        p.PaidAt >= fromDt && p.PaidAt < toDt &&
                        (!supplierId.HasValue || p.SupplierId == supplierId))
            .SumAsync(p => (decimal?)p.Amount) ?? 0;
        // Lọc theo chi nhánh: thanh toán NCC không gắn chi nhánh → chỉ tính tiền trả trên chính các phiếu nhập của chi nhánh.
        if (branchScoped) paidInPeriod = receipts.Sum(r => r.PaidAmount);
        // Phiếu nhập không chọn NCC: tiền trả ngay chỉ ghi sổ quỹ (không có bản ghi thanh toán NCC) — vẫn là đã trả.
        if (!supplierId.HasValue && !branchScoped)
            paidInPeriod += await receiptQ.Where(r => r.SupplierId == null)
                .SumAsync(r => (decimal?)r.PaidAmount) ?? 0;

        return Ok(AppResponse<object>.Success(new
        {
            from = fromVn.Date,
            to = toVnEx.AddDays(-1).Date,
            receiptCount = receipts.Count,
            receiptQty = receipts.Sum(x => x.TotalQty),
            receiptAmount = receipts.Sum(x => x.grandTotal),
            receiptVat = receipts.Sum(x => x.TotalVat),
            receiptDiscount = receipts.Sum(x => x.DiscountAmount),
            // Đã trả / còn nợ trên các phiếu nhập trong kỳ (cùng một cách tính dù xem cả cửa hàng hay một chi nhánh).
            paidOnReceipts = receipts.Sum(x => x.PaidAmount),
            balanceDue = receipts.Sum(x => x.balanceDue),
            // Tiền chi cho NCC trong kỳ (kể cả trả nợ phiếu kỳ trước); thanh toán NCC không gắn chi nhánh → khi lọc
            // chi nhánh chỉ còn tiền trả trên phiếu của chi nhánh đó.
            paidInPeriod,
            paidInPeriodBranchApprox = branchScoped,
            returnCount = returns.Count,
            returnQty = returns.Sum(x => x.TotalQty),
            returnAmount = returns.Sum(x => x.netAmount),
            returnGrossAmount = returns.Sum(x => x.TotalAmount),
            returnRefundReceived = returns.Sum(x => x.RefundReceived),
            returnVat = returns.Sum(x => x.TotalVat),
            netAmount = receipts.Sum(x => x.grandTotal) - returns.Sum(x => x.netAmount),
            topProducts,
            bySupplier,
            receipts,
            returns,
        }));
    }

    /// <summary>
    /// Đặt chỗ / cọc theo kỳ.
    /// dateBasis=usage (mặc định): lọc theo ngày khách dùng bàn (ReservedAt).
    /// dateBasis=created: lọc theo ngày nhân viên nhận lịch (CreatedAt) — cọc thu hôm nay vẫn vào két ngày thu.
    /// </summary>
    [HttpGet("reservations/summary")]
    [RequireModulePermission("PosSalesReport", ModulePermissionAction.View)]
    public async Task<ActionResult<AppResponse<object>>> GetReservationsSummary(
        [FromQuery] DateTime? from,
        [FromQuery] DateTime? to,
        [FromQuery] string? status = null,
        [FromQuery] int? dayStartHour = null,
        [FromQuery] string? dateBasis = "usage")
    {
        var storeId = RequiredStoreId;
        var hour = await ResolveReportDayStartHourAsync(storeId, dayStartHour);
        var (fromDt, toDt, fromVn, toVnEx) = ResolvePosRange(from, to, hour, defaultLookbackDays: 30);

        var byCreated = string.Equals(dateBasis, "created", StringComparison.OrdinalIgnoreCase)
            || string.Equals(dateBasis, "booked", StringComparison.OrdinalIgnoreCase)
            || string.Equals(dateBasis, "dat", StringComparison.OrdinalIgnoreCase);

        // (Lịch đã xóa mềm bị bộ lọc chung Deleted == null của DbContext loại sẵn.)
        // Chi nhánh: theo bàn / phòng của lịch (bàn chưa gắn chi nhánh — dữ liệu cũ — chi nhánh nào cũng thấy, như
        // sơ đồ bàn). Trước đây người chỉ được xem một chi nhánh thấy lịch đặt của mọi chi nhánh.
        var resourceIds = PosSellIndustryController.ApplyResourceBranchScope(
                dbContext.PosServiceResources.AsNoTracking().Where(r => r.StoreId == storeId),
                HttpContext.BranchContext())
            .Select(r => r.Id);
        var query = dbContext.PosResourceReservations.AsNoTracking()
            .Where(x => x.StoreId == storeId && resourceIds.Contains(x.ResourceId));
        query = byCreated
            ? query.Where(x => x.CreatedAt >= fromDt && x.CreatedAt < toDt)
            // Giờ khách dùng bàn: đặt giữ chỗ (không thời lượng) lưu giờ đến ở ReservedUntil.
            : query.Where(x => (x.DurationMinutes > 0 ? x.ReservedAt : (x.ReservedUntil ?? x.ReservedAt)) >= fromDt
                            && (x.DurationMinutes > 0 ? x.ReservedAt : (x.ReservedUntil ?? x.ReservedAt)) < toDt);

        if (!string.IsNullOrWhiteSpace(status) &&
            Enum.TryParse<PosResourceReservationStatus>(status, true, out var st))
            query = query.Where(x => x.Status == st);

        var ordered = byCreated
            ? query.OrderByDescending(x => x.CreatedAt)
            : query.OrderByDescending(x => x.DurationMinutes > 0 ? x.ReservedAt : (x.ReservedUntil ?? x.ReservedAt));

        var rows = await ordered
            .Select(x => new
            {
                x.Id,
                ReservedAt = x.DurationMinutes > 0 ? x.ReservedAt : (x.ReservedUntil ?? x.ReservedAt),
                ReservedUntil = x.DurationMinutes > 0 ? x.ReservedUntil : null,
                x.CreatedAt,
                x.GuestCount,
                x.CustomerName,
                x.Phone,
                resourceName = x.Resource != null ? x.Resource.Name : "",
                resourceCode = x.Resource != null ? x.Resource.Code : "",
                status = x.Status.ToString(),
                x.DepositAmount,
                x.DepositPaid,
                x.CustomerId,
                x.DepositAppliedOrderId,
                depositStatus = x.DepositStatus.ToString(),
                depositPaymentMethod = x.DepositPaymentMethod,
                x.Note,
                x.Occasion,
                x.SpecialRequest,
            })
            .ToListAsync();

        static string StatusVi(string s) => s switch
        {
            "Booked" => "Đã đặt",
            "Seated" => "Đã nhận",
            "Cancelled" => "Hủy",
            "NoShow" => "Không đến",
            _ => s,
        };

        static string DepositVi(string s) => s switch
        {
            "Held" => "Đang giữ",
            "Applied" => "Đã trừ HĐ",
            "Refunded" => "Đã hoàn",
            "Forfeited" => "Mất cọc",
            "None" => "Chưa thu",
            _ => s,
        };

        static string OccasionVi(string? s) => (s ?? "").ToLowerInvariant() switch
        {
            "birthday" => "Sinh nhật",
            "party" => "Liên hoan",
            "reunion" => "Họp lớp",
            "partner" => "Gặp đối tác",
            "other" => "Khác",
            "" => "",
            _ => s!,
        };

        var advanceCount = rows.Count(x =>
            ReservationVnDate(x.CreatedAt) < ReservationVnDate(x.ReservedAt));
        var useLaterCount = rows.Count(x =>
            x.status == "Booked" && x.ReservedAt >= toDt);

        return Ok(AppResponse<object>.Success(new
        {
            from = fromVn.Date,
            to = toVnEx.AddDays(-1).Date,
            dateBasis = byCreated ? "created" : "usage",
            bookedCount = rows.Count(x => x.status == "Booked"),
            seatedCount = rows.Count(x => x.status == "Seated"),
            cancelledCount = rows.Count(x => x.status == "Cancelled"),
            noShowCount = rows.Count(x => x.status == "NoShow"),
            advanceCount,
            useLaterCount,
            depositHeld = rows.Where(x => x.depositStatus == "Held").Sum(x => x.DepositPaid),
            depositApplied = rows.Where(x => x.depositStatus == "Applied").Sum(x => x.DepositPaid),
            depositForfeited = rows.Where(x => x.depositStatus == "Forfeited").Sum(x => x.DepositPaid),
            depositRefunded = rows.Where(x => x.depositStatus == "Refunded").Sum(x => x.DepositPaid),
            items = rows.Select(x => new
            {
                x.Id,
                x.ReservedAt,
                x.ReservedUntil,
                x.CreatedAt,
                x.GuestCount,
                x.CustomerName,
                x.Phone,
                x.resourceName,
                x.resourceCode,
                x.status,
                statusLabel = StatusVi(x.status),
                x.DepositAmount,
                x.DepositPaid,
                x.CustomerId,
                x.DepositAppliedOrderId,
                x.depositStatus,
                depositStatusLabel = DepositVi(x.depositStatus),
                x.depositPaymentMethod,
                x.Note,
                x.Occasion,
                occasionLabel = OccasionVi(x.Occasion),
                x.SpecialRequest,
            }).ToList(),
        }));
    }

    static DateTime ReservationVnDate(DateTime utc)
    {
        var u = utc.Kind == DateTimeKind.Utc ? utc : DateTime.SpecifyKind(utc, DateTimeKind.Utc);
        return u.AddHours(7).Date;
    }
}
