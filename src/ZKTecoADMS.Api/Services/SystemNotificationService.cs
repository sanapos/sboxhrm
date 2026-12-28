using Microsoft.AspNetCore.SignalR;
using Microsoft.EntityFrameworkCore;
using ZKTecoADMS.Api.Hubs;
using ZKTecoADMS.Application.Constants;
using ZKTecoADMS.Application.Notifications;
using ZKTecoADMS.Application.Interfaces;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Domain.Enums;
using ZKTecoADMS.Domain.Repositories;
using ZKTecoADMS.Infrastructure;
using ZKTecoADMS.Infrastructure.Helpers;
using ZKTecoADMS.Infrastructure.Services;
using ZKTecoADMS.Infrastructure.Services.Push;

namespace ZKTecoADMS.Api.Services;

/// <summary>
/// Service for sending real-time system notifications via SignalR
/// </summary>
public class SystemNotificationService : ISystemNotificationService
{
    private readonly IHubContext<AttendanceHub> _hubContext;
    private readonly ILogger<SystemNotificationService> _logger;
    private readonly IRepository<Notification> _notificationRepository;
    private readonly ZKTecoDbContext _dbContext;
    private readonly IPushNotificationService _push;
    private readonly IZaloBotOutbox? _zalo;
    private readonly IServiceScopeFactory? _scopeFactory;

    public SystemNotificationService(
        IHubContext<AttendanceHub> hubContext,
        ILogger<SystemNotificationService> logger,
        IRepository<Notification> notificationRepository,
        ZKTecoDbContext dbContext,
        IPushNotificationService push,
        IZaloBotOutbox? zalo = null,
        IServiceScopeFactory? scopeFactory = null)
    {
        _hubContext = hubContext;
        _logger = logger;
        _notificationRepository = notificationRepository;
        _dbContext = dbContext;
        _push = push;
        _zalo = zalo;
        _scopeFactory = scopeFactory;
    }

    public async Task SendToUserAsync(Guid userId, Notification notification)
    {
        var display = await BuildPushDisplayAsync(notification);
        try
        {
            var dto = NotificationDtoMapper.ToSignalRPayload(notification, display);
            await _hubContext.Clients.Group($"user_{userId}").SendAsync("NewNotification", dto);
            _logger.LogInformation("📢 Sent notification to user {UserId}: {Title}", userId, display.Title);
        }
        catch (Exception ex)
        {
            // Log notification id so the row can be re-pushed manually or by a future
            // retry job (the entity is already persisted by the caller before we get here).
            _logger.LogError(ex,
                "Failed to send notification {NotificationId} to user {UserId}; row remains in DB and will appear on next history reload",
                notification.Id, userId);
        }

        // Best-effort FCM fan-out (silent no-op when Firebase isn't configured).
        try
        {
            if (notification.StoreId is Guid sid &&
                !await StorePackageHelper.CanSendFcmAsync(_dbContext, sid, notification.CategoryCode))
            {
                return;
            }
            var fcmData = NotificationDtoMapper.ToFcmData(notification, display: display);
            var tag = notification.CategoryCode ?? "sbox_hrm";
            var relatedUrl = notification.RelatedUrl;
            var notificationId = notification.Id;
            if (_scopeFactory != null)
            {
                // FCM chạy nền như bản gửi nhiều người: request (chấm công, đơn từ, thu chi…) không chờ Firebase.
                var scopeFactory = _scopeFactory;
                var logger = _logger;
                _ = Task.Run(async () =>
                {
                    try
                    {
                        using var scope = scopeFactory.CreateScope();
                        var push = scope.ServiceProvider.GetRequiredService<IPushNotificationService>();
                        await push.PushToUserAsync(userId, display.Title, display.Body, relatedUrl, fcmData,
                            androidTag: tag);
                    }
                    catch (Exception ex)
                    {
                        logger.LogError(ex, "FCM push failed for notification {NotificationId}", notificationId);
                    }
                });
                return;
            }
            await _push.PushToUserAsync(userId, display.Title, display.Body, relatedUrl, fcmData,
                androidTag: tag);
        }
        catch (Exception ex)
        {
            _logger.LogError(ex, "FCM push failed for notification {NotificationId}", notification.Id);
        }
    }

