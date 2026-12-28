using Microsoft.EntityFrameworkCore;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Domain.Enums;
using ZKTecoADMS.Infrastructure;

namespace ZKTecoADMS.Api.Services.PaymentGateway;

public interface IPosNotificationCreditService
{
    Task<PosStoreNotificationCredit> GetOrCreateAsync(Guid storeId, CancellationToken ct = default);
    Task<NotificationCreditBalanceDto> GetBalanceAsync(Guid storeId, CancellationToken ct = default);
    Task<(bool ok, int balanceAfter, string? error)> TryConsumeOneAsync(
        Guid storeId,
        PosPaymentNotifyProvider provider,
        string providerTransactionCode,
        Guid? referenceId,
        string? note,
        CancellationToken ct = default);
    Task GrantAsync(
        Guid storeId,
        int creditCount,
        PosNotificationCreditLedgerSource source,
        Guid? referenceId,
        string? note,
        string? createdBy,
        CancellationToken ct = default);
}

public sealed class PosNotificationCreditService(ZKTecoDbContext db) : IPosNotificationCreditService
{
    public async Task<PosStoreNotificationCredit> GetOrCreateAsync(Guid storeId, CancellationToken ct = default)
    {
        var row = await db.PosStoreNotificationCredits.AsTracking()
            .FirstOrDefaultAsync(x => x.StoreId == storeId && x.Deleted == null, ct);
        if (row != null) return row;

        row = new PosStoreNotificationCredit
        {
            Id = Guid.NewGuid(),
            StoreId = storeId,
            RemainingCount = 0,
            TotalGranted = 0,
            TotalConsumed = 0,
            IsActive = true,
            CreatedBy = "system",
        };
        db.PosStoreNotificationCredits.Add(row);
        await db.SaveChangesAsync(ct);
        return row;
    }

    public async Task<NotificationCreditBalanceDto> GetBalanceAsync(Guid storeId, CancellationToken ct = default)
    {
        var row = await GetOrCreateAsync(storeId, ct);
        return new NotificationCreditBalanceDto(row.RemainingCount, row.TotalGranted, row.TotalConsumed);
    }

    public async Task<(bool ok, int balanceAfter, string? error)> TryConsumeOneAsync(
        Guid storeId,
        PosPaymentNotifyProvider provider,
        string providerTransactionCode,
        Guid? referenceId,
        string? note,
        CancellationToken ct = default)
    {
        if (string.IsNullOrWhiteSpace(providerTransactionCode))
            return (false, 0, "Thiếu mã giao dịch");

        var credit = await GetOrCreateAsync(storeId, ct);
        await using var tx = await LockAndReloadAsync(credit, ct);
        var dup = await db.PosNotificationCreditLedgers.AsNoTracking()
            // Theo cửa hàng: mã giao dịch có thể trùng giữa các cửa hàng / cổng — trước đây cửa hàng thứ hai trùng mã được
            // báo miễn phí, không ghi sổ trừ lượt.
            .AnyAsync(x => x.ProviderTransactionCode == providerTransactionCode && x.StoreId == storeId
                && x.Deleted == null, ct);
        if (dup)
            return (true, credit.RemainingCount, null); // idempotent

        if (credit.RemainingCount <= 0)
            return (false, credit.RemainingCount, "Hết lượt thông báo chuyển khoản — vui lòng mua thêm gói");

        credit.RemainingCount -= 1;
        credit.TotalConsumed += 1;
        credit.UpdatedAt = DateTime.UtcNow;

        db.PosNotificationCreditLedgers.Add(new PosNotificationCreditLedger
        {
            Id = Guid.NewGuid(),
            StoreId = storeId,
            Delta = -1,
            BalanceAfter = credit.RemainingCount,
            Source = PosNotificationCreditLedgerSource.WebhookConsume,
            ReferenceId = referenceId,
            ProviderTransactionCode = providerTransactionCode,
            Provider = provider,
            Note = note,
            IsActive = true,
            CreatedBy = "webhook",
        });
        await db.SaveChangesAsync(ct);
        if (tx != null) await tx.CommitAsync(ct);
        return (true, credit.RemainingCount, null);
    }

    /// <summary>
    /// Giữ khóa số dư của cửa hàng rồi đọc lại số dư: dòng <paramref name="credit"/> có thể đã nạp trước khi yêu cầu khác
    /// cộng / trừ xong. Nơi gọi đang có giao dịch → trả null, khóa theo giao dịch đó.
    /// </summary>
    async Task<Microsoft.EntityFrameworkCore.Storage.IDbContextTransaction?> LockAndReloadAsync(
        PosStoreNotificationCredit credit, CancellationToken ct)
    {
        var tx = await PosStoreLock.BeginAsync(db, credit.StoreId, PosStoreLock.NotifyCredit, ct);
        await db.Entry(credit).ReloadAsync(ct);
        return tx;
    }

    public async Task GrantAsync(
        Guid storeId,
        int creditCount,
        PosNotificationCreditLedgerSource source,
        Guid? referenceId,
        string? note,
        string? createdBy,
        CancellationToken ct = default)
    {
        if (creditCount <= 0) return;
        var credit = await GetOrCreateAsync(storeId, ct);
        await using var tx = await LockAndReloadAsync(credit, ct);
        credit.RemainingCount += creditCount;
        credit.TotalGranted += creditCount;
        credit.UpdatedAt = DateTime.UtcNow;
        credit.UpdatedBy = createdBy;

        db.PosNotificationCreditLedgers.Add(new PosNotificationCreditLedger
        {
            Id = Guid.NewGuid(),
            StoreId = storeId,
            Delta = creditCount,
            BalanceAfter = credit.RemainingCount,
            Source = source,
            ReferenceId = referenceId,
            Note = note,
            IsActive = true,
            CreatedBy = createdBy ?? "system",
        });
        await db.SaveChangesAsync(ct);
        if (tx != null) await tx.CommitAsync(ct);
    }
}
