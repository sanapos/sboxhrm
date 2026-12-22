using Microsoft.EntityFrameworkCore;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Domain.Enums;
using ZKTecoADMS.Infrastructure;

namespace ZKTecoADMS.Api.Controllers;

public static class PosCustomerFinanceHelper
{
    /// <summary>
    /// Khóa dòng khách trong giao dịch đang mở trước khi đọc rồi ghi số nợ / điểm tuyệt đối — không thì thao tác chạy
    /// song song (thu nợ quầy khi đang đối soát COD) bị ghi đè, mất khoản đã thu. Không có giao dịch thì bỏ qua.
    /// </summary>
    public static Task LockCustomerRowAsync(ZKTecoDbContext db, Guid customerId, CancellationToken ct = default) =>
        db.Database.ProviderName == "Npgsql.EntityFrameworkCore.PostgreSQL" && db.Database.CurrentTransaction != null
            ? db.Database.ExecuteSqlRawAsync("SELECT 1 FROM \"PosCustomers\" WHERE \"Id\" = {0} FOR UPDATE",
                new object[] { customerId }, ct)
            : Task.CompletedTask;

    /// <summary>Fallback khi cửa hàng chưa cấu hình: 1 điểm / 10.000đ.</summary>
    public const decimal PointsPerAmount = 10_000m;

    /// <summary>Fallback: 1 điểm = 100đ giảm giá.</summary>
    public const decimal PointRedeemValue = 100m;

    public readonly record struct PosLoyaltyRates(
        bool Enabled,
        decimal EarnPerAmount,
        decimal RedeemValue,
        decimal MaxRedeemPercent)
    {
        public static PosLoyaltyRates Defaults { get; } = new(true, PointsPerAmount, PointRedeemValue, 100m);

        public bool CanEarn => Enabled && EarnPerAmount > 0;
        public bool CanRedeem => Enabled && RedeemValue > 0;

        public static PosLoyaltyRates From(PosStoreSellSettings? s)
        {
            if (s == null) return Defaults;
            var maxPct = s.LoyaltyMaxRedeemPercent;
            if (maxPct <= 0) maxPct = 100m;
            if (maxPct > 100m) maxPct = 100m;
            return new(
                s.LoyaltyEnabled,
                Math.Max(0, s.LoyaltyEarnPerAmount),
                Math.Max(0, s.LoyaltyRedeemValue),
                maxPct);
        }
    }

    public static PosLoyaltyRates ResolveRates(PosStoreSellSettings? s) => PosLoyaltyRates.From(s);

    public record VoucherApplyResult(PosVoucher Voucher, decimal DiscountAmount, string? Error);

    public static async Task<VoucherApplyResult?> TryApplyVoucherAsync(
        ZKTecoDbContext db,
        Guid storeId,
        string? code,
        decimal orderAmountBeforeVoucher,
        Guid? customerId)
    {
        if (string.IsNullOrWhiteSpace(code)) return null;
        var normalized = code.Trim().ToUpperInvariant();
        var voucher = await db.PosVouchers.AsTracking()
            .FirstOrDefaultAsync(v => v.StoreId == storeId && v.Deleted == null && v.IsActive &&
                                      v.Code.ToUpper() == normalized);
        if (voucher == null)
            return new VoucherApplyResult(null!, 0, "Mã voucher không hợp lệ");

        var now = DateTime.UtcNow;
        if (voucher.ValidFrom.HasValue && now < voucher.ValidFrom.Value)
            return new VoucherApplyResult(voucher, 0, "Voucher chưa có hiệu lực");
        if (voucher.ValidTo.HasValue && now > voucher.ValidTo.Value)
            return new VoucherApplyResult(voucher, 0, "Voucher đã hết hạn");
        if (voucher.MaxUses.HasValue && voucher.UsedCount >= voucher.MaxUses.Value)
            return new VoucherApplyResult(voucher, 0, "Voucher đã hết lượt dùng");
        if (voucher.CustomerId.HasValue && voucher.CustomerId != customerId)
            return new VoucherApplyResult(voucher, 0, "Voucher không áp dụng cho khách này");
        if (orderAmountBeforeVoucher < voucher.MinOrderAmount)
            return new VoucherApplyResult(voucher, 0,
                $"Đơn tối thiểu {_fmt(voucher.MinOrderAmount)} đ để dùng voucher");

        decimal discount = voucher.DiscountType == PosVoucherDiscountType.Percent
            // Chặn % > 100 (dữ liệu cũ lưu nhầm kiểu giảm) — không bao giờ giảm quá giá trị đơn theo %.
            ? Math.Round(orderAmountBeforeVoucher * Math.Min(voucher.DiscountValue, 100m) / 100m, 0)
            : voucher.DiscountValue;
        if (voucher.MaxDiscountAmount.HasValue)
            discount = Math.Min(discount, voucher.MaxDiscountAmount.Value);
        discount = Math.Max(0, Math.Min(discount, orderAmountBeforeVoucher));
        if (discount <= 0)
            return new VoucherApplyResult(voucher, 0, "Voucher không giảm được giá trị đơn");

        return new VoucherApplyResult(voucher, discount, null);
    }

