using ZKTecoADMS.Domain.Entities.Base;
using Microsoft.EntityFrameworkCore.ChangeTracking;
using Microsoft.EntityFrameworkCore.Diagnostics;
using Microsoft.EntityFrameworkCore;

namespace ZKTecoADMS.Infrastructure.Interceptors;

public class AuditableEntityInterceptor : SaveChangesInterceptor
{
    public override InterceptionResult<int> SavingChanges(DbContextEventData eventData, InterceptionResult<int> result)
    {
        UpdateEntities(eventData.Context);
        return base.SavingChanges(eventData, result);
    }

    public override ValueTask<InterceptionResult<int>> SavingChangesAsync(DbContextEventData eventData, InterceptionResult<int> result, CancellationToken cancellationToken = default)
    {
        UpdateEntities(eventData.Context);
        return base.SavingChangesAsync(eventData, result, cancellationToken);
    }

    public static void UpdateEntities(DbContext? context)
    {
        if (context == null) return;

        // Các dòng thêm trong một lần lưu cách nhau 1 micro giây theo thứ tự thêm (cơ sở dữ liệu chỉ giữ tới micro giây) —
        // CreatedAt là căn cứ xếp dòng phiếu / đơn khi mở lại, xem DocLineOrder.
        var now = DateTime.UtcNow;
        var added = 0;
        foreach (var entry in context.ChangeTracker.Entries<AuditableEntity<Guid>>())
        {
            switch (entry.State)
            {
                case EntityState.Added:
                    if (string.IsNullOrEmpty(entry.Entity.CreatedBy))
                        entry.Entity.CreatedBy = "API";
                    entry.Entity.CreatedAt = now.AddTicks(added++ * TimeSpan.TicksPerMicrosecond);
                    entry.Entity.LastModified = DateTime.UtcNow;
                    if (string.IsNullOrEmpty(entry.Entity.LastModifiedBy))
                        entry.Entity.LastModifiedBy = entry.Entity.CreatedBy;
                    break;
                case EntityState.Modified:
                    entry.Entity.LastModified = DateTime.UtcNow; // khớp nhánh Added (UtcNow)
                    if (string.IsNullOrEmpty(entry.Entity.LastModifiedBy))
                        entry.Entity.LastModifiedBy = "API";
                    break;
                case EntityState.Deleted:
                    entry.Entity.Deleted = DateTime.UtcNow;
                    entry.Entity.DeletedBy = "API";
                    break;
            }
        }
        // Thẻ kho nhiều dòng trong một lần lưu: thứ tự và cột «tồn cuối» nối tiếp nhau.
        PosStockLedgerSequence.Apply(context, DateTime.UtcNow);
    }
}

public static class Extensions
{
    public static bool HasChangedOwnedEntities(this EntityEntry entry) =>
        entry.References.Any(r =>
            r.TargetEntry != null &&
            r.TargetEntry.Metadata.IsOwned() &&
            (r.TargetEntry.State == EntityState.Added || r.TargetEntry.State == EntityState.Modified));
}