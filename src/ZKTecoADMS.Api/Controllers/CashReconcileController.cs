using Microsoft.AspNetCore.Authorization;
using Microsoft.AspNetCore.Mvc;
using Microsoft.EntityFrameworkCore;
using ZKTecoADMS.Api.Authorization;
using ZKTecoADMS.Api.Controllers.Base;
using ZKTecoADMS.Api.Services.PaymentGateway;
using ZKTecoADMS.Application.Constants;
using ZKTecoADMS.Application.Models;
using ZKTecoADMS.Application.Services;
using ZKTecoADMS.Domain.Enums;
using ZKTecoADMS.Infrastructure;

namespace ZKTecoADMS.Api.Controllers;

/// <summary>
/// Đối soát sổ quỹ ↔ chứng từ gốc (từng cửa hàng, theo chi nhánh đang xem): phiếu mất liên kết, chứng từ đã hủy
/// mà phiếu còn hiệu lực, đơn bán đã thu mà sổ quỹ thiếu / thừa.
/// </summary>
[ApiController]
[Route("api/cashtransactions/reconcile")]
[Authorize(Policy = PolicyNames.AtLeastEmployee)]
public class CashReconcileController(ZKTecoDbContext db) : AuthenticatedControllerBase
{
    public sealed record Issue(
        string Kind, string Message, Guid? CashId, string? CashCode, decimal Amount,
        string? SourceLabel, string? DocumentNo, DateTime? Date);

