using Microsoft.EntityFrameworkCore;
using ZKTecoADMS.Application.Helpers;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Domain.Enums;

namespace ZKTecoADMS.Infrastructure.Services;

/// <summary>
/// Đồng bộ phiếu thu/chi quỹ khi hoàn thành bán hàng, nhập hàng, trả hàng POS.
/// </summary>
public static class PosFinanceSyncHelper
{
    public const string SaleMarker = "pos bán hàng #";
    public const string ReservationDepositMarker = "pos cọc đặt chỗ #";
    public const string ReservationDepositRefundMarker = "pos hoàn cọc đặt chỗ #";
    public const string PurchaseReceiptMarker = "pos nhập hàng #";
    public const string SupplierPaymentMarker = "pos thanh toán ncc #";
    public const string CodReceiptMarker = "pos cod #";
    public const string CustomerReturnMarker = "pos trả khách #";
    public const string CustomerPaymentMarker = "pos thu nợ kh #";
    public const string PurchaseReturnRefundMarker = "pos thu trả ncc #";
    /// <summary>NCC hoàn tiền khi hủy phiếu nhập đã trả ở ngày / ca đã chốt (phiếu thu ngày hủy).</summary>
    public const string PurchaseCancelRefundMarker = "pos ncc hoàn hủy nhập #";

    public static async Task SyncSaleOnCompleteAsync(
        ZKTecoDbContext db,
        PosSaleOrder order,
        Guid createdByUserId,
        IReadOnlyList<SalePaymentSync>? payments = null,
        CancellationToken cancellationToken = default)
    {
        if (order.Status != PosSaleOrderStatus.Completed)
            return;

        var payList = payments?
            .Where(p => p.Amount > 0)
            .ToList();
        if (payList == null)
        {
            // Không truyền danh sách TT → dùng PaidAmount (luồng cũ).
            if (order.PaidAmount <= 0) return;
            payList = [new SalePaymentSync(order.PaidAmount, order.PaymentMethod, null)];
        }
        else if (payList.Count == 0)
        {
            // Danh sách rỗng chủ đích: cọc đã thu quỹ, không phiếu bán hàng thêm.
            return;
        }

        var category = await EnsureCategoryAsync(
            db, order.StoreId, CashTransactionType.Income, "Bán hàng",
            "shopping_cart", "#22C55E", cancellationToken);
        if (category == null) return;

        // Đơn online COD (giao nội bộ): tiền vào lúc người giao thu, có thể sau ngày xác nhận đơn. Trước đây phiếu thu
        // lấy ngày xác nhận (SaleDate) → sổ quỹ / báo cáo ngày ghi sai ngày → giờ ngày phiếu = lúc ghi phiếu (lúc thu).
        var codPaidAt = string.Equals(order.PaymentMethod?.Trim(), "COD", StringComparison.OrdinalIgnoreCase)
            ? DateTime.UtcNow
            : (DateTime?)null;

        for (var i = 0; i < payList.Count; i++)
        {
            var pay = payList[i];
            var marker = $"{SaleMarker}{order.Id}|{i}";
            if (await HasActiveCashAsync(db, order.StoreId, marker, cancellationToken))
                continue;

            var cash = new CashTransaction
            {
                Id = Guid.NewGuid(),
                TransactionCode = await GenerateCodeAsync(db, order.StoreId, CashTransactionType.Income, cancellationToken),
                Type = CashTransactionType.Income,
                CategoryId = category.Id,
                Amount = pay.Amount,
                TransactionDate = VnTimeHelper.UtcToVn(codPaidAt ?? order.SaleDate ?? order.CreatedAt), // ngày phiếu thu chi = giờ VN
                Description = $"Bán hàng POS — {order.OrderNo}" +
                              (string.IsNullOrWhiteSpace(order.CustomerName) ? "" : $" — {order.CustomerName}") +
                              (payList.Count > 1 ? $" ({PaymentMethodVi(pay.PaymentMethod)})" : ""),
                PaymentMethod = ParsePaymentMethod(pay.PaymentMethod, pay.BankAccountId),
                BankAccountId = pay.BankAccountId,
                Status = CashTransactionStatus.Completed,
                IsPaid = true,
                PaidDate = codPaidAt ?? order.SaleDate ?? DateTime.UtcNow,
                ContactName = order.CustomerName,
                CreatedByUserId = createdByUserId,
                StoreId = order.StoreId,
                // Chi nhánh của ĐƠN (như phiếu hoàn / thu nợ): chủ đang chọn chi nhánh A thanh toán đơn của chi nhánh B
                // trước đây ghi phiếu thu vào A → cuối ngày B thiếu tiền (hiện «ghi nợ»), A thừa tiền không có đơn.
                // null (đơn cũ chưa gắn chi nhánh) → interceptor gán chi nhánh hiện tại như trước.
                BranchId = order.BranchId,
                InternalNote = marker,
                IsActive = true,
                CreatedAt = DateTime.UtcNow,
            };
            db.CashTransactions.Add(cash);
        }
    }

    public record SalePaymentSync(decimal Amount, string PaymentMethod, Guid? BankAccountId);

    /// <summary>Trừ cọc đã thu quỹ khỏi danh sách TT (tránh phiếu thu bán hàng cộng trùng cọc).</summary>
    public static List<SalePaymentSync> SubtractAlreadyCashed(
        IReadOnlyList<SalePaymentSync> payments, decimal alreadyCashed)
    {
        if (alreadyCashed <= 0 || payments.Count == 0)
            return payments.ToList();
        var left = alreadyCashed;
        var result = new List<SalePaymentSync>(payments.Count);
        foreach (var p in payments)
        {
            if (left <= 0)
            {
                result.Add(p);
                continue;
            }
            if (p.Amount <= left)
            {
                left -= p.Amount;
                continue;
            }
            result.Add(p with { Amount = p.Amount - left });
            left = 0;
        }
        return result;
    }

    public static async Task SyncReservationDepositCollectedAsync(
        ZKTecoDbContext db,
        PosResourceReservation booking,
        decimal amount,
        Guid createdByUserId,
        Guid? bankAccountId = null,
        CancellationToken cancellationToken = default)
    {
        if (amount <= 0) return;
        var marker = $"{ReservationDepositMarker}{booking.Id}|{amount:0.##}|{DateTime.UtcNow.Ticks}";
        var category = await EnsureCategoryAsync(
            db, booking.StoreId, CashTransactionType.Income, "Cọc đặt chỗ",
            "payments", "#0F766E", cancellationToken);
        if (category == null) return;

        db.CashTransactions.Add(new CashTransaction
        {
            Id = Guid.NewGuid(),
            TransactionCode = await GenerateCodeAsync(db, booking.StoreId, CashTransactionType.Income, cancellationToken),
            Type = CashTransactionType.Income,
            CategoryId = category.Id,
            Amount = amount,
            TransactionDate = VnTimeHelper.NowVn(),
            Description = $"Thu cọc đặt chỗ — {booking.CustomerName}" +
                          (string.IsNullOrWhiteSpace(booking.Phone) ? "" : $" — {booking.Phone}"),
            PaymentMethod = ParsePaymentMethod(booking.DepositPaymentMethod, bankAccountId),
            BankAccountId = bankAccountId,
            Status = CashTransactionStatus.Completed,
            IsPaid = true,
            PaidDate = DateTime.UtcNow,
            ContactName = booking.CustomerName,
            ContactPhone = booking.Phone,
            CreatedByUserId = createdByUserId,
            StoreId = booking.StoreId,
            InternalNote = marker,
            IsActive = true,
            CreatedAt = DateTime.UtcNow,
        });
    }

