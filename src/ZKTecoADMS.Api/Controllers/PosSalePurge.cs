using System.Globalization;
using Microsoft.EntityFrameworkCore;
using ZKTecoADMS.Application.Helpers;
using ZKTecoADMS.Application.Services;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Domain.Enums;
using ZKTecoADMS.Infrastructure;
using ZKTecoADMS.Infrastructure.Services;

namespace ZKTecoADMS.Api.Controllers;

/// <summary>
/// «Xóa hoàn toàn đơn hàng»: gom đơn + MỌI chứng từ phát sinh từ đơn (phiếu thu / chi, thẻ kho, phiếu trả, thu nợ,
/// điểm, sổ công nợ, hoa hồng, bảo hành, gói buổi, cọc, phiếu hủy món, vận đơn, yêu cầu chuyển khoản) để xem trước
/// rồi ẩn hết (xóa mềm — mọi màn / báo cáo đã lọc Deleted). Chỉ còn bản chụp trong «Lịch sử thao tác».
/// <para>Hoàn tác tác động của đơn còn hiệu lực KHÔNG lập chứng từ hoàn nào: tồn kho cộng lại đúng phần còn xuất
/// (cộng dồn thẻ kho của đơn, kể cả phiếu trả / hủy trả), điểm theo tổng sổ điểm của đơn, công nợ / doanh số khách,
/// lượt voucher, cọc, bảo hành, gói buổi. Đơn đã hủy / trả hết thì tác động đã hoàn — chỉ ẩn chứng từ.</para>
/// </summary>
public static class PosSalePurge
{
    /// <summary>Đuôi PartyType của dòng sổ công nợ đã ẩn (bảng không có cột Deleted; mọi nơi đọc sổ đều lọc PartyType).</summary>
    public const string HiddenPartyPrefix = "del:";

    public const string RestoreNotePrefix = "Xóa hoàn toàn: ";

    static readonly CultureInfo Vi = CultureInfo.GetCultureInfo("vi-VN");
    public static string Money(decimal v) => v.ToString("#,##0", Vi);
    static string Qty(decimal v) => v.ToString("0.###", CultureInfo.InvariantCulture);

    public sealed class Plan
    {
        public required PosSaleOrder Order { get; init; }
        public List<PosSaleOrderLine> Lines { get; } = [];
        public List<CashTransaction> Cash { get; } = [];
        public List<PosStockTransaction> Stock { get; } = [];
        public List<PosSaleReturnLine> ReturnLines { get; } = [];
        public List<PosCustomerPointTransaction> Points { get; } = [];
        public List<PosCustomerPayment> Payments { get; } = [];
        public List<PosDebtLedgerEntry> Ledger { get; } = [];
        public List<PosResourceReservation> Deposits { get; } = [];
        public List<PosSaleCommissionLine> Commissions { get; } = [];
        public List<PosKitchenVoidSlip> VoidSlips { get; } = [];
        public List<PosProductWarrantyRegistration> Warranties { get; } = [];
        public List<PosCustomerSessionBalance> SessionBalances { get; } = [];
        public List<PosCustomerSessionTransaction> SessionTxs { get; } = [];
        public List<PosShipmentEvent> ShipmentEvents { get; } = [];
        public List<PosTransferPaymentIntent> Intents { get; } = [];
        public List<string> Blockers { get; } = [];
        public PosCustomer? Customer { get; set; }
        /// <summary>Trả hết đơn đã trả lại lượt voucher (phiếu trả còn hiệu lực) — không trả lần hai.</summary>
        public bool VoucherReleased { get; set; }
        public Dictionary<Guid, string> ProductNames { get; } = [];
        public Dictionary<Guid, PosProductVariant> Variants { get; } = [];
        public Dictionary<Guid, string> BranchNames { get; } = [];

        /// <summary>Số dòng sẽ ẩn (đơn + mọi chứng từ) — máy gửi lại số này, lệch = có chứng từ mới / đã đổi → 409.</summary>
        public int RowCount =>
            1 + Lines.Count + Cash.Count + Stock.Count + ReturnLines.Count + Points.Count + Payments.Count +
            Ledger.Count + Deposits.Count + Commissions.Count + VoidSlips.Count + Warranties.Count +
            SessionBalances.Count + SessionTxs.Count + ShipmentEvents.Count + Intents.Count;

        public bool IsCompleted => Order.Status == PosSaleOrderStatus.Completed;

        /// <summary>Phần tồn còn xuất theo (hàng, biến thể, lô, chi nhánh): dương = cộng lại kho khi xóa.</summary>
        public List<(Guid ProductId, Guid? VariantId, Guid? LotId, Guid? BranchId, decimal Restore)> StockRestore() =>
            Stock.Where(t => t.QtyChange != 0)
                .GroupBy(t => (t.ProductId, t.VariantId, t.LotId, t.BranchId))
                .Select(g => (g.Key.ProductId, g.Key.VariantId, g.Key.LotId, g.Key.BranchId, Restore: -g.Sum(t => t.QtyChange)))
                .Where(x => Math.Abs(x.Restore) > 0.0001m)
                .ToList();

        /// <summary>Điểm đơn đã làm đổi số dư khách (đổi điểm ghi số dương nhưng là trừ).</summary>
        public decimal PointsNet => Points.Sum(SignedPoints);

        public decimal DebtReduction => IsCompleted && Customer != null
            ? Math.Min(Customer.CurrentDebt, Math.Max(0, Order.PayableTotal - Order.PaidAmount))
            : 0;

        public decimal PurchaseReduction => IsCompleted && Customer != null
            ? Math.Min(Customer.TotalPurchase, Math.Max(0, Order.Total))
            : 0;

