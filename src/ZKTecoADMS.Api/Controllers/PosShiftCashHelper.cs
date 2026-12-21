using Microsoft.EntityFrameworkCore;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Domain.Enums;
using ZKTecoADMS.Infrastructure;
using ZKTecoADMS.Infrastructure.Services;

namespace ZKTecoADMS.Api.Controllers;

/// <summary>
/// Tiền két của một ca thu ngân = tiền đầu ca + mọi phiếu thu tiền mặt − mọi phiếu chi tiền mặt do CHÍNH người mở ca
/// ghi trong giờ ca (theo sổ quỹ, cùng nguồn với «Tổng kết cuối ngày»), cộng phiếu hoàn tiền POS do người không có ca
/// ghi trong giờ ca ở cùng chi nhánh (quản lý hoàn tiền từ két thu ngân — xem <see cref="OrphanRefundsAsync"/>).
/// <para>Trước đây chỉ cộng đơn có phương thức đúng chữ «Tiền mặt» và khớp người bán theo email: đơn trả
/// «Tiền mặt + Chuyển khoản» mất cả phần tiền mặt, không trừ tiền hoàn / phiếu chi, không cộng tiền thu nợ / cọc,
/// đơn phục vụ tạo nhưng thu ngân thu tiền không vào ca → két đúng mà vẫn báo lệch.</para>
/// </summary>
public static class PosShiftCashHelper
{
    public sealed record Breakdown(
        decimal OpeningCash,
        decimal SaleCash,
        decimal DebtCash,
        decimal DepositCash,
        decimal OtherCashIn,
        decimal RefundCash,
        decimal DepositRefundCash,
        decimal OtherCashOut,
        decimal ExpectedCash,
        List<(string Method, decimal Total, int Count)> SalePayments,
        List<Guid> SaleOrderIds);

    public static string PayLabel(PaymentMethodType method) => method switch
    {
        PaymentMethodType.Cash => "Tiền mặt",
        PaymentMethodType.BankTransfer => "Chuyển khoản",
        PaymentMethodType.VietQR => "VietQR",
        PaymentMethodType.Card => "Thẻ",
        PaymentMethodType.EWallet => "Ví điện tử",
        _ => "Khác",
    };

    static Guid? OrderIdOf(string? note)
    {
        if (note == null || !note.StartsWith(PosFinanceSyncHelper.SaleMarker)) return null;
        var rest = note[PosFinanceSyncHelper.SaleMarker.Length..];
        var bar = rest.IndexOf('|');
        return Guid.TryParse(bar >= 0 ? rest[..bar] : rest, out var id) ? id : null;
    }