    public async Task SendToUsersAsync(IEnumerable<Guid> userIds, Notification notification)
    {
        var idList = userIds as IList<Guid> ?? userIds.ToList();
        var display = await BuildPushDisplayAsync(notification);
        try
        {
            var dto = NotificationDtoMapper.ToSignalRPayload(notification, display);
            var groupNames = idList.Select(id => $"user_{id}").ToList();
            await _hubContext.Clients.Groups(groupNames).SendAsync("NewNotification", dto);
            _logger.LogInformation("📢 Sent notification to {Count} users: {Title}", groupNames.Count, display.Title);
        }
        catch (Exception ex)
        {
            _logger.LogError(ex, "Failed to send notification to multiple users");
        }

        try
        {
            if (notification.StoreId is Guid sid &&
                !await StorePackageHelper.CanSendFcmAsync(_dbContext, sid, notification.CategoryCode))
            {
                return;
            }
            await _push.PushToUsersAsync(idList, display.Title, display.Body,
                notification.RelatedUrl,
                NotificationDtoMapper.ToFcmData(notification, display: display));
        }
        catch (Exception ex)
        {
            _logger.LogError(ex, "FCM bulk push failed for notification {NotificationId}", notification.Id);
        }
    }

    /// <summary>
    /// Phát một thông báo đã có sẵn cho người quản lý cửa hàng (chủ, giám đốc, quản lý); không gắn cửa hàng thì cho quản trị
    /// hệ thống. Không phát ra mọi máy đang mở: thông báo của cửa hàng này từng lọt sang cửa hàng khác.
    /// </summary>
    public async Task SendToAllAsync(Notification notification)
    {
        var ids = await CommonRecipientsAsync(notification.StoreId, notification.RelatedEntityType,
            notification.RelatedEntityId, notification.FromUserId);
        ids.ExceptWith(await NotificationMutes.MutedAsync(_dbContext, notification.StoreId, ids, notification.CategoryCode));
        if (ids.Count > 0) await SendToUsersAsync(ids, notification);
    }

    /// <summary>Người nhận việc chung của cửa hàng (thêm phòng ban, nhân viên mới, máy chấm công…), bỏ người vừa làm.</summary>
    private async Task<HashSet<Guid>> CommonRecipientsAsync(
        Guid? storeId, string? entityType, Guid? entityId, Guid? fromUserId)
    {
        List<Guid> ids;
        if (storeId is not Guid sid)
        {
            ids = await _dbContext.Users.AsNoTracking()
                .Where(u => u.IsActive && u.Role == nameof(Roles.SuperAdmin)).Select(u => u.Id).ToListAsync();
        }
        else
        {
            var people = await NotifyRecipients.PeopleAsync(_dbContext, sid,
                [nameof(Roles.Admin), nameof(Roles.Director), nameof(Roles.Manager)]);
            if (ModuleOf(entityType) is string module)
                people = await NotifyRecipients.WithPermissionAsync(_dbContext, sid, people, new(module));
            // Nhân viên thuộc một chi nhánh → chỉ quản lý thấy chi nhánh đó. Phòng ban, máy chấm công là của cả cửa hàng.
            if (entityType == "Employee" && entityId is Guid eid)
            {
                var employee = await _dbContext.Employees.IgnoreQueryFilters().AsNoTracking()
                    .Where(e => e.Id == eid).Select(e => new { e.BranchId }).FirstOrDefaultAsync();
                if (employee != null)
                    people = await NotifyRecipients.InBranchAsync(_dbContext, sid, employee.BranchId, people);
            }
            ids = people.Select(p => p.Id).ToList();
        }
        return ids.Where(id => id != fromUserId).ToHashSet();
    }

    /// <summary>Chức năng phải xem được thì mới nhận thông báo chung về loại đối tượng này.</summary>
    private static string? ModuleOf(string? entityType) => entityType switch
    {
        "Employee" => "Employee",
        "Department" => "Department",
        "Device" => "Device",
        "Benefit" => "SalarySettings",
        _ => null,
    };

    private async Task<List<Guid>> GetStoreEmployeeUserIdsAsync(Guid storeId)
    {
        return await _dbContext.Users
            .AsNoTracking()
            .Where(u => u.IsActive && u.StoreId == storeId)
            .Select(u => u.Id)
            .ToListAsync();
    }

