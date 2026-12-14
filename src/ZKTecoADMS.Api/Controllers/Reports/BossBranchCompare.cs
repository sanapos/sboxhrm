namespace ZKTecoADMS.Api.Controllers.Reports;

/// <summary>
/// SBOX BOSS — thẻ «So sánh chi nhánh hôm nay» trên Tổng quan khi xem «Tất cả chi nhánh»: doanh thu, số đơn, lãi gộp
/// và % so với cùng giờ hôm qua của từng chi nhánh, xếp theo doanh thu. Đơn chưa gắn chi nhánh tính cho trụ sở (giống
/// <see cref="Base.BranchScopeExtensions"/>). Hàm thuần để kiểm thử không cần CSDL.
/// </summary>
public static class BossBranchCompare
{
    /// <summary>Một đơn đã chốt: <see cref="OrderId"/> để tra giá vốn (đơn hôm qua không cần, để Guid.Empty).</summary>
    public sealed record Sale(Guid OrderId, Guid? BranchId, decimal Total);

    public sealed record Row(
        Guid BranchId, string Name, decimal Revenue, int OrderCount, decimal GrossProfit,
        decimal YesterdaySameTime, decimal? DeltaPct, decimal Share);

    public static List<Row> Build(
        IReadOnlyList<(Guid Id, string Name)> branches,
        Guid? headquarterId,
        IReadOnlyCollection<Sale> today,
        IReadOnlyCollection<Sale> yesterdaySameTime,
        IReadOnlyDictionary<Guid, decimal> cogsByOrder)
    {
        var hq = headquarterId ?? Guid.Empty;
        Guid Key(Guid? b) => b ?? hq;
        var todayBy = today.GroupBy(x => Key(x.BranchId)).ToDictionary(g => g.Key, g => g.ToList());
        var yBy = yesterdaySameTime.GroupBy(x => Key(x.BranchId)).ToDictionary(g => g.Key, g => g.Sum(x => x.Total));
        var totalRevenue = today.Sum(x => x.Total);

        return branches
            .Select(b =>
            {
                var rows = todayBy.GetValueOrDefault(b.Id) ?? [];
                var revenue = rows.Sum(x => x.Total);
                var cogs = rows.Sum(x => cogsByOrder.GetValueOrDefault(x.OrderId));
                var y = yBy.GetValueOrDefault(b.Id);
                return new Row(
                    b.Id, b.Name, revenue, rows.Count, revenue - cogs, y,
                    y > 0 ? Math.Round((revenue - y) / y * 100, 1) : null,
                    totalRevenue > 0 ? Math.Round(revenue / totalRevenue * 100, 1) : 0);
            })
            .OrderByDescending(r => r.Revenue)
            .ThenBy(r => r.Name)
            .ToList();
    }
}