    public static async Task<Breakdown> ComputeAsync(ZKTecoDbContext db, PosCashierShift shift, Guid? headquarterBranchId)
    {
        var from = shift.OpenedAt;
        var to = shift.ClosedAt ?? DateTime.UtcNow;
        var hq = headquarterBranchId ?? Guid.Empty;
        var branch = shift.BranchId;
        // Đơn bán offline đồng bộ muộn: phiếu thu sinh lúc đồng bộ nhưng tiền vào két lúc bán → tính theo giờ bán
        // (OfflineAt) — trước đây rơi sang ca đang mở lúc có mạng lại (ca sau báo thừa, ca bán báo thiếu).
        // Đồng bộ muộn nhất 7 ngày (PosOfflineSaleRules).
        var lateUntil = to.AddDays(7);
        var rows = await db.CashTransactions.AsNoTracking()
            .Where(c => c.StoreId == shift.StoreId && c.Deleted == null && c.IsActive &&
                        c.Status == CashTransactionStatus.Completed &&
                        c.CreatedByUserId == shift.OpenedByUserId &&
                        (branch == null || (c.BranchId ?? hq) == branch) &&
                        ((c.CreatedAt >= from && c.CreatedAt <= to) ||
                         (c.CreatedAt > to && c.CreatedAt <= lateUntil && c.InternalNote != null &&
                          c.InternalNote.StartsWith(PosFinanceSyncHelper.SaleMarker))))
            .Select(c => new Row(c.Type, c.Amount, c.PaymentMethod, c.InternalNote, c.CreatedAt))
            .ToListAsync();
        rows.AddRange(await OrphanRefundsAsync(db, shift, from, to, hq));
        rows.AddRange(await OrphanOfflineSalesAsync(db, shift, from, to, lateUntil, hq));
        var saleOrderIds = rows.Select(r => OrderIdOf(r.InternalNote)).Where(x => x.HasValue).Select(x => x!.Value)
            .Distinct().ToList();
        var offlineAt = saleOrderIds.Count == 0
            ? new Dictionary<Guid, DateTime>()
            : await db.PosSaleOrders.AsNoTracking()
                .Where(o => o.StoreId == shift.StoreId && saleOrderIds.Contains(o.Id) && o.OfflineAt != null)
                .ToDictionaryAsync(o => o.Id, o => o.OfflineAt!.Value);
        var tx = rows.Where(r =>
        {
            var at = OrderIdOf(r.InternalNote) is Guid oid && offlineAt.TryGetValue(oid, out var sold) ? sold : r.CreatedAt;
            return at >= from && at <= to;
        }).ToList();

        bool Has(string? note, string marker) => note != null && note.StartsWith(marker);
        var cashIn = tx.Where(t => t.Type == CashTransactionType.Income && t.PaymentMethod == PaymentMethodType.Cash).ToList();
        var cashOut = tx.Where(t => t.Type == CashTransactionType.Expense && t.PaymentMethod == PaymentMethodType.Cash).ToList();

        var sale = cashIn.Where(t => Has(t.InternalNote, PosFinanceSyncHelper.SaleMarker)).Sum(t => t.Amount);
        var debt = cashIn.Where(t => Has(t.InternalNote, PosFinanceSyncHelper.CustomerPaymentMarker)).Sum(t => t.Amount);
        var deposit = cashIn.Where(t => Has(t.InternalNote, PosFinanceSyncHelper.ReservationDepositMarker)).Sum(t => t.Amount);
        var otherIn = cashIn.Sum(t => t.Amount) - sale - debt - deposit;
        var refund = cashOut.Where(t => Has(t.InternalNote, PosFinanceSyncHelper.CustomerReturnMarker)).Sum(t => t.Amount);
        var depositRefund = cashOut.Where(t => Has(t.InternalNote, PosFinanceSyncHelper.ReservationDepositRefundMarker)).Sum(t => t.Amount);
        var otherOut = cashOut.Sum(t => t.Amount) - refund - depositRefund;

        var saleTx = tx.Where(t => t.Type == CashTransactionType.Income && Has(t.InternalNote, PosFinanceSyncHelper.SaleMarker)).ToList();
        var payments = saleTx
            .GroupBy(t => PayLabel(t.PaymentMethod))
            .Select(g => (g.Key, g.Sum(x => x.Amount), g.Count()))
            .OrderByDescending(x => x.Item2)
            .ToList();
        var orderIds = saleTx.Select(t => OrderIdOf(t.InternalNote)).Where(x => x.HasValue).Select(x => x!.Value).Distinct().ToList();

        var expected = shift.OpeningCash + cashIn.Sum(t => t.Amount) - cashOut.Sum(t => t.Amount);
        return new Breakdown(shift.OpeningCash, sale, debt, deposit, otherIn, refund, depositRefund, otherOut,
            expected, payments, orderIds);
    }

    sealed record Row(CashTransactionType Type, decimal Amount, PaymentMethodType PaymentMethod, string? InternalNote, DateTime CreatedAt);

