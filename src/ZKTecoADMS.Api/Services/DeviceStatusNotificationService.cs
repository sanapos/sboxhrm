using System.Globalization;
using Microsoft.AspNetCore.SignalR;
using Microsoft.EntityFrameworkCore;
using Microsoft.Extensions.DependencyInjection;
using ZKTecoADMS.Api.Hubs;
using ZKTecoADMS.Application.Interfaces;
using ZKTecoADMS.Application.Notifications;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Domain.Enums;
using ZKTecoADMS.Domain.Repositories;
using ZKTecoADMS.Infrastructure;
using ZKTecoADMS.Infrastructure.Helpers;
using ZKTecoADMS.Infrastructure.Services;

namespace ZKTecoADMS.Api.Services;

/// <summary>
/// Báo trạng thái máy chấm công (mất kết nối, kết nối lại, lỗi đồng bộ…): chủ, giám đốc, quản lý có quyền xem thiết bị và trông
/// chi nhánh có nhân viên khai trên máy (<see cref="AttendanceAudience.ForDeviceAsync"/>), cộng quản trị hệ thống.
/// Trước đây chỉ chủ và quản trị hệ thống: máy ở chi nhánh hỏng mà quản lý chi nhánh không hay.
/// </summary>
public class DeviceStatusNotificationService : IDeviceStatusNotificationService
{
    private readonly IHubContext<AttendanceHub> _hubContext;
    private readonly IRepository<Notification> _notificationRepository;
    private readonly ILogger<DeviceStatusNotificationService> _logger;
    private readonly IServiceScopeFactory _serviceScopeFactory;

    public DeviceStatusNotificationService(
        IHubContext<AttendanceHub> hubContext,
        IRepository<Notification> notificationRepository,
        ILogger<DeviceStatusNotificationService> logger,
        IServiceScopeFactory serviceScopeFactory)
    {
        _hubContext = hubContext;
        _notificationRepository = notificationRepository;
        _logger = logger;
        _serviceScopeFactory = serviceScopeFactory;
    }

    private static string DeviceLabel(Device device) =>
        string.IsNullOrWhiteSpace(device.DeviceName) ? device.SerialNumber : device.DeviceName.Trim();

    /// <summary>«HH:mm dd/MM» giờ VN (Timestamp/LastOnline lưu UTC).</summary>
    private static string VnStamp(DateTime utc) =>
        ZKTecoADMS.Application.Helpers.VnTimeHelper.UtcToVn(utc).ToString("HH:mm dd/MM", CultureInfo.InvariantCulture);

    /// <summary>Số kiểu Việt: 85000 → «85.000».</summary>
    private static string VnNumber(long value) =>
        value.ToString("#,0", CultureInfo.InvariantCulture).Replace(',', '.');

    /// <summary>
    /// Tên cửa hàng của máy — SuperAdmin nhận thông báo của mọi cửa hàng nên cần biết máy ở đâu.
    /// </summary>
    private async Task<string?> GetStoreNameAsync(Device device)
    {
        if (!string.IsNullOrWhiteSpace(device.Store?.Name)) return device.Store!.Name.Trim();
        if (!device.StoreId.HasValue) return null;
        try
        {
            using var scope = _serviceScopeFactory.CreateScope();
            var db = scope.ServiceProvider.GetService<ZKTecoADMS.Infrastructure.ZKTecoDbContext>();
            if (db == null) return null;
            var storeId = device.StoreId.Value;
            var name = await db.Stores.IgnoreQueryFilters().AsNoTracking()
                .Where(s => s.Id == storeId)
                .Select(s => s.Name)
                .FirstOrDefaultAsync();
            return string.IsNullOrWhiteSpace(name) ? null : name.Trim();
        }
        catch (Exception ex)
        {
            _logger.LogDebug(ex, "Could not resolve store name for device {SN}", device.SerialNumber);
            return null;
        }
    }

    /// <summary>Ghép các ý bằng « · », bỏ ý trống.</summary>
    private static string JoinParts(params string?[] parts) =>
        string.Join(" · ", parts.Where(p => !string.IsNullOrWhiteSpace(p)).Select(p => p!.Trim()));