    [HttpGet]
    [RequireModulePermission("CashTransaction", ModulePermissionAction.View)]
    public async Task<ActionResult<AppResponse<object>>> Get(
        [FromQuery] DateTime? fromDate, [FromQuery] DateTime? toDate, CancellationToken ct)
    {
        var storeId = RequiredStoreId;
        var nowVn = DateTime.UtcNow.AddHours(7);
        var fromVn = (fromDate ?? new DateTime(nowVn.Year, nowVn.Month, 1)).Date;
        var toVn = (toDate ?? nowVn).Date.AddDays(1);
        var from = fromVn.AddHours(-7);
        var to = toVn.AddHours(-7);
        var issues = new List<Issue>();

        var cash = await db.CashTransactions.AsNoTracking()
            .Where(c => c.StoreId == storeId && c.IsActive && c.Deleted == null
                        && c.TransactionDate >= fromVn && c.TransactionDate < toVn)
            .ApplyBranchScope(HttpContext.BranchContext())
            .Select(c => new { c.Id, c.TransactionCode, c.Type, c.Amount, c.TransactionDate, c.Description,
                c.SourceType, c.SourceId, c.InternalNote, c.Status })
            .ToListAsync(ct);

        // 1. Phiếu có dấu hiệu tự sinh nhưng mất liên kết (ghi chú bị sửa trước khi khóa).
        foreach (var c in cash.Where(c => !CashSources.IsLinked(c.SourceType)
                                          && CashSources.ParseNote(c.InternalNote) == null
                                          && (c.Description.StartsWith("Bán hàng POS") || c.Description.StartsWith("Thu tiền hợp đồng")
                                              || c.Description.StartsWith("Chi lương") || c.Description.Contains("ứng lương"))))
            issues.Add(new("unlinked", "Phiếu có vẻ tự sinh nhưng mất liên kết chứng từ — kiểm tra trùng / thiếu",
                c.Id, c.TransactionCode, c.Amount, null, null, c.TransactionDate));

        // 2. Phiếu bán hàng còn hiệu lực nhưng đơn đã hủy / xóa.
        var saleCash = cash.Where(c => c.SourceType == CashSources.PosSale && c.SourceId != null
                                       && c.Status != CashTransactionStatus.Cancelled).ToList();
        var orderIds = saleCash.Select(c => c.SourceId!.Value).Distinct().ToList();
        var orders = await db.PosSaleOrders.IgnoreQueryFilters().AsNoTracking()
            .Where(o => orderIds.Contains(o.Id))
            .Select(o => new { o.Id, o.OrderNo, o.Status, o.Deleted, o.PaidAmount })
            .ToDictionaryAsync(o => o.Id, ct);
        // Hủy đơn của ngày / ca đã khép: phiếu thu giữ nguyên, có phiếu chi hoàn tiền (loại «trả khách») → đơn đó không lệch.
        var refundedIds = orders.Values.Where(o => o.Status == PosSaleOrderStatus.Cancelled).Select(o => o.Id).ToList();
        var netByOrder = refundedIds.Count == 0
            ? new Dictionary<Guid, decimal>()
            : await db.CashTransactions.AsNoTracking()
                .Where(c => c.StoreId == storeId && c.IsActive && c.Deleted == null && c.Status != CashTransactionStatus.Cancelled
                            && (c.SourceType == CashSources.PosSale || c.SourceType == CashSources.PosCustomerReturn)
                            && c.SourceId != null && refundedIds.Contains(c.SourceId.Value))
                .GroupBy(c => c.SourceId!.Value)
                .Select(g => new { Id = g.Key, Sum = g.Sum(x => x.Type == CashTransactionType.Income ? x.Amount : -x.Amount) })
                .ToDictionaryAsync(x => x.Id, x => x.Sum, ct);
        foreach (var c in saleCash)
        {
            if (netByOrder.TryGetValue(c.SourceId!.Value, out var net) && Math.Abs(net) < 1) continue;
            if (!orders.TryGetValue(c.SourceId!.Value, out var o) || o.Deleted != null || o.Status == PosSaleOrderStatus.Cancelled)
                issues.Add(new("source_cancelled", "Đơn đã hủy / xóa nhưng phiếu thu bán hàng còn hiệu lực",
                    c.Id, c.TransactionCode, c.Amount, CashSources.Label(c.SourceType), o?.OrderNo, c.TransactionDate));
        }

        // 3. Đơn đã thu trong kỳ: tiền đã thu (ròng, sau trả hàng) ≠ phiếu thu bán hàng + cọc đã trừ vào đơn − phiếu chi trả khách.
        var completed = await db.PosSaleOrders.AsNoTracking()
            .Where(o => o.StoreId == storeId && o.Deleted == null && o.IsActive && o.Status == PosSaleOrderStatus.Completed
                        && (o.SaleDate ?? o.CreatedAt) >= from && (o.SaleDate ?? o.CreatedAt) < to && o.PaidAmount > 0)
            .ApplyBranchScope(HttpContext.BranchContext())
            .Select(o => new { o.Id, o.OrderNo, o.PaidAmount, o.DeliveryCodDirectAmount, o.CustomerId, At = o.SaleDate ?? o.CreatedAt })
            .ToListAsync(ct);
        var completedIds = completed.Select(o => o.Id).ToList();
        var receiptSums = await db.CashTransactions.AsNoTracking()
            .Where(c => c.StoreId == storeId && c.IsActive && c.Deleted == null && c.Status != CashTransactionStatus.Cancelled
                        && (c.SourceType == CashSources.PosSale || c.SourceType == CashSources.PosCustomerReturn || c.SourceType == CashSources.PosCodReceipt)
                        && c.SourceId != null && completedIds.Contains(c.SourceId.Value))
            .GroupBy(c => c.SourceId!.Value)
            .Select(g => new { Id = g.Key, Sum = g.Sum(x => x.Type == CashTransactionType.Income ? x.Amount : -x.Amount) })
            .ToDictionaryAsync(x => x.Id, x => x.Sum, ct);
        // Thu nợ sau bán (phiếu «pos thu nợ kh») cũng là tiền của đơn. Trước đây chỉ khớp phiếu gắn đúng một đơn
        // (SaleOrderId) → mọi đơn được trừ nợ bằng phiếu thu chung nhiều đơn (SaleOrderId null) bị báo «thiếu phiếu thu».
        // (a) Sổ phân bổ phiếu → đơn (phiếu mới): đúng số trừ vào từng đơn.
        var allocated = PosDebtPaymentAlloc.AllocatedPaymentIds(db, storeId);
        var allocs = await PosDebtPaymentAlloc.Active(db, storeId)
            .Where(a => completedIds.Contains(a.OrderId))
            .ToListAsync(ct);
        // (b) Phiếu cũ gắn một đơn.
        var legacyDirect = await db.PosCustomerPayments.AsNoTracking()
            .Where(p => p.StoreId == storeId && p.Deleted == null && p.SaleOrderId != null
                        && completedIds.Contains(p.SaleOrderId.Value) && !allocated.Contains(p.Id))
            .Select(p => new { p.Id, OrderId = p.SaleOrderId!.Value })
            .ToListAsync(ct);
        var debtPayIds = allocs.Select(a => a.PaymentId).Concat(legacyDirect.Select(p => p.Id)).Distinct().ToList();
        var debtCash = debtPayIds.Count == 0
            ? new Dictionary<Guid, decimal>()
            : await db.CashTransactions.AsNoTracking()
                .Where(c => c.StoreId == storeId && c.IsActive && c.Deleted == null && c.Status != CashTransactionStatus.Cancelled
                            && c.SourceType == CashSources.PosCustomerPayment && c.SourceId != null && debtPayIds.Contains(c.SourceId.Value))
                .GroupBy(c => c.SourceId!.Value)
                .Select(g => new { Id = g.Key, Sum = g.Sum(x => x.Type == CashTransactionType.Income ? x.Amount : -x.Amount) })
                .ToDictionaryAsync(x => x.Id, x => x.Sum, ct);
        foreach (var a in allocs)
            if (debtCash.GetValueOrDefault(a.PaymentId) >= 0.5m)
                receiptSums[a.OrderId] = receiptSums.GetValueOrDefault(a.OrderId) + a.Amount;
        foreach (var p in legacyDirect)
            if (debtCash.TryGetValue(p.Id, out var amt))
                receiptSums[p.OrderId] = receiptSums.GetValueOrDefault(p.OrderId) + amt;
        var deposits = await db.PosResourceReservations.AsNoTracking()
            .Where(r => r.StoreId == storeId && r.DepositAppliedOrderId != null && completedIds.Contains(r.DepositAppliedOrderId.Value))
            .GroupBy(r => r.DepositAppliedOrderId!.Value)
            .Select(g => new { Id = g.Key, Sum = g.Sum(x => x.DepositPaid) })
            .ToDictionaryAsync(x => x.Id, x => x.Sum, ct);
        // (c) Phiếu cũ thu nợ chung nhiều đơn (không gắn đơn, chưa có sổ phân bổ): không biết đơn nào nhận bao nhiêu →
        // chia lại theo đúng cách lúc thu (đơn cũ trước, chỉ đơn bán trước lúc thu) cho các đơn đang thiếu của khách đó.
        decimal InCashOf(Guid id, decimal? codDirect) =>
            receiptSums.GetValueOrDefault(id) + deposits.GetValueOrDefault(id) + (codDirect ?? 0m);
        var shortCustomers = completed
            .Where(o => o.CustomerId != null && o.PaidAmount - InCashOf(o.Id, o.DeliveryCodDirectAmount) >= 1)
            .Select(o => o.CustomerId!.Value).Distinct().ToList();
        if (shortCustomers.Count > 0)
        {
            var legacyMulti = await db.PosCustomerPayments.AsNoTracking()
                .Where(p => p.StoreId == storeId && p.Deleted == null && p.SaleOrderId == null
                            && shortCustomers.Contains(p.CustomerId) && !allocated.Contains(p.Id))
                .Select(p => new { p.Id, p.CustomerId, p.PaidAt })
                .ToListAsync(ct);
            var multiIds = legacyMulti.Select(p => p.Id).ToList();
            var multiCash = multiIds.Count == 0
                ? new Dictionary<Guid, decimal>()
                : await db.CashTransactions.AsNoTracking()
                    .Where(c => c.StoreId == storeId && c.IsActive && c.Deleted == null && c.Status != CashTransactionStatus.Cancelled
                                && c.SourceType == CashSources.PosCustomerPayment && c.SourceId != null && multiIds.Contains(c.SourceId.Value))
                    .GroupBy(c => c.SourceId!.Value)
                    .Select(g => new { Id = g.Key, Sum = g.Sum(x => x.Type == CashTransactionType.Income ? x.Amount : -x.Amount) })
                    .ToDictionaryAsync(x => x.Id, x => x.Sum, ct);
            foreach (var byCustomer in legacyMulti.GroupBy(p => p.CustomerId))
            {
                var pool = byCustomer.OrderBy(p => p.PaidAt)
                    .Select(p => (p.PaidAt, Left: multiCash.GetValueOrDefault(p.Id)))
                    .Where(p => p.Left > 0).ToList();
                foreach (var o in completed.Where(x => x.CustomerId == byCustomer.Key).OrderBy(x => x.At))
                {
                    var need = o.PaidAmount - InCashOf(o.Id, o.DeliveryCodDirectAmount);
                    for (var i = 0; i < pool.Count && need >= 1; i++)
                    {
                        if (pool[i].PaidAt < o.At.AddMinutes(-1) || pool[i].Left <= 0) continue;
                        var take = Math.Min(need, pool[i].Left);
                        pool[i] = (pool[i].PaidAt, pool[i].Left - take);
                        receiptSums[o.Id] = receiptSums.GetValueOrDefault(o.Id) + take;
                        need -= take;
                    }
                }
            }
        }

        foreach (var o in completed)
        {
            // Cước khách trả thẳng hãng (đối soát COD) tính vào «đã trả» nhưng không có tiền về quỹ.
            var inCash = InCashOf(o.Id, o.DeliveryCodDirectAmount);
            var diff = o.PaidAmount - inCash;
            if (Math.Abs(diff) < 1) continue;
            issues.Add(new(diff > 0 ? "missing_receipt" : "extra_receipt",
                diff > 0
                    ? $"Đơn đã thu {o.PaidAmount:N0}đ nhưng sổ quỹ chỉ có {inCash:N0}đ (thiếu {diff:N0}đ)"
                    : $"Sổ quỹ ghi {inCash:N0}đ, nhiều hơn số đơn đã thu {o.PaidAmount:N0}đ (thừa {-diff:N0}đ)",
                null, null, Math.Abs(diff), CashSources.Label(CashSources.PosSale), o.OrderNo, o.At));
        }

        // 4. Phiếu nhân sự còn hiệu lực nhưng chứng từ gốc đã bị xóa.
        //    Trước đây hỏi CSDL một lần cho MỖI phiếu (kỳ dài vài nghìn phiếu lương → vài nghìn truy vấn); nay một truy
        //    vấn cho mỗi loại chứng từ.
        var hrCash = cash.Where(c => CashSources.IsHrmPayable(c.SourceType) || c.SourceType == CashSources.Payslip).ToList();
        var existingHr = new HashSet<(string?, Guid)>();
        foreach (var byType in hrCash.Where(c => c.SourceId != null).GroupBy(c => c.SourceType))
        {
            var ids = byType.Select(c => c.SourceId!.Value).Distinct().ToList();
            var found = byType.Key switch
            {
                CashSources.Payslip => await db.Payslips.Where(p => ids.Contains(p.Id)).Select(p => p.Id).ToListAsync(ct),
                CashSources.Advance => await db.AdvanceRequests.Where(a => ids.Contains(a.Id)).Select(a => a.Id).ToListAsync(ct),
                CashSources.Reward => await db.PaymentTransactions.Where(p => ids.Contains(p.Id)).Select(p => p.Id).ToListAsync(ct),
                CashSources.PenaltyTicket => await db.PenaltyTickets.Where(p => ids.Contains(p.Id)).Select(p => p.Id).ToListAsync(ct),
                CashSources.TripAdvance => await db.BusinessTripAdvanceClaims.Where(p => ids.Contains(p.Id)).Select(p => p.Id).ToListAsync(ct),
                _ => await db.BusinessTripSettlementClaims.Where(p => ids.Contains(p.Id)).Select(p => p.Id).ToListAsync(ct),
            };
            foreach (var f in found) existingHr.Add((byType.Key, f));
        }
        foreach (var c in hrCash)
        {
            var exists = c.SourceId is Guid sid && existingHr.Contains((c.SourceType, sid));
            if (!exists)
                issues.Add(new("source_missing", "Chứng từ nhân sự đã bị xóa nhưng phiếu thu / chi còn hiệu lực",
                    c.Id, c.TransactionCode, c.Amount, CashSources.Label(c.SourceType), null, c.TransactionDate));
        }

        // 5. Giao dịch loa MoMo tự xác nhận theo SỐ TIỀN (không theo mã đơn — loa không gửi mã). Đây là các khoản
        //    DỄ SAI nhất, phải đối soát tay: (a) khớp mềm theo số tiền → có thể nhầm đơn / nhầm khách;
        //    (b) ≥2 đơn cùng số tiền → chưa tự khớp; (c) không khớp đơn nào (thiếu/thừa tiền, đơn đã đóng tay);
        //    (d) nghi trùng (tran_id đã chặn ở webhook, nhưng cùng số tiền sát giờ vẫn cần để mắt).
        var momo = await db.PosTransferPaymentIntents.AsNoTracking()
            .Where(t => t.StoreId == storeId && t.Deleted == null
                        && t.Provider == PosPaymentNotifyProvider.Momo
                        && t.ConfirmedAt != null && t.ConfirmedAt >= from && t.ConfirmedAt < to)
            .Select(t => new { t.OrderNo, t.AmountExpected, t.TransferContent, t.ProviderTransactionCode,
                t.Status, t.ConfirmedAt })
            .ToListAsync(ct);
        const string loaLabel = "Loa MoMo";
        foreach (var t in momo)
        {
            // Đã rà tay + đánh dấu «Đã xử lý» ở báo cáo đối soát tiền về → không báo lại.
            if (TransferReview.Parse(t.TransferContent) != null) continue;
            var at = t.ConfirmedAt?.AddHours(7);
            if (MomoAutoConfirm.HasFlag(t.TransferContent, MomoAutoConfirm.FlagSoftMatched))
                issues.Add(new("momo_soft_match",
                    $"Loa MoMo tự khớp {t.AmountExpected:N0}đ theo SỐ TIỀN (không theo mã đơn) — kiểm tra đã ghi đúng đơn, đúng khách",
                    null, null, t.AmountExpected, loaLabel, t.OrderNo, at));
            else if (MomoAutoConfirm.HasFlag(t.TransferContent, MomoAutoConfirm.FlagDuplicate))
                issues.Add(new("momo_duplicate_amount",
                    $"Loa MoMo nhận {t.AmountExpected:N0}đ trùng số tiền với nhiều đơn — chưa tự khớp, thu ngân kiểm tra rồi thanh toán",
                    null, null, t.AmountExpected, loaLabel, t.OrderNo, at));
            else if (MomoAutoConfirm.HasFlag(t.TransferContent, MomoAutoConfirm.FlagNoMatch))
                issues.Add(new("momo_no_match",
                    $"Loa MoMo nhận {t.AmountExpected:N0}đ nhưng không khớp đơn nào (sai số tiền hoặc đơn đã đóng tay) — đối soát riêng",
                    null, null, t.AmountExpected, loaLabel, t.OrderNo, at));
        }
        // Nghi trùng: ≥2 giao dịch loa cùng số tiền trong vòng 10 phút (loa báo lặp / khách chuyển 2 lần).
        foreach (var g in momo.Where(m => m.ConfirmedAt != null)
                     .GroupBy(m => m.AmountExpected)
                     .Where(g => g.Count() >= 2))
        {
            var ordered = g.OrderBy(m => m.ConfirmedAt).ToList();
            for (var i = 1; i < ordered.Count; i++)
            {
                if ((ordered[i].ConfirmedAt!.Value - ordered[i - 1].ConfirmedAt!.Value).TotalMinutes > 10) continue;
                if (TransferReview.Parse(ordered[i].TransferContent) != null) continue; // đã rà tay
                issues.Add(new("momo_suspected_duplicate",
                    $"Nghi trùng: 2 giao dịch loa MoMo cùng {g.Key:N0}đ sát giờ ({ordered[i - 1].ProviderTransactionCode} / {ordered[i].ProviderTransactionCode})",
                    null, null, g.Key, loaLabel, null, ordered[i].ConfirmedAt?.AddHours(7)));
            }
        }

        return Ok(AppResponse<object>.Success(new
        {
            from = from.AddHours(7).Date,
            to = to.AddHours(7).Date.AddDays(-1),
            checkedVouchers = cash.Count,
            checkedOrders = completed.Count,
            issues = issues.OrderBy(i => i.Date).ToList(),
        }));
    }
}