    /// <summary>
    /// Phiếu hoàn tiền POS (trả hàng / hủy đơn / hoàn cọc / hủy thu nợ và phiếu thu lại khi hủy các phiếu đó) do người
    /// KHÔNG có ca mở lúc đó ghi — thường là quản lý hoàn tiền từ két của thu ngân. Trước đây ca chỉ tính phiếu của chính
    /// người mở ca → phiếu chi không thuộc ca nào, ca giữ két báo thừa đúng số đã trả khách.
    /// <para>Quy tắc: phiếu thuộc về ca mở trong cùng chi nhánh tại thời điểm ghi phiếu; nhiều ca cùng mở → ca mở sớm
    /// nhất (cùng giờ → Id nhỏ nhất) — mỗi phiếu tính đúng một ca, không cộng trùng. Người ghi phiếu có ca của riêng
    /// mình (cùng chi nhánh, đang mở lúc đó) → phiếu thuộc ca của họ như trước, không chuyển sang ca khác.</para>
    /// </summary>
    /// <summary>
    /// Phiếu thu của đơn bán OFFLINE do người khác đồng bộ (máy lưu hàng chờ theo cửa hàng, ai đăng nhập sau thì gửi).
    /// Tiền vào két lúc bán (OfflineAt) nhưng phiếu mang tên người đồng bộ → trước đây không ca nào tính: ca bán báo thừa,
    /// ca người đồng bộ cũng bỏ vì giờ bán trước lúc mở ca. Nay thuộc ca đang mở lúc bán (cùng chi nhánh, ca sớm nhất —
    /// như phiếu hoàn mồ côi); người đồng bộ có ca phủ giờ bán thì vẫn thuộc ca của họ (truy vấn chính đã tính).
    /// </summary>
    static async Task<List<Row>> OrphanOfflineSalesAsync(ZKTecoDbContext db, PosCashierShift shift, DateTime from,
        DateTime to, DateTime lateUntil, Guid hq)
    {
        var branch = shift.BranchId;
        var saleMarker = PosFinanceSyncHelper.SaleMarker;
        var offlineOrders = db.PosSaleOrders.AsNoTracking()
            .Where(o => o.StoreId == shift.StoreId && o.OfflineAt != null && o.OfflineAt >= from && o.OfflineAt <= to)
            .Select(o => o.Id.ToString());
        var cand = await db.CashTransactions.AsNoTracking()
            .Where(c => c.StoreId == shift.StoreId && c.Deleted == null && c.IsActive &&
                        c.Status == CashTransactionStatus.Completed &&
                        c.CreatedByUserId != shift.OpenedByUserId &&
                        (branch == null || (c.BranchId ?? hq) == branch) &&
                        c.CreatedAt >= from && c.CreatedAt <= lateUntil &&
                        c.InternalNote != null && c.InternalNote.StartsWith(saleMarker) &&
                        offlineOrders.Contains(c.InternalNote.Substring(saleMarker.Length, 36)))
            .Select(c => new { c.Type, c.Amount, c.PaymentMethod, c.InternalNote, c.CreatedAt, c.CreatedByUserId, c.BranchId })
            .ToListAsync();
        if (cand.Count == 0) return [];
        var ids = cand.Select(c => OrderIdOf(c.InternalNote)).Where(x => x.HasValue).Select(x => x!.Value).Distinct().ToList();
        var soldAt = await db.PosSaleOrders.AsNoTracking()
            .Where(o => o.StoreId == shift.StoreId && ids.Contains(o.Id) && o.OfflineAt != null)
            .ToDictionaryAsync(o => o.Id, o => o.OfflineAt!.Value);
        var shifts = await db.PosCashierShifts.AsNoTracking()
            .Where(s => s.StoreId == shift.StoreId && s.Deleted == null && s.OpenedAt <= to &&
                        (s.ClosedAt == null || s.ClosedAt >= from))
            .Select(s => new { s.Id, s.OpenedByUserId, s.BranchId, s.OpenedAt, s.ClosedAt })
            .ToListAsync();
        var result = new List<Row>();
        foreach (var c in cand)
        {
            if (OrderIdOf(c.InternalNote) is not Guid oid || !soldAt.TryGetValue(oid, out var at)) continue;
            var cBranch = c.BranchId ?? hq;
            var covering = shifts
                .Where(s => s.OpenedAt <= at && (s.ClosedAt == null || s.ClosedAt >= at) &&
                            (s.BranchId == null || s.BranchId == cBranch))
                .ToList();
            if (covering.Any(s => s.OpenedByUserId == c.CreatedByUserId)) continue;
            var owner = covering.OrderBy(s => s.OpenedAt).ThenBy(s => s.Id).FirstOrDefault();
            // CreatedAt = giờ bán để bộ lọc «trong ca» phía dưới giữ dòng này.
            if (owner?.Id == shift.Id)
                result.Add(new Row(c.Type, c.Amount, c.PaymentMethod, c.InternalNote, at));
        }
        return result;
    }