    public static async Task SyncReservationDepositRefundAsync(
        ZKTecoDbContext db,
        PosResourceReservation booking,
        Guid createdByUserId,
        CancellationToken cancellationToken = default)
    {
        if (booking.DepositPaid <= 0) return;
        var marker = $"{ReservationDepositRefundMarker}{booking.Id}";
        if (await HasActiveCashAsync(db, booking.StoreId, marker, cancellationToken))
            return;

        var category = await EnsureCategoryAsync(
            db, booking.StoreId, CashTransactionType.Expense, "Hoàn cọc đặt chỗ",
            "undo", "#DC2626", cancellationToken);
        if (category == null) return;

        var origPrefix = $"{ReservationDepositMarker}{booking.Id}";
        var origList = await db.CashTransactions.AsNoTracking()
            .Where(c => c.StoreId == booking.StoreId && c.Deleted == null && c.IsActive
                && c.Type == CashTransactionType.Income
                && c.InternalNote != null && c.InternalNote.StartsWith(origPrefix))
            .OrderByDescending(c => c.CreatedAt)
            .ToListAsync(cancellationToken);
        var orig = origList.FirstOrDefault();

        // Cọc thu nhiều lần bằng nhiều hình thức (200k tiền mặt + 300k chuyển khoản): hoàn đúng từng nguồn. Trước đây
        // hoàn cả 500k theo hình thức của lần thu cuối → két thừa 200k, ngân hàng thiếu 200k.
        var parts = origList
            .GroupBy(c => (c.PaymentMethod, c.BankAccountId))
            .Select(g => (Method: g.Key.PaymentMethod, Bank: g.Key.BankAccountId, Amount: g.Sum(c => c.Amount)))
            .Where(x => x.Amount > 0)
            .ToList();
        if (parts.Count > 1 && parts.Sum(x => x.Amount) == booking.DepositPaid)
        {
            foreach (var part in parts)
            {
                db.CashTransactions.Add(new CashTransaction
                {
                    Id = Guid.NewGuid(),
                    TransactionCode = await GenerateCodeAsync(db, booking.StoreId, CashTransactionType.Expense, cancellationToken),
                    Type = CashTransactionType.Expense,
                    CategoryId = category.Id,
                    Amount = part.Amount,
                    TransactionDate = VnTimeHelper.NowVn(),
                    Description = $"Hoàn cọc đặt chỗ — {booking.CustomerName}",
                    PaymentMethod = part.Method,
                    BankAccountId = part.Bank,
                    Status = CashTransactionStatus.Completed,
                    IsPaid = true,
                    PaidDate = DateTime.UtcNow,
                    ContactName = booking.CustomerName,
                    ContactPhone = booking.Phone,
                    CreatedByUserId = createdByUserId,
                    StoreId = booking.StoreId,
                    InternalNote = marker,
                    IsActive = true,
                    CreatedAt = DateTime.UtcNow,
                });
            }
            return;
        }

        db.CashTransactions.Add(new CashTransaction
        {
            Id = Guid.NewGuid(),
            TransactionCode = await GenerateCodeAsync(db, booking.StoreId, CashTransactionType.Expense, cancellationToken),
            Type = CashTransactionType.Expense,
            CategoryId = category.Id,
            Amount = booking.DepositPaid,
            TransactionDate = VnTimeHelper.NowVn(),
            Description = $"Hoàn cọc đặt chỗ — {booking.CustomerName}",
            PaymentMethod = orig?.PaymentMethod ?? ParsePaymentMethod(booking.DepositPaymentMethod),
            BankAccountId = orig?.BankAccountId,
            Status = CashTransactionStatus.Completed,
            IsPaid = true,
            PaidDate = DateTime.UtcNow,
            ContactName = booking.CustomerName,
            ContactPhone = booking.Phone,
            CreatedByUserId = createdByUserId,
            StoreId = booking.StoreId,
            InternalNote = marker,
            IsActive = true,
            CreatedAt = DateTime.UtcNow,
        });
    }

    /// <summary>
    /// Mất cọc: không tạo phiếu thu mới (tiền đã vào quỹ lúc thu).
    /// Đổi danh mục phiếu cọc → «Mất cọc đặt chỗ» để sổ quỹ / cuối ngày nhận là thu nhập.
    /// </summary>
    public static async Task ReclassifyDepositOnForfeitAsync(
        ZKTecoDbContext db,
        PosResourceReservation booking,
        CancellationToken cancellationToken = default)
    {
        if (booking.DepositPaid <= 0) return;
        var prefix = $"{ReservationDepositMarker}{booking.Id}";
        var cashList = await db.CashTransactions
            .AsTracking()
            .Where(c => c.StoreId == booking.StoreId && c.Deleted == null && c.IsActive
                && c.Type == CashTransactionType.Income
                && c.InternalNote != null && c.InternalNote.StartsWith(prefix))
            .ToListAsync(cancellationToken);
        if (cashList.Count == 0) return;

        var category = await EnsureCategoryAsync(
            db, booking.StoreId, CashTransactionType.Income, "Mất cọc đặt chỗ",
            "gavel", "#B45309", cancellationToken);
        if (category == null) return;

        foreach (var cash in cashList)
        {
            cash.CategoryId = category.Id;
            cash.Description = $"Mất cọc đặt chỗ — {booking.CustomerName}";
        }
    }

    /// <summary>Đuôi chứng từ của phiếu chi hoàn tiền khi hủy đơn: «pos trả khách #&lt;đơn&gt;|HUY|&lt;phiếu thu&gt;».</summary>
    public const string CancelRefundTag = "HUY";

