using Microsoft.EntityFrameworkCore;
using ZKTecoADMS.Application.Interfaces;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Domain.Enums;
using ZKTecoADMS.Infrastructure;
using ZKTecoADMS.Infrastructure.Services;

namespace ZKTecoADMS.Api.Controllers;

/// <summary>
/// Thẻ kho theo chi nhánh: phạm vi xem (chi nhánh chọn / chi nhánh được phép) và tồn chạy của một chi nhánh.
/// Dòng thẻ kho chưa gắn chi nhánh (BranchId null) tính là của trụ sở — cùng quy ước với các báo cáo khác.
/// </summary>
internal static class PosStockLedgerBranch
{
    private const decimal Eps = 0.0001m;

    /// <summary>Quá số dòng này thì không dựng tồn chạy (trang rất sâu của cả cửa hàng) — hiện tồn toàn cửa hàng.</summary>
    private const int MaxWalkRows = 20000;

    /// <summary>
    /// Dòng thẻ kho hiển thị. Dòng trả hàng của phiếu trả đã hủy bị tắt nhưng dòng bù «Hủy trả hàng» (xuất) vẫn hiện →
    /// thẻ kho phải giữ cả dòng trả gốc, nếu không cộng dồn bị trừ 2 lần.
    /// </summary>
    public static IQueryable<PosStockTransaction> Visible(IQueryable<PosStockTransaction> q, Guid storeId) =>
        q.Where(t => t.StoreId == storeId && t.Deleted == null
                     && (t.IsActive || t.TransactionType == PosStockTransactionType.Return));

    /// <param name="UsesBranches">Cửa hàng đã tạo chi nhánh.</param>
    /// <param name="Hq">Trụ sở (dòng BranchId null thuộc trụ sở).</param>
    /// <param name="Single">Đang xem đúng một chi nhánh.</param>
    /// <param name="Allowed">Chi nhánh người dùng được xem (null = tất cả).</param>
    public sealed record Scope(bool UsesBranches, Guid Hq, Guid? Single, IReadOnlyCollection<Guid>? Allowed);

    /// <summary>
    /// ?branchId=: "all" = mọi chi nhánh được phép; mã chi nhánh = đúng chi nhánh đó (phải được phép xem);
    /// bỏ trống = theo chi nhánh đang xem của app (header X-Branch-Id) như các báo cáo khác.
    /// </summary>
    public static (Scope? scope, string? error) Resolve(IBranchContext? ctx, string? branchId)
    {
        if (ctx is not { StoreUsesBranches: true }) return (new Scope(false, Guid.Empty, null, null), null);
        var hq = ctx.HeadquarterBranchId ?? Guid.Empty;
        var allowed = ctx.AllowedBranchIds;
        var raw = branchId?.Trim();
        if (string.Equals(raw, "all", StringComparison.OrdinalIgnoreCase))
            return (new Scope(true, hq, OnlyOne(allowed), allowed), null);
        if (!string.IsNullOrEmpty(raw))
        {
            if (!Guid.TryParse(raw, out var g)) return (null, "Mã chi nhánh không hợp lệ");
            if (!ctx.CanAccess(g)) return (null, "Tài khoản không được xem thẻ kho của chi nhánh này");
            return (new Scope(true, hq, g, allowed), null);
        }
        return (new Scope(true, hq, ctx.FilterBranchId ?? OnlyOne(allowed), allowed), null);
    }

    private static Guid? OnlyOne(IReadOnlyCollection<Guid>? allowed) => allowed is { Count: 1 } ? allowed.First() : null;

    public static IQueryable<PosStockTransaction> Apply(IQueryable<PosStockTransaction> q, Scope s)
    {
        if (!s.UsesBranches) return q;
        var hq = s.Hq;
        if (s.Single is Guid b) return q.Where(t => (t.BranchId ?? hq) == b);
        if (s.Allowed is { } allowed)
        {
            var list = allowed.ToList();
            return q.Where(t => list.Contains(t.BranchId ?? hq));
        }
        return q;
    }

