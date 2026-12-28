using Microsoft.AspNetCore.Mvc;
using Microsoft.EntityFrameworkCore;
using ZKTecoADMS.Api.Authorization;
using ZKTecoADMS.Application.Constants;
using ZKTecoADMS.Application.Models;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Domain.Enums;
using ZKTecoADMS.Infrastructure.Services;

namespace ZKTecoADMS.Api.Controllers;

public partial class PosCustomersController
{
    public record CancelCustomerPaymentDto(string? Reason);

    /// <summary>
    /// Hủy phiếu thu nợ khách (nhập sai số tiền, thu nhầm khách…). Trước đây không có cách hủy: phiếu quỹ tự động bị
    /// chặn xóa, «Điều chỉnh công nợ» chỉ sửa số nợ — phiếu thu vẫn còn, «đã trả» của các đơn vẫn cộng → sổ quỹ và
    /// công nợ lệch nhau mãi. Nay: phiếu thu nợ đánh dấu đã hủy; phiếu quỹ trong ngày / ca chưa đóng bị hủy, của ngày /
    /// ca đã chốt thì giữ và lập phiếu chi trả lại; trừ lại «đã trả» đúng từng đơn đã được trừ nợ; cộng lại nợ khách.
    /// Quyền: như «Điều chỉnh công nợ» (PosDebtAdjust · Sửa).
    /// </summary>
    [HttpPost("{id:guid}/payments/{paymentId:guid}/cancel")]
    [StoreWriteQueue]
    [RequireModulePermission("PosDebtAdjust", ModulePermissionAction.Edit)]
    public async Task<ActionResult<AppResponse<object>>> CancelPayment(
        Guid id, Guid paymentId, [FromBody] CancelCustomerPaymentDto? dto)
    {
        var storeId = RequiredStoreId;
        var reason = dto?.Reason?.Trim();
        if (string.IsNullOrEmpty(reason))
            return BadRequest(AppResponse<object>.Fail("Nhập lý do hủy phiếu thu nợ"));

        for (var attempt = 0; ; attempt++)
        {
            await using var tx = await dbContext.Database.BeginTransactionAsync(System.Data.IsolationLevel.RepeatableRead);
            try
            {
                var customer = await dbContext.PosCustomers.AsTracking()
                    .FirstOrDefaultAsync(c => c.Id == id && c.StoreId == storeId && c.Deleted == null);
                if (customer == null)
                    return NotFound(AppResponse<object>.Fail("Không tìm thấy khách hàng"));
                var pay = await dbContext.PosCustomerPayments.AsTracking()
                    .FirstOrDefaultAsync(p => p.Id == paymentId && p.StoreId == storeId && p.CustomerId == id
                                              && p.Deleted == null);
                if (pay == null)
                    return NotFound(AppResponse<object>.Fail("Không tìm thấy phiếu thu nợ hoặc phiếu đã hủy"));

                var (allocs, allocErr) = await PaymentAllocationsAsync(storeId, pay);
                if (allocErr != null)
                {
                    await tx.RollbackAsync();
                    return BadRequest(AppResponse<object>.Fail(allocErr));
                }

                // Khóa các đơn được trừ nợ: hủy / trả hàng đơn đó cùng lúc sẽ chờ (hoặc lỗi tuần tự → thử lại).
                var orderIds = allocs.Select(a => a.OrderId).Distinct().ToList();
                await PosFloorOpGuard.LockOrderRowsAsync(dbContext, orderIds.Select(x => (Guid?)x));
                var orders = orderIds.Count == 0
                    ? new Dictionary<Guid, PosSaleOrder>()
                    : await dbContext.PosSaleOrders.AsTracking().IgnoreQueryFilters()
                        .Where(o => o.StoreId == storeId && orderIds.Contains(o.Id))
                        .ToDictionaryAsync(o => o.Id);
                foreach (var g in allocs.GroupBy(a => a.OrderId))
                {
                    var amount = g.Sum(a => a.Amount);
                    if (!orders.TryGetValue(g.Key, out var o) || o.Deleted != null || o.Status == PosSaleOrderStatus.Cancelled)
                    {
                        await tx.RollbackAsync();
                        return BadRequest(AppResponse<object>.Fail(
                            $"Đơn {o?.OrderNo ?? ""} được trừ nợ bằng phiếu này đã hủy / xóa — không hủy tự động được, dùng «Điều chỉnh công nợ»"));
                    }
                    if (o.PaidAmount + 0.5m < amount)
                    {
                        await tx.RollbackAsync();
                        return BadRequest(AppResponse<object>.Fail(
                            $"Đơn {o.OrderNo} đã hoàn tiền / trả hàng sau khi thu nợ (đã trả {o.PaidAmount:N0}đ < {amount:N0}đ của phiếu) — không hủy tự động được, dùng «Điều chỉnh công nợ»"));
                    }
                }

                var now = DateTime.UtcNow;
                var by = CurrentUserEmail;
                var touched = new List<object>();
                foreach (var g in allocs.GroupBy(a => a.OrderId))
                {
                    var o = orders[g.Key];
                    var amount = g.Sum(a => a.Amount);
                    o.PaidAmount = Math.Max(0, o.PaidAmount - amount);
                    o.UpdatedAt = now;
                    o.UpdatedBy = by;
                    touched.Add(new { orderId = o.Id, orderNo = o.OrderNo, amount, paidAmount = o.PaidAmount });
                }

                // Lúc thu đã trừ đúng số tiền phiếu khỏi nợ (thu không được vượt nợ) → cộng lại đúng số đó.
                var before = customer.CurrentDebt;
                customer.CurrentDebt += pay.Amount;
                customer.UpdatedAt = now;
                customer.UpdatedBy = by;
                PosDebtLedger.Add(dbContext, storeId, PosDebtLedger.Customer, customer.Id, before, customer.CurrentDebt,
                    "Adjust", pay.Id, pay.PaymentNo, $"Hủy phiếu thu nợ {pay.PaymentNo}: {reason}", now, by,
                    branchId: orderIds.Count > 0 ? orders[orderIds[0]].BranchId : null);

                pay.Deleted = now;
                pay.DeletedBy = by;
                pay.IsActive = false;
                pay.UpdatedAt = now;
                pay.UpdatedBy = by;
                var cancelNote = $"Đã hủy: {reason}";
                pay.Note = string.IsNullOrWhiteSpace(pay.Note) ? cancelNote : $"{pay.Note} · {cancelNote}";
                if (pay.Note.Length > 500) pay.Note = pay.Note[..500];

                await PosFinanceSyncHelper.ReverseCustomerPaymentAsync(dbContext, pay, CurrentUserId, reason);
                await dbContext.SaveChangesAsync();
                await tx.CommitAsync();
                return Ok(AppResponse<object>.Success(new
                {
                    paymentId = pay.Id,
                    paymentNo = pay.PaymentNo,
                    amount = pay.Amount,
                    currentDebt = customer.CurrentDebt,
                    orders = touched,
                }));
            }
            catch (Exception ex) when (attempt < 3 && IsDebtWriteConflict(ex))
            {
                await tx.RollbackAsync();
                dbContext.ChangeTracker.Clear();
            }
        }
    }