        public string ProductLabel(Guid productId, Guid? variantId)
        {
            var name = ProductNames.GetValueOrDefault(productId) ?? "Hàng đã xóa";
            if (variantId is Guid v && Variants.TryGetValue(v, out var vr) && !string.IsNullOrWhiteSpace(vr.Name)
                && !PosVariantStockHelper.IsUnitOnlyVariant(vr.AttributeJson))
                name += $" ({vr.Name})";
            return name;
        }
    }

    public static decimal SignedPoints(PosCustomerPointTransaction t) =>
        t.TransactionType == PosCustomerPointType.Redeem ? -t.Points : t.Points;

    static IQueryable<CashTransaction> CashBy(ZKTecoDbContext db, Guid storeId, string prefix) =>
        db.CashTransactions.AsNoTracking()
            .Where(c => c.StoreId == storeId && c.InternalNote != null && c.InternalNote.StartsWith(prefix));

    /// <summary>Gom đơn + chứng từ liên quan (chỉ đọc) và các lý do không được xóa.</summary>
    public static async Task<Plan> CollectAsync(ZKTecoDbContext db, Guid storeId, PosSaleOrder order)
    {
        var id = order.Id;
        var plan = new Plan { Order = order };
        plan.Lines.AddRange(await db.PosSaleOrderLines.AsNoTracking()
            .Where(l => l.SaleOrderId == id && l.StoreId == storeId).ToListAsync());

        if (order.Status != PosSaleOrderStatus.Draft)
        {
            plan.Stock.AddRange(await db.PosStockTransactions.AsNoTracking()
                .Where(t => t.SaleOrderId == id && t.StoreId == storeId)
                .OrderBy(t => t.CreatedAt).ToListAsync());
            plan.ReturnLines.AddRange(await db.PosSaleReturnLines.AsNoTracking()
                .Where(r => r.SaleOrderId == id && r.StoreId == storeId).ToListAsync());
            plan.Points.AddRange(await db.PosCustomerPointTransactions.AsNoTracking()
                .Where(t => t.SaleOrderId == id && t.StoreId == storeId).OrderBy(t => t.CreatedAt).ToListAsync());
            plan.Commissions.AddRange(await db.PosSaleCommissionLines.AsNoTracking()
                .Where(c => c.SaleOrderId == id && c.StoreId == storeId).ToListAsync());
            plan.Warranties.AddRange(await db.PosProductWarrantyRegistrations.AsNoTracking()
                .Where(r => r.SaleOrderId == id && r.StoreId == storeId).ToListAsync());
            plan.SessionTxs.AddRange(await db.PosCustomerSessionTransactions.AsNoTracking()
                .Where(t => t.SaleOrderId == id && t.StoreId == storeId).ToListAsync());
            var packIds = plan.SessionTxs.Where(t => t.TransactionType == PosSessionTxnType.Purchase)
                .Select(t => t.BalanceId).Distinct().ToList();
            if (packIds.Count > 0)
                plan.SessionBalances.AddRange(await db.PosCustomerSessionBalances.AsNoTracking()
                    .Where(b => packIds.Contains(b.Id) && b.StoreId == storeId).ToListAsync());
            plan.ShipmentEvents.AddRange(await db.PosShipmentEvents.AsNoTracking()
                .Where(e => e.SaleOrderId == id && e.StoreId == storeId).ToListAsync());
            plan.Deposits.AddRange(await db.PosResourceReservations.AsNoTracking()
                .Where(r => (r.StoreId == storeId || r.StoreId == Guid.Empty) && r.DepositAppliedOrderId == id)
                .ToListAsync());
        }
        plan.VoidSlips.AddRange(await db.PosKitchenVoidSlips.AsNoTracking()
            .Where(s => s.SaleOrderId == id && s.StoreId == storeId).ToListAsync());
        plan.Intents.AddRange(await db.PosTransferPaymentIntents.AsNoTracking()
            .Where(i => i.SaleOrderId == id && i.StoreId == storeId).ToListAsync());

        if (order.VoucherId.HasValue && order.Status == PosSaleOrderStatus.Completed)
            foreach (var no in plan.ReturnLines.Where(r => !r.IsVoided).Select(r => r.ReturnNo).Distinct())
            {
                var tag = PosSalesController.VoucherReleaseNote(no);
                if (!await db.PosCancelReturnAudits.AsNoTracking().AnyAsync(a =>
                        a.StoreId == storeId && a.SaleOrderId == id && a.ActionType == PosCancelAuditHelper.SaleReturn
                        && a.DetailNote != null && a.DetailNote.StartsWith(tag))) continue;
                plan.VoucherReleased = true;
                break;
            }

        if (order.CustomerId is Guid cid)
            plan.Customer = await db.PosCustomers.AsNoTracking()
                .FirstOrDefaultAsync(c => c.Id == cid && c.StoreId == storeId);

        if (order.Status != PosSaleOrderStatus.Draft)
        {
            await CollectPaymentsAsync(db, storeId, plan);
            await CollectCashAsync(db, storeId, plan);
            await CollectLedgerAsync(db, storeId, plan);
            await CollectBlockersAsync(db, storeId, plan);
        }

        var productIds = plan.Stock.Select(t => t.ProductId).Concat(plan.Lines.Select(l => l.ProductId)).Distinct().ToList();
        if (productIds.Count > 0)
            foreach (var p in await db.PosProducts.AsNoTracking().IgnoreQueryFilters()
                         .Where(p => productIds.Contains(p.Id) && p.StoreId == storeId)
                         .Select(p => new { p.Id, p.Name }).ToListAsync())
                plan.ProductNames[p.Id] = p.Name;
        var variantIds = plan.Stock.Where(t => t.VariantId != null).Select(t => t.VariantId!.Value).Distinct().ToList();
        if (variantIds.Count > 0)
            foreach (var v in await db.PosProductVariants.AsNoTracking().IgnoreQueryFilters()
                         .Where(v => variantIds.Contains(v.Id)).ToListAsync())
                plan.Variants[v.Id] = v;
        foreach (var b in await db.Branches.AsNoTracking().Where(b => b.StoreId == storeId)
                     .Select(b => new { b.Id, b.Name }).ToListAsync())
            plan.BranchNames[b.Id] = b.Name;
        return plan;
    }

    /// <summary>Phiếu thu nợ của đơn — chỉ phiếu trả riêng đơn này (đủ số tiền) được ẩn kèm; phiếu trả chung nhiều đơn → chặn.</summary>
    static async Task CollectPaymentsAsync(ZKTecoDbContext db, Guid storeId, Plan plan)
    {
        var order = plan.Order;
        var allocRows = await db.PosDebtLedgerEntries.AsNoTracking()
            .Where(e => e.StoreId == storeId && e.PartyType == PosDebtPaymentAlloc.PartyType && e.PartyId == order.Id && e.DocId != null)
            .Select(e => e.DocId!.Value).Distinct().ToListAsync();
        var payments = await db.PosCustomerPayments.AsNoTracking()
            .Where(p => p.StoreId == storeId && (p.SaleOrderId == order.Id || allocRows.Contains(p.Id)))
            .ToListAsync();
        foreach (var p in payments)
        {
            var allocs = await db.PosDebtLedgerEntries.AsNoTracking()
                .Where(e => e.StoreId == storeId && e.PartyType == PosDebtPaymentAlloc.PartyType && e.DocId == p.Id)
                .Select(e => new { e.PartyId, Amount = -e.Delta })
                .ToListAsync();
            if (allocs.Any(a => a.PartyId != order.Id && a.Amount > 0))
            {
                plan.Blockers.Add($"Phiếu thu nợ {p.PaymentNo} trả chung cho nhiều đơn — xóa đơn này sẽ làm sai phiếu thu và công nợ " +
                                  "của các đơn còn lại. Hủy phiếu thu nợ đó trước (Khách hàng → Công nợ) rồi xóa.");
                continue;
            }
            var applied = allocs.Count > 0 ? allocs.Sum(a => a.Amount) : p.Amount;
            if (applied + 0.5m < p.Amount)
            {
                plan.Blockers.Add($"Phiếu thu nợ {p.PaymentNo} ({Money(p.Amount)}đ) lớn hơn phần trừ vào đơn ({Money(applied)}đ) — " +
                                  "hủy phiếu thu nợ đó trước rồi xóa.");
                continue;
            }
            plan.Payments.Add(p);
        }
        // Phiếu thu nợ cũ (trước khi có sổ phân bổ) trả nhiều đơn: không biết đơn này nhận bao nhiêu → chặn.
        // (Đơn đã hủy: hủy đơn đã chặn khi có thu nợ, và phiếu thu bán đã hủy làm phép suy phiếu cũ báo nhầm → bỏ qua.)
        if (order.Status == PosSaleOrderStatus.Completed
            && await PosDebtPaymentAlloc.DebtPaymentNoOnOrderAsync(db, storeId, order) is { } payNo
            && plan.Payments.All(p => p.PaymentNo != payNo)
            && plan.Blockers.All(b => !b.Contains(payNo)))
            plan.Blockers.Add($"Khách đã trả nợ cho đơn này qua phiếu thu {payNo} (phiếu trả chung nhiều đơn, không rõ phần của đơn) — " +
                              "hủy phiếu thu nợ đó trước rồi xóa.");
    }

    static async Task CollectCashAsync(ZKTecoDbContext db, Guid storeId, Plan plan)
    {
        var id = plan.Order.Id;
        var prefixes = new List<string>
        {
            $"{PosFinanceSyncHelper.SaleMarker}{id}",
            $"{PosFinanceSyncHelper.CustomerReturnMarker}{id}",
            $"{PosFinanceSyncHelper.CodReceiptMarker}{id}",
        };
        foreach (var d in plan.Deposits)
        {
            prefixes.Add($"{PosFinanceSyncHelper.ReservationDepositMarker}{d.Id}");
            prefixes.Add($"{PosFinanceSyncHelper.ReservationDepositRefundMarker}{d.Id}");
        }
        foreach (var p in plan.Payments)
            prefixes.Add($"{PosFinanceSyncHelper.CustomerPaymentMarker}{p.Id}");
        var seen = new HashSet<Guid>();
        foreach (var prefix in prefixes)
            foreach (var c in await CashBy(db, storeId, prefix).ToListAsync())
                if (seen.Add(c.Id)) plan.Cash.Add(c);
        var bySource = await db.CashTransactions.AsNoTracking()
            .Where(c => c.StoreId == storeId && c.SourceId == id &&
                        (c.SourceType == CashSources.PosSale || c.SourceType == CashSources.PosCustomerReturn ||
                         c.SourceType == CashSources.PosCodReceipt))
            .ToListAsync();
        foreach (var c in bySource)
            if (seen.Add(c.Id)) plan.Cash.Add(c);
        plan.Cash.Sort((a, b) => a.CreatedAt.CompareTo(b.CreatedAt));
    }

    static async Task CollectLedgerAsync(ZKTecoDbContext db, Guid storeId, Plan plan)
    {
        var order = plan.Order;
        var docIds = plan.Payments.Select(p => (Guid?)p.Id).Append(order.Id).ToList();
        if (order.CustomerId is Guid cid)
            plan.Ledger.AddRange(await db.PosDebtLedgerEntries.AsNoTracking()
                .Where(e => e.StoreId == storeId && e.PartyType == PosDebtLedger.Customer && e.PartyId == cid
                            && docIds.Contains(e.DocId))
                .ToListAsync());
        var payIds = plan.Payments.Select(p => (Guid?)p.Id).ToList();
        plan.Ledger.AddRange(await db.PosDebtLedgerEntries.AsNoTracking()
            .Where(e => e.StoreId == storeId && e.PartyType == PosDebtPaymentAlloc.PartyType
                        && (e.PartyId == order.Id || payIds.Contains(e.DocId)))
            .ToListAsync());
        plan.Ledger.Sort((a, b) => a.At != b.At ? a.At.CompareTo(b.At) : a.CreatedAt.CompareTo(b.CreatedAt));
    }