    public async Task NotifyDeviceOnlineAsync(Device device)
    {
        try
        {
            var storeName = await GetStoreNameAsync(device);
            var message = JoinParts(DeviceLabel(device), storeName, $"lúc {VnStamp(DateTime.UtcNow)}");

            var notification = new DeviceStatusNotification(
                DeviceId: device.Id.ToString(),
                SerialNumber: device.SerialNumber,
                DeviceName: device.DeviceName ?? device.SerialNumber,
                Location: device.Location,
                Status: "Online",
                EventType: "DeviceOnline",
                Timestamp: DateTime.UtcNow,
                Message: message
            );

            var audience = await GetAudienceAsync(device);
            await SendDeviceStatusToTargetsAsync(notification, audience, device);

            await SendAndSaveNotificationAsync(
                title: "Máy chấm công đã kết nối lại",
                message: message,
                type: NotificationType.Success,
                audience: audience,
                relatedEntityId: device.Id,
                relatedEntityType: "Device",
                storeId: device.StoreId
            );
            
            _logger.LogInformation("📡 Device ONLINE notification: {DeviceName}, Targets={Count}", 
                device.DeviceName, audience.Count);
        }
        catch (Exception ex)
        {
            _logger.LogError(ex, "Failed to send device online notification for {SN}", device.SerialNumber);
        }
    }

    public async Task NotifyDeviceOfflineAsync(Device device)
    {
        try
        {
            var storeName = await GetStoreNameAsync(device);
            // LastOnline (UTC) = nhịp tim cuối — mốc máy bắt đầu mất kết nối.
            var since = VnStamp(device.LastOnline ?? DateTime.UtcNow);
            var message = JoinParts(DeviceLabel(device), storeName, $"từ {since}", "kiểm tra điện, mạng của máy");

            var notification = new DeviceStatusNotification(
                DeviceId: device.Id.ToString(),
                SerialNumber: device.SerialNumber,
                DeviceName: device.DeviceName ?? device.SerialNumber,
                Location: device.Location,
                Status: "Offline",
                EventType: "DeviceOffline",
                Timestamp: DateTime.UtcNow,
                Message: message
            );

            var audience = await GetAudienceAsync(device);
            await SendDeviceStatusToTargetsAsync(notification, audience, device);

            await SendAndSaveNotificationAsync(
                title: "Máy chấm công mất kết nối",
                message: message,
                type: NotificationType.Warning,
                audience: audience,
                relatedEntityId: device.Id,
                relatedEntityType: "Device",
                storeId: device.StoreId
            );
            
            _logger.LogInformation("📡 Device OFFLINE notification: {DeviceName}, Targets={Count}", 
                device.DeviceName, audience.Count);
        }
        catch (Exception ex)
        {
            _logger.LogError(ex, "Failed to send device offline notification for {SN}", device.SerialNumber);
        }
    }

    public async Task NotifyNewDeviceDetectedAsync(Device device)
    {
        try
        {
            var storeName = await GetStoreNameAsync(device);
            var message = JoinParts(
                $"Serial {device.SerialNumber}",
                storeName ?? "chưa gán cửa hàng",
                $"lúc {VnStamp(DateTime.UtcNow)}",
                "mở Thiết bị để duyệt");

            var notification = new DeviceStatusNotification(
                DeviceId: device.Id.ToString(),
                SerialNumber: device.SerialNumber,
                DeviceName: device.DeviceName ?? device.SerialNumber,
                Location: device.Location,
                Status: "Pending",
                EventType: "NewDeviceDetected",
                Timestamp: DateTime.UtcNow,
                Message: message
            );

            var audience = await GetAudienceAsync(device);
            await SendDeviceStatusToTargetsAsync(notification, audience, device);

            await SendAndSaveNotificationAsync(
                title: "Có máy chấm công mới",
                message: message,
                type: NotificationType.Info,
                audience: audience,
                relatedEntityId: device.Id,
                relatedEntityType: "Device",
                storeId: device.StoreId
            );
            
            _logger.LogInformation("📡 New device detected: SN={SN}, Targets={Count}", 
                device.SerialNumber, audience.Count);
        }
        catch (Exception ex)
        {
            _logger.LogError(ex, "Failed to send new device detected notification for {SN}", device.SerialNumber);
        }
    }

