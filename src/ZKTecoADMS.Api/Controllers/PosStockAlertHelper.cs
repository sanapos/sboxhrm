using Microsoft.EntityFrameworkCore;
using ZKTecoADMS.Api.Controllers.Base;
using ZKTecoADMS.Application.Interfaces;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Domain.Enums;
using ZKTecoADMS.Infrastructure;

namespace ZKTecoADMS.Api.Controllers;

/// <summary>
/// Một định nghĩa chung cho cảnh báo kho (Tổng quan, báo cáo, thông báo hằng ngày):
/// tồn thấp = còn hàng nhưng ≤ tồn tối thiểu; hết hàng = tồn ≤ 0;
/// lô sắp hết hạn = còn ≤ «số ngày cảnh báo» của từng hàng; lô hết hạn = HSD trước hôm nay (giờ VN).
/// </summary>
internal static class PosStockAlertHelper
{
    public static bool IsLowStock(decimal onHand, decimal minStock) =>
        minStock > 0 && onHand > 0 && onHand <= minStock;

    /// <summary>
    /// Mặt hàng có tồn của chính nó. Món chế biến theo định lượng bán ra trừ nguyên liệu, tồn món luôn 0 → không phải
    /// «hết hàng» (quán có 60 món định lượng trước đây luôn báo 60 mặt hàng đã hết). Topping tắt quản lý tồn cũng vậy.
    /// </summary>
    public static IQueryable<PosProduct> WithOwnStock(ZKTecoDbContext db, IQueryable<PosProduct> q) =>
        q.Where(p => (p.ProductType == PosProductType.Goods || p.ProductType == PosProductType.Material
                      || (p.ProductType == PosProductType.Topping && p.ToppingTrackStock)
                      || (p.ProductType == PosProductType.Combo && p.ComboTrackStock))
                     && !db.PosProductRecipeLines.Any(r => r.ParentProductId == p.Id && r.Deleted == null
                                                           && r.VariantId == null && r.UnitId == null));

    /// <summary>«Hàng đã hết» — cùng một bộ lọc cho Tổng quan và màn Hàng hóa, để bấm số nào ra đúng danh sách đó.</summary>
    public static IQueryable<PosProduct> OutOfStock(ZKTecoDbContext db, IQueryable<PosProduct> q) =>
        WithOwnStock(db, q).Where(p => p.OnHandQty <= 0);

    /// <summary>«Dưới tồn tối thiểu» (còn hàng) — cùng nghĩa <see cref="IsLowStock"/>.</summary>
    public static IQueryable<PosProduct> LowStock(ZKTecoDbContext db, IQueryable<PosProduct> q) =>
        WithOwnStock(db, q).Where(p => p.MinStockQty > 0 && p.OnHandQty > 0 && p.OnHandQty <= p.MinStockQty);

    public sealed record ExpiryLot(Guid LotId, Guid ProductId, string ProductName, string? LotNo,
        DateTime ExpiryDate, decimal QtyOnHand, int DaysLeft, bool Expired, Guid? BranchId = null);

    /// <summary>Lô còn tồn đã hết hạn hoặc trong ngưỡng cảnh báo (theo ExpiryWarningDays của hàng).</summary>
    public static async Task<List<ExpiryLot>> ExpiryLotsAsync(ZKTecoDbContext db, Guid storeId, CancellationToken ct = default,
        IBranchContext? branch = null)
    {
        var today = PosStockLotHelper.ExpiryCutoffUtc();
        // Ngưỡng tối đa 365 ngày để giới hạn số dòng đọc; lọc chính xác theo từng hàng ở dưới.
        var horizon = today.AddDays(365);
        var rows = await db.PosStockLots.AsNoTracking().ApplyBranchScope(branch)
            .Where(l => l.StoreId == storeId && l.Deleted == null && l.IsActive &&
                        l.Status == PosStockLotStatus.Active && l.QtyOnHand > 0 &&
                        l.ExpiryDate != null && l.ExpiryDate <= horizon &&
                        // Lô của hàng đã xóa không có trong báo cáo hạn dùng → không đếm.
                        l.Product != null && l.Product.Deleted == null)
            .Select(l => new
            {
                l.Id, l.ProductId, l.LotNo, l.QtyOnHand, l.BranchId, Expiry = l.ExpiryDate!.Value,
                Name = l.Product != null ? l.Product.Name : "",
                Warn = l.Product != null ? l.Product.ExpiryWarningDays : 30,
            })
            .ToListAsync(ct);
        return rows
            .Select(r => (r, days: (r.Expiry.Date - today.Date).Days))
            .Where(x => x.days < 0 || x.days <= PosReportsController.ExpiryWarnDays(x.r.Warn))
            .OrderBy(x => x.r.Expiry)
            .Select(x => new ExpiryLot(x.r.Id, x.r.ProductId, x.r.Name, x.r.LotNo, x.r.Expiry,
                x.r.QtyOnHand, x.days, x.days < 0, x.r.BranchId))
            .ToList();
    }
}
