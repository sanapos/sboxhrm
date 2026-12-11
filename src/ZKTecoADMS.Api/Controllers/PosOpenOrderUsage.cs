using System.Linq.Expressions;
using Microsoft.EntityFrameworkCore;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Domain.Enums;
using ZKTecoADMS.Infrastructure;

namespace ZKTecoADMS.Api.Controllers;

/// <summary>
/// Chặn xóa danh mục (hàng hóa, biến thể, đơn vị tính, bảng giá) khi còn nằm trên đơn CHƯA thanh toán
/// (phòng / bàn đang mở, đơn tạm).
///
/// Lỗi thật (karaoke, 11/12/2026): xóa hàng «DỊCH VỤ (NAM)» lúc món còn trên 2 phòng → máy bán không dựng
/// được món (giỏ trống «Thiếu món trên giỏ»), lưu / thanh toán báo «Hàng hóa không hợp lệ», 300.000đ mắc kẹt.
/// Cùng kiểu: xóa biến thể → lưu đơn lỗi; xóa ĐVT (thùng 24) → trừ kho như 1 đơn vị cơ bản; xóa bảng giá →
/// mọi lần lưu bàn đang dùng báo «Bảng giá không hợp lệ».
/// </summary>
internal static class PosOpenOrderUsage
{
    /// <summary>
    /// Câu báo nếu có đơn chưa thanh toán khớp <paramref name="match"/>; null = không vướng, xóa được.
    /// <paramref name="what"/>: «Hàng», «Biến thể «Size L»»…; <paramref name="advice"/>: cách xử lý thay thế.
    /// </summary>
    public static async Task<string?> BlockMessageAsync(
        ZKTecoDbContext db, Guid storeId, Expression<Func<PosSaleOrder, bool>> match, string what, string? advice = null)
    {
        var rows = await db.PosSaleOrders.AsNoTracking()
            .Where(o => o.StoreId == storeId && o.Deleted == null && o.Status == PosSaleOrderStatus.Draft)
            .Where(match)
            .OrderByDescending(o => o.UpdatedAt ?? o.CreatedAt)
            .Select(o => new
            {
                o.Id,
                Room = o.ServiceResource != null ? o.ServiceResource.Name : null,
                o.OrderNo,
            })
            .Take(50)
            .ToListAsync();
        if (rows.Count == 0) return null;

        var where = rows
            .Select(x => !string.IsNullOrWhiteSpace(x.Room) ? x.Room!
                : string.IsNullOrWhiteSpace(x.OrderNo) ? "đơn tạm" : x.OrderNo)
            .Distinct()
            .ToList();
        var list = string.Join(", ", where.Take(3)) + (where.Count > 3 ? $" và {where.Count - 3} đơn khác" : "");
        var count = rows.Count >= 50 ? "nhiều" : rows.Count.ToString();
        return $"{what} đang có trên {count} đơn chưa thanh toán ({list}). "
               + "Thanh toán hoặc bỏ món khỏi các đơn đó trước"
               + (string.IsNullOrWhiteSpace(advice) ? "." : $" — {advice}.");
    }
}