    static async Task CollectBlockersAsync(ZKTecoDbContext db, Guid storeId, Plan plan)
    {
        var o = plan.Order;
        if (o.EInvoiceStatus is "Issued")
            plan.Blockers.Add($"Đơn đã xuất hóa đơn điện tử{(string.IsNullOrWhiteSpace(o.EInvoiceNo) ? "" : " số " + o.EInvoiceNo)} — " +
                              "hóa đơn điện tử là chứng từ pháp lý, phải hủy hóa đơn điện tử trước rồi mới xóa đơn.");
        else if (o.EInvoiceStatus is "Pending")
            plan.Blockers.Add("Hóa đơn điện tử của đơn đang được phát hành — chờ có kết quả (hoặc hủy) rồi mới xóa đơn.");

        var hasCarrierOrder = !string.IsNullOrWhiteSpace(o.DeliveryCarrierCode)
            && (!string.IsNullOrWhiteSpace(o.DeliveryCarrierOrderId) || !string.IsNullOrWhiteSpace(o.DeliveryTrackingCode));
        if (hasCarrierOrder && o.DeliveryCancelledAt == null && o.DeliveryDeliveredAt == null && o.DeliveryReturnReceivedAt == null)
            plan.Blockers.Add($"Đơn đang giao qua hãng vận chuyển (mã {o.DeliveryTrackingCode ?? o.DeliveryCarrierOrderId}) — " +
                              "hủy vận đơn với hãng (hoặc chờ giao xong / nhận hàng hoàn) rồi mới xóa đơn.");

        var used = await PosSellIndustryController.UsedSessionPacksOnOrderAsync(db, storeId, o.Id);
        if (used.Count > 0)
            plan.Blockers.Add("Khách đã dùng gói buổi bán trong đơn (" +
                              string.Join(", ", used.Select(u => $"«{u.PackageName}» {u.Used} buổi")) +
                              ") — xóa đơn sẽ xóa cả buổi khách đã làm. Điều chỉnh gói ở hồ sơ khách trước.");
        if (plan.SessionTxs.Any(t => t.TransactionType == PosSessionTxnType.Redeem))
            plan.Blockers.Add("Đơn đã trừ buổi từ gói của khách — xóa đơn không trả lại được buổi đó. Hủy buổi đã trừ ở hồ sơ khách trước.");

        var regIds = plan.Warranties.Select(w => w.Id).ToList();
        if (regIds.Count > 0)
        {
            var claims = await db.PosWarrantyClaims.AsNoTracking()
                .Where(c => c.StoreId == storeId && regIds.Contains(c.RegistrationId))
                .Select(c => c.ClaimNo).ToListAsync();
            if (claims.Count > 0)
                plan.Blockers.Add($"Hàng trong đơn đã có phiếu bảo hành / sửa chữa ({string.Join(", ", claims.Where(x => x != null).Take(5))}) — " +
                                  "xử lý / xóa phiếu bảo hành trước.");
        }
    }

    // ───────────── Xem trước ─────────────

    public sealed record DocumentDto(string Type, string TypeLabel, string? Code, DateTime? Date, decimal? Amount,
        string? BranchName, bool InClosedShift, bool PastDay, string? Note);

    public sealed record ClosedShiftDto(Guid Id, string Label, DateTime OpenedAt, DateTime? ClosedAt, string? Cashier,
        decimal ExpectedCashBefore, decimal ExpectedCashAfter, decimal AmountDelta);

    /// <summary>Ngày đã qua bị đổi số liệu: doanh thu bán (đơn thuộc ngày đó) và tiền sổ quỹ (thu − chi) tách riêng.</summary>
    public sealed record PastDayDto(string Date, decimal Revenue, decimal Cash);

    public sealed record StockEffectDto(Guid ProductId, string ProductName, decimal Qty);

    public sealed record EffectsDto(List<StockEffectDto> Stock, string? CustomerName, decimal DebtDelta,
        decimal TotalPurchaseDelta, decimal PointsDelta, string? VoucherCode, List<string> Lines);

    static DateTime VnDate(DateTime utc) => VnTimeHelper.UtcToVn(utc).Date;