    /// <summary>
    /// Tồn chạy của MỘT chi nhánh sau từng dòng trên trang: neo vào tồn chi nhánh hiện tại rồi trừ ngược các dòng mới
    /// hơn. Chỉ trả kết quả khi đáng tin: với mọi (hàng, biến thể) trên trang, tổng toàn bộ thẻ kho của chi nhánh phải
    /// bằng tồn chi nhánh hiện tại (thẻ kho đủ từ đầu) — dữ liệu cũ thiếu dòng thì trả null để màn hình hiện
    /// tồn toàn cửa hàng kèm nhãn, không đoán.
    /// </summary>
    /// <param name="branchQuery">Dòng hiển thị của chi nhánh (đã lọc hàng / biến thể), KHÔNG lọc ngày.</param>
    /// <param name="page">Các dòng cần số tồn — theo đúng thứ tự CreatedAt giảm dần, Id giảm dần.</param>
    public static async Task<Dictionary<Guid, decimal>?> RunningBalanceAsync(
        ZKTecoDbContext db, Guid storeId, Guid branchId, Guid hq,
        IQueryable<PosStockTransaction> branchQuery,
        IReadOnlyCollection<(Guid Id, Guid ProductId, Guid? VariantId, DateTime CreatedAt)> page)
    {
        if (page.Count == 0) return [];
        var productIds = page.Select(r => r.ProductId).Distinct().ToList();

        // Biến thể chỉ-đơn-vị dùng chung tồn hàng cha (thẻ kho ghi theo đơn vị cơ bản) → khóa (hàng, null).
        var unitOnly = (await db.PosProductVariants.AsNoTracking()
                .Where(v => v.StoreId == storeId && productIds.Contains(v.ProductId))
                .Select(v => new { v.Id, v.AttributeJson })
                .ToListAsync())
            .Where(v => PosVariantStockHelper.IsUnitOnlyVariant(v.AttributeJson))
            .Select(v => v.Id)
            .ToHashSet();
        (Guid, Guid?) Key(Guid p, Guid? v) => (p, v is Guid g && unitOnly.Contains(g) ? null : v);
        var keys = page.Select(r => Key(r.ProductId, r.VariantId)).ToHashSet();

        var now = await BranchStockService.GetBranchQtyAsync(db, storeId, branchId, hq == Guid.Empty ? null : hq, productIds);
        var sums = await branchQuery.Where(t => productIds.Contains(t.ProductId))
            .GroupBy(t => new { t.ProductId, t.VariantId })
            .Select(g => new { g.Key.ProductId, g.Key.VariantId, Qty = g.Sum(x => x.QtyChange) })
            .ToListAsync();
        var total = new Dictionary<(Guid, Guid?), decimal>();
        foreach (var s in sums)
        {
            var k = Key(s.ProductId, s.VariantId);
            total[k] = total.GetValueOrDefault(k) + s.Qty;
        }
        if (keys.Any(k => Math.Abs(total.GetValueOrDefault(k) - now.GetValueOrDefault(k)) > Eps)) return null;

        var oldest = page.Min(r => r.CreatedAt);
        var newer = branchQuery.Where(t => productIds.Contains(t.ProductId) && t.CreatedAt >= oldest);
        if (await newer.CountAsync() > MaxWalkRows) return null;
        var walk = await newer
            .OrderByDescending(t => t.CreatedAt).ThenByDescending(t => t.Id)
            .Select(t => new { t.Id, t.ProductId, t.VariantId, t.QtyChange })
            .ToListAsync();

        var balance = keys.ToDictionary(k => k, k => now.GetValueOrDefault(k));
        var wanted = page.Select(r => r.Id).ToHashSet();
        var result = new Dictionary<Guid, decimal>();
        foreach (var t in walk)
        {
            var k = Key(t.ProductId, t.VariantId);
            if (!balance.TryGetValue(k, out var b)) continue;
            if (wanted.Contains(t.Id)) result[t.Id] = b;
            balance[k] = b - t.QtyChange;
        }
        return result.Count == wanted.Count ? result : null;
    }
}
