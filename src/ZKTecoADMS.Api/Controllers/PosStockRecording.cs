using Microsoft.EntityFrameworkCore;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Domain.Enums;
using ZKTecoADMS.Infrastructure;
using ZKTecoADMS.Infrastructure.Services;

namespace ZKTecoADMS.Api.Controllers;

/// <summary>Ghi biến động tồn kho khi sửa trực tiếp số lượng (form hàng hóa / sửa nhanh).</summary>
internal static class PosStockRecording
{
    /// <summary>
    /// Thẻ kho điều chỉnh tồn (mã DC) khi sửa tay số tồn. Ghi kèm giá vốn để dòng có giá trị: giá trị dòng = |SL| × giá vốn
    /// (cùng quy ước dòng kiểm kê), báo cáo KQKD tính −SL × giá vốn (giảm = chi phí, tăng = trừ lại).
    /// <paramref name="unitCost"/> null → lấy giá vốn của hàng / biến thể đang được DbContext theo dõi.
    /// </summary>
    public static void RecordAdjustIfChanged(
        ZKTecoDbContext db,
        Guid storeId,
        Guid productId,
        Guid? variantId,
        decimal oldQty,
        decimal newQty,
        string? createdBy,
        string? note = null,
        decimal? unitCost = null)
    {
        if (oldQty == newQty) return;

        var cost = unitCost ?? TrackedCost(db, productId, variantId);
        var change = newQty - oldQty;
        db.PosStockTransactions.Add(new PosStockTransaction
        {
            Id = Guid.NewGuid(),
            StoreId = storeId,
            ProductId = productId,
            VariantId = variantId,
            TransactionType = PosStockTransactionType.Adjust,
            QtyChange = change,
            QtyAfter = newQty,
            UnitCost = cost,
            LineAmount = cost.HasValue ? Math.Abs(change) * cost.Value : null,
            ReferenceNo = PosStockDocumentNo.NewAdjust(),
            Note = note?.Trim() ?? "Cập nhật tồn từ sửa hàng hóa",
            IsActive = true,
            CreatedBy = createdBy,
        });
    }

    /// <summary>Ghi thẻ kho khi đổi giá vốn (SL = 0, kiểu KiotViet CP…).</summary>
    public static void RecordCostChangeIfChanged(
        ZKTecoDbContext db,
        Guid storeId,
        Guid productId,
        Guid? variantId,
        decimal qtyAfter,
        decimal oldCost,
        decimal newCost,
        string? createdBy,
        Guid? branchId = null)
    {
        if (oldCost == newCost) return;

        db.PosStockTransactions.Add(new PosStockTransaction
        {
            Id = Guid.NewGuid(),
            StoreId = storeId,
            ProductId = productId,
            VariantId = variantId,
            TransactionType = PosStockTransactionType.Adjust,
            QtyChange = 0,
            QtyAfter = qtyAfter,
            ReferenceNo = PosStockDocumentNo.NewCostUpdate(),
            Note = $"Cập nhật giá vốn: {oldCost:N0} → {newCost:N0}",
            // Chi nhánh của chứng từ gây đổi giá (null → chi nhánh đang chọn như trước).
            BranchId = branchId,
            IsActive = true,
            CreatedBy = createdBy,
        });
    }

    /// <summary>
    /// Tồn đầu kỳ (tạo hàng / biến thể / nhập Excel có tồn): thẻ kho điều chỉnh mã TDK, giá trị theo giá vốn.
    /// Không ghi khi SL = 0. Chi nhánh để trống → interceptor gán chi nhánh đang thao tác (cùng chi nhánh nhận tồn).
    /// </summary>
    public static PosStockTransaction? RecordOpening(
        ZKTecoDbContext db,
        Guid storeId,
        Guid productId,
        Guid? variantId,
        decimal qty,
        decimal unitCost,
        string? createdBy,
        string note = "Tồn đầu kỳ khi tạo hàng hóa",
        decimal? qtyAfter = null)
    {
        if (qty == 0) return null;
        var tx = new PosStockTransaction
        {
            Id = Guid.NewGuid(),
            StoreId = storeId,
            ProductId = productId,
            VariantId = variantId,
            TransactionType = PosStockTransactionType.Adjust,
            QtyChange = qty,
            QtyAfter = qtyAfter ?? qty,
            UnitCost = unitCost,
            LineAmount = Math.Abs(qty) * unitCost,
            ReferenceNo = PosStockDocumentNo.NewOpening(),
            Note = note,
            IsActive = true,
            CreatedBy = createdBy,
        };
        db.PosStockTransactions.Add(tx);
        return tx;
    }

