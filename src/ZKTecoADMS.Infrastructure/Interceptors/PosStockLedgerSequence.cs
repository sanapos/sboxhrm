using Microsoft.EntityFrameworkCore;
using ZKTecoADMS.Domain.Entities;

namespace ZKTecoADMS.Infrastructure.Interceptors;

/// <summary>
/// Thẻ kho ghi cùng một lần lưu: cột «tồn cuối» phải nối tiếp nhau khi đọc từ trên xuống.
/// <para>Một dòng bán / xuất / hủy nhập lấy hàng từ nhiều lô ghi nhiều dòng thẻ kho mà dòng nào cũng mang tồn SAU CÙNG
/// (tồn 7, bán 4 lấy 2 lô → hai dòng đều ghi 3 thay vì 5 rồi 3). Dòng «Cập nhật giá vốn» (SL 0) ghi trước dòng xuất
/// nhưng mang tồn sau xuất. Cả lô dòng cùng thời điểm nên màn thẻ kho xếp theo mã ngẫu nhiên.</para>
/// Ở đây chia lại tồn cuối cho nhóm cùng chứng từ và đánh thời điểm tăng dần (1 micro giây) theo đúng thứ tự.
/// Không đổi số lượng, giá vốn hay tồn kho.
/// </summary>
public static class PosStockLedgerSequence
{
    public static void Apply(DbContext context, DateTime now)
    {
        var added = context.ChangeTracker.Entries<PosStockTransaction>()
            .Where(e => e.State == EntityState.Added)
            .Select(e => e.Entity)
            .ToList();
        if (added.Count < 2) return;
        foreach (var product in added.GroupBy(t => (t.StoreId, t.ProductId)))
        {
            var rows = Arrange(product.ToList());
            for (var i = 0; i < rows.Count; i++)
                rows[i].CreatedAt = now.AddTicks(i * TimeSpan.TicksPerMicrosecond);
        }
    }

    /// <summary>Thứ tự đọc đúng của các dòng CÙNG một hàng (theo thứ tự đã ghi) và chia lại «tồn cuối».</summary>
    public static List<PosStockTransaction> Arrange(List<PosStockTransaction> rows)
    {
        // Nhóm dòng liền nhau của cùng chứng từ mà CÙNG mang một tồn cuối = một lần xuất / nhập chia nhiều lô.
        for (var start = 0; start < rows.Count;)
        {
            var end = start;
            while (end + 1 < rows.Count && SameMovement(rows[start], rows[end + 1])) end++;
            for (var i = end - 1; i >= start; i--)
                rows[i].QtyAfter = rows[i + 1].QtyAfter - rows[i + 1].QtyChange;
            start = end + 1;
        }

        // Dòng đổi giá vốn đi ngay sau dòng xuất / nhập có cùng tồn cuối.
        var costs = rows.Where(r => r.QtyChange == 0).ToList();
        if (costs.Count == 0 || costs.Count == rows.Count) return rows;
        var result = new List<PosStockTransaction>(rows.Count);
        foreach (var r in rows)
        {
            if (r.QtyChange == 0) continue;
            result.Add(r);
            foreach (var c in costs.Where(c => c.QtyAfter == r.QtyAfter).ToList())
            {
                result.Add(c);
                costs.Remove(c);
            }
        }
        // Không khớp dòng nào (đổi giá vốn riêng) → giữ ở đầu như thứ tự ghi.
        result.InsertRange(0, costs);
        return result;
    }

    /// <summary>Hai dòng có thay đổi thật thì không thể cùng tồn cuối — trừ khi là một lần xuất chia nhiều lô.</summary>
    private static bool SameMovement(PosStockTransaction a, PosStockTransaction b) =>
        a.QtyChange != 0 && b.QtyChange != 0
        && a.QtyAfter == b.QtyAfter
        && a.VariantId == b.VariantId
        && a.TransactionType == b.TransactionType
        && a.ReferenceNo == b.ReferenceNo;
}