    /// <summary>
    /// Hủy đơn đã thu tiền. Phiếu thu trong ngày, ca chưa đóng → hủy phiếu thu như cũ. Phiếu thu của ngày trước hoặc của
    /// ca thu ngân đã đóng → giữ nguyên (ngày / ca đó thật sự đã thu) và lập phiếu chi hoàn tiền lúc này do người hủy ghi
    /// (cùng loại «trả khách» nên tiền ca, cuối ngày, đối soát tính là tiền hoàn). Trước đây luôn hủy phiếu thu: số của
    /// ngày đã chốt bị đổi, còn ca đang trả tiền khách từ két không có phiếu chi nào nên báo thiếu.
    /// <paramref name="refundByUserId"/> null (hệ thống tự hủy, không ai trả tiền tại quầy) → luôn hủy phiếu thu.
    /// </summary>
    public static async Task ReverseSaleOnCancelAsync(
        ZKTecoDbContext db,
        PosSaleOrder order,
        Guid? refundByUserId = null,
        CancellationToken cancellationToken = default)
    {
        var prefix = $"{SaleMarker}{order.Id}";
        // Gồm phiếu thu COD hãng vận chuyển đã đối soát («pos cod #đơn»): trước đây hủy đơn giao hàng đã thu COD vẫn để
        // phiếu thu 300.000đ trên đơn đã hủy, không có phiếu chi hoàn.
        var codPrefix = $"{CodReceiptMarker}{order.Id}";
        // .AsTracking(): CancelLinkedCashTransaction ghi IsActive/Status lên cash rồi
        // SaveChangesAsync ở caller — thiếu tracking thì thu tiền bán hàng vẫn "active"
        // sau khi hủy đơn, làm sai số dư quỹ.
        var cashList = await db.CashTransactions
            .AsTracking()
            .Where(c => c.StoreId == order.StoreId && c.Deleted == null && c.IsActive
                && c.InternalNote != null
                && (c.InternalNote.StartsWith(prefix)
                    || (c.Type == CashTransactionType.Income && c.InternalNote.StartsWith(codPrefix))))
            .ToListAsync(cancellationToken);
        var todayVn = VnTimeHelper.NowVn().Date;
        TransactionCategory? category = null;
        foreach (var cash in cashList)
        {
            if (refundByUserId is not Guid by || by == Guid.Empty
                || cash.Status != CashTransactionStatus.Completed
                || (!await IsSettledEarlierAsync(db, cash, todayVn, cancellationToken)
                    && !await RefundFromOtherOpenShiftAsync(db, cash, by, cancellationToken)))
            {
                PaymentFinanceHelper.CancelLinkedCashTransaction(cash, $"Hủy đơn {order.OrderNo}");
                continue;
            }

            var marker = $"{CustomerReturnMarker}{order.Id}|{CancelRefundTag}|{cash.Id}";
            if (await HasActiveCashAsync(db, order.StoreId, marker, cancellationToken))
                continue;
            category ??= await EnsureCategoryAsync(
                db, order.StoreId, CashTransactionType.Expense, "Hoàn tiền hủy đơn",
                "undo", "#DC2626", cancellationToken);
            if (category == null)
            {
                PaymentFinanceHelper.CancelLinkedCashTransaction(cash, $"Hủy đơn {order.OrderNo}");
                continue;
            }
            db.CashTransactions.Add(new CashTransaction
            {
                Id = Guid.NewGuid(),
                TransactionCode = await GenerateCodeAsync(db, order.StoreId, CashTransactionType.Expense, cancellationToken),
                Type = CashTransactionType.Expense,
                CategoryId = category.Id,
                Amount = cash.Amount,
                TransactionDate = VnTimeHelper.NowVn(),
                Description = $"Hoàn tiền hủy đơn — {order.OrderNo} (phiếu thu {cash.TransactionCode})",
                PaymentMethod = cash.PaymentMethod,
                BankAccountId = cash.BankAccountId,
                Status = CashTransactionStatus.Completed,
                IsPaid = true,
                PaidDate = DateTime.UtcNow,
                ContactName = order.CustomerName,
                CreatedByUserId = by,
                StoreId = order.StoreId,
                BranchId = cash.BranchId ?? order.BranchId,
                InternalNote = marker,
                SourceType = Application.Services.CashSources.PosCustomerReturn,
                SourceId = order.Id,
                IsActive = true,
                CreatedAt = DateTime.UtcNow,
            });
        }
    }

    /// <summary>
    /// Thu ngân khác (đang mở ca của mình) hủy đơn: tiền trả khách ra từ két của người hủy, tiền thu vẫn nằm trong két
    /// người thu. Trước đây hủy phiếu thu → ca người thu thừa, ca người hủy thiếu. Giờ giữ phiếu thu, lập phiếu chi
    /// trên ca người hủy. Người hủy không mở ca (dùng chung két với người thu) → hủy phiếu thu như cũ.
    /// </summary>
    static async Task<bool> RefundFromOtherOpenShiftAsync(
        ZKTecoDbContext db, CashTransaction cash, Guid refundBy, CancellationToken ct)
    {
        if (cash.CreatedByUserId == Guid.Empty || cash.CreatedByUserId == refundBy) return false;
        return await db.PosCashierShifts.AsNoTracking().AnyAsync(s =>
            s.StoreId == cash.StoreId && s.Deleted == null && s.ClosedAt == null
            && s.OpenedByUserId == refundBy, ct);
    }

    /// <summary>Phiếu thu đã thuộc về một ngày / ca đã khép: ngày VN trước hôm nay, hoặc nằm trong ca đã đóng của người ghi.</summary>
    /// <summary>
    /// Hủy phiếu nhập đã trả NCC: phiếu chi của ngày / ca đã chốt GIỮ NGUYÊN, lập phiếu thu «NCC hoàn tiền» ngày hủy (như
    /// hủy đơn bán). Trước đây hủy luôn phiếu chi ngày cũ: két ngày 10/12 (đã chốt) thừa 5.000.000, hôm nay nhận lại tiền
    /// từ NCC mà không có phiếu → ca hôm nay thừa. Phiếu chi cùng ngày, ca chưa chốt → hủy như cũ.
    /// </summary>
    public static async Task ReversePurchaseCashOnCancelAsync(
        ZKTecoDbContext db, Guid storeId, Guid receiptId, string receiptNo, string? supplierName,
        IEnumerable<CashTransaction> cashList, Guid byUserId, string reason, CancellationToken ct = default)
    {
        var todayVn = VnTimeHelper.NowVn().Date;
        TransactionCategory? category = null;
        foreach (var cash in cashList)
        {
            if (byUserId == Guid.Empty || cash.Type != CashTransactionType.Expense
                || cash.Status != CashTransactionStatus.Completed
                || !await IsSettledEarlierAsync(db, cash, todayVn, ct))
            {
                PaymentFinanceHelper.CancelLinkedCashTransaction(cash, reason);
                continue;
            }
            var marker = $"{PurchaseCancelRefundMarker}{receiptId}|{cash.Id}";
            if (await HasActiveCashAsync(db, storeId, marker, ct)) continue;
            category ??= await EnsureCategoryAsync(
                db, storeId, CashTransactionType.Income, "NCC hoàn tiền", "undo", "#16A34A", ct);
            if (category == null)
            {
                PaymentFinanceHelper.CancelLinkedCashTransaction(cash, reason);
                continue;
            }
            db.CashTransactions.Add(new CashTransaction
            {
                Id = Guid.NewGuid(),
                TransactionCode = await GenerateCodeAsync(db, storeId, CashTransactionType.Income, ct),
                Type = CashTransactionType.Income,
                CategoryId = category.Id,
                Amount = cash.Amount,
                TransactionDate = VnTimeHelper.NowVn(),
                Description = $"NCC hoàn tiền hủy phiếu nhập — {receiptNo} (phiếu chi {cash.TransactionCode})",
                PaymentMethod = cash.PaymentMethod,
                BankAccountId = cash.BankAccountId,
                Status = CashTransactionStatus.Completed,
                IsPaid = true,
                PaidDate = DateTime.UtcNow,
                ContactName = supplierName ?? cash.ContactName,
                CreatedByUserId = byUserId,
                StoreId = storeId,
                BranchId = cash.BranchId,
                InternalNote = marker,
                SourceType = Application.Services.CashSources.PosPurchaseReceipt,
                SourceId = receiptId,
                IsActive = true,
                CreatedAt = DateTime.UtcNow,
            });
        }
    }

    static async Task<bool> IsSettledEarlierAsync(
        ZKTecoDbContext db, CashTransaction cash, DateTime todayVn, CancellationToken ct)
    {
        if (cash.TransactionDate.Date < todayVn) return true;
        var at = cash.CreatedAt;
        return await db.PosCashierShifts.AsNoTracking().AnyAsync(s =>
            s.StoreId == cash.StoreId && s.Deleted == null && s.ClosedAt != null
            && s.OpenedByUserId == cash.CreatedByUserId && s.OpenedAt <= at && s.ClosedAt >= at, ct);
    }

