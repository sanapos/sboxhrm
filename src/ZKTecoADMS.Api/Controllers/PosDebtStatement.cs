using ZKTecoADMS.Api.Controllers.Base;
using Microsoft.EntityFrameworkCore;
using ZKTecoADMS.Application.Helpers;
using ZKTecoADMS.Infrastructure;

namespace ZKTecoADMS.Api.Controllers;

/// <summary>Sổ đối chiếu công nợ (khách hàng / nhà cung cấp) từ sổ công nợ: đầu kỳ, phát sinh tăng / giảm, cuối kỳ.</summary>
internal static class PosDebtStatement
{
    static string Label(string docType) => docType switch
    {
        "Opening" => "Số dư đầu (trước khi có sổ)",
        "Sale" => "Bán hàng",
        "SaleCancel" => "Hủy đơn bán",
        "Return" => "Khách trả hàng",
        "ReturnVoid" => "Hủy phiếu trả hàng",
        "Payment" => "Thanh toán",
        "Receipt" => "Nhập hàng",
        "ReceiptCancel" => "Hủy phiếu nhập",
        "PurchaseReturn" => "Trả hàng NCC",
        "PurchaseReturnCancel" => "Hủy phiếu trả NCC",
        "Adjust" => "Điều chỉnh công nợ",
        _ => docType,
    };

    /// <param name="from">Ngày VN (mặc định đầu tháng).</param>
    /// <param name="to">Ngày VN (mặc định hôm nay).</param>
    public static async Task<object> BuildAsync(
        ZKTecoDbContext db, Guid storeId, string partyType, Guid partyId, decimal currentBalance,
        DateTime? from, DateTime? to, ZKTecoADMS.Application.Interfaces.IBranchContext? branchCtx = null)
    {
        var todayVn = VnTimeHelper.NowVn().Date;
        var fromVn = (from ?? new DateTime(todayVn.Year, todayVn.Month, 1)).Date;
        var toVn = (to ?? todayVn).Date;
        if (toVn < fromVn) (fromVn, toVn) = (toVn, fromVn);
        var fromUtc = fromVn.AddHours(-7);
        var toUtc = toVn.AddDays(1).AddHours(-7);

        var q = db.PosDebtLedgerEntries.AsNoTracking()
            .Where(e => e.StoreId == storeId && e.PartyType == partyType && e.PartyId == partyId);
        // Xem theo chi nhánh: số dư là phát sinh của riêng chi nhánh (cộng dồn Delta), không phải số dư cả cửa hàng.
        var branchScoped = branchCtx is { StoreUsesBranches: true } && (branchCtx.FilterBranchId != null || branchCtx.AllowedBranchIds != null);
        if (branchScoped) q = q.ApplyBranchScope(branchCtx);
        decimal opening;
        if (branchScoped)
            opening = await q.Where(e => e.At < fromUtc).SumAsync(e => (decimal?)e.Delta) ?? 0;
        else
        {
            // Neo vào số dư hiện tại trừ phát sinh từ đầu kỳ: BalanceAfter ghi theo thứ tự NHẬP, còn sổ xếp theo ngày
            // chứng từ (At) — phiếu lùi ngày làm đầu kỳ / số dư từng dòng lệch, «đầu kỳ + tăng − giảm ≠ cuối kỳ».
            // Vẫn đúng với nợ cũ có trước khi có sổ (không có dòng nào).
            var sinceFrom = await q.Where(e => e.At >= fromUtc).SumAsync(e => (decimal?)e.Delta) ?? 0;
            opening = currentBalance - sinceFrom;
        }
        var rows = await q.Where(e => e.At >= fromUtc && e.At < toUtc)
            .OrderBy(e => e.At).ThenBy(e => e.CreatedAt)
            .ToListAsync();
        var running = opening;
        var balances = new Dictionary<Guid, decimal>();
        foreach (var r in rows)
            balances[r.Id] = running += r.Delta;
        var increase = rows.Where(r => r.Delta > 0).Sum(r => r.Delta);
        var decrease = -rows.Where(r => r.Delta < 0).Sum(r => r.Delta);
        var closing = rows.Count > 0 ? balances[rows[^1].Id] : opening;
        // Phiếu thu nợ khách → đơn đã trừ nợ (mở hóa đơn gốc từ dòng sổ).
        var payIds = rows.Where(r => r.DocType == "Payment" && r.DocId.HasValue).Select(r => r.DocId!.Value).Distinct().ToList();
        var pays = new Dictionary<Guid, (Guid? OrderId, string? Note)>();
        if (partyType == PosDebtLedger.Customer && payIds.Count > 0)
            foreach (var p in await db.PosCustomerPayments.AsNoTracking()
                         .Where(p => p.StoreId == storeId && payIds.Contains(p.Id))
                         .Select(p => new { p.Id, p.SaleOrderId, p.Note })
                         .ToListAsync())
                pays[p.Id] = (p.SaleOrderId, p.Note);

        return new
        {
            from = fromVn,
            to = toVn,
            opening,
            increase,
            decrease,
            closing,
            currentBalance,
            items = rows.Select(r => new
            {
                r.Id,
                at = VnTimeHelper.UtcToVn(r.At),
                r.DocType,
                docLabel = Label(r.DocType),
                r.DocId,
                r.DocNo,
                increase = r.Delta > 0 ? r.Delta : 0,
                decrease = r.Delta < 0 ? -r.Delta : 0,
                balance = balances[r.Id],
                // Ghi chú cũ ghép tiền kiểu invariant («30,000đ») → hiển thị «30.000đ».
                note = Services.VnMoneyText.Normalize(
                    pays.TryGetValue(r.DocId ?? Guid.Empty, out var pn) && !string.IsNullOrWhiteSpace(pn.Note)
                        ? $"{r.Note} · {pn.Note}"
                        : r.Note),
                orderId = pays.TryGetValue(r.DocId ?? Guid.Empty, out var po) ? po.OrderId : null,
            }).ToList(),
        };
    }
}