    /// <summary>Danh sách chứng từ hiển thị (gộp dòng con cùng phiếu). Ngày trả về là UTC.</summary>
    public static List<DocumentDto> Documents(Plan plan, IReadOnlyList<ShiftWindow> closed)
    {
        var o = plan.Order;
        var todayVn = VnTimeHelper.NowVn().Date;
        string? Br(Guid? b) => b is Guid g && plan.BranchNames.TryGetValue(g, out var n) ? n : null;
        bool InClosed(DateTime createdUtc, Guid? userId) =>
            closed.Any(s => s.OpenedAt <= createdUtc && s.ClosedAt >= createdUtc && (userId == null || s.UserId == userId));
        var list = new List<DocumentDto>();
        var soldAt = o.SaleDate ?? o.CreatedAt;
        list.Add(new DocumentDto("order", "Hóa đơn bán", o.OrderNo, soldAt,
            o.Status == PosSaleOrderStatus.Draft ? o.Total : o.PayableTotal, Br(o.BranchId),
            false,
            o.Status != PosSaleOrderStatus.Draft && VnDate(soldAt) < todayVn,
            o.Status switch
            {
                PosSaleOrderStatus.Draft => "Đơn tạm",
                PosSaleOrderStatus.Cancelled => "Đã hủy",
                _ => $"{plan.Lines.Count} dòng hàng",
            }));
        foreach (var c in plan.Cash)
        {
            var income = c.Type == CashTransactionType.Income;
            var at = VnTimeHelper.VnLocalToUtcWall(c.TransactionDate);
            var cancelled = c.Status == CashTransactionStatus.Cancelled || !c.IsActive;
            list.Add(new DocumentDto(income ? "cash_in" : "cash_out", income ? "Phiếu thu" : "Phiếu chi", c.TransactionCode,
                at, c.Amount, Br(c.BranchId), !cancelled && InClosed(c.CreatedAt, c.CreatedByUserId),
                c.TransactionDate.Date < todayVn,
                (c.Description ?? "") + (cancelled ? " (đã hủy)" : "") + $" · {PosShiftCashHelper.PayLabel(c.PaymentMethod)}"));
        }
        foreach (var g in plan.Stock.GroupBy(t => (t.ReferenceNo, Kind: StockKind(t))))
        {
            var first = g.OrderBy(t => t.CreatedAt).First();
            var qty = g.Sum(t => t.QtyChange);
            list.Add(new DocumentDto("stock", "Thẻ kho", g.Key.ReferenceNo, first.CreatedAt,
                g.Sum(t => Math.Abs(t.QtyChange) * (t.UnitCost ?? 0)), Br(first.BranchId), false,
                VnDate(first.CreatedAt) < todayVn,
                $"{g.Key.Kind} · {g.Count()} dòng · SL {(qty > 0 ? "+" : "")}{Qty(qty)}"));
        }
        foreach (var g in plan.ReturnLines.GroupBy(r => r.ReturnNo))
            list.Add(new DocumentDto("return", "Phiếu trả hàng", g.Key, g.Min(r => r.CreatedAt),
                g.Sum(r => r.RefundAmount + r.VatRefund), null, false, VnDate(g.Min(r => r.CreatedAt)) < todayVn,
                g.All(r => r.IsVoided) ? "Đã hủy phiếu trả" : $"{g.Count()} dòng"));
        foreach (var p in plan.Payments)
            list.Add(new DocumentDto("debt_payment", "Phiếu thu nợ", p.PaymentNo, p.PaidAt, p.Amount, null, false,
                VnDate(p.PaidAt) < todayVn, p.Note));
        foreach (var d in plan.Deposits)
            list.Add(new DocumentDto("deposit", "Cọc đặt chỗ", d.CustomerName, d.DepositPaidAt ?? d.CreatedAt, d.DepositPaid,
                null, false, VnDate(d.DepositPaidAt ?? d.CreatedAt) < todayVn,
                d.DepositStatus switch
                {
                    PosReservationDepositStatus.Applied => "Đã trừ vào đơn → phiếu thu cọc bị ẩn, lịch đặt ghi «Đã hoàn cọc»",
                    PosReservationDepositStatus.Refunded => "Đã hoàn cọc → phiếu thu / chi cọc bị ẩn",
                    _ => null,
                }));
        foreach (var t in plan.Points)
            list.Add(new DocumentDto("points", "Lịch sử điểm", null, t.CreatedAt, null, null, false,
                VnDate(t.CreatedAt) < todayVn, $"{t.Note} ({(SignedPoints(t) > 0 ? "+" : "")}{Qty(SignedPoints(t))} điểm)"));
        foreach (var e in plan.Ledger.Where(e => e.PartyType == PosDebtLedger.Customer))
            list.Add(new DocumentDto("debt_ledger", "Sổ công nợ khách", e.DocNo, e.At, e.Delta, Br(e.BranchId), false,
                VnDate(e.At) < todayVn, e.Note));
        if (plan.Commissions.Count > 0)
            list.Add(new DocumentDto("commission", "Hoa hồng nhân viên", null, plan.Commissions.Min(c => c.CreatedAt),
                plan.Commissions.Sum(c => c.CommissionAmount), null, false, false,
                string.Join(", ", plan.Commissions.Select(c => c.EmployeeName).Where(n => !string.IsNullOrWhiteSpace(n)).Distinct().Take(5))));
        foreach (var w in plan.Warranties)
            list.Add(new DocumentDto("warranty", "Phiếu bảo hành", w.SerialNumber, w.SaleDate, null, null, false, false,
                w.Status == PosWarrantyStatus.Active ? "Còn hiệu lực → hủy, seri về kho" : null));
        foreach (var b in plan.SessionBalances)
            list.Add(new DocumentDto("session_pack", "Gói buổi", b.PackageName, b.CreatedAt, null, null, false, false,
                $"Còn {b.RemainingSessions}/{b.TotalSessions} buổi"));
        foreach (var s in plan.VoidSlips)
            list.Add(new DocumentDto("kitchen_void", "Phiếu hủy món bếp", s.ProductName, s.VoidedAt, null, null, false, false,
                $"{Qty(s.Qty)} {s.UnitName}".Trim()));
        if (plan.ShipmentEvents.Count > 0)
            list.Add(new DocumentDto("shipment", "Lịch sử vận chuyển", o.DeliveryTrackingCode, plan.ShipmentEvents.Min(e => e.CreatedAt),
                null, null, false, false, $"{plan.ShipmentEvents.Count} sự kiện"));
        foreach (var i in plan.Intents)
            list.Add(new DocumentDto("transfer_qr", "Yêu cầu chuyển khoản QR", i.ExternalOrderId, i.CreatedAt, i.AmountExpected,
                null, false, false, i.Status.ToString()));
        return list;
    }

    static string StockKind(PosStockTransaction t)
    {
        var note = t.Note ?? "";
        if (note == PosSaleStockHelper.ServiceCostNote) return "Giá vốn dịch vụ";
        if (note.StartsWith("Hủy đơn")) return "Nhập lại kho do hủy đơn";
        if (note.StartsWith("Hủy trả hàng")) return "Xuất kho do hủy phiếu trả";
        if (note.StartsWith(RestoreNotePrefix)) return "Nhập lại kho do xóa đơn";
        return t.TransactionType switch
        {
            PosStockTransactionType.Sale => "Xuất kho bán hàng",
            PosStockTransactionType.Return => "Nhập kho khách trả",
            _ => t.TransactionType.ToString(),
        };
    }