    public async Task CreateAndSendToStoreEmployeesAsync(
        Guid storeId,
        NotificationType type,
        string title,
        string message,
        string? relatedUrl = null,
        Guid? relatedEntityId = null,
        string? relatedEntityType = null,
        Guid? fromUserId = null,
        string? categoryCode = null)
    {
        var userIds = await GetStoreEmployeeUserIdsAsync(storeId);
        if (userIds.Count == 0)
        {
            _logger.LogWarning(
                "Skipped employee broadcast — no active users for store {StoreId}: {Title}",
                storeId, title);
            return;
        }

        await CreateAndSendToUsersAsync(
            userIds,
            type,
            title,
            message,
            relatedUrl,
            relatedEntityId,
            relatedEntityType,
            fromUserId,
            categoryCode,
            storeId);
    }

    public async Task NotifyEmployeesWithoutAccountAsync(
        Guid storeId,
        IEnumerable<Guid> employeeIds,
        string title,
        string message,
        string? categoryCode)
    {
        if (_zalo == null) return;
        var ids = employeeIds.Where(id => id != Guid.Empty).Distinct().ToList();
        if (ids.Count == 0) return;
        try
        {
            await _zalo.EnqueueEmployeesAsync(storeId, ids, categoryCode,
                VnMoneyText.Normalize(title), VnMoneyText.Normalize(message));
        }
        catch (Exception ex)
        {
            _logger.LogWarning(ex, "Zalo notify (no account) failed for store {StoreId}", storeId);
        }
    }

    public async Task CreateAndSendAsync(
        Guid? targetUserId,
        NotificationType type,
        string title,
        string message,
        string? relatedUrl = null,
        Guid? relatedEntityId = null,
        string? relatedEntityType = null,
        Guid? fromUserId = null,
        string? categoryCode = null,
        Guid? storeId = null)
    {
        IEnumerable<Guid> targets = targetUserId is Guid one
            ? [one]
            : await CommonRecipientsAsync(storeId, relatedEntityType, relatedEntityId, fromUserId);
        await DeliverAsync(null, targets, type, title, message, relatedUrl, relatedEntityId, relatedEntityType,
            fromUserId, categoryCode, storeId, null);
    }

    public Task CreateAndSendToUsersAsync(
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
        Guid? batchId = null) =>
        DeliverAsync(null, targetUserIds, type, title, message, relatedUrl, relatedEntityId, relatedEntityType,
            fromUserId, categoryCode, storeId, batchId);

