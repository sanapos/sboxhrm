using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Domain.Enums;

namespace ZKTecoADMS.Application.Interfaces;

/// <summary>
/// Interface for sending real-time system notifications via SignalR
/// </summary>
public interface ISystemNotificationService
{
    /// <summary>
    /// Send a notification to a specific user
    /// </summary>
    Task SendToUserAsync(Guid userId, Notification notification);
    
    /// <summary>
    /// Send a notification to multiple users
    /// </summary>
    Task SendToUsersAsync(IEnumerable<Guid> userIds, Notification notification);
    
    /// <summary>
    /// Send a notification to all connected clients
    /// </summary>
    Task SendToAllAsync(Notification notification);
    
    /// <summary>
    /// Tạo và gửi thông báo cho một người. <paramref name="targetUserId"/> null = việc chung của cửa hàng: gửi cho chủ, giám đốc,
    /// quản lý (mỗi người một bản ghi riêng); không có cửa hàng thì gửi quản trị hệ thống.
    /// </summary>
    Task CreateAndSendAsync(
        Guid? targetUserId,
        NotificationType type,
        string title,
        string message,
        string? relatedUrl = null,
        Guid? relatedEntityId = null,
        string? relatedEntityType = null,
        Guid? fromUserId = null,
        string? categoryCode = null,
        Guid? storeId = null);

    /// <summary>
    /// Create and send a notification to multiple users in batch
    /// </summary>
    Task CreateAndSendToUsersAsync(
        IEnumerable<Guid> targetUserIds,
        NotificationType type,
        string title,
        string message,
        string? relatedUrl = null,
        Guid? relatedEntityId = null,
        string? relatedEntityType = null,
        Guid? fromUserId = null,
        string? categoryCode = null,
        Guid? storeId = null,
        Guid? batchId = null);

    /// <summary>
    /// Như <see cref="CreateAndSendToUsersAsync"/> nhưng ghi rõ việc thuộc chi nhánh nào, để áp đúng thiết lập bật / tắt theo
    /// chi nhánh của chủ (null = lấy chi nhánh của từng người nhận).
    /// </summary>
    Task CreateAndSendToBranchAsync(
        Guid? branchId,
        IEnumerable<Guid> targetUserIds,
        NotificationType type,
        string title,
        string message,
        string? relatedUrl = null,
        Guid? relatedEntityId = null,
        string? relatedEntityType = null,
        Guid? fromUserId = null,
        string? categoryCode = null,
        Guid? storeId = null) =>
        CreateAndSendToUsersAsync(targetUserIds, type, title, message, relatedUrl, relatedEntityId, relatedEntityType,
            fromUserId, categoryCode, storeId);

    /// <summary>
    /// Gửi thông báo tới mọi tài khoản đang hoạt động trong cửa hàng (vd. thực đơn suất ăn).
    /// Mỗi NV nhận bản ghi riêng (TargetUserId) để hiện trong lịch sử thông báo.
    /// </summary>
    Task CreateAndSendToStoreEmployeesAsync(
        Guid storeId,
        NotificationType type,
        string title,
        string message,
        string? relatedUrl = null,
        Guid? relatedEntityId = null,
        string? relatedEntityType = null,
        Guid? fromUserId = null,
        string? categoryCode = null);

    /// <summary>
    /// Nhân viên chưa có tài khoản app (không nhận được thông báo trong app): gửi qua Zalo bot của cửa hàng nếu nhân viên
    /// đã liên kết Zalo theo hồ sơ (bảng mã liên kết). Nhân viên có tài khoản bị bỏ qua — gửi họ bằng CreateAndSend*.
    /// </summary>
    Task NotifyEmployeesWithoutAccountAsync(
        Guid storeId,
        IEnumerable<Guid> employeeIds,
        string title,
        string message,
        string? categoryCode) => Task.CompletedTask;
}