    public static async Task SyncPurchaseReceiptPaymentAsync(
        ZKTecoDbContext db,
        PosStockReceipt receipt,
        Guid createdByUserId,
        string? paymentMethod = null,
        CancellationToken cancellationToken = default)
    {
        if (receipt.Status != PosPurchaseReceiptStatus.Completed || receipt.PaidAmount <= 0)
            return;
        // Phương thức trả trước: theo DTO; không có (hoàn thành phiếu tạm) → theo lần thanh toán NCC của phiếu.
        // Trước đây luôn «Tiền mặt»: trả trước bằng chuyển khoản vẫn trừ quỹ tiền mặt + ca thu ngân báo thiếu giả.
        if (string.IsNullOrWhiteSpace(paymentMethod))
        {
            paymentMethod = db.PosSupplierPayments.Local
                .Where(p => p.StockReceiptId == receipt.Id && p.Deleted == null)
                .Select(p => p.PaymentMethod).FirstOrDefault()
                ?? await db.PosSupplierPayments.AsNoTracking()
                    .Where(p => p.StockReceiptId == receipt.Id && p.StoreId == receipt.StoreId && p.Deleted == null)
                    .OrderBy(p => p.CreatedAt).Select(p => p.PaymentMethod).FirstOrDefaultAsync(cancellationToken);
        }

        var marker = $"{PurchaseReceiptMarker}{receipt.Id}";
        if (await HasActiveCashAsync(db, receipt.StoreId, marker, cancellationToken))
            return;

        var category = await EnsureCategoryAsync(
            db, receipt.StoreId, CashTransactionType.Expense, "Nhập hàng",
            "inventory", "#EF4444", cancellationToken);
        if (category == null) return;

        var cash = new CashTransaction
        {
            Id = Guid.NewGuid(),
            TransactionCode = await GenerateCodeAsync(db, receipt.StoreId, CashTransactionType.Expense, cancellationToken),
            Type = CashTransactionType.Expense,
            CategoryId = category.Id,
            Amount = receipt.PaidAmount,
            TransactionDate = VnTimeHelper.UtcToVn(receipt.ImportDate ?? receipt.CreatedAt),
            Description = $"Thanh toán nhập hàng — {receipt.ReceiptNo}",
            PaymentMethod = ParsePaymentMethod(paymentMethod),
            Status = CashTransactionStatus.Completed,
            IsPaid = true,
            PaidDate = receipt.ImportDate ?? DateTime.UtcNow,
            CreatedByUserId = createdByUserId,
            StoreId = receipt.StoreId,
            // Quỹ của chi nhánh nhập hàng (sổ công nợ NCC cũng theo chi nhánh phiếu). Thiếu thì interceptor gán chi nhánh
            // người bấm đang xem → trả phiếu chi nhánh B khi đang ở trụ sở thì phiếu chi rơi vào quỹ trụ sở.
            BranchId = receipt.BranchId,
            InternalNote = marker,
            IsActive = true,
            CreatedAt = DateTime.UtcNow,
        };
        db.CashTransactions.Add(cash);
    }

    public static async Task SyncSupplierPaymentAsync(
        ZKTecoDbContext db,
        PosSupplierPayment payment,
        PosStockReceipt? receipt,
        Guid createdByUserId,
        CancellationToken cancellationToken = default)
    {
        if (payment.Amount <= 0) return;

        var marker = $"{SupplierPaymentMarker}{payment.Id}";
        if (await HasActiveCashAsync(db, payment.StoreId, marker, cancellationToken))
            return;

        var category = await EnsureCategoryAsync(
            db, payment.StoreId, CashTransactionType.Expense, "Nhập hàng",
            "inventory", "#EF4444", cancellationToken);
        if (category == null) return;

        var cash = new CashTransaction
        {
            Id = Guid.NewGuid(),
            TransactionCode = await GenerateCodeAsync(db, payment.StoreId, CashTransactionType.Expense, cancellationToken),
            Type = CashTransactionType.Expense,
            CategoryId = category.Id,
            Amount = payment.Amount,
            TransactionDate = VnTimeHelper.UtcToVn(payment.PaidAt),
            Description = $"Thanh toán NCC — {receipt?.ReceiptNo ?? "nợ ngoài phiếu"} ({payment.PaymentNo})",
            PaymentMethod = ParsePaymentMethod(payment.PaymentMethod),
            Status = CashTransactionStatus.Completed,
            IsPaid = true,
            PaidDate = payment.PaidAt,
            CreatedByUserId = createdByUserId,
            StoreId = payment.StoreId,
            BranchId = receipt?.BranchId, // nợ ngoài phiếu (null) → interceptor gán chi nhánh hiện tại như trước
            InternalNote = marker,
            IsActive = true,
            CreatedAt = DateTime.UtcNow,
        };
        db.CashTransactions.Add(cash);
    }

    public static async Task SyncCustomerReturnAsync(
        ZKTecoDbContext db,
        PosSaleOrder order,
        string returnNo,
        decimal refundAmount,
        string? paymentMethod,
        Guid createdByUserId,
        CancellationToken cancellationToken = default)
    {
        if (refundAmount <= 0) return;

        var marker = $"{CustomerReturnMarker}{order.Id}|{returnNo}";
        if (await HasActiveCashAsync(db, order.StoreId, marker, cancellationToken))
            return;

        var category = await EnsureCategoryAsync(
            db, order.StoreId, CashTransactionType.Expense, "Trả hàng khách",
            "undo", "#F59E0B", cancellationToken);
        if (category == null) return;

        var refundMethod = ParsePaymentMethod(paymentMethod ?? order.PaymentMethod);
        // Hoàn không phải tiền mặt → rút từ đúng tài khoản tiền đã vào (phiếu thu bán hàng cùng loại của đơn).
        // Trước đây không gắn tài khoản: tài khoản nhận tiền giữ nguyên số dư, dòng «chưa gán tài khoản» bị âm.
        Guid? refundBankId = null;
        if (refundMethod != PaymentMethodType.Cash)
        {
            var saleMarker = $"{SaleMarker}{order.Id}|";
            var receipts = await db.CashTransactions.AsNoTracking()
                .Where(c => c.StoreId == order.StoreId && c.Deleted == null && c.IsActive
                    && c.Type == CashTransactionType.Income && c.BankAccountId != null
                    && c.InternalNote != null && c.InternalNote.StartsWith(saleMarker))
                .Select(c => new { c.PaymentMethod, c.BankAccountId })
                .ToListAsync(cancellationToken);
            refundBankId = (receipts.FirstOrDefault(r => r.PaymentMethod == refundMethod) ?? receipts.FirstOrDefault())
                ?.BankAccountId;
        }

        var cash = new CashTransaction
        {
            Id = Guid.NewGuid(),
            TransactionCode = await GenerateCodeAsync(db, order.StoreId, CashTransactionType.Expense, cancellationToken),
            Type = CashTransactionType.Expense,
            CategoryId = category.Id,
            Amount = refundAmount,
            TransactionDate = VnTimeHelper.NowVn(),
            Description = $"Hoàn tiền trả hàng — {order.OrderNo} ({returnNo})",
            PaymentMethod = refundMethod,
            BankAccountId = refundBankId,
            Status = CashTransactionStatus.Completed,
            IsPaid = true,
            PaidDate = DateTime.UtcNow,
            ContactName = order.CustomerName,
            CreatedByUserId = createdByUserId,
            StoreId = order.StoreId,
            // Chi nhánh của ĐƠN (tiền ra từ quỹ chi nhánh đã thu) — không để trống cho hệ thống gán chi nhánh đang thao
            // tác của người hoàn (quản lý đứng ở trụ sở hoàn đơn chi nhánh B → phiếu chi rơi sang quỹ trụ sở).
            BranchId = order.BranchId,
            InternalNote = marker,
            IsActive = true,
            CreatedAt = DateTime.UtcNow,
        };
        db.CashTransactions.Add(cash);
    }