    public static EffectsDto Effects(Plan plan)
    {
        var o = plan.Order;
        var lines = new List<string>();
        var stock = new List<StockEffectDto>();
        if (o.Status == PosSaleOrderStatus.Draft)
        {
            if (plan.Lines.Count > 0) lines.Add("Nhả số lượng hàng đang giữ chỗ cho đơn tạm");
            return new EffectsDto(stock, o.CustomerName, 0, 0, 0, null, lines);
        }
        foreach (var g in plan.StockRestore().GroupBy(x => (x.ProductId, x.VariantId)))
        {
            var q = g.Sum(x => x.Restore);
            if (Math.Abs(q) < 0.0001m) continue;
            var name = plan.ProductLabel(g.Key.ProductId, g.Key.VariantId);
            stock.Add(new StockEffectDto(g.Key.ProductId, name, q));
            lines.Add(q > 0 ? $"Trả lại kho: {Qty(q)} × {name}" : $"Trừ kho: {Qty(-q)} × {name}");
        }
        var custName = plan.Customer?.Name ?? o.CustomerName;
        if (plan.DebtReduction > 0)
            lines.Add($"Công nợ khách {custName}: giảm {Money(plan.DebtReduction)}đ");
        if (plan.PurchaseReduction > 0)
            lines.Add($"Doanh số tích lũy khách {custName}: giảm {Money(plan.PurchaseReduction)}đ");
        var pts = plan.PointsNet;
        if (plan.Customer != null && Math.Abs(pts) > 0)
            lines.Add(pts > 0 ? $"Điểm khách {custName}: trừ {Qty(pts)} điểm đã tích"
                              : $"Điểm khách {custName}: trả lại {Qty(-pts)} điểm đã đổi");
        string? voucher = null;
        if (plan.IsCompleted && o.VoucherId.HasValue && !plan.VoucherReleased)
        {
            voucher = o.VoucherCode;
            lines.Add($"Trả lại 1 lượt dùng mã giảm giá {o.VoucherCode}".TrimEnd());
        }
        foreach (var d in plan.Deposits.Where(d => d.DepositStatus == PosReservationDepositStatus.Applied && d.DepositPaid > 0))
            lines.Add($"Cọc đặt chỗ {Money(d.DepositPaid)}đ của {d.CustomerName}: ẩn phiếu thu cọc, lịch đặt ghi «Đã hoàn cọc»");
        var activeWarranty = plan.Warranties.Count(w => w.Status == PosWarrantyStatus.Active);
        if (plan.IsCompleted && activeWarranty > 0)
            lines.Add($"Hủy {activeWarranty} phiếu bảo hành, seri trả về kho");
        foreach (var b in plan.SessionBalances.Where(b => b.Deleted == null && b.IsActive))
            lines.Add($"Thu hồi gói buổi «{b.PackageName}»");
        var cashNet = plan.Cash.Where(c => c.IsActive && c.Status == CashTransactionStatus.Completed)
            .Sum(c => c.Type == CashTransactionType.Income ? c.Amount : -c.Amount);
        if (cashNet != 0)
            lines.Add(cashNet > 0 ? $"Sổ quỹ: bớt {Money(cashNet)}đ tiền thu" : $"Sổ quỹ: bớt {Money(-cashNet)}đ tiền chi");
        return new EffectsDto(stock, custName,
            -plan.DebtReduction, -plan.PurchaseReduction, plan.Customer == null ? 0 : -pts, voucher, lines);
    }

    public static List<PastDayDto> PastDays(Plan plan)
    {
        if (plan.Order.Status == PosSaleOrderStatus.Draft) return [];
        var todayVn = VnTimeHelper.NowVn().Date;
        var map = new SortedDictionary<DateTime, (decimal Revenue, decimal Cash)>();
        void Add(DateTime d, decimal revenue, decimal cash)
        {
            if (d >= todayVn) return;
            var cur = map.GetValueOrDefault(d);
            map[d] = (cur.Revenue + revenue, cur.Cash + cash);
        }
        var o = plan.Order;
        if (plan.IsCompleted) Add(VnDate(o.SaleDate ?? o.CreatedAt), o.PayableTotal, 0);
        foreach (var c in plan.Cash.Where(c => c.IsActive && c.Status == CashTransactionStatus.Completed))
            Add(c.TransactionDate.Date, 0, c.Type == CashTransactionType.Income ? c.Amount : -c.Amount);
        foreach (var s in plan.Stock) Add(VnDate(s.CreatedAt), 0, 0);
        return map.Select(kv => new PastDayDto(kv.Key.ToString("yyyy-MM-dd"), kv.Value.Revenue, kv.Value.Cash)).ToList();
    }

    // ───────────── Ca thu ngân đã đóng ─────────────

    public sealed record ShiftWindow(Guid Id, Guid? UserId, DateTime OpenedAt, DateTime ClosedAt);

    /// <summary>Ca đã đóng có thể chứa phiếu thu / chi của đơn (giờ ghi phiếu hoặc giờ bán offline nằm trong ca).</summary>
    public static async Task<List<PosCashierShift>> CandidateClosedShiftsAsync(ZKTecoDbContext db, Guid storeId, Plan plan)
    {
        var times = plan.Cash.Select(c => c.CreatedAt).ToList();
        if (plan.Order.OfflineAt is DateTime off) times.Add(off);
        if (times.Count == 0) return [];
        var min = times.Min();
        var max = times.Max();
        return await db.PosCashierShifts.AsNoTracking()
            .Where(s => s.StoreId == storeId && s.ClosedAt != null && s.OpenedAt <= max && s.ClosedAt >= min.AddDays(-7))
            .OrderBy(s => s.OpenedAt)
            .ToListAsync();
    }