    public static (decimal PointsDiscount, decimal PointsRedeemed, string? Error) CalcPointsRedeem(
        decimal pointsToRedeem, decimal customerBalance, decimal maxDiscountFromOrder,
        PosLoyaltyRates? rates = null)
    {
        if (pointsToRedeem <= 0) return (0, 0, null);
        var r = rates ?? PosLoyaltyRates.Defaults;
        if (!r.CanRedeem)
            return (0, 0, "Cửa hàng chưa bật đổi điểm");
        if (pointsToRedeem > customerBalance)
            return (0, 0, "Khách không đủ điểm");
        var cap = maxDiscountFromOrder;
        if (r.MaxRedeemPercent < 100m)
            // Làm tròn nửa lên như app (roundToDouble) — mặc định C# làm tròn về số chẵn: 6.172,5 → 6.172 / app 6.173.
            cap = Math.Min(cap, Math.Round(maxDiscountFromOrder * r.MaxRedeemPercent / 100m, 0, MidpointRounding.AwayFromZero));
        cap = Math.Max(0, cap);
        var discount = pointsToRedeem * r.RedeemValue;
        if (discount > cap)
        {
            pointsToRedeem = Math.Floor(cap / r.RedeemValue);
            discount = pointsToRedeem * r.RedeemValue;
        }
        if (pointsToRedeem <= 0)
            return (0, 0, "Số điểm đổi quá nhỏ so với đơn hàng");
        return (discount, pointsToRedeem, null);
    }

    /// <summary>Một dòng hàng để tính điểm: thành tiền dòng + % tích lũy riêng của hàng (null = mức chung).</summary>
    public readonly record struct EarnLine(decimal LineTotal, decimal? LoyaltyPercent);

    /// <summary>
    /// Điểm tích của đơn khi có hàng tích theo %: tiền dòng được chia lại theo tổng đơn thực trả (đã trừ giảm đơn,
    /// voucher, đổi điểm — không vượt thành tiền dòng). Dòng có % → tích (tiền × %) quy ra điểm theo giá trị 1 điểm
    /// (VD 100.000đ × 20% = 20.000đ = 200 điểm khi 1 điểm = 100đ). Dòng không có % → mức chung (X đồng = 1 điểm).
    /// </summary>
    public static decimal CalcPointsEarn(decimal orderTotal, IReadOnlyCollection<EarnLine> lines, PosLoyaltyRates rates)
    {
        if (!rates.Enabled || orderTotal <= 0) return 0;
        if (!lines.Any(l => l.LoyaltyPercent is > 0)) return CalcPointsEarn(orderTotal, rates);
        var sum = lines.Sum(l => Math.Max(0, l.LineTotal));
        if (sum <= 0) return 0;
        var ratio = Math.Min(1m, orderTotal / sum);
        decimal percentMoney = 0, rest = 0;
        foreach (var l in lines)
        {
            var net = Math.Max(0, l.LineTotal) * ratio;
            if (l.LoyaltyPercent is > 0) percentMoney += net * Math.Min(100m, l.LoyaltyPercent.Value) / 100m;
            else rest += net;
        }
        var points = rates.RedeemValue > 0 ? Math.Floor(percentMoney / rates.RedeemValue) : 0;
        if (rates.CanEarn) points += Math.Floor(rest / rates.EarnPerAmount);
        return points;
    }

