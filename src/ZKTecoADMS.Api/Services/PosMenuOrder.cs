using ZKTecoADMS.Domain.Entities;

namespace ZKTecoADMS.Api.Services;

/// <summary>
/// Thứ tự thực đơn: NHÓM trước (SortOrder nhóm → tên nhóm, món chưa có nhóm xuống cuối),
/// món trong nhóm sau (SortOrder món). SortOrder của món được đánh lại từ 0 ở TỪNG nhóm
/// (NextProductSortOrderAsync), nên xếp theo SortOrder suông thì món các nhóm xen nhau.
/// Giống thứ tự màn bán hàng (PosSalesController) — sửa một chỗ thì sửa cả hai.
/// </summary>
public static class PosMenuOrder
{
    public static IOrderedQueryable<PosProduct> OrderByMenu(this IQueryable<PosProduct> query) =>
        query
            .OrderBy(p => p.CategoryId == null)
            .ThenBy(p => p.Category!.SortOrder)
            .ThenBy(p => p.Category!.Name)
            .ThenBy(p => p.SortOrder);
}