    /// <summary>
    /// Đơn nào được phiếu thu nợ trừ bao nhiêu: sổ phân bổ (phiếu mới); phiếu cũ: đơn gắn trên phiếu, hoặc danh sách
    /// «Trừ nợ đơn: …» trong ghi chú (đơn cuối danh sách được trừ sau cùng → hoàn tác ngược lại). Ghi chú bị cắt
    /// (&gt; 20 đơn / &gt; 500 ký tự) → không biết đủ đơn → báo lỗi, không đoán.
    /// </summary>
    async Task<(List<(Guid OrderId, decimal Amount)> Allocs, string? Error)> PaymentAllocationsAsync(
        Guid storeId, PosCustomerPayment pay)
    {
        var rows = await dbContext.PosDebtLedgerEntries.AsNoTracking()
            .Where(e => e.StoreId == storeId && e.PartyType == PosDebtPaymentAlloc.PartyType && e.DocId == pay.Id)
            .Select(e => new { e.PartyId, Amount = -e.Delta })
            .ToListAsync();
        if (rows.Count > 0)
            return (rows.Where(r => r.Amount > 0).Select(r => (r.PartyId, r.Amount)).ToList(), null);

        if (pay.SaleOrderId is Guid oid)
        {
            var paid = await dbContext.PosSaleOrders.AsNoTracking().IgnoreQueryFilters()
                .Where(o => o.Id == oid && o.StoreId == storeId)
                .Select(o => (decimal?)o.PaidAmount)
                .FirstOrDefaultAsync();
            if (paid == null) return ([], "Không tìm thấy đơn của phiếu thu nợ");
            var take = Math.Min(pay.Amount, paid.Value);
            return (take > 0 ? [(oid, take)] : [], null);
        }

        // Thu nợ chung không trừ đơn nào (nợ đầu kỳ) → chỉ cộng lại công nợ.
        if (pay.Note == null || !pay.Note.Contains("Trừ nợ đơn:", StringComparison.Ordinal))
            return ([], null);
        var nos = PosDebtPaymentAlloc.ParseLegacyOrderNos(pay.Note);
        if (nos == null)
            return ([], $"Phiếu thu {pay.PaymentNo} (trước khi có sổ phân bổ) trả nợ cho nhiều đơn nhưng không lưu đủ danh sách đơn — không hủy tự động được, dùng «Điều chỉnh công nợ»");
        var orders = await dbContext.PosSaleOrders.AsNoTracking()
            .Where(o => o.StoreId == storeId && o.CustomerId == pay.CustomerId && o.Deleted == null && nos.Contains(o.OrderNo))
            .Select(o => new { o.Id, o.OrderNo, o.PaidAmount })
            .ToListAsync();
        var result = new List<(Guid, decimal)>();
        var left = pay.Amount;
        foreach (var no in Enumerable.Reverse(nos))
        {
            if (left <= 0) break;
            var o = orders.FirstOrDefault(x => x.OrderNo == no);
            if (o == null) continue;
            var take = Math.Min(left, o.PaidAmount);
            if (take <= 0) continue;
            result.Add((o.Id, take));
            left -= take;
        }
        return (result, null);
    }
}