    /// <summary>Dòng tính điểm của đơn (đọc % tích lũy của hàng).</summary>
    public static async Task<List<EarnLine>> EarnLinesAsync(ZKTecoDbContext db, Guid storeId, PosSaleOrder order)
    {
        List<(Guid ProductId, decimal LineTotal)> lines;
        if (order.Lines.Count > 0)
            lines = order.Lines.Where(l => l.Deleted == null).Select(l => (l.ProductId, l.LineTotal)).ToList();
        else
            lines = (await db.PosSaleOrderLines.AsNoTracking()
                    .Where(l => l.SaleOrderId == order.Id && l.Deleted == null)
                    .Select(l => new { l.ProductId, l.LineTotal })
                    .ToListAsync())
                .Select(x => (x.ProductId, x.LineTotal)).ToList();
        var ids = lines.Select(l => l.ProductId).Distinct().ToList();
        var pct = await db.PosProducts.AsNoTracking()
            .Where(p => p.StoreId == storeId && ids.Contains(p.Id) && p.LoyaltyPercent != null)
            .Select(p => new { p.Id, p.LoyaltyPercent })
            .ToDictionaryAsync(p => p.Id, p => p.LoyaltyPercent);
        return lines.Select(l => new EarnLine(l.LineTotal, pct.GetValueOrDefault(l.ProductId))).ToList();
    }

    public static decimal CalcPointsEarn(decimal netTotalAfterRedeem, PosLoyaltyRates? rates = null)
    {
        var r = rates ?? PosLoyaltyRates.Defaults;
        if (!r.CanEarn || netTotalAfterRedeem <= 0) return 0;
        return Math.Floor(netTotalAfterRedeem / r.EarnPerAmount);
    }

    public static async Task ApplyPointsOnSaleCompleteAsync(
        ZKTecoDbContext db,
        Guid storeId,
        PosSaleOrder order,
        PosCustomer customer,
        string createdBy)
    {
        if (order.PointsRedeemed > 0)
        {
            customer.PointBalance = Math.Max(0, customer.PointBalance - order.PointsRedeemed);
            db.PosCustomerPointTransactions.Add(new PosCustomerPointTransaction
            {
                Id = Guid.NewGuid(),
                StoreId = storeId,
                CustomerId = customer.Id,
                SaleOrderId = order.Id,
                TransactionType = PosCustomerPointType.Redeem,
                Points = order.PointsRedeemed,
                BalanceAfter = customer.PointBalance,
                Note = $"Đổi điểm đơn {order.OrderNo}",
                IsActive = true,
                CreatedBy = createdBy,
            });
        }

        if (order.PointsEarned > 0)
        {
            customer.PointBalance += order.PointsEarned;
            db.PosCustomerPointTransactions.Add(new PosCustomerPointTransaction
            {
                Id = Guid.NewGuid(),
                StoreId = storeId,
                CustomerId = customer.Id,
                SaleOrderId = order.Id,
                TransactionType = PosCustomerPointType.Earn,
                Points = order.PointsEarned,
                BalanceAfter = customer.PointBalance,
                Note = $"Tích điểm đơn {order.OrderNo}",
                IsActive = true,
                CreatedBy = createdBy,
            });
        }

        customer.UpdatedAt = DateTime.UtcNow;
        await Task.CompletedTask;
    }

    public static async Task ReversePointsOnSaleCancelAsync(
        ZKTecoDbContext db, Guid storeId, PosSaleOrder order, string updatedBy)
    {
        if (!order.CustomerId.HasValue) return;
        var customer = await db.PosCustomers.AsTracking()
            .FirstOrDefaultAsync(c => c.Id == order.CustomerId && c.StoreId == storeId && c.Deleted == null);
        if (customer == null) return;

        // Hoàn điểm đã đổi TRƯỚC rồi mới thu điểm đã tích: thu trước khi số dư còn ít thì bị chặn ở 0
        // → mất phần thu, khách được hoàn dư (vd đổi 20 / tích 4, số dư 0 → được +20 thay vì +16).
        // Phần điểm đã hoàn khi trả hàng trước đó thì không hoàn lần nữa.
        var redeemLeft = order.PointsRedeemed > 0
            ? Math.Max(0, order.PointsRedeemed - await RedeemRefundedAsync(db, storeId, order.Id))
            : 0;
        if (redeemLeft > 0)
        {
            customer.PointBalance += redeemLeft;
            db.PosCustomerPointTransactions.Add(new PosCustomerPointTransaction
            {
                Id = Guid.NewGuid(),
                StoreId = storeId,
                CustomerId = customer.Id,
                SaleOrderId = order.Id,
                TransactionType = PosCustomerPointType.Adjust,
                Points = redeemLeft,
                BalanceAfter = customer.PointBalance,
                Note = $"Hoàn điểm đổi đơn {order.OrderNo}",
                IsActive = true,
                CreatedBy = updatedBy,
            });
        }
        if (order.PointsEarned > 0)
        {
            // Thu hồi đủ, cho phép âm («nợ điểm», lần tích sau bù): trước đây chặn ở 0 → khách tích 2.000 điểm, đổi hết
            // sang đơn khác rồi trả đơn gốc lấy đủ tiền — 200.000đ hàng không mất gì, sổ điểm lệch số dư.
            customer.PointBalance -= order.PointsEarned;
            db.PosCustomerPointTransactions.Add(new PosCustomerPointTransaction
            {
                Id = Guid.NewGuid(),
                StoreId = storeId,
                CustomerId = customer.Id,
                SaleOrderId = order.Id,
                TransactionType = PosCustomerPointType.Adjust,
                Points = -order.PointsEarned,
                BalanceAfter = customer.PointBalance,
                Note = $"Hủy tích điểm đơn {order.OrderNo}",
                IsActive = true,
                CreatedBy = updatedBy,
            });
        }
        customer.UpdatedAt = DateTime.UtcNow;
    }

