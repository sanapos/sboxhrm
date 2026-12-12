using Microsoft.EntityFrameworkCore;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Domain.Enums;
using ZKTecoADMS.Infrastructure;
using ZKTecoADMS.Infrastructure.Services;

namespace ZKTecoADMS.Api.Controllers;

/// <summary>
/// Phân bổ phiếu thu nợ khách vào từng đơn (đơn nào được trừ bao nhiêu). Trước đây chỉ ghi vào ghi chú phiếu
/// «Trừ nợ đơn: …» (tối đa 20 mã đơn, cắt ở 500 ký tự) và SaleOrderId null khi trả nhiều đơn → không biết đơn thứ 21
/// trở đi đã nhận tiền: hủy được đơn đó (khách mất tiền đã trả), đối soát báo «thiếu phiếu thu», không hủy được phiếu thu.
/// <para>Lưu trong sổ công nợ (PosDebtLedgerEntries) với loại bên riêng <see cref="PartyType"/> — PartyId = đơn,
/// DocId = phiếu thu, Delta = −số trừ vào đơn — không cần thêm bảng / cột. Sổ công nợ khách / NCC luôn lọc theo
/// «customer» / «supplier» nên các dòng này không lẫn vào sổ đối chiếu công nợ.</para>
/// </summary>
internal static class PosDebtPaymentAlloc
{
    public const string PartyType = "cust_pay_alloc";
    public const string DocType = "PayAlloc";

    /// <summary>Khởi tạo kiểu thuộc tính (không dùng constructor) để EF dịch được Where / Select nối sau phép chiếu.</summary>
    public sealed class Alloc
    {
        public Guid OrderId { get; init; }
        public Guid PaymentId { get; init; }
        public string PaymentNo { get; init; } = "";
        public decimal Amount { get; init; }
    }

    /// <summary>Ghi phần phiếu thu nợ trừ vào một đơn (gọi cùng lúc cộng PaidAmount của đơn, trước SaveChanges).</summary>
    public static void Add(ZKTecoDbContext db, Guid storeId, PosSaleOrder order, PosCustomerPayment pay,
        decimal applied, string? by)
    {
        if (applied <= 0) return;
        db.PosDebtLedgerEntries.Add(new PosDebtLedgerEntry
        {
            Id = Guid.NewGuid(),
            StoreId = storeId,
            BranchId = order.BranchId,
            PartyType = PartyType,
            PartyId = order.Id,
            At = pay.PaidAt,
            DocType = DocType,
            DocId = pay.Id,
            DocNo = pay.PaymentNo is { Length: > 60 } no ? no[..60] : pay.PaymentNo,
            Delta = -applied,
            BalanceAfter = Math.Max(0, order.PayableTotal - order.PaidAmount),
            Note = order.OrderNo is { Length: > 300 } on ? on[..300] : order.OrderNo,
            CreatedBy = by,
        });
    }

    /// <summary>Phân bổ còn hiệu lực (phiếu thu chưa hủy) của các đơn / một phiếu.</summary>
    public static IQueryable<Alloc> Active(ZKTecoDbContext db, Guid storeId) =>
        from e in db.PosDebtLedgerEntries.AsNoTracking()
        join p in db.PosCustomerPayments.AsNoTracking() on e.DocId equals (Guid?)p.Id
        where e.StoreId == storeId && e.PartyType == PartyType && p.StoreId == storeId && p.Deleted == null
        select new Alloc { OrderId = e.PartyId, PaymentId = p.Id, PaymentNo = p.PaymentNo, Amount = -e.Delta };

    /// <summary>Phiếu đã ghi phân bổ (phiếu thu từ khi có sổ phân bổ) — phiếu cũ không có.</summary>
    public static IQueryable<Guid> AllocatedPaymentIds(ZKTecoDbContext db, Guid storeId) =>
        db.PosDebtLedgerEntries.AsNoTracking()
            .Where(e => e.StoreId == storeId && e.PartyType == PartyType && e.DocId != null)
            .Select(e => e.DocId!.Value);