    public static async Task<Dictionary<Guid, decimal>> ExpectedCashAsync(
        ZKTecoDbContext db, IEnumerable<PosCashierShift> shifts, Guid? hq)
    {
        var map = new Dictionary<Guid, decimal>();
        foreach (var s in shifts)
            map[s.Id] = (await PosShiftCashHelper.ComputeAsync(db, s, hq)).ExpectedCash;
        return map;
    }

    public static string ShiftLabel(PosCashierShift s)
    {
        var open = VnTimeHelper.UtcToVn(s.OpenedAt);
        var close = s.ClosedAt is DateTime c ? VnTimeHelper.UtcToVn(c) : (DateTime?)null;
        var range = close == null ? open.ToString("HH:mm dd/MM/yyyy")
            : close.Value.Date == open.Date ? $"{open:HH:mm}–{close:HH:mm} {open:dd/MM/yyyy}"
            : $"{open:HH:mm dd/MM} – {close:HH:mm dd/MM/yyyy}";
        return $"Ca {range}{(string.IsNullOrWhiteSpace(s.OpenedByName) ? "" : " — " + s.OpenedByName)}";
    }

    // ───────────── Ẩn chứng từ ─────────────

    /// <summary>Xóa mềm mọi dòng đã gom + dòng phát sinh lúc xóa (thẻ kho cộng lại, sổ gói buổi thu hồi).</summary>
    public static async Task HideAsync(ZKTecoDbContext db, Guid storeId, Plan plan, string? by)
    {
        var id = plan.Order.Id;
        var now = DateTime.UtcNow;
        await db.PosSaleOrderLines.Where(l => l.SaleOrderId == id && l.StoreId == storeId)
            .ExecuteUpdateAsync(s => s.SetProperty(x => x.Deleted, now).SetProperty(x => x.DeletedBy, by)
                .SetProperty(x => x.UpdatedAt, now).SetProperty(x => x.UpdatedBy, by));
        var cashIds = plan.Cash.Select(c => c.Id).ToList();
        if (cashIds.Count > 0)
            await db.CashTransactions.Where(c => cashIds.Contains(c.Id))
                .ExecuteUpdateAsync(s => s.SetProperty(x => x.Deleted, now).SetProperty(x => x.DeletedBy, by)
                    .SetProperty(x => x.UpdatedAt, now).SetProperty(x => x.UpdatedBy, by));
        await db.PosStockTransactions.Where(t => t.SaleOrderId == id && t.StoreId == storeId)
            .ExecuteUpdateAsync(s => s.SetProperty(x => x.Deleted, now).SetProperty(x => x.DeletedBy, by)
                .SetProperty(x => x.UpdatedAt, now).SetProperty(x => x.UpdatedBy, by));
        await db.PosSaleReturnLines.Where(r => r.SaleOrderId == id && r.StoreId == storeId)
            .ExecuteUpdateAsync(s => s.SetProperty(x => x.Deleted, now).SetProperty(x => x.DeletedBy, by)
                .SetProperty(x => x.UpdatedAt, now).SetProperty(x => x.UpdatedBy, by));
        await db.PosCustomerPointTransactions.Where(t => t.SaleOrderId == id && t.StoreId == storeId)
            .ExecuteUpdateAsync(s => s.SetProperty(x => x.Deleted, now).SetProperty(x => x.DeletedBy, by)
                .SetProperty(x => x.UpdatedAt, now).SetProperty(x => x.UpdatedBy, by));
        var payIds = plan.Payments.Select(p => p.Id).ToList();
        if (payIds.Count > 0)
            await db.PosCustomerPayments.Where(p => payIds.Contains(p.Id))
                .ExecuteUpdateAsync(s => s.SetProperty(x => x.Deleted, now).SetProperty(x => x.DeletedBy, by)
                    .SetProperty(x => x.UpdatedAt, now).SetProperty(x => x.UpdatedBy, by));
        await db.PosSaleCommissionLines.Where(c => c.SaleOrderId == id && c.StoreId == storeId)
            .ExecuteUpdateAsync(s => s.SetProperty(x => x.Deleted, now).SetProperty(x => x.DeletedBy, by)
                .SetProperty(x => x.UpdatedAt, now).SetProperty(x => x.UpdatedBy, by));
        await db.PosKitchenVoidSlips.Where(v => v.SaleOrderId == id && v.StoreId == storeId)
            .ExecuteUpdateAsync(s => s.SetProperty(x => x.Deleted, now).SetProperty(x => x.DeletedBy, by)
                .SetProperty(x => x.UpdatedAt, now).SetProperty(x => x.UpdatedBy, by));
        await db.PosProductWarrantyRegistrations.Where(r => r.SaleOrderId == id && r.StoreId == storeId)
            .ExecuteUpdateAsync(s => s.SetProperty(x => x.Deleted, now).SetProperty(x => x.DeletedBy, by)
                .SetProperty(x => x.UpdatedAt, now).SetProperty(x => x.UpdatedBy, by));
        await db.PosCustomerSessionTransactions.Where(t => t.SaleOrderId == id && t.StoreId == storeId)
            .ExecuteUpdateAsync(s => s.SetProperty(x => x.Deleted, now).SetProperty(x => x.DeletedBy, by)
                .SetProperty(x => x.UpdatedAt, now).SetProperty(x => x.UpdatedBy, by));
        var packIds = plan.SessionBalances.Select(b => b.Id).ToList();
        if (packIds.Count > 0)
            await db.PosCustomerSessionBalances.IgnoreQueryFilters().Where(b => packIds.Contains(b.Id) && b.StoreId == storeId)
                .ExecuteUpdateAsync(s => s.SetProperty(x => x.IsActive, false)
                    .SetProperty(x => x.Deleted, x => x.Deleted ?? now).SetProperty(x => x.DeletedBy, x => x.DeletedBy ?? by)
                    .SetProperty(x => x.UpdatedAt, now).SetProperty(x => x.UpdatedBy, by));
        await db.PosShipmentEvents.Where(e => e.SaleOrderId == id && e.StoreId == storeId)
            .ExecuteUpdateAsync(s => s.SetProperty(x => x.Deleted, now).SetProperty(x => x.DeletedBy, by)
                .SetProperty(x => x.UpdatedAt, now).SetProperty(x => x.UpdatedBy, by));
        await db.PosTransferPaymentIntents.Where(i => i.SaleOrderId == id && i.StoreId == storeId)
            .ExecuteUpdateAsync(s => s.SetProperty(x => x.Deleted, now).SetProperty(x => x.DeletedBy, by)
                .SetProperty(x => x.UpdatedAt, now).SetProperty(x => x.UpdatedBy, by));

        // Sổ công nợ không có cột Deleted: đổi loại bên → mọi nơi đọc sổ (lọc «customer» / phân bổ) không thấy nữa.
        foreach (var e in plan.Ledger)
        {
            var hidden = HiddenPartyPrefix + e.PartyType;
            if (hidden.Length > 20) hidden = hidden[..20];
            await db.PosDebtLedgerEntries.Where(x => x.Id == e.Id)
                .ExecuteUpdateAsync(s => s.SetProperty(x => x.PartyType, hidden));
        }

        await db.PosSaleOrders.Where(o => o.Id == id && o.StoreId == storeId)
            .ExecuteUpdateAsync(s => s.SetProperty(x => x.Deleted, now).SetProperty(x => x.DeletedBy, by)
                .SetProperty(x => x.UpdatedAt, now).SetProperty(x => x.UpdatedBy, by)
                .SetProperty(x => x.InvoiceSlot, (int?)null)
                .SetProperty(x => x.LockedByUserId, (Guid?)null)
                .SetProperty(x => x.LockedByEmployeeId, (Guid?)null)
                .SetProperty(x => x.LockedByDisplayName, (string?)null)
                .SetProperty(x => x.LockedByDeviceId, (string?)null)
                .SetProperty(x => x.LockedByDeviceName, (string?)null)
                .SetProperty(x => x.LockedAt, (DateTime?)null)
                .SetProperty(x => x.LockExpiresAt, (DateTime?)null));
    }