    /// <summary>Đầu ghi chú giao dịch «hoàn điểm đã đổi khi trả hàng» — dùng để cộng dồn / hủy theo phiếu trả.</summary>
    public const string RedeemRefundNotePrefix = "Hoàn điểm đã đổi do trả hàng ";

    /// <summary>Đầu ghi chú «thu hồi điểm đã tích khi trả hàng» + số phiếu trả — hủy phiếu trả hoàn đúng số đã thu.</summary>
    public const string EarnRevokeNotePrefix = "Thu hồi điểm do trả hàng ";

    /// <summary>Tổng điểm đã đổi trên đơn đã được hoàn lại qua các phiếu trả (còn hiệu lực).</summary>
    public static async Task<decimal> RedeemRefundedAsync(ZKTecoDbContext db, Guid storeId, Guid orderId) =>
        await db.PosCustomerPointTransactions.AsNoTracking()
            .Where(t => t.StoreId == storeId && t.SaleOrderId == orderId && t.IsActive && t.Deleted == null
                        && t.Note != null && t.Note.StartsWith(RedeemRefundNotePrefix))
            .SumAsync(t => (decimal?)t.Points) ?? 0;

    /// <summary>
    /// Điều chỉnh điểm khi trả hàng: thu hồi điểm đã tích theo tỷ lệ doanh thu trả lại.
    /// Nếu cửa hàng bật «Hoàn điểm đã đổi khi trả hàng»: hoàn lại phần điểm khách đã đổi trên đơn theo cùng tỷ lệ
    /// (trả hết đơn → hoàn hết). Tắt: điểm đã đổi coi như đã dùng (đã trừ tiền lúc bán).
    /// </summary>
    public static async Task AdjustPointsOnReturnAsync(
        ZKTecoDbContext db,
        Guid storeId,
        PosSaleOrder order,
        decimal refundTotal,
        decimal totalBeforeRefund,
        string updatedBy,
        string? returnNo = null)
    {
        if (!order.CustomerId.HasValue || refundTotal <= 0 || totalBeforeRefund <= 0) return;
        var ratio = Math.Min(1m, refundTotal / totalBeforeRefund);

        var revoke = order.PointsEarned > 0 ? Math.Min(order.PointsEarned, Math.Floor(order.PointsEarned * ratio)) : 0;

        decimal refundRedeem = 0;
        if (order.PointsRedeemed > 0)
        {
            var refundOn = await db.PosStoreSellSettings.AsNoTracking()
                .Where(x => x.StoreId == storeId && x.Deleted == null)
                .Select(x => x.LoyaltyRefundRedeemOnReturn)
                .FirstOrDefaultAsync();
            if (refundOn)
            {
                var left = Math.Max(0, order.PointsRedeemed - await RedeemRefundedAsync(db, storeId, order.Id));
                refundRedeem = ratio >= 1m ? left : Math.Min(left, Math.Floor(left * ratio));
            }
        }
        if (revoke <= 0 && refundRedeem <= 0) return;

        var customer = await db.PosCustomers.AsTracking()
            .FirstOrDefaultAsync(c => c.Id == order.CustomerId && c.StoreId == storeId && c.Deleted == null);
        if (customer == null) return;

        if (revoke > 0)
        {
            // Thu hồi đủ, cho phép âm («nợ điểm», lần tích sau bù): trước đây chặn ở 0 → khách tích 2.000 điểm, đổi hết
            // sang đơn khác rồi trả đơn gốc lấy đủ tiền — 200.000đ hàng không mất gì, sổ điểm lệch số dư.
            customer.PointBalance -= revoke;
            order.PointsEarned = Math.Max(0, order.PointsEarned - revoke);
            db.PosCustomerPointTransactions.Add(new PosCustomerPointTransaction
            {
                Id = Guid.NewGuid(),
                StoreId = storeId,
                CustomerId = customer.Id,
                SaleOrderId = order.Id,
                TransactionType = PosCustomerPointType.Adjust,
                Points = -revoke,
                BalanceAfter = customer.PointBalance,
                Note = string.IsNullOrWhiteSpace(returnNo)
                    ? $"{EarnRevokeNotePrefix}đơn {order.OrderNo}"
                    : $"{EarnRevokeNotePrefix}{returnNo} · đơn {order.OrderNo}",
                IsActive = true,
                CreatedBy = updatedBy,
            });
        }
        if (refundRedeem > 0)
        {
            customer.PointBalance += refundRedeem;
            db.PosCustomerPointTransactions.Add(new PosCustomerPointTransaction
            {
                Id = Guid.NewGuid(),
                StoreId = storeId,
                CustomerId = customer.Id,
                SaleOrderId = order.Id,
                TransactionType = PosCustomerPointType.Adjust,
                Points = refundRedeem,
                BalanceAfter = customer.PointBalance,
                Note = $"{RedeemRefundNotePrefix}{returnNo ?? ""} · đơn {order.OrderNo}",
                IsActive = true,
                CreatedBy = updatedBy,
            });
        }
        order.UpdatedAt = DateTime.UtcNow;
        order.UpdatedBy = updatedBy;
        customer.UpdatedAt = DateTime.UtcNow;
    }