    static async Task<List<Row>> OrphanRefundsAsync(ZKTecoDbContext db, PosCashierShift shift, DateTime from, DateTime to, Guid hq)
    {
        var branch = shift.BranchId;
        var refundMarker = PosFinanceSyncHelper.CustomerReturnMarker;
        var depositRefundMarker = PosFinanceSyncHelper.ReservationDepositRefundMarker;
        var payVoidMarker = PosFinanceSyncHelper.CustomerPaymentMarker;
        // Thu nợ / nhận cọc TIỀN MẶT do người không mở ca (quản lý) ghi: tiền bỏ vào két ca đang mở — trước đây chỉ tính
        // phiếu chi mồ côi, phiếu thu mồ côi không vào ca nào → ca giữ két đóng ca báo thừa đúng số đó.
        var depositMarker = PosFinanceSyncHelper.ReservationDepositMarker;
        var cand = await db.CashTransactions.AsNoTracking()
            .Where(c => c.StoreId == shift.StoreId && c.Deleted == null && c.IsActive &&
                        c.Status == CashTransactionStatus.Completed &&
                        c.CreatedByUserId != shift.OpenedByUserId &&
                        (branch == null || (c.BranchId ?? hq) == branch) &&
                        c.CreatedAt >= from && c.CreatedAt <= to &&
                        c.InternalNote != null &&
                        (c.InternalNote.StartsWith(refundMarker) || c.InternalNote.StartsWith(depositRefundMarker) ||
                         c.InternalNote.StartsWith(payVoidMarker) || c.InternalNote.StartsWith(depositMarker)))
            .Select(c => new { c.Type, c.Amount, c.PaymentMethod, c.InternalNote, c.CreatedAt, c.CreatedByUserId, c.BranchId })
            .ToListAsync();
        if (cand.Count == 0) return [];

        var minAt = cand.Min(c => c.CreatedAt);
        var maxAt = cand.Max(c => c.CreatedAt);
        var shifts = await db.PosCashierShifts.AsNoTracking()
            .Where(s => s.StoreId == shift.StoreId && s.Deleted == null && s.OpenedAt <= maxAt &&
                        (s.ClosedAt == null || s.ClosedAt >= minAt))
            .Select(s => new { s.Id, s.OpenedByUserId, s.BranchId, s.OpenedAt, s.ClosedAt })
            .ToListAsync();
        var result = new List<Row>();
        foreach (var c in cand)
        {
            var cBranch = c.BranchId ?? hq;
            var covering = shifts
                .Where(s => s.OpenedAt <= c.CreatedAt && (s.ClosedAt == null || s.ClosedAt >= c.CreatedAt) &&
                            (s.BranchId == null || s.BranchId == cBranch))
                .ToList();
            if (covering.Any(s => s.OpenedByUserId == c.CreatedByUserId)) continue;
            var owner = covering.OrderBy(s => s.OpenedAt).ThenBy(s => s.Id).FirstOrDefault();
            if (owner?.Id == shift.Id)
                result.Add(new Row(c.Type, c.Amount, c.PaymentMethod, c.InternalNote, c.CreatedAt));
        }
        return result;
    }
}