    /// <summary>
    /// Hủy phiếu thu nợ khách. Phiếu thu trong ngày, ca chưa đóng → hủy phiếu thu. Phiếu thu của ngày trước / ca đã đóng
    /// → giữ nguyên (ngày / ca đó thật sự đã thu) và lập phiếu CHI trả lại lúc này do người hủy ghi, đuôi «|HUY|&lt;phiếu&gt;»
    /// — như hủy đơn / hủy phiếu trả. Trước đây phiếu thu nợ không hủy được (phiếu tự động bị chặn xóa), sửa sai chỉ có
    /// «Điều chỉnh công nợ» → sổ quỹ và công nợ lệch nhau mãi.
    /// </summary>
    public static async Task ReverseCustomerPaymentAsync(
        ZKTecoDbContext db,
        PosCustomerPayment payment,
        Guid voidByUserId,
        string? reason = null,
        CancellationToken cancellationToken = default)
    {
        var marker = $"{CustomerPaymentMarker}{payment.Id}";
        var cashList = await db.CashTransactions
            .AsTracking()
            .Where(c => c.StoreId == payment.StoreId && c.Deleted == null && c.IsActive
                && c.Type == CashTransactionType.Income
                && c.InternalNote != null && (c.InternalNote == marker || c.InternalNote.StartsWith(marker + "|")))
            .ToListAsync(cancellationToken);
        var todayVn = VnTimeHelper.NowVn().Date;
        var why = string.IsNullOrWhiteSpace(reason) ? "" : $": {reason.Trim()}";
        TransactionCategory? category = null;
        foreach (var cash in cashList)
        {
            // Như hủy đơn: thu ngân khác (đang mở ca) hủy phiếu thu nợ hôm nay và trả tiền từ két mình → giữ phiếu thu
            // của người thu, lập phiếu chi trên ca người hủy (trước: ca người thu thừa, ca người hủy thiếu).
            if (voidByUserId == Guid.Empty
                || cash.Status != CashTransactionStatus.Completed
                || (!await IsSettledEarlierAsync(db, cash, todayVn, cancellationToken)
                    && !await RefundFromOtherOpenShiftAsync(db, cash, voidByUserId, cancellationToken)))
            {
                PaymentFinanceHelper.CancelLinkedCashTransaction(cash, $"Hủy phiếu thu nợ {payment.PaymentNo}{why}");
                continue;
            }
            var backMarker = $"{marker}|{CancelRefundTag}|{cash.Id}";
            if (await HasActiveCashAsync(db, payment.StoreId, backMarker, cancellationToken))
                continue;
            category ??= await EnsureCategoryAsync(
                db, payment.StoreId, CashTransactionType.Expense, "Hủy thu nợ khách",
                "undo", "#DC2626", cancellationToken);
            if (category == null)
            {
                PaymentFinanceHelper.CancelLinkedCashTransaction(cash, $"Hủy phiếu thu nợ {payment.PaymentNo}{why}");
                continue;
            }
            db.CashTransactions.Add(new CashTransaction
            {
                Id = Guid.NewGuid(),
                TransactionCode = await GenerateCodeAsync(db, payment.StoreId, CashTransactionType.Expense, cancellationToken),
                Type = CashTransactionType.Expense,
                CategoryId = category.Id,
                Amount = cash.Amount,
                TransactionDate = VnTimeHelper.NowVn(),
                Description = $"Hủy phiếu thu nợ {payment.PaymentNo} (phiếu thu {cash.TransactionCode}){why}",
                PaymentMethod = cash.PaymentMethod,
                BankAccountId = cash.BankAccountId,
                Status = CashTransactionStatus.Completed,
                IsPaid = true,
                PaidDate = DateTime.UtcNow,
                ContactName = cash.ContactName,
                CreatedByUserId = voidByUserId,
                StoreId = payment.StoreId,
                BranchId = cash.BranchId,
                InternalNote = backMarker,
                SourceType = Application.Services.CashSources.PosCustomerPayment,
                SourceId = payment.Id,
                IsActive = true,
                CreatedAt = DateTime.UtcNow,
            });
        }
    }

    /// <summary>
    /// Hủy phiếu trả hàng. Phiếu chi hoàn tiền trong ngày, ca chưa đóng → hủy phiếu chi như cũ. Phiếu chi của ngày
    /// trước / ca đã đóng → giữ nguyên (ngày / ca đó thật sự đã chi) và lập phiếu THU lại số tiền đó lúc này do người
    /// hủy ghi — giống hủy đơn (<see cref="ReverseSaleOnCancelAsync"/>). Trước đây luôn hủy phiếu chi: báo cáo ngày đã
    /// chốt tự tăng, còn ca hiện tại nhận lại tiền khách mà không có phiếu thu nên báo thừa két.
    /// Phiếu thu lại mang đuôi «|HUY|» cùng tiền tố «trả khách» → báo cáo trừ vào tiền hoàn của ngày lập.
    /// </summary>
    public static async Task ReverseCustomerReturnAsync(
        ZKTecoDbContext db,
        PosSaleOrder order,
        string returnNo,
        Guid? voidByUserId = null,
        CancellationToken cancellationToken = default)
    {
        var marker = $"{CustomerReturnMarker}{order.Id}|{returnNo}";
        var cashList = await db.CashTransactions
            .AsTracking()
            .Where(c => c.StoreId == order.StoreId && c.Deleted == null && c.IsActive
                && c.InternalNote != null && c.InternalNote.StartsWith(marker))
            .ToListAsync(cancellationToken);
        var todayVn = VnTimeHelper.NowVn().Date;
        TransactionCategory? category = null;
        foreach (var cash in cashList)
        {
            if (voidByUserId is not Guid by || by == Guid.Empty
                || cash.Type != CashTransactionType.Expense
                || cash.Status != CashTransactionStatus.Completed
                || !await IsSettledEarlierAsync(db, cash, todayVn, cancellationToken))
            {
                PaymentFinanceHelper.CancelLinkedCashTransaction(cash, $"Hủy trả hàng {returnNo} — {order.OrderNo}");
                continue;
            }
            var backMarker = $"{marker}|{CancelRefundTag}|{cash.Id}";
            if (await HasActiveCashAsync(db, order.StoreId, backMarker, cancellationToken))
                continue;
            category ??= await EnsureCategoryAsync(
                db, order.StoreId, CashTransactionType.Income, "Thu lại tiền hoàn trả hàng",
                "undo", "#16A34A", cancellationToken);
            if (category == null)
            {
                PaymentFinanceHelper.CancelLinkedCashTransaction(cash, $"Hủy trả hàng {returnNo} — {order.OrderNo}");
                continue;
            }
            db.CashTransactions.Add(new CashTransaction
            {
                Id = Guid.NewGuid(),
                TransactionCode = await GenerateCodeAsync(db, order.StoreId, CashTransactionType.Income, cancellationToken),
                Type = CashTransactionType.Income,
                CategoryId = category.Id,
                Amount = cash.Amount,
                TransactionDate = VnTimeHelper.NowVn(),
                Description = $"Thu lại tiền hoàn — hủy phiếu trả {returnNo} ({order.OrderNo}, phiếu chi {cash.TransactionCode})",
                PaymentMethod = cash.PaymentMethod,
                BankAccountId = cash.BankAccountId,
                Status = CashTransactionStatus.Completed,
                IsPaid = true,
                PaidDate = DateTime.UtcNow,
                ContactName = order.CustomerName,
                CreatedByUserId = by,
                StoreId = order.StoreId,
                BranchId = cash.BranchId ?? order.BranchId,
                InternalNote = backMarker,
                SourceType = Application.Services.CashSources.PosCustomerReturn,
                SourceId = order.Id,
                IsActive = true,
                CreatedAt = DateTime.UtcNow,
            });
        }
    }