    /// <summary>
    /// Số phiếu thu nợ đã trừ vào đơn (null = không có). Dùng để chặn hủy đơn: hủy chỉ trừ phần còn nợ, phần khách đã
    /// trả qua «Thu nợ» không được hoàn → lệch công nợ / quỹ.
    /// <list type="number">
    /// <item>Sổ phân bổ (phiếu mới) — chính xác.</item>
    /// <item>Phiếu cũ gắn đơn (SaleOrderId) hoặc ghi chú có mã đơn.</item>
    /// <item>Phiếu cũ trả nhiều đơn (ghi chú chỉ giữ 20 mã đầu): đơn đã thu nhiều hơn tiền thu lúc bán (phiếu thu
    /// bán hàng + cọc + COD) và khách có phiếu thu nợ cũ không gắn đơn từ lúc bán trở đi → coi như đã nhận tiền thu nợ.</item>
    /// </list>
    /// </summary>
    public static async Task<string?> DebtPaymentNoOnOrderAsync(ZKTecoDbContext db, Guid storeId, PosSaleOrder order)
    {
        if (!order.CustomerId.HasValue) return null;
        var byAlloc = await Active(db, storeId)
            .Where(a => a.OrderId == order.Id && a.Amount > 0)
            .Select(a => a.PaymentNo)
            .FirstOrDefaultAsync();
        if (byAlloc != null) return byAlloc;

        var allocated = AllocatedPaymentIds(db, storeId);
        var legacy = db.PosCustomerPayments.AsNoTracking()
            .Where(p => p.StoreId == storeId && p.Deleted == null && p.CustomerId == order.CustomerId
                        && !allocated.Contains(p.Id));
        if (!string.IsNullOrEmpty(order.OrderNo))
        {
            var orderNo = order.OrderNo;
            var direct = await legacy
                .Where(p => p.SaleOrderId == order.Id
                            || (p.Note != null && p.Note.Contains("Trừ nợ đơn:") && p.Note.Contains(orderNo)))
                .Select(p => p.PaymentNo)
                .FirstOrDefaultAsync();
            if (direct != null) return direct;
        }
        else
        {
            var direct = await legacy.Where(p => p.SaleOrderId == order.Id).Select(p => p.PaymentNo).FirstOrDefaultAsync();
            if (direct != null) return direct;
        }

        var soldAt = order.SaleDate ?? order.CreatedAt;
        var multi = await legacy
            .Where(p => p.SaleOrderId == null && p.PaidAt >= soldAt.AddMinutes(-1))
            .OrderBy(p => p.PaidAt)
            .Select(p => p.PaymentNo)
            .FirstOrDefaultAsync();
        if (multi == null) return null;
        var paidAtSale = await PaidAtSaleAsync(db, storeId, order.Id);
        return order.PaidAmount > paidAtSale + 0.5m ? multi : null;
    }

    /// <summary>Tiền thu lúc bán của đơn: phiếu thu bán hàng còn hiệu lực + cọc đã trừ vào đơn + COD hãng chuyển.</summary>
    public static async Task<decimal> PaidAtSaleAsync(ZKTecoDbContext db, Guid storeId, Guid orderId)
    {
        var sale = $"{PosFinanceSyncHelper.SaleMarker}{orderId}|";
        var saleExact = $"{PosFinanceSyncHelper.SaleMarker}{orderId}";
        var cod = $"{PosFinanceSyncHelper.CodReceiptMarker}{orderId}";
        var receipts = await db.CashTransactions.AsNoTracking()
            .Where(c => c.StoreId == storeId && c.Deleted == null && c.IsActive
                        && c.Status == CashTransactionStatus.Completed && c.Type == CashTransactionType.Income
                        && c.InternalNote != null
                        && (c.InternalNote.StartsWith(sale) || c.InternalNote == saleExact || c.InternalNote == cod))
            .SumAsync(c => (decimal?)c.Amount) ?? 0m;
        var deposits = await db.PosResourceReservations.AsNoTracking()
            .Where(r => r.DepositAppliedOrderId == orderId && r.DepositStatus == PosReservationDepositStatus.Applied)
            .SumAsync(r => (decimal?)r.DepositPaid) ?? 0m;
        var codDirect = await db.PosSaleOrders.AsNoTracking()
            .Where(o => o.Id == orderId && o.StoreId == storeId)
            .Select(o => o.DeliveryCodDirectAmount)
            .FirstOrDefaultAsync() ?? 0m;
        return receipts + deposits + codDirect;
    }

    /// <summary>Đọc danh sách mã đơn trong ghi chú «Trừ nợ đơn: A, B…» của phiếu cũ (null nếu bị cắt / không có).</summary>
    public static List<string>? ParseLegacyOrderNos(string? note)
    {
        if (string.IsNullOrWhiteSpace(note)) return null;
        const string tag = "Trừ nợ đơn:";
        var i = note.IndexOf(tag, StringComparison.Ordinal);
        if (i < 0) return null;
        var list = note[(i + tag.Length)..];
        // Phiếu trả > 20 đơn ghi «…», ghi chú > 500 ký tự bị cắt → danh sách không đủ.
        if (list.Contains('…') || note.Length >= 500) return null;
        var nos = list.Split(',', StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries)
            .Where(x => x.Length > 0).ToList();
        return nos.Count == 0 ? null : nos;
    }
}
