using Microsoft.EntityFrameworkCore;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Domain.Enums;
using ZKTecoADMS.Infrastructure;

namespace ZKTecoADMS.Api.Services;

/// <summary>
/// Số khách CÒN phải trả cho một đơn nháp — một chỗ tính chung cho hóa đơn / QR trên trang khách, lệnh chờ chuyển khoản
/// và lúc tiền về. Trước đây mỗi nơi một kiểu: trang khách cộng VAT nhưng bỏ phụ thu, voucher, điểm và cọc; lúc tiền về
/// thì so với tổng đơn không VAT → loa đọc «khách chuyển DƯ» đúng bằng tiền thuế, đơn có phụ thu thì không bao giờ tự
/// chốt, bàn có cọc thì khách bị đòi đủ tiền.
/// </summary>
public static class PosDraftPayableHelper
{
    public readonly record struct Result(decimal Due, decimal Payable, decimal Vat, decimal VatMissing, decimal AlreadyPaid);

    /// <param name="order">Đơn đã nạp kèm Lines.</param>
    public static async Task<Result> ComputeAsync(
        ZKTecoDbContext db, Guid storeId, PosSaleOrder order, CancellationToken ct = default)
    {
        var sell = await db.PosStoreSellSettings.AsNoTracking()
            .Where(s => s.StoreId == storeId && s.Deleted == null)
            .Select(s => s.ExtraJson)
            .FirstOrDefaultAsync(ct);
        // Nháp lưu VAT 0 (app chỉ gửi VAT lúc thanh toán) → bổ sung theo thiết lập thuế màn bán, cùng quy tắc lúc chốt.
        var vatMissing = order.Status == PosSaleOrderStatus.Draft
            ? await PosDraftVatHelper.ComputeMissingAsync(db, storeId, order, sell, ct)
            : 0m;
        // PayableTotal = tổng sau giảm giá / voucher / điểm + VAT + phụ thu + phí giao.
        var payable = order.PayableTotal + vatMissing;
        // Đã trả trước (cọc lịch đặt áp vào đơn) → QR chỉ đòi phần còn lại. Nháp lưu từ app có PaidAmount 0 nên đọc cả
        // khoản cọc đã áp.
        var already = Math.Max(Math.Max(0m, order.PaidAmount), await AppliedDepositAsync(db, order.Id, ct));
        return new Result(Math.Max(0m, payable - already), payable,
            Math.Max(0m, order.VatAmount) + vatMissing, vatMissing, already);
    }

    public static async Task<decimal> AppliedDepositAsync(ZKTecoDbContext db, Guid orderId, CancellationToken ct = default) =>
        await db.PosResourceReservations.AsNoTracking()
            .Where(x => x.DepositAppliedOrderId == orderId && x.DepositStatus == PosReservationDepositStatus.Applied)
            .SumAsync(x => (decimal?)x.DepositPaid, ct) ?? 0m;
}