    /// <summary>Hoàn lại điểm đã thu hồi khi hủy phiếu trả.</summary>
    public static async Task RestorePointsOnReturnVoidAsync(
        ZKTecoDbContext db,
        Guid storeId,
        PosSaleOrder order,
        decimal refundReversed,
        decimal totalAfterVoid,
        string updatedBy,
        string? returnNo = null)
    {
        if (!order.CustomerId.HasValue || refundReversed <= 0) return;

        // Hủy phiếu trả → thu lại phần điểm đã đổi từng được hoàn theo phiếu đó.
        if (!string.IsNullOrWhiteSpace(returnNo))
        {
            var marker = $"{RedeemRefundNotePrefix}{returnNo} ";
            var refunds = await db.PosCustomerPointTransactions.AsTracking()
                .Where(t => t.StoreId == storeId && t.SaleOrderId == order.Id && t.IsActive && t.Deleted == null
                            && t.Note != null && t.Note.StartsWith(marker))
                .ToListAsync();
            if (refunds.Count > 0)
            {
                var cust = await db.PosCustomers.AsTracking()
                    .FirstOrDefaultAsync(c => c.Id == order.CustomerId && c.StoreId == storeId && c.Deleted == null);
                var back = refunds.Sum(t => t.Points);
                foreach (var t in refunds) t.IsActive = false;
                if (cust != null && back > 0)
                {
                    cust.PointBalance -= back; // như thu hồi điểm tích: không chặn ở 0
                    cust.UpdatedAt = DateTime.UtcNow;
                    db.PosCustomerPointTransactions.Add(new PosCustomerPointTransaction
                    {
                        Id = Guid.NewGuid(),
                        StoreId = storeId,
                        CustomerId = cust.Id,
                        SaleOrderId = order.Id,
                        TransactionType = PosCustomerPointType.Adjust,
                        Points = -back,
                        BalanceAfter = cust.PointBalance,
                        Note = $"Thu lại điểm đã hoàn do hủy trả {returnNo} · đơn {order.OrderNo}",
                        IsActive = true,
                        CreatedBy = updatedBy,
                    });
                }
            }
        }
        var totalBeforeVoid = totalAfterVoid - refundReversed;
        if (totalBeforeVoid < 0) totalBeforeVoid = 0;

        // Phiếu trả có ghi số điểm đã thu hồi → hoàn ĐÚNG số đó. Trước đây tính lại cả đơn theo tỷ lệ tích điểm HIỆN
        // TẠI: cửa hàng đổi tỷ lệ sau khi bán thì hủy phiếu trả cộng thừa (đơn 1tr: +910 điểm) hoặc xóa sạch điểm.
        if (!string.IsNullOrWhiteSpace(returnNo))
        {
            var revokeMarker = $"{EarnRevokeNotePrefix}{returnNo} ";
            var revokes = await db.PosCustomerPointTransactions.AsTracking()
                .Where(t => t.StoreId == storeId && t.SaleOrderId == order.Id && t.IsActive && t.Deleted == null
                            && t.Note != null && t.Note.StartsWith(revokeMarker))
                .ToListAsync();
            if (revokes.Count > 0)
            {
                var restore = -revokes.Sum(t => t.Points);
                foreach (var t in revokes) t.IsActive = false;
                var c = await db.PosCustomers.AsTracking()
                    .FirstOrDefaultAsync(x => x.Id == order.CustomerId && x.StoreId == storeId && x.Deleted == null);
                if (c != null && restore > 0)
                {
                    c.PointBalance += restore;
                    c.UpdatedAt = DateTime.UtcNow;
                    order.PointsEarned += restore;
                    order.UpdatedAt = DateTime.UtcNow;
                    order.UpdatedBy = updatedBy;
                    db.PosCustomerPointTransactions.Add(new PosCustomerPointTransaction
                    {
                        Id = Guid.NewGuid(),
                        StoreId = storeId,
                        CustomerId = c.Id,
                        SaleOrderId = order.Id,
                        TransactionType = PosCustomerPointType.Adjust,
                        Points = restore,
                        BalanceAfter = c.PointBalance,
                        Note = $"Hoàn điểm đã thu hồi do hủy trả {returnNo} · đơn {order.OrderNo}",
                        IsActive = true,
                        CreatedBy = updatedBy,
                    });
                }
                return;
            }
        }

        // Tính lại điểm đáng có theo Total sau khi void return + tỷ lệ cửa hàng hiện tại.
        var settings = await db.PosStoreSellSettings.AsNoTracking()
            .FirstOrDefaultAsync(x => x.StoreId == storeId && x.Deleted == null);
        var targetEarned = CalcPointsEarn(order.Total, await EarnLinesAsync(db, storeId, order), PosLoyaltyRates.From(settings));
        var delta = targetEarned - order.PointsEarned;
        if (delta == 0) return;

        var customer = await db.PosCustomers.AsTracking()
            .FirstOrDefaultAsync(c => c.Id == order.CustomerId && c.StoreId == storeId && c.Deleted == null);
        if (customer == null) return;

        if (delta > 0)
            customer.PointBalance += delta;
        else
            customer.PointBalance += delta; // như thu hồi điểm tích: không chặn ở 0

        order.PointsEarned = targetEarned;
        order.UpdatedAt = DateTime.UtcNow;
        order.UpdatedBy = updatedBy;
        customer.UpdatedAt = DateTime.UtcNow;

        db.PosCustomerPointTransactions.Add(new PosCustomerPointTransaction
        {
            Id = Guid.NewGuid(),
            StoreId = storeId,
            CustomerId = customer.Id,
            SaleOrderId = order.Id,
            TransactionType = PosCustomerPointType.Adjust,
            Points = delta,
            BalanceAfter = customer.PointBalance,
            Note = $"Điều chỉnh điểm khi hủy trả hàng đơn {order.OrderNo}",
            IsActive = true,
            CreatedBy = updatedBy,
        });
    }

