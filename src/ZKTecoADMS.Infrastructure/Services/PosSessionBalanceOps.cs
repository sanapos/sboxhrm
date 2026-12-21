using Microsoft.EntityFrameworkCore;
using ZKTecoADMS.Domain.Entities;

namespace ZKTecoADMS.Infrastructure.Services;

/// <summary>Trừ buổi trên gói buổi / thẻ tập an toàn khi nhiều máy cùng trừ.</summary>
public static class PosSessionBalanceOps
{
    /// <summary>
    /// Trừ <paramref name="sessions"/> buổi bằng một câu UPDATE có điều kiện «còn đủ buổi». Trước đây đọc số còn → trừ
    /// trong bộ nhớ → ghi đè: bấm đúp hoặc quầy trừ cùng lúc khách quét máy ra 2 dòng trừ buổi mà số còn chỉ giảm 1, gói
    /// còn 1 buổi thì cả hai lệnh đều qua. Trả số buổi còn sau khi trừ, null = không đủ buổi (máy khác vừa trừ).
    /// Cập nhật <paramref name="balance"/> trong bộ nhớ mà không để SaveChanges ghi đè lại số buổi.
    /// </summary>
    public static async Task<int?> TryTakeAsync(ZKTecoDbContext db, PosCustomerSessionBalance balance, int sessions, string? actor)
    {
        var now = DateTime.UtcNow;
        var took = await db.PosCustomerSessionBalances
            .Where(b => b.Id == balance.Id && b.Deleted == null && b.RemainingSessions >= sessions)
            .ExecuteUpdateAsync(s => s
                .SetProperty(b => b.RemainingSessions, b => b.RemainingSessions - sessions)
                .SetProperty(b => b.UpdatedAt, now)
                .SetProperty(b => b.UpdatedBy, actor));
        if (took == 0) return null;
        var after = await db.PosCustomerSessionBalances.AsNoTracking()
            .Where(b => b.Id == balance.Id).Select(b => b.RemainingSessions).FirstAsync();
        var entry = db.Entry(balance);
        balance.RemainingSessions = after;
        balance.UpdatedAt = now;
        balance.UpdatedBy = actor;
        if (entry.State != EntityState.Detached)
        {
            foreach (var name in new[] { nameof(PosCustomerSessionBalance.RemainingSessions),
                         nameof(PosCustomerSessionBalance.UpdatedAt), nameof(PosCustomerSessionBalance.UpdatedBy) })
            {
                var p = entry.Property(name);
                p.OriginalValue = p.CurrentValue;
                p.IsModified = false;
            }
        }
        return after;
    }
}
