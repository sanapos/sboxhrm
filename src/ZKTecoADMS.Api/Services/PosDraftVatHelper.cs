using Microsoft.EntityFrameworkCore;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Infrastructure;

namespace ZKTecoADMS.Api.Services;

/// <summary>
/// Đơn nháp lưu VAT = 0 (app chỉ gửi VAT lúc thanh toán ở màn bán). Hoàn tất nháp ở nơi khác — tiền về qua Tingee /
/// cổng thanh toán, nút «Hoàn thành» ở danh sách đơn — trước đây giữ VAT 0: đơn ghi thiếu thuế, hóa đơn điện tử tự
/// phát hành thiếu thuế, khách chuyển đủ tiền có thuế thì đơn «thu dư». Tính lại theo đúng quy tắc thuế màn bán
/// (thiết lập «sellTax» của cửa hàng, giống BuildSaleAsync) khi đơn chưa có VAT.
/// </summary>
public static class PosDraftVatHelper
{
    public static async Task ApplyIfMissingAsync(
        ZKTecoDbContext db, Guid storeId, PosSaleOrder order, string? sellExtraJson, CancellationToken ct = default)
    {
        var vat = await ComputeMissingAsync(db, storeId, order, sellExtraJson, ct);
        if (vat > 0) order.VatAmount = vat;
    }

    /// <summary>VAT còn thiếu của đơn (0 nếu đơn đã có VAT / cửa hàng để giá đã gồm thuế / không tính được).</summary>
    public static async Task<decimal> ComputeMissingAsync(
        ZKTecoDbContext db, Guid storeId, PosSaleOrder order, string? sellExtraJson, CancellationToken ct = default)
    {
        if (order.VatAmount > 0) return 0;
        var tax = QrOrderTaxHelper.Resolve(sellExtraJson, null);
        var mode = (tax.Mode ?? "included").Trim().ToLowerInvariant();
        if (mode is not ("order_total" or "added" or "per_item" or "peritem")) return 0;
        // Thuế trên tổng đơn: thu ngân đã chọn «Không VAT» / thuế suất riêng cho đơn → theo lựa chọn đó. Trước đây
        // hoàn tất từ danh sách đơn cộng thuế cửa hàng: tạm tính 100.000 «Không VAT» thành 108.000, đơn ghi nợ 8.000.
        if (mode is "order_total" or "added")
        {
            if (order.OrderVatExempt) return 0;
            if (order.OrderVatRate is { } r) tax = tax with { VatRate = r };
        }
        var lines = order.Lines?.Where(l => l.Deleted == null).ToList() ?? [];
        if (lines.Count == 0) return 0;
        var pids = lines.Select(l => l.ProductId).Distinct().ToList();
        var productTax = await db.PosProducts.AsNoTracking()
            .Where(p => p.StoreId == storeId && pids.Contains(p.Id))
            .ToDictionaryAsync(p => p.Id, p => (Rate: p.VatRate, Exempt: p.VatExempt), ct);
        // Giảm giá đơn / voucher / điểm chia theo tỷ lệ từng dòng (như PosSellTax trên app).
        var gross = lines.Sum(l => l.LineTotal);
        var ratio = gross > 0 ? Math.Min(1m, Math.Max(0m, order.Total) / gross) : 1m;
        var taxLines = lines.Select(l =>
        {
            productTax.TryGetValue(l.ProductId, out var pt);
            return (l.LineTotal * ratio, pt.Rate, pt.Exempt);
        }).ToList();
        var (vat, _) = QrOrderTaxHelper.Compute(tax, order.Total, taxLines);
        return Math.Max(0, vat);
    }
}
