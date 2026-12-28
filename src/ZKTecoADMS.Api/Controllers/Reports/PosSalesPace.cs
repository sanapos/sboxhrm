using Microsoft.EntityFrameworkCore;
using ZKTecoADMS.Domain.Entities;

namespace ZKTecoADMS.Api.Controllers.Reports;

/// <summary>
/// Tốc độ bán / dùng mỗi ngày chỉ chia cho số ngày hàng CÓ MẶT trong kho. Chia cả kỳ 30 ngày thì hàng mới về hôm nay,
/// bán ngay 7 trong 48 cái, vẫn bị báo «đủ bán 176 ngày — bán chậm»; nguyên liệu mới dùng thì báo còn đủ lâu gấp nhiều lần.
/// </summary>
public static class PosSalesPace
{
    /// <summary>Ít hơn chừng này ngày thì chưa đủ để nói nhanh / chậm: chia tối thiểu 7 ngày và không xếp «bán chậm».</summary>
    public const int MinDays = 7;

    /// <summary>Số ngày hàng có mặt trong kỳ [from, to) — mọi mốc cùng một múi giờ.</summary>
    public static int DaysOnShelf(DateTime from, DateTime to, DateTime? firstAvailable)
    {
        var start = firstAvailable is { } f && f > from ? f : from;
        return Math.Max(1, (int)Math.Ceiling((to - start).TotalDays));
    }

    public static int DivideBy(int periodDays, int daysOnShelf) => Math.Min(periodDays, Math.Max(MinDays, daysOnShelf));

    /// <summary>
    /// Lần đầu hàng vào kho (UTC) theo thẻ kho <paramref name="tx"/> đã lọc cửa hàng / chi nhánh. Thẻ kho mở đầu bằng một
    /// lần xuất = tồn có từ trước khi ghi thẻ → không có trong kết quả, dùng ngày tạo hàng.
    /// </summary>
    public static async Task<Dictionary<Guid, DateTime>> FirstInAsync(IQueryable<PosStockTransaction> tx, CancellationToken ct = default) =>
        (await tx.GroupBy(t => t.ProductId)
            .Select(g => new
            {
                g.Key,
                First = g.Min(x => x.CreatedAt),
                FirstIn = g.Where(x => x.QtyChange > 0).Min(x => (DateTime?)x.CreatedAt),
            })
            .ToListAsync(ct))
        .Where(x => x.FirstIn == x.First)
        .ToDictionary(x => x.Key, x => x.First);
}