    /// <summary>Hãng vận chuyển chuyển tiền COD (thu hộ) cho shop → phiếu thu trong sổ quỹ.</summary>
    public static async Task SyncCodReceiptAsync(
        ZKTecoDbContext db,
        PosSaleOrder order,
        decimal amount,
        DateTime paidAt,
        Guid createdByUserId,
        string? carrierName,
        CancellationToken cancellationToken = default)
    {
        if (amount <= 0) return;
        var marker = $"{CodReceiptMarker}{order.Id}";
        if (await HasActiveCashAsync(db, order.StoreId, marker, cancellationToken)) return;
        var category = await EnsureCategoryAsync(
            db, order.StoreId, CashTransactionType.Income, "Thu hộ COD",
            "local_shipping", "#0EA5E9", cancellationToken);
        if (category == null) return;
        db.CashTransactions.Add(new CashTransaction
        {
            Id = Guid.NewGuid(),
            TransactionCode = await GenerateCodeAsync(db, order.StoreId, CashTransactionType.Income, cancellationToken),
            Type = CashTransactionType.Income,
            CategoryId = category.Id,
            Amount = amount,
            TransactionDate = VnTimeHelper.UtcToVn(paidAt),
            Description = $"Hãng {(string.IsNullOrWhiteSpace(carrierName) ? "vận chuyển" : carrierName)} chuyển tiền COD — {order.OrderNo}",
            PaymentMethod = ParsePaymentMethod("Chuyển khoản"),
            Status = CashTransactionStatus.Completed,
            IsPaid = true,
            PaidDate = paidAt,
            ContactName = order.CustomerName,
            CreatedByUserId = createdByUserId,
            StoreId = order.StoreId,
            BranchId = order.BranchId,
            InternalNote = marker,
            IsActive = true,
            CreatedAt = DateTime.UtcNow,
        });
    }

    public static async Task SyncCustomerPaymentAsync(
        ZKTecoDbContext db,
        PosCustomerPayment payment,
        PosCustomer customer,
        Guid createdByUserId,
        Guid? bankAccountId = null,
        CancellationToken cancellationToken = default)
    {
        if (payment.Amount <= 0) return;

        var marker = $"{CustomerPaymentMarker}{payment.Id}";
        if (await HasActiveCashAsync(db, payment.StoreId, marker, cancellationToken))
            return;

        var category = await EnsureCategoryAsync(
            db, payment.StoreId, CashTransactionType.Income, "Thu nợ khách",
            "account_balance_wallet", "#0EA5E9", cancellationToken);
        if (category == null) return;

        var cash = new CashTransaction
        {
            Id = Guid.NewGuid(),
            TransactionCode = await GenerateCodeAsync(db, payment.StoreId, CashTransactionType.Income, cancellationToken),
            Type = CashTransactionType.Income,
            CategoryId = category.Id,
            Amount = payment.Amount,
            TransactionDate = VnTimeHelper.UtcToVn(payment.PaidAt),
            Description = $"Thu nợ khách — {customer.Name} ({payment.PaymentNo})",
            PaymentMethod = ParsePaymentMethod(payment.PaymentMethod, bankAccountId),
            BankAccountId = bankAccountId,
            Status = CashTransactionStatus.Completed,
            IsPaid = true,
            PaidDate = payment.PaidAt,
            ContactName = customer.Name,
            CreatedByUserId = createdByUserId,
            StoreId = payment.StoreId,
            InternalNote = marker,
            IsActive = true,
            CreatedAt = DateTime.UtcNow,
        };
        db.CashTransactions.Add(cash);
    }

    public static async Task SyncPurchaseReturnRefundAsync(
        ZKTecoDbContext db,
        PosPurchaseReturn ret,
        Guid createdByUserId,
        CancellationToken cancellationToken = default)
    {
        if (ret.Status != PosPurchaseReturnStatus.Completed || ret.RefundReceived <= 0)
            return;

        var marker = $"{PurchaseReturnRefundMarker}{ret.Id}";
        if (await HasActiveCashAsync(db, ret.StoreId, marker, cancellationToken))
            return;

        var category = await EnsureCategoryAsync(
            db, ret.StoreId, CashTransactionType.Income, "Thu trả hàng NCC",
            "reply", "#3B82F6", cancellationToken);
        if (category == null) return;

        var cash = new CashTransaction
        {
            Id = Guid.NewGuid(),
            TransactionCode = await GenerateCodeAsync(db, ret.StoreId, CashTransactionType.Income, cancellationToken),
            Type = CashTransactionType.Income,
            CategoryId = category.Id,
            Amount = ret.RefundReceived,
            TransactionDate = VnTimeHelper.UtcToVn(ret.ReturnDate ?? ret.CreatedAt),
            Description = $"NCC hoàn tiền trả hàng — {ret.ReturnNo}",
            PaymentMethod = PaymentMethodType.Cash,
            Status = CashTransactionStatus.Completed,
            IsPaid = true,
            PaidDate = ret.ReturnDate ?? DateTime.UtcNow,
            CreatedByUserId = createdByUserId,
            StoreId = ret.StoreId,
            BranchId = ret.BranchId,
            InternalNote = marker,
            IsActive = true,
            CreatedAt = DateTime.UtcNow,
        };
        db.CashTransactions.Add(cash);
    }

    public const string QuoteContractPaymentMarker = "pos thu hđ #";

    /// <summary>Phiếu thu quỹ cho lần thu tiền hợp đồng (cọc / các đợt). Chưa SaveChanges.</summary>
    public static async Task<CashTransaction?> AddQuoteContractReceiptAsync(
        ZKTecoDbContext db,
        PosQuote quote,
        PosQuotePayment payment,
        string? stageTitle,
        Guid createdByUserId,
        CancellationToken cancellationToken = default)
    {
        if (payment.Amount <= 0) return null;
        var category = await EnsureCategoryAsync(
            db, quote.StoreId, CashTransactionType.Income, "Thu tiền hợp đồng",
            "handshake", "#2563EB", cancellationToken);
        if (category == null) return null;

        var docNo = string.IsNullOrWhiteSpace(quote.ContractNo) ? quote.QuoteNo : quote.ContractNo;
        var cash = new CashTransaction
        {
            Id = Guid.NewGuid(),
            TransactionCode = await GenerateCodeAsync(db, quote.StoreId, CashTransactionType.Income, cancellationToken),
            Type = CashTransactionType.Income,
            CategoryId = category.Id,
            Amount = payment.Amount,
            TransactionDate = VnTimeHelper.UtcToVn(payment.PaidAt),
            Description = $"Thu tiền HĐ {docNo}" +
                          (string.IsNullOrWhiteSpace(stageTitle) ? "" : $" — {stageTitle}") +
                          (string.IsNullOrWhiteSpace(quote.CustomerName) ? "" : $" — {quote.CustomerName}"),
            PaymentMethod = ParsePaymentMethod(payment.PaymentMethod, payment.BankAccountId),
            BankAccountId = payment.BankAccountId,
            Status = CashTransactionStatus.Completed,
            IsPaid = true,
            PaidDate = payment.PaidAt,
            ContactName = quote.CustomerName,
            ContactPhone = quote.CustomerPhone,
            CreatedByUserId = createdByUserId,
            StoreId = quote.StoreId,
            InternalNote = $"{QuoteContractPaymentMarker}{quote.Id}|{payment.Id}",
            SourceType = "PosQuote",
            SourceId = quote.Id,
            IsActive = true,
            CreatedAt = DateTime.UtcNow,
        };
        db.CashTransactions.Add(cash);
        return cash;
    }

    public const string WarrantyFeeMarker = "pos phí bảo hành #";