    public static async Task<(PosCustomerPayment? payment, string? error)> CollectDebtAsync(
        ZKTecoDbContext db,
        Guid storeId,
        PosCustomer customer,
        decimal amount,
        string paymentMethod,
        DateTime? paidAt,
        string? note,
        Guid? saleOrderId,
        string createdBy,
        ZKTecoADMS.Application.Interfaces.IBranchContext? branch = null)
    {
        if (amount <= 0) return (null, "Số tiền phải > 0");
        if (amount > customer.CurrentDebt)
            return (null, $"Số thu vượt công nợ hiện tại ({_fmt(customer.CurrentDebt)} đ)");

        if (saleOrderId.HasValue)
        {
            var ok = await db.PosSaleOrders.AnyAsync(o =>
                o.Id == saleOrderId && o.StoreId == storeId && o.CustomerId == customer.Id && o.Deleted == null);
            if (!ok) return (null, "Đơn hàng không thuộc khách này");
            // Đơn tạm / đã hủy không có nợ — trước đây vẫn cộng «đã trả» vào đơn đó.
            var completed = await db.PosSaleOrders.AnyAsync(o =>
                o.Id == saleOrderId && o.Status == PosSaleOrderStatus.Completed);
            if (!completed) return (null, "Chỉ thu nợ cho đơn đã hoàn thành");
        }

        // Cửa hàng nhiều chi nhánh: thu nợ trừ đơn của chi nhánh đang thu trước. Người bị giới hạn chi nhánh chỉ trừ được
        // đơn chi nhánh mình được ghi — trước đây trừ đơn cũ nhất ở mọi chi nhánh → đơn chi nhánh khác bị chặn ghi, cả
        // lệnh thu báo 403; chủ thu ở A thì tiền vào quỹ A mà đơn B được ghi «đã trả».
        var branchOn = branch is { StoreUsesBranches: true };
        var hq = branch?.HeadquarterBranchId;
        bool Writable(Guid? orderBranch) => !branchOn || !branch!.RestrictWrites || branch.CanAccess(orderBranch ?? hq);
        if (branchOn && branch!.RestrictWrites && !saleOrderId.HasValue)
        {
            var dueRows = await db.PosSaleOrders.AsNoTracking()
                .Where(o => o.StoreId == storeId && o.CustomerId == customer.Id && o.Deleted == null
                            && o.Status == PosSaleOrderStatus.Completed
                            && o.PaidAmount < o.Total + o.VatAmount + o.SurchargeAmount + o.DeliveryFee)
                .Select(o => new { o.BranchId, Due = o.Total + o.VatAmount + o.SurchargeAmount + o.DeliveryFee - o.PaidAmount })
                .ToListAsync();
            var totalDue = dueRows.Sum(x => x.Due);
            var here = dueRows.Where(x => Writable(x.BranchId)).Sum(x => x.Due);
            // Nợ không gắn đơn (nợ đầu kỳ / điều chỉnh) vẫn thu được ở đây; chỉ chặn phần nợ thuộc đơn chi nhánh khác.
            var maxHere = customer.CurrentDebt - (totalDue - here);
            if (amount > maxHere + 0.5m)
                return (null, maxHere <= 0
                    ? "Nợ của khách thuộc đơn chi nhánh khác — thu nợ tại chi nhánh đó"
                    : $"Tại chi nhánh này chỉ thu được tối đa {_fmt(maxHere)} đ — phần còn lại là nợ đơn của chi nhánh khác");
        }
        if (saleOrderId.HasValue && branchOn && branch!.RestrictWrites)
        {
            var ob = await db.PosSaleOrders.AsNoTracking().Where(o => o.Id == saleOrderId).Select(o => o.BranchId).FirstOrDefaultAsync();
            if (!Writable(ob)) return (null, "Đơn thuộc chi nhánh khác — thu nợ tại chi nhánh đó");
        }

        var pay = new PosCustomerPayment
        {
            Id = Guid.NewGuid(),
            StoreId = storeId,
            CustomerId = customer.Id,
            SaleOrderId = saleOrderId,
            PaymentNo = PosStockDocumentNo.NewCustomerPayment(),
            Amount = amount,
            PaymentMethod = ZKTecoADMS.Infrastructure.Services.PosFinanceSyncHelper.FitPaymentMethodLabel(paymentMethod),
            PaidAt = paidAt ?? DateTime.UtcNow,
            Note = note?.Trim(),
            IsActive = true,
            CreatedBy = createdBy,
        };
        // Thu nợ theo đơn → chi nhánh của đơn; thu chung → chi nhánh đang thao tác (hệ thống tự gán khi lưu).
        Guid? ledgerBranch = saleOrderId.HasValue
            ? await db.PosSaleOrders.AsNoTracking().Where(o => o.Id == saleOrderId).Select(o => o.BranchId).FirstOrDefaultAsync()
            : null;
        var debtBefore = customer.CurrentDebt;
        customer.CurrentDebt = Math.Max(0, customer.CurrentDebt - amount);
        customer.UpdatedAt = DateTime.UtcNow;
        db.PosCustomerPayments.Add(pay);
        PosDebtLedger.Add(db, storeId, PosDebtLedger.Customer, customer.Id, debtBefore, customer.CurrentDebt,
            "Payment", pay.Id, pay.PaymentNo, $"Thu nợ ({pay.PaymentMethod})", pay.PaidAt, createdBy,
            branchId: ledgerBranch);

        // Cập nhật PaidAmount đơn: ưu tiên SaleOrderId; không có thì FIFO theo đơn còn nợ.
        var remaining = amount;
        if (saleOrderId.HasValue)
        {
            var order = await db.PosSaleOrders.AsTracking()
                .FirstOrDefaultAsync(o =>
                    o.Id == saleOrderId && o.StoreId == storeId &&
                    o.CustomerId == customer.Id && o.Deleted == null);
            if (order != null)
            {
                var applied = ApplyPaidToOrder(order, remaining, createdBy);
                remaining -= applied;
                PosDebtPaymentAlloc.Add(db, storeId, order, pay, applied, createdBy);
            }
        }
        // Thu nhiều hơn nợ của đơn chỉ định: phần dư trừ tiếp các đơn còn nợ cũ nhất — trước đây công nợ khách giảm đủ số
        // mà các đơn khác vẫn «còn nợ» (lệch công nợ với đơn).
        if (remaining > 0)
        {
            var explicitId = saleOrderId;
            var unpaid = await db.PosSaleOrders.AsTracking()
                .Where(o => o.StoreId == storeId && o.CustomerId == customer.Id &&
                            o.Id != explicitId &&
                            o.Deleted == null &&
                            o.Status == PosSaleOrderStatus.Completed &&
                            o.PaidAmount < o.Total + o.VatAmount + o.SurchargeAmount + o.DeliveryFee)
                .OrderBy(o => o.SaleDate)
                .ThenBy(o => o.CreatedAt)
                .ToListAsync();
            if (branchOn)
            {
                var cur = branch!.CurrentBranchId;
                unpaid = unpaid.Where(o => Writable(o.BranchId))
                    .OrderBy(o => cur.HasValue && (o.BranchId ?? hq) == cur ? 0 : 1)
                    .ThenBy(o => o.SaleDate).ThenBy(o => o.CreatedAt)
                    .ToList();
            }
            var settled = new List<string>();
            foreach (var order in unpaid)
            {
                if (remaining <= 0) break;
                var applied = ApplyPaidToOrder(order, remaining, createdBy);
                remaining -= applied;
                // Ghi chú chỉ giữ 20 mã đơn đầu → ghi phân bổ đầy đủ theo từng đơn (hủy đơn / hủy phiếu / đối soát đọc).
                PosDebtPaymentAlloc.Add(db, storeId, order, pay, applied, createdBy);
                if (applied > 0 && !string.IsNullOrEmpty(order.OrderNo)) settled.Add(order.OrderNo);
            }
            if (settled.Count == 1 && pay.SaleOrderId == null)
                pay.SaleOrderId = unpaid.First(o => o.OrderNo == settled[0]).Id;
            if (settled.Count > 0)
            {
                var list = $"Trừ nợ đơn: {string.Join(", ", settled.Take(20))}{(settled.Count > 20 ? "…" : "")}";
                pay.Note = string.IsNullOrWhiteSpace(pay.Note) ? list : $"{pay.Note} · {list}";
                if (pay.Note.Length > 500) pay.Note = pay.Note[..500];
            }
        }

        return (pay, null);
    }

    private static decimal ApplyPaidToOrder(PosSaleOrder order, decimal amount, string createdBy)
    {
        // Phải thu = tiền hàng + VAT + phụ thu + phí giao (như công nợ khách) — trước đây chỉ tiền hàng
        // → khách trả hết nợ mà đơn vẫn «còn nợ» phần VAT, thu nợ FIFO bỏ qua đơn đó.
        var due = Math.Max(0, order.Total + order.VatAmount + order.SurchargeAmount + order.DeliveryFee - order.PaidAmount);
        var applied = Math.Min(amount, due);
        if (applied <= 0) return 0;
        order.PaidAmount += applied;
        order.UpdatedAt = DateTime.UtcNow;
        order.UpdatedBy = createdBy;
        return applied;
    }

    // Tiền trong thông báo: 50.000 (trước đây 50000).
    private static string _fmt(decimal v) => v.ToString("#,##0.##", System.Globalization.CultureInfo.GetCultureInfo("vi-VN"));
}