    /// <summary>
    /// Số dư «sau dòng» lưu sẵn trên sổ (thẻ kho QtyAfter, sổ công nợ BalanceAfter, sổ điểm BalanceAfter) của các dòng
    /// còn lại ghi SAU dòng bị ẩn → trừ phần dòng bị ẩn đã cộng, như thể đơn chưa từng có. Gọi sau khi đã ẩn.
    /// </summary>
    public static async Task RebaseRunningBalancesAsync(ZKTecoDbContext db, Guid storeId, Plan plan)
    {
        // Thẻ kho: QtyAfter = tồn hàng (không biến thể / biến thể chỉ đổi ĐVT) hoặc tồn biến thể.
        var productIds = plan.Stock.Where(t => t.QtyChange != 0).Select(t => t.ProductId).Distinct().ToList();
        if (productIds.Count > 0)
        {
            var unitOnly = (await db.PosProductVariants.AsNoTracking().IgnoreQueryFilters()
                    .Where(v => productIds.Contains(v.ProductId))
                    .Select(v => new { v.Id, v.AttributeJson }).ToListAsync())
                .Where(v => PosVariantStockHelper.IsUnitOnlyVariant(v.AttributeJson)).Select(v => (Guid?)v.Id).ToList();
            foreach (var h in plan.Stock.Where(t => t.QtyChange != 0))
            {
                var at = h.CreatedAt;
                var d = h.QtyChange;
                var pid = h.ProductId;
                if (h.VariantId == null || unitOnly.Contains(h.VariantId))
                    await db.PosStockTransactions
                        .Where(t => t.StoreId == storeId && t.ProductId == pid && t.CreatedAt > at
                                    && (t.VariantId == null || unitOnly.Contains(t.VariantId)))
                        .ExecuteUpdateAsync(s => s.SetProperty(t => t.QtyAfter, t => t.QtyAfter - d));
                else
                {
                    var vid = h.VariantId;
                    await db.PosStockTransactions
                        .Where(t => t.StoreId == storeId && t.VariantId == vid && t.CreatedAt > at)
                        .ExecuteUpdateAsync(s => s.SetProperty(t => t.QtyAfter, t => t.QtyAfter - d));
                }
            }
        }

        foreach (var h in plan.Ledger.Where(e => e.PartyType == PosDebtLedger.Customer && e.Delta != 0))
        {
            var at = h.At;
            var created = h.CreatedAt;
            var d = h.Delta;
            var party = h.PartyId;
            await db.PosDebtLedgerEntries
                .Where(e => e.StoreId == storeId && e.PartyType == PosDebtLedger.Customer && e.PartyId == party
                            && (e.At > at || (e.At == at && e.CreatedAt > created)))
                .ExecuteUpdateAsync(s => s.SetProperty(e => e.BalanceAfter, e => e.BalanceAfter - d));
        }

        foreach (var h in plan.Points)
        {
            var d = SignedPoints(h);
            if (d == 0) continue;
            var at = h.CreatedAt;
            var cid = h.CustomerId;
            await db.PosCustomerPointTransactions
                .Where(t => t.StoreId == storeId && t.CustomerId == cid && t.CreatedAt > at)
                .ExecuteUpdateAsync(s => s.SetProperty(t => t.BalanceAfter, t => t.BalanceAfter - d));
        }
    }
}
