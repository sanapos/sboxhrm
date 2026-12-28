using ZKTecoADMS.Application.Interfaces;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Domain.Enums;

namespace ZKTecoADMS.Infrastructure.Services;

/// <summary>
/// Gửi thông báo khi tạo phiếu thu/chi tới chủ, giám đốc, kế toán và quản lý ĐÚNG chi nhánh của phiếu (có quyền xem Thu chi).
/// Trước đây báo mọi tài khoản có quyền tạo phiếu nên thu ngân và quản lý chi nhánh khác cũng thấy số tiền.
/// </summary>
public static class CashTransactionNotificationHelper
{
    static readonly string[] Roles =
        [nameof(Domain.Enums.Roles.Admin), nameof(Domain.Enums.Roles.Director), nameof(Domain.Enums.Roles.Accountant), nameof(Domain.Enums.Roles.Manager)];

    public static async Task NotifyOnCreatedAsync(
        ZKTecoDbContext context,
        ISystemNotificationService notificationService,
        CashTransaction transaction,
        Guid creatorUserId,
        Guid storeId,
        CancellationToken cancellationToken = default)
    {
        var targets = await NotifyRecipients.PickAsync(
            context, storeId, transaction.BranchId, Roles, new("CashTransaction"),
            ownerAnywhere: true, exclude: creatorUserId, ct: cancellationToken);
        if (targets.Count == 0) return;

        // Người tạo = fromUserId → formatter tự thêm tên vào body (trước đây message tự ghi tên + formatter lặp lại).
        var typeLabel = transaction.Type == CashTransactionType.Income ? "thu" : "chi";
        var description = transaction.Description?.Trim() ?? string.Empty;
        if (description.Length > 60) description = description[..60].TrimEnd() + "…";
        var branch = await NotifyRecipients.BranchLabelAsync(context, storeId, transaction.BranchId, cancellationToken);
        var body = string.Join(" · ", new[] { description, transaction.TransactionCode, branch }
            .Where(s => !string.IsNullOrWhiteSpace(s)));

        await notificationService.CreateAndSendToBranchAsync(
            transaction.BranchId,
            targets,
            NotificationType.Info,
            $"Phiếu {typeLabel} {CashTransactionLinkageHelper.Vnd(transaction.Amount)}",
            body,
            relatedEntityId: transaction.Id,
            relatedEntityType: "CashTransaction",
            fromUserId: creatorUserId,
            categoryCode: "transaction",
            storeId: storeId);
    }
}