    /// <summary>Phiếu thu phí sửa máy bảo hành (khách trả khi nhận máy / lúc hoàn tất).</summary>
    public static async Task<CashTransaction?> AddWarrantyFeeReceiptAsync(
        ZKTecoDbContext db,
        Guid storeId,
        Guid? branchId,
        PosWarrantyClaim claim,
        string productName,
        string serial,
        string? paymentMethod,
        Guid? bankAccountId,
        Guid createdByUserId,
        CancellationToken cancellationToken = default)
    {
        if (claim.Fee <= 0) return null;
        var category = await EnsureCategoryAsync(
            db, storeId, CashTransactionType.Income, "Phí sửa chữa bảo hành",
            "build", "#7C3AED", cancellationToken);
        if (category == null) return null;
        var now = DateTime.UtcNow;
        var cash = new CashTransaction
        {
            Id = Guid.NewGuid(),
            TransactionCode = await GenerateCodeAsync(db, storeId, CashTransactionType.Income, cancellationToken),
            Type = CashTransactionType.Income,
            CategoryId = category.Id,
            Amount = claim.Fee,
            TransactionDate = VnTimeHelper.UtcToVn(now),
            Description = $"Phí sửa {productName} · seri {serial}" +
                          (string.IsNullOrWhiteSpace(claim.ClaimNo) ? "" : $" — phiếu {claim.ClaimNo}"),
            PaymentMethod = ParsePaymentMethod(paymentMethod, bankAccountId),
            BankAccountId = bankAccountId,
            Status = CashTransactionStatus.Completed,
            IsPaid = true,
            PaidDate = now,
            ContactName = claim.ContactName,
            ContactPhone = claim.ContactPhone,
            CreatedByUserId = createdByUserId,
            StoreId = storeId,
            BranchId = branchId,
            InternalNote = $"{WarrantyFeeMarker}{claim.Id}",
            SourceType = ZKTecoADMS.Application.Services.CashSources.PosWarranty,
            SourceId = claim.Id,
            IsActive = true,
            CreatedAt = now,
        };
        db.CashTransactions.Add(cash);
        return cash;
    }

    /// <summary>
    /// Chuỗi phương thức trên chứng từ → phương thức phiếu quỹ. Chuỗi lạ mặc định Tiền mặt, nên mọi kênh
    /// chuyển khoản (Tingee, tên ngân hàng «Ngân hàng … 99…», «CK», «Bank») phải nhận diện ở đây — trước đây
    /// rơi vào Tiền mặt làm quỹ tiền mặt cao hơn thực tế. COD: shipper thu tiền mặt → Tiền mặt.
    /// </summary>
    /// <summary>
    /// Hình thức thanh toán của đơn («Cash», «Cash + BankTransfer», «Debt»…) → tiếng Việt cho chứng từ / sổ sách
    /// («Tiền mặt + Chuyển khoản»). Từ không nhận ra giữ nguyên.
    /// </summary>
    public static string PaymentMethodVi(string? method)
    {
        if (string.IsNullOrWhiteSpace(method)) return "";
        var parts = method.Split('+', StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries);
        return string.Join(" + ", parts.Select(p =>
        {
            var m = p.ToLowerInvariant();
            if (m is "cash" or "tiền mặt" or "tien mat") return "Tiền mặt";
            if (m.Contains("debt") || m.Contains("nợ") || m.Contains("credit")) return "Ghi nợ";
            if (m.Contains("point") || m.Contains("điểm")) return "Điểm";
            if (m.Contains("voucher")) return "Voucher";
            return ParsePaymentMethod(p) switch
            {
                PaymentMethodType.BankTransfer => "Chuyển khoản",
                PaymentMethodType.Card => "Thẻ",
                PaymentMethodType.VietQR => "VietQR",
                PaymentMethodType.EWallet => "Ví điện tử",
                _ => p,
            };
        }));
    }

    /// <summary>Độ dài tối đa cột PaymentMethod (đơn bán, phiếu thu nợ khách / NCC).</summary>
    public const int PaymentMethodMaxLength = 50;

    /// <summary>
    /// Nhãn phương thức thanh toán vừa cột 50 ký tự. Màn bán ghi «&lt;tên ngân hàng&gt; &lt;số TK&gt;»: tên đầy đủ
    /// («Ngân hàng TMCP Ngoại thương Việt Nam…») cộng số tài khoản, hoặc nhiều khoản «A + B», vượt 50 ký tự
    /// → lưu đơn lỗi 22001, thu ngân thấy «lỗi hệ thống». Rút gọn từng khoản, giữ số tài khoản cuối nhãn
    /// (để <see cref="ParsePaymentMethod(string?)"/> vẫn nhận ra chuyển khoản) và dấu « + » giữa các khoản.
    /// </summary>
    public static string FitPaymentMethodLabel(string? raw, string fallback = "Tiền mặt")
    {
        var s = string.IsNullOrWhiteSpace(raw) ? fallback : raw.Trim();
        if (s.Length <= PaymentMethodMaxLength) return s;
        var parts = s.Split(" + ", StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries);
        if (parts.Length == 0) return fallback;
        var budget = Math.Max(8, (PaymentMethodMaxLength - 3 * (parts.Length - 1)) / parts.Length);
        var joined = string.Join(" + ", parts.Select(p => FitOne(p, budget)));
        return joined.Length <= PaymentMethodMaxLength ? joined : FitOne(joined, PaymentMethodMaxLength);

        static string FitOne(string p, int max)
        {
            if (p.Length <= max) return p;
            // Từ cuối có chữ số (số tài khoản) → giữ nguyên, rút gọn phần tên đứng trước.
            var cut = p.LastIndexOf(' ');
            var tail = cut > 0 ? p[(cut + 1)..] : "";
            if (tail.Length > 0 && tail.Length <= max - 4 && tail.Any(char.IsDigit))
            {
                var head = p[..cut].TrimEnd();
                var room = max - tail.Length - 2;
                return $"{head[..Math.Min(head.Length, room)].TrimEnd()}… {tail}";
            }
            return p[..(max - 1)].TrimEnd() + "…";
        }
    }

    public static PaymentMethodType ParsePaymentMethod(string? method)
    {
        if (string.IsNullOrWhiteSpace(method)) return PaymentMethodType.Cash;
        var m = method.Trim().ToLowerInvariant();
        if (m.Contains("chuyển") || m.Contains("chuyen") || m.Contains("transfer")
            || m.Contains("tingee") || m.Contains("ngân hàng") || m.Contains("ngan hang")
            || m.Contains("bank") || m == "ck" || m.StartsWith("ck "))
            return PaymentMethodType.BankTransfer;
        if (m.Contains("thẻ") || m.Contains("the ") || m.Contains("card") || m.Contains("pos quẹt"))
            return PaymentMethodType.Card;
        if (m.Contains("qr")) return PaymentMethodType.VietQR;
        if (m.Contains("ví") || m.Contains("vi ") || m.Contains("wallet") || m.Contains("momo")
            || m.Contains("zalopay") || m.Contains("vnpay") || m.Contains("shopeepay"))
            return PaymentMethodType.EWallet;
        // Nguồn tài khoản màn bán ghi «<tên NH> <số TK>» (vd «BIDV 12345678», «MB 0123456789»): tên không chứa
        // «bank» → trước đây rơi về Tiền mặt (hoàn tiền / đơn nháp không kèm id tài khoản bị trừ két).
        if (!m.Contains("mặt") && !m.Contains("cash") && LooksLikeBankAccountLabel(m))
            return PaymentMethodType.BankTransfer;
        // «Khác» (hộp thu nợ khách / trả nợ NCC): trước đây thành Tiền mặt → tiền không qua két vẫn cộng vào tiền
        // két dự kiến của ca / «Tiền mặt két» cuối ngày.
        if (m is "khác" or "khac" or "other") return PaymentMethodType.Other;
        return PaymentMethodType.Cash;
    }