    /// <summary>
    /// Ghi một thay đổi tồn (cả số lượng của hàng / biến thể) tách theo chi nhánh đang giữ hàng: mỗi chi nhánh (không phải
    /// trụ sở) một dòng theo số tồn đã lưu của chi nhánh đó, phần còn lại ở trụ sở. Interceptor tồn chi nhánh thấy các dòng
    /// ở nhiều chi nhánh cộng đúng bằng chênh lệch tồn → trừ / cộng tồn từng chi nhánh tương ứng (xóa / bật lại biến thể,
    /// đổi loại hàng không quản lý tồn). Cửa hàng chưa dùng chi nhánh → một dòng.
    /// <paramref name="change"/> âm = rời kho (chi nhánh i: −tồn i), dương = quay lại (chi nhánh i: +tồn i).
    /// </summary>
    public static async Task<List<PosStockTransaction>> RecordSplitByBranchAsync(
        ZKTecoDbContext db,
        Guid storeId,
        Guid productId,
        Guid? variantId,
        decimal change,
        decimal qtyAfter,
        decimal unitCost,
        string note,
        string? createdBy,
        string? referenceNo = null,
        CancellationToken ct = default)
    {
        var result = new List<PosStockTransaction>();
        if (change == 0) return result;
        var refNo = referenceNo ?? PosStockDocumentNo.NewAdjust();

        PosStockTransaction Row(Guid? branchId, decimal qty)
        {
            var tx = new PosStockTransaction
            {
                Id = Guid.NewGuid(),
                StoreId = storeId,
                BranchId = branchId,
                ProductId = productId,
                VariantId = variantId,
                TransactionType = PosStockTransactionType.Adjust,
                QtyChange = qty,
                QtyAfter = qtyAfter,
                UnitCost = unitCost,
                LineAmount = Math.Abs(qty) * unitCost,
                ReferenceNo = refNo,
                Note = note,
                IsActive = true,
                CreatedBy = createdBy,
            };
            db.PosStockTransactions.Add(tx);
            result.Add(tx);
            return tx;
        }

        var branches = await BranchStockService.GetStoreBranchesAsync(db, storeId, ct);
        var hq = BranchStockService.ResolveHeadquarter(branches);
        if (hq == null)
        {
            Row(null, change);
            return result;
        }

        var ids = branches.Select(b => b.Id).ToHashSet();
        var held = await db.PosBranchStocks.AsNoTracking()
            .Where(s => s.StoreId == storeId && s.ProductId == productId && s.VariantId == variantId &&
                        s.BranchId != hq.Value && s.Qty != 0)
            .GroupBy(s => s.BranchId)
            .Select(g => new { BranchId = g.Key, Qty = g.Sum(x => x.Qty) })
            .ToListAsync(ct);
        var sign = change < 0 ? -1m : 1m;
        decimal placed = 0;
        foreach (var h in held.Where(h => ids.Contains(h.BranchId) && h.Qty != 0).OrderBy(h => h.BranchId))
        {
            var qty = sign * h.Qty;
            Row(h.BranchId, qty);
            placed += qty;
        }
        if (change - placed != 0) Row(hq.Value, change - placed);
        return result;
    }

    /// <summary>Giá vốn của biến thể (có giá riêng) hoặc hàng đang được DbContext theo dõi; không thấy → null.</summary>
    private static decimal? TrackedCost(ZKTecoDbContext db, Guid productId, Guid? variantId)
    {
        if (variantId is Guid vid)
        {
            var v = db.ChangeTracker.Entries<PosProductVariant>().FirstOrDefault(e => e.Entity.Id == vid)?.Entity;
            if (v != null && !PosVariantStockHelper.IsUnitOnlyVariant(v.AttributeJson) && v.CostPrice > 0)
                return v.CostPrice;
        }
        return db.ChangeTracker.Entries<PosProduct>().FirstOrDefault(e => e.Entity.Id == productId)?.Entity.CostPrice;
    }

    /// <summary>Giá vốn dùng cho thẻ kho của biến thể: giá riêng của biến thể (nếu có) hoặc giá vốn hàng.</summary>
    public static decimal VariantCost(PosProduct product, PosProductVariant? variant) =>
        variant != null && !PosVariantStockHelper.IsUnitOnlyVariant(variant.AttributeJson) && variant.CostPrice > 0
            ? variant.CostPrice
            : product.CostPrice;

    /// <summary>
    /// Hàng chuyển sang loại không quản lý tồn (dịch vụ, combo không theo dõi tồn) — NormalizeByProductType đưa tồn về 0.
    /// Ghi thẻ kho xuất hết số tồn đó («Đổi loại hàng — không quản lý tồn»), tách theo chi nhánh đang giữ hàng để tồn chi
    /// nhánh cũng về 0. Hàng có biến thể (size / màu giữ tồn riêng): mỗi biến thể một dòng và tồn biến thể về 0.
    /// Gọi trước SaveChanges, sau khi NormalizeByProductType đã chạy trên <paramref name="product"/> (đang theo dõi).
    /// </summary>
    public static async Task RecordStopTrackingAsync(
        ZKTecoDbContext db, Guid storeId, PosProduct product, decimal qtyBefore, string? createdBy,
        CancellationToken ct = default)
    {
        if (product.OnHandQty == qtyBefore) return;
        const string note = "Đổi loại hàng — không quản lý tồn";
        var refNo = PosStockDocumentNo.NewAdjust();
        decimal explained = 0;

        var variants = await db.PosProductVariants.AsTracking()
            .Where(v => v.ProductId == product.Id && v.StoreId == storeId && v.Deleted == null && v.IsActive)
            .ToListAsync(ct);
        foreach (var v in variants.Where(v => !PosVariantStockHelper.IsUnitOnlyVariant(v.AttributeJson) && v.OnHandQty != 0))
        {
            var qty = v.OnHandQty;
            await RecordSplitByBranchAsync(db, storeId, product.Id, v.Id, -qty, 0, VariantCost(product, v),
                $"{note} (biến thể «{v.Name}»)", createdBy, refNo, ct);
            v.OnHandQty = 0;
            v.UpdatedAt = DateTime.UtcNow;
            v.UpdatedBy = createdBy;
            explained += -qty;
        }

        var rest = product.OnHandQty - qtyBefore - explained;
        if (rest != 0)
            await RecordSplitByBranchAsync(db, storeId, product.Id, null, rest, product.OnHandQty, product.CostPrice,
                note, createdBy, refNo, ct);
    }
}