    public Task CreateAndSendToBranchAsync(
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
        DeliverAsync(branchId, targetUserIds, type, title, message, relatedUrl, relatedEntityId, relatedEntityType,
            fromUserId, categoryCode, storeId, null);

    /// <summary>
    /// Lưu cho mọi người nhận rồi báo (popup, đẩy điện thoại, Zalo) cho người chưa tắt loại này. Người đã tắt vẫn có bản ghi
    /// trong mục Thông báo nhưng coi như đã đọc: không cộng vào số chưa đọc trên chuông và biểu tượng app.
    /// </summary>
    private async Task DeliverAsync(
        Guid? branchId,
        IEnumerable<Guid> targetUserIds,
        NotificationType type,
        string title,
        string message,
        string? relatedUrl,
        Guid? relatedEntityId,
        string? relatedEntityType,
        Guid? fromUserId,
        string? categoryCode,
        Guid? storeId,
        Guid? batchId)
    {
        title = VnMoneyText.Normalize(title);
        message = VnMoneyText.Normalize(message);
        try
        {
            var userIdList = targetUserIds.Where(id => id != Guid.Empty).Distinct().ToList();
            if (userIdList.Count == 0) return;

            var people = await _dbContext.Users.IgnoreQueryFilters().AsNoTracking()
                .Where(u => userIdList.Contains(u.Id))
                .Select(u => new { u.Id, u.IsActive, u.StoreId, u.Role })
                .ToListAsync();
            // Tài khoản đã khóa không nhận gì nữa, dù nơi gọi còn đưa vào (quản lý trực tiếp đã nghỉ việc…).
            var locked = people.Where(p => !p.IsActive).Select(p => p.Id).ToHashSet();
            userIdList.RemoveAll(locked.Contains);
            if (userIdList.Count == 0) return;

            // Chủ đứng tên nhiều cửa hàng, tài khoản đang gắn cửa hàng khác: ghi thêm tên cửa hàng, lưu vào chuông của cửa hàng
            // đang dùng, không gắn đối tượng (bấm vào sẽ không mở được dữ liệu của cửa hàng kia).
            var elsewhere = storeId is Guid sid
                ? people.Where(p => p.IsActive && p.StoreId != null && p.StoreId != sid
                        && p.Role != nameof(Roles.SuperAdmin) && p.Role != nameof(Roles.Agent))
                    .ToDictionary(p => p.Id, p => p.StoreId)
                : [];
            var storeName = elsewhere.Count == 0 ? null
                : (await _dbContext.Stores.IgnoreQueryFilters().AsNoTracking()
                    .Where(s => s.Id == storeId).Select(s => s.Name).FirstOrDefaultAsync())?.Trim();

            var muted = await NotificationMutes.MutedAsync(_dbContext, storeId, userIdList, categoryCode, branchId);

            var all = new List<Notification>();
            foreach (var userId in userIdList)
            {
                var other = elsewhere.TryGetValue(userId, out var home);
                all.Add(new Notification
                {
                    Id = Guid.NewGuid(),
                    TargetUserId = userId,
                    Type = type,
                    Title = title,
                    Message = other && !string.IsNullOrEmpty(storeName) ? $"{message} · {storeName}" : message,
                    Timestamp = DateTime.UtcNow,
                    // Đợt gửi của quản lý (có mã đợt) giữ «chưa đọc» để người gửi biết ai chưa xem.
                    IsRead = batchId == null && muted.Contains(userId),
                    FromUserId = fromUserId,
                    RelatedUrl = other ? null : relatedUrl,
                    RelatedEntityId = other ? null : relatedEntityId,
                    RelatedEntityType = other ? null : relatedEntityType,
                    CategoryCode = NotificationCategoryCodes.Normalize(categoryCode) ?? categoryCode,
                    StoreId = other ? home : storeId,
                    BatchId = batchId
                });
            }
            var notifications = all.Where(n => !muted.Contains(n.TargetUserId!.Value)).ToList();

            // Batch save all notifications BEFORE pushing via SignalR. The DB row
            // is the source of truth; any push that fails after this point can be
            // recovered by the client via /api/notifications.
            await _notificationRepository.AddRangeAsync(all);
            await CloseHandledApprovalsAsync(all, storeId);
            if (notifications.Count == 0) return;

            var senderNames = await ResolveSenderNamesAsync(
                notifications.Select(n => n.FromUserId));

            // Send individual notification DTOs to each user's group
            // Each user should receive their own notification with correct userId
            foreach (var notification in notifications)
            {
                if (notification.TargetUserId.HasValue)
                {
                    try
                    {
                        var display = BuildPushDisplay(notification, senderNames);
                        var dto = NotificationDtoMapper.ToSignalRPayload(notification, display);
                        await _hubContext.Clients.Group($"user_{notification.TargetUserId.Value}")
                            .SendAsync("NewNotification", dto);
                    }
                    catch (Exception perUserEx)
                    {
                        // Don't let one failed user-push abort the rest of the batch.
                        _logger.LogError(perUserEx,
                            "Failed to push notification {NotificationId} to user {UserId}; row persisted in DB",
                            notification.Id, notification.TargetUserId.Value);
                    }
                }
            }

            // Gói dịch vụ không có FCM → chỉ lưu + SignalR (trước đây đoạn gửi hàng loạt bỏ qua kiểm tra này).
            var canFcm = true;
            try
            {
                if (storeId is Guid fcmStore)
                    canFcm = await StorePackageHelper.CanSendFcmAsync(_dbContext, fcmStore, categoryCode);
            }
            catch (Exception ex)
            {
                _logger.LogWarning(ex, "CanSendFcm check failed for store {StoreId}", storeId);
            }

            // FCM per user so each device gets the correct notificationId in data payload.
            // Đã lưu + SignalR xong ở trên; FCM (4 truy vấn + gọi Firebase mỗi người) chạy NỀN —
            // trước đây request chờ gửi tuần tự cho từng người: đặt bàn trên POS quay 5–7 giây.
            var pushes = new List<(Guid UserId, Guid NotificationId, string Title, string Body,
                IDictionary<string, string> Data, string Tag)>();
            if (canFcm)
            {
                foreach (var notification in notifications)
                {
                    if (!notification.TargetUserId.HasValue) continue;
                    var display = BuildPushDisplay(notification, senderNames);
                    pushes.Add((notification.TargetUserId.Value, notification.Id, display.Title, display.Body,
                        NotificationDtoMapper.ToFcmData(notification, display: display),
                        notification.CategoryCode ?? "sbox_hrm"));
                }
            }
            if (pushes.Count > 0)
            {
                if (_scopeFactory != null)
                {
                    var scopeFactory = _scopeFactory;
                    var logger = _logger;
                    _ = Task.Run(async () =>
                    {
                        try
                        {
                            using var scope = scopeFactory.CreateScope();
                            var push = scope.ServiceProvider.GetRequiredService<IPushNotificationService>();
                            await SendBatchPushesAsync(push, logger, pushes, relatedUrl);
                        }
                        catch (Exception ex)
                        {
                            logger.LogError(ex, "Background FCM batch failed: {Title}", title);
                        }
                    });
                }
                else
                {
                    await SendBatchPushesAsync(_push, _logger, pushes, relatedUrl);
                }
            }

            if (_zalo != null) await _zalo.EnqueueAsync(notifications);

            _logger.LogInformation("📢 Batch created and sent {Count} notifications: {Title}", notifications.Count, title);
        }
        catch (Exception ex)
        {
            _logger.LogError(ex, "Failed to batch create and send notifications");
        }
    }

    /// <summary>
    /// Đơn từ và điện thoại chấm công cần duyệt. Không có đợt công tác: một đợt có thể chờ duyệt cùng lúc nhiều phiếu ứng, hạch toán.
    /// </summary>
    private static readonly HashSet<string> ApprovalEntityTypes = new(StringComparer.Ordinal)
    {
        "Leave", "Overtime", "AdvanceRequest", "AttendanceCorrection", "ShiftSwap", "ScheduleRegistration",
        "MobileAttendance", "AuthorizedMobileDevice", "DeviceChangeRequest",
    };

    /// <summary>
    /// Đơn đã có người xử lý thì tin «Cần duyệt» của các người duyệt còn lại coi như đã đọc. Trước đây tin đó nằm mãi trên chuông
    /// của họ, bấm vào thì không còn đơn nào.
    /// <list type="bullet">
    /// <item>Đã duyệt / từ chối (loại thành công, cảnh báo, lỗi): mọi tin xin duyệt của đơn đó.</item>
    /// <item>Chuyển bước duyệt sau: tin của bước trước.</item>
    /// <item>Đơn bị hủy, bị sửa: tin cũ của đúng người vừa được báo.</item>
    /// </list>
    /// </summary>
    private async Task CloseHandledApprovalsAsync(IReadOnlyList<Notification> sent, Guid? storeId)
    {
        var first = sent.FirstOrDefault(n => n.RelatedEntityId != null);
        if (storeId is not Guid sid || first?.RelatedEntityId is not Guid entity
            || first.RelatedEntityType is not string kind || !ApprovalEntityTypes.Contains(kind)) return;
        try
        {
            var now = DateTime.UtcNow;
            var since = now.AddDays(-60); // chặn theo chỉ mục (StoreId, Timestamp)
            var justSent = sent.Select(n => n.Id).ToList();
            var open = _dbContext.Notifications.IgnoreQueryFilters()
                .Where(n => n.StoreId == sid && n.Timestamp >= since && n.RelatedEntityId == entity && n.RelatedEntityType == kind
                    && n.Type == NotificationType.ApprovalRequired && !n.IsRead && !justSent.Contains(n.Id));
            if (first.Type is not (NotificationType.Success or NotificationType.Warning or NotificationType.Error))
            {
                // Có nơi báo lần lượt từng người duyệt: tin cùng một lần xin không được coi là bước trước.
                var earlier = now.AddSeconds(-10);
                open = open.Where(n => n.Timestamp < earlier);
                if (first.Type != NotificationType.ApprovalRequired)
                {
                    var told = sent.Select(n => n.TargetUserId).ToList();
                    open = open.Where(n => told.Contains(n.TargetUserId));
                }
            }
            var rows = await open.Select(n => new { n.Id, n.TargetUserId }).ToListAsync();
            if (rows.Count == 0) return;
            var ids = rows.Select(r => r.Id).ToList();
            await _dbContext.Notifications.IgnoreQueryFilters().Where(n => ids.Contains(n.Id))
                .ExecuteUpdateAsync(s => s
                    .SetProperty(n => n.IsRead, true)
                    .SetProperty(n => n.ReadAt, (DateTime?)now)
                    .SetProperty(n => n.UpdatedAt, (DateTime?)now));
            foreach (var row in rows)
                await _hubContext.Clients.Group($"user_{row.TargetUserId}")
                    .SendAsync("NotificationRead", new { id = row.Id.ToString(), all = false });
            var readers = rows.Select(r => r.TargetUserId).OfType<Guid>().Distinct().ToList();
            if (_scopeFactory is { } scopes)
            {
                _ = Task.Run(async () =>
                {
                    try
                    {
                        using var scope = scopes.CreateScope();
                        var push = scope.ServiceProvider.GetRequiredService<IPushNotificationService>();
                        foreach (var reader in readers) await push.SyncBadgeAsync(reader); // số trên biểu tượng app
                    }
                    catch (Exception ex)
                    {
                        _logger.LogWarning(ex, "Sync FCM badge after approval {EntityId} failed", entity);
                    }
                });
            }
        }
        catch (Exception ex)
        {
            _logger.LogWarning(ex, "Could not close handled approval notifications of {EntityType} {EntityId}", kind, entity);
        }
    }

    private static async Task SendBatchPushesAsync(
        IPushNotificationService push,
        ILogger logger,
        List<(Guid UserId, Guid NotificationId, string Title, string Body,
            IDictionary<string, string> Data, string Tag)> pushes,
        string? relatedUrl)
    {
        foreach (var p in pushes)
        {
            try
            {
                await push.PushToUserAsync(p.UserId, p.Title, p.Body, relatedUrl, p.Data, androidTag: p.Tag);
            }
            catch (Exception ex)
            {
                logger.LogError(ex,
                    "FCM push failed for batch notification {NotificationId} user {UserId}",
                    p.NotificationId, p.UserId);
            }
        }
    }

    private async Task<NotificationPushDisplay> BuildPushDisplayAsync(Notification notification)
    {
        var senderNames = await ResolveSenderNamesAsync(
            notification.FromUserId.HasValue
                ? new[] { notification.FromUserId }
                : Array.Empty<Guid?>());
        return BuildPushDisplay(notification, senderNames);
    }

    private static NotificationPushDisplay BuildPushDisplay(
        Notification notification,
        IReadOnlyDictionary<Guid, string> senderNames)
    {
        string? senderName = null;
        if (notification.FromUserId.HasValue
            && senderNames.TryGetValue(notification.FromUserId.Value, out var resolved)
            && !string.IsNullOrWhiteSpace(resolved))
        {
            senderName = resolved;
        }

        return NotificationPushFormatter.Format(notification, senderName);
    }

    private async Task<Dictionary<Guid, string>> ResolveSenderNamesAsync(
        IEnumerable<Guid?> userIds)
    {
        var ids = userIds
            .Where(id => id.HasValue)
            .Select(id => id!.Value)
            .Distinct()
            .ToList();
        if (ids.Count == 0) return new Dictionary<Guid, string>();

        var users = await _dbContext.Users
            .AsNoTracking()
            .Where(u => ids.Contains(u.Id))
            .Select(u => new { u.Id, u.LastName, u.FirstName, u.UserName, u.Email })
            .ToListAsync();

        return users.ToDictionary(
            u => u.Id,
            u => NotificationPushFormatter.FormatUserDisplayName(
                u.LastName, u.FirstName, u.UserName, u.Email));
    }
}

/// <summary>
/// Số tiền trong thông báo được ghép bằng {x:N0} (văn hoá invariant → «6,000,000đ»);
/// đổi sang kiểu Việt «6.000.000đ» cho khớp app. Chỉ đụng số có đ/₫/VND đi sau.
/// </summary>
public static class VnMoneyText
{
    private static readonly System.Text.RegularExpressions.Regex Money = new(
        @"(?<![\d.,])(\d{1,3}(?:,\d{3})+)(?=\s?(?:đ|₫|VNĐ|VND|vnđ))",
        System.Text.RegularExpressions.RegexOptions.Compiled);

    public static string Normalize(string? text) =>
        string.IsNullOrEmpty(text) ? text ?? string.Empty : Money.Replace(text, m => m.Value.Replace(',', '.'));
}