    static readonly HashSet<string> BankShortNames = new(StringComparer.Ordinal)
    {
        "bidv", "vcb", "acb", "mb", "vib", "shb", "ocb", "msb", "scb", "tcb", "ncb", "vpb", "tpb", "hdb",
        "abb", "bvb", "vab", "kienlong", "kienlongbank", "cake", "timo", "ubank", "tnex", "liobank",
    };

    static bool LooksLikeBankAccountLabel(string m)
    {
        var tokens = m.Split([' ', '-', '·', '|', ':', '/', '(', ')', ','], StringSplitOptions.RemoveEmptyEntries);
        foreach (var t in tokens)
        {
            if (BankShortNames.Contains(t)) return true;
            // Số tài khoản (≥ 6 chữ số liền) — nhãn tiền mặt / thẻ / ví không bao giờ có.
            if (t.Length >= 6 && t.All(char.IsDigit)) return true;
        }
        return false;
    }

    /// <summary>Như <see cref="ParsePaymentMethod(string?)"/>, nhưng tiền đã vào một tài khoản ngân hàng thì không thể là Tiền mặt.</summary>
    public static PaymentMethodType ParsePaymentMethod(string? method, Guid? bankAccountId)
    {
        var t = ParsePaymentMethod(method);
        return t == PaymentMethodType.Cash && bankAccountId != null ? PaymentMethodType.BankTransfer : t;
    }

    private static async Task<bool> HasActiveCashAsync(
        ZKTecoDbContext db, Guid storeId, string marker, CancellationToken ct) =>
        await FindActiveCashAsync(db, storeId, marker, ct) != null;

    private static async Task<CashTransaction?> FindActiveCashAsync(
        ZKTecoDbContext db, Guid storeId, string marker, CancellationToken ct)
    {
        // Exact match trước; fallback prefix (marker + "|..." hoặc ghi chú hủy nối thêm).
        var exact = await db.CashTransactions
            .Where(c => c.StoreId == storeId && c.Deleted == null && c.IsActive
                && c.InternalNote == marker)
            .OrderByDescending(c => c.CreatedAt)
            .FirstOrDefaultAsync(ct);
        if (exact != null) return exact;

        return await db.CashTransactions
            .Where(c => c.StoreId == storeId && c.Deleted == null && c.IsActive
                && c.InternalNote != null
                && (c.InternalNote.StartsWith(marker + "|")
                    || c.InternalNote.StartsWith(marker + " ")
                    || c.InternalNote.StartsWith(marker + "\n")))
            .OrderByDescending(c => c.CreatedAt)
            .FirstOrDefaultAsync(ct);
    }

    private static async Task<TransactionCategory?> EnsureCategoryAsync(
        ZKTecoDbContext db,
        Guid storeId,
        CashTransactionType type,
        string name,
        string icon,
        string color,
        CancellationToken ct)
    {
        var categories = await db.TransactionCategories
            .Where(c => c.IsActive && c.StoreId == storeId && c.Type == type)
            .ToListAsync(ct);
        // Danh mục vừa tạo trong cùng lần lưu (vd. trả nợ NCC gộp nhiều phiếu) — tránh tạo trùng.
        categories.AddRange(db.TransactionCategories.Local.Where(c =>
            c.IsActive && c.StoreId == storeId && c.Type == type && db.Entry(c).State == EntityState.Added));

        var existing = categories.FirstOrDefault(c =>
            c.Name == name || VietnameseEncodingFix.TryFix(c.Name) == name);
        if (existing != null) return existing;

        var category = new TransactionCategory
        {
            Id = Guid.NewGuid(),
            Name = name,
            Description = $"Tự động từ POS — {name}",
            Type = type,
            Icon = icon,
            Color = color,
            IsSystem = true,
            IsActive = true,
            StoreId = storeId,
            CreatedAt = DateTime.UtcNow,
        };
        db.TransactionCategories.Add(category);
        return category;
    }

    private static async Task<string> GenerateCodeAsync(
        ZKTecoDbContext db, Guid storeId, CashTransactionType type, CancellationToken ct)
    {
        var prefix = type == CashTransactionType.Income ? "TH" : "CH";
        var dateStr = DateTime.UtcNow.AddHours(7).ToString("yyyyMMdd") /* ngày VN */;
        var fullPrefix = $"{prefix}-{dateStr}";
        // Số lớn nhất đã cấp (gồm phiếu đã xóa) — đếm phiếu thì xóa phiếu giữa ngày làm mã mới trùng phiếu đang có.
        var dbMax = await CashTransactionCodeHelper.MaxSeqAsync(db, storeId, fullPrefix, ct);
        // Đơn bán chia nhiều hình thức thanh toán gọi hàm này nhiều lần LIÊN TIẾP trong cùng 1
        // request, TRƯỚC khi SaveChanges — phải tính cả các CashTransaction vừa Add (chưa lưu)
        // để mỗi payment nhận mã khác nhau, tránh trùng mã chắc chắn ngay trong 1 batch.
        var pendingMax = db.ChangeTracker.Entries<CashTransaction>()
            .Where(e => e.State == Microsoft.EntityFrameworkCore.EntityState.Added
                && e.Entity.StoreId == storeId
                && e.Entity.TransactionCode.StartsWith(fullPrefix))
            .Select(e => CashTransactionCodeHelper.Seq(e.Entity.TransactionCode))
            .DefaultIfEmpty(0)
            .Max();
        return CashTransactionCodeHelper.Format(fullPrefix, Math.Max(dbMax, pendingMax) + 1);
    }

    /// <summary>
    /// GenerateCodeAsync đếm rồi +1 (không lock) — 2 request cùng store tạo phiếu thu/chi gần
    /// như đồng thời (rất thường gặp khi nhiều máy POS bán hàng cùng lúc) có thể tính ra cùng mã,
    /// SaveChangesAsync ném DbUpdateException do trùng unique (StoreId, TransactionCode). Gọi hàm
    /// này trong catch để cấp lại mã mới cho mọi CashTransaction vừa Add trong batch rồi retry.
    /// </summary>
    public static async Task RegenerateDuplicateCodesAsync(
        ZKTecoDbContext db, Guid storeId, CancellationToken ct = default)
    {
        var pending = db.ChangeTracker.Entries<CashTransaction>()
            .Where(e => e.State == Microsoft.EntityFrameworkCore.EntityState.Added &&
                        e.Entity.StoreId == storeId)
            .Select(e => e.Entity)
            .ToList();
        if (pending.Count == 0) return;

        var dateStr = DateTime.UtcNow.AddHours(7).ToString("yyyyMMdd") /* ngày VN */;
        foreach (var group in pending.GroupBy(c => c.Type))
        {
            var prefix = group.Key == CashTransactionType.Income ? "TH" : "CH";
            // Gồm cả phiếu đã xóa: không cấp lại mã đã dùng, bắt đầu sau số lớn nhất.
            var existingCodes = (await db.CashTransactions.IgnoreQueryFilters()
                .Where(x => x.StoreId == storeId && x.TransactionCode.StartsWith($"{prefix}-{dateStr}"))
                .Select(x => x.TransactionCode)
                .ToListAsync(ct)).ToHashSet();

            var next = (existingCodes.Count == 0 ? 0 : existingCodes.Max(CashTransactionCodeHelper.Seq)) + 1;
            foreach (var cash in group)
            {
                string candidate;
                do
                {
                    candidate = $"{prefix}-{dateStr}-{next:D4}";
                    next++;
                } while (!existingCodes.Add(candidate));
                cash.TransactionCode = candidate;
            }
        }
    }
}
