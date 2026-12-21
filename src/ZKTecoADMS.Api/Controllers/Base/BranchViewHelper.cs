using Microsoft.EntityFrameworkCore;
using ZKTecoADMS.Infrastructure;

namespace ZKTecoADMS.Api.Controllers.Base;

/// <summary>
/// Phạm vi chi nhánh khi XEM dữ liệu nhân sự: chi nhánh đang chọn (kèm chi nhánh con) hoặc các chi nhánh được phép.
/// Null = không lọc (cửa hàng chưa dùng chi nhánh / đang xem tất cả).
/// Nhân viên chưa gán chi nhánh được tính thuộc trụ sở.
/// </summary>
public static class BranchViewHelper
{
    public static async Task<HashSet<Guid>?> ViewBranchIdsAsync(HttpContext http, ZKTecoDbContext db, Guid storeId)
    {
        var ctx = http.BranchContext();
        if (ctx == null || !ctx.StoreUsesBranches) return null;
        // Không chọn chi nhánh: đúng tập được phép (middleware đã gồm chi nhánh con theo «Gồm chi nhánh con» của quyền).
        // Trước đây mở rộng thêm mọi chi nhánh con → thấy cả chi nhánh con quyền không cho.
        if (ctx.FilterBranchId is not Guid f)
            return ctx.AllowedBranchIds == null ? null : new HashSet<Guid>(ctx.AllowedBranchIds);
        var branches = await db.Branches.AsNoTracking().Where(b => b.StoreId == storeId && b.Deleted == null)
            .Select(b => new { b.Id, b.ParentBranchId }).ToListAsync();
        var set = new HashSet<Guid> { f };
        var queue = new Queue<Guid>(set);
        while (queue.Count > 0)
        {
            var cur = queue.Dequeue();
            foreach (var c in branches.Where(b => b.ParentBranchId == cur))
                if (set.Add(c.Id)) queue.Enqueue(c.Id);
        }
        // Chi nhánh đang chọn kèm con — nhưng chỉ phần nằm trong phạm vi được phép.
        if (ctx.AllowedBranchIds != null) set.IntersectWith(ctx.AllowedBranchIds);
        return set;
    }

    /// <summary>Nhân viên có thuộc phạm vi xem không (null branch = trụ sở).</summary>
    public static bool InView(HashSet<Guid>? view, Guid? employeeBranchId, Guid? headquarterId) =>
        view == null || view.Contains(employeeBranchId ?? headquarterId ?? Guid.Empty);
}