    public async Task NotifyDeviceAlertAsync(Device device, string code, string message, int records = 0, long durationMs = 0)
    {
        try
        {
            var (title, eventType, type, status) = MapAlert(code);
            var name = DeviceLabel(device);
            var storeName = await GetStoreNameAsync(device);
            var normalizedCode = (code ?? "").Trim().ToUpperInvariant();

            // Body: máy · cửa hàng · giờ VN · số liệu (kiểu Việt) · việc cần làm / lý do gateway gửi lên.
            var parts = new List<string?> { name, storeName, $"lúc {VnStamp(DateTime.UtcNow)}" };
            if (records > 0)
                parts.Add($"{VnNumber(records)} lượt trên máy");
            if (durationMs > 0)
                parts.Add($"mất {(durationMs / 1000.0).ToString("0.#", CultureInfo.InvariantCulture).Replace('.', ',')} giây");
            if (normalizedCode == "SYNC_SLOW")
                parts.Add("nên xóa bớt log trên máy");
            else if (normalizedCode == "ZK_OFFLINE")
                parts.Add("kiểm tra điện, mạng của máy");
            else if (normalizedCode != "ZK_ONLINE" && !string.IsNullOrWhiteSpace(message))
                parts.Add(message.Trim()); // lý do chi tiết do gateway gửi lên (lỗi giao tiếp, đồng bộ lỗi, mã lạ)

            var fullMessage = JoinParts(parts.ToArray());

            var notification = new DeviceStatusNotification(
                DeviceId: device.Id.ToString(),
                SerialNumber: device.SerialNumber,
                DeviceName: name,
                Location: device.Location,
                Status: status,
                EventType: eventType,
                Timestamp: DateTime.UtcNow,
                Message: fullMessage
            );

            var audience = await GetAudienceAsync(device);
            await SendDeviceStatusToTargetsAsync(notification, audience, device);

            await SendAndSaveNotificationAsync(
                title: title,
                message: fullMessage,
                type: type,
                audience: audience,
                relatedEntityId: device.Id,
                relatedEntityType: "Device",
                storeId: device.StoreId
            );

            _logger.LogInformation(
                "📡 Device ALERT {Code}: {DeviceName}, Targets={Count}",
                code, name, audience.Count);
        }
        catch (Exception ex)
        {
            _logger.LogError(ex, "Failed to send device alert {Code} for {SN}", code, device.SerialNumber);
        }
    }

    private static (string Title, string EventType, NotificationType Type, string Status) MapAlert(string code)
    {
        return (code ?? "").Trim().ToUpperInvariant() switch
        {
            "ZK_OFFLINE" => ("Mất kết nối máy chấm công", "ZkOffline", NotificationType.Warning, "ZkOffline"),
            "ZK_ONLINE" => ("Máy chấm công đã kết nối lại", "ZkOnline", NotificationType.Success, "Online"),
            "COMM_ERROR" => ("Lỗi giao tiếp máy chấm công", "CommError", NotificationType.Warning, "CommError"),
            "SYNC_SLOW" => ("Máy chấm công đồng bộ chậm", "SyncSlow", NotificationType.Warning, "SyncSlow"),
            "SYNC_FAILED" => ("Đồng bộ chấm công thất bại", "SyncFailed", NotificationType.Error, "SyncFailed"),
            _ => ("Cảnh báo máy chấm công", "GatewayAlert", NotificationType.Warning, "Alert"),
        };
    }

    /// <summary>Người nhận: tài khoản, có phải quản trị hệ thống không, đã tắt loại «Thiết bị» chưa (tắt = chỉ lưu, không báo).</summary>
    private sealed record Target(Guid UserId, bool SuperAdmin, bool Muted);

    private async Task<List<Target>> GetAudienceAsync(Device device)
    {
        using var scope = _serviceScopeFactory.CreateScope();
        var db = scope.ServiceProvider.GetRequiredService<ZKTecoDbContext>();
        var supers = await db.Users.AsNoTracking()
            .Where(u => u.IsActive && u.Role == nameof(Roles.SuperAdmin)).Select(u => u.Id).ToListAsync();
        var staff = device.StoreId is Guid storeId
            ? await AttendanceAudience.ForDeviceAsync(db, storeId, device.Id, "Device")
            : [];
        var ids = supers.Union(staff).ToList();
        var muted = await NotificationMutes.MutedAsync(db, device.StoreId, ids, "device");
        return ids.Select(id => new Target(id, supers.Contains(id), muted.Contains(id))).ToList();
    }

    /// <summary>Phát DeviceStatusChanged tới màn hình đang mở của người nhận.</summary>
    private async Task SendDeviceStatusToTargetsAsync(
        DeviceStatusNotification notification, List<Target> audience, Device device)
    {
        var groups = audience.Where(t => !t.Muted).Select(t => $"user_{t.UserId}").ToList();
        if (groups.Count > 0)
            await _hubContext.Clients.Groups(groups).SendAsync("DeviceStatusChanged", notification);
        else
            _logger.LogWarning("⚠️ No target admins for device status notification: {DeviceName}", device.DeviceName);
    }

    /// <summary>Lưu cho từng người rồi báo (popup, đẩy điện thoại) cho người chưa tắt loại «Thiết bị».</summary>
    private async Task SendAndSaveNotificationAsync(
        string title,
        string message,
        NotificationType type,
        List<Target> audience,
        Guid? relatedEntityId = null,
        string? relatedEntityType = null,
        Guid? storeId = null)
    {
        try
        {
            if (audience.Count == 0)
            {
                _logger.LogWarning("⚠️ No target admins for device notification: {Title}", title);
                return;
            }

            var supers = audience.Where(t => t.SuperAdmin).Select(t => t.UserId).ToHashSet();
            var all = audience.Select(t => new Notification
            {
                Id = Guid.NewGuid(),
                TargetUserId = t.UserId,
                Type = type,
                Title = title,
                Message = message,
                Timestamp = DateTime.UtcNow,
                IsRead = t.Muted,
                RelatedEntityId = relatedEntityId,
                RelatedEntityType = relatedEntityType,
                RelatedUrl = t.SuperAdmin ? "/admin/devices" : "/adms-devices",
                CategoryCode = "device",
                StoreId = storeId
            }).ToList();

            await _notificationRepository.AddRangeAsync(all);
            var notifications = all.Where(n => !n.IsRead).ToList();
            if (notifications.Count == 0) return;

            // FCM push (app background/closed). Per-user so each device's tray entry
            // carries its own notificationId — tapping it can then mark the right row
            // as read on the server, which keeps the icon badge correct.
            try
            {
                using var pushScope = _serviceScopeFactory.CreateScope();
                var push = pushScope.ServiceProvider.GetService<ZKTecoADMS.Infrastructure.Services.Push.IPushNotificationService>();
                if (push != null)
                {
                    // Gói của cửa hàng không có đẩy loại «Thiết bị» thì chỉ quản trị hệ thống nhận đẩy.
                    var storePush = storeId is not Guid sid || await StorePackageHelper.CanSendFcmAsync(
                        pushScope.ServiceProvider.GetRequiredService<ZKTecoDbContext>(), sid, "device");
                    foreach (var n in notifications.Where(n => storePush || supers.Contains(n.TargetUserId!.Value)))
                    {
                        var display = NotificationPushFormatter.Format(n);
                        var pushData = NotificationDtoMapper.ToFcmData(n, display: display);
                        await push.PushToUserAsync(n.TargetUserId!.Value, display.Title, display.Body,
                            actionUrl: n.RelatedUrl, data: pushData);
                    }
                }
            }
            catch (Exception pushEx)
            {
                _logger.LogWarning(pushEx, "FCM push for device-status notification failed (non-fatal)");
            }

            foreach (var n in notifications)
            {
                try
                {
                    var display = NotificationPushFormatter.Format(n);
                    var dto = NotificationDtoMapper.ToSignalRPayload(n, display);
                    await _hubContext.Clients.Group($"user_{n.TargetUserId}").SendAsync("NewNotification", dto);
                }
                catch (Exception perUserEx)
                {
                    _logger.LogError(perUserEx,
                        "Failed to push device-status notification {NotificationId} to user {UserId}",
                        n.Id, n.TargetUserId);
                }
            }
        }
        catch (Exception ex)
        {
            _logger.LogError(ex, "Failed to save notification: {Title}", title);
        }
    }
}

/// <summary>
/// DTO for real-time device status notification
/// </summary>
public record DeviceStatusNotification(
    string DeviceId,
    string SerialNumber,
    string DeviceName,
    string? Location,
    string Status,
    string EventType,
    DateTime Timestamp,
    string Message
);
