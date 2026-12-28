using Microsoft.Extensions.DependencyInjection;
using Microsoft.Extensions.Logging;
using ZKTecoADMS.Application.Constants;
using ZKTecoADMS.Application.Interfaces;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Domain.Enums;
using ZKTecoADMS.Domain.Repositories;

namespace ZKTecoADMS.Application.Commands.IClock.CDataPost.Strategy;

/// <summary>
/// Handles attendance log data uploads from device to server.
/// Format: [PIN]\t[Punch date/time]\t[Attendance State]\t[Verify Mode]\t[Workcode]\t[Reserved 1]\t[Reserved 2]
/// </summary>
public class PostAttendancesStrategy(IServiceProvider serviceProvider) : IPostStrategy
{
    /// <summary>Chỉ push thông báo cho lần chấm trong cửa sổ này (tránh nổ khi máy upload log cũ).</summary>
    private static readonly TimeSpan RealtimeNotifyWindow = TimeSpan.FromMinutes(15);

    /// <summary>
    /// Mốc «gần đây» để báo realtime: máy gửi giờ tường theo múi nơi đặt máy (Unspecified), nên so với
    /// giờ hiện tại ĐÚNG múi của máy — máy ở Pháp chậm 6 giờ so với giờ Việt Nam, so theo giờ VN thì
    /// mọi lần chấm đều bị coi là log cũ và không báo (khách báo 11/12/2026).
    /// </summary>
    internal static DateTime RealtimeCutoffFor(Device device) =>
        DeviceTimeZone.NowFor(device.TimeZoneMinutes).Subtract(RealtimeNotifyWindow);

    /// <summary>
    /// Các lượt chấm vừa xong, mới nhất trước. Trước đây chỉ lấy 5 lượt: đầu ca mạng chập chờn, máy dồn 8 người vào một lần gửi
    /// thì 3 người và quản lý của họ không được báo. Phần gộp cho quản lý do dịch vụ thông báo lo, ở đây chỉ chặn lô bất thường.
    /// </summary>
    internal static List<Attendance> RecentOnly(IEnumerable<Attendance> attendances, DateTime cutoff) =>
        attendances.Where(a => a.AttendanceTime >= cutoff).OrderByDescending(a => a.AttendanceTime).Take(MaxNotified).ToList();

    internal const int MaxNotified = 300;

    private readonly IAttendanceOperationService _attendanceOperationService = serviceProvider.GetRequiredService<IAttendanceOperationService>();
    private readonly IAttendanceService _attendanceService = serviceProvider.GetRequiredService<IAttendanceService>();
    private readonly ILogger<PostAttendancesStrategy> _logger = serviceProvider.GetRequiredService<ILogger<PostAttendancesStrategy>>();
    private readonly IShiftService _shiftService = serviceProvider.GetRequiredService<IShiftService>();
    private readonly IGoogleSheetService? _googleSheetService = serviceProvider.GetService<IGoogleSheetService>();
    private readonly IAttendanceNotificationService? _notificationService = serviceProvider.GetService<IAttendanceNotificationService>();
    private readonly IMealRecordService? _mealRecordService = serviceProvider.GetService<IMealRecordService>();
    private readonly IGymCheckInService? _gymCheckInService = serviceProvider.GetService<IGymCheckInService>();
    private readonly IDeviceCmdService _deviceCmdService = serviceProvider.GetRequiredService<IDeviceCmdService>();
    private readonly IRepository<Attendance> _attendanceRepository =
        serviceProvider.GetRequiredService<IRepository<Attendance>>();
    private readonly IRepository<DeviceInfo> _deviceInfoRepository =
        serviceProvider.GetRequiredService<IRepository<DeviceInfo>>();

    public async Task<string> ProcessDataAsync(Device device, string body)
    {
        if (string.IsNullOrWhiteSpace(body))
        {
            AttendanceBulkSyncTracker.RecordAttlogUpload(device.Id);

            var serverCount = await _attendanceRepository.CountAsync(a => a.DeviceId == device.Id);
            var deviceInfo = await _deviceInfoRepository.GetSingleAsync(di => di.DeviceId == device.Id);
            var localCount = deviceInfo?.AttendanceCount ?? 0;

            if (!AttendanceBulkSyncTracker.IsServerCountSufficient(localCount, serverCount))
            {
                _logger.LogWarning(
                    "Device-SN-{SN}: empty ATTLOG but server {Server} < machine {Machine} — keep SyncAttendances open",
                    device.SerialNumber, serverCount, localCount);
                return ClockResponses.Ok;
            }

            _logger.LogInformation(
                "Device-SN-{SN}: empty ATTLOG — end of attendance sync for device {DeviceId} (server={Server}, machine={Machine})",
                device.SerialNumber, device.Id, serverCount, localCount);
            await CompleteSyncAttendanceCommandsAsync(device.Id);
            return ClockResponses.Ok;
        }

        AttendanceBulkSyncTracker.RecordAttlogUpload(device.Id);

        var bulkSyncInProgress = await IsAttendanceBulkSyncInProgressAsync(device.Id);
        var attendances = await _attendanceOperationService.ProcessAttendancesFromDeviceAsync(device, body);

        if (attendances.Count == 0)
        {
            _logger.LogWarning(
                "Device-SN-{SN}: no new attendance rows saved from device {DeviceId} (duplicates or parse skip; bulk={Bulk})",
                device.SerialNumber, device.Id, bulkSyncInProgress);
            // Chỉ kết thúc sync khi máy gửi ATTLOG rỗng (end marker) — không đóng khi batch toàn bản ghi trùng.
            return bulkSyncInProgress ? ClockResponses.Ok : ClockResponses.Fail;
        }

        // Chỉ xử lý tiếp (phạt, hội viên gym, thông báo…) các dòng ĐÃ ghi: dòng trùng gần (bấm 2 lần trong 60 giây)
        // bị bỏ khi ghi nhưng trước đây vẫn sinh phiếu phạt trỏ tới lần chấm không tồn tại → lỗi khoá ngoại,
        // mất luôn các phiếu còn lại của lô.
        attendances = await _attendanceService.CreateAttendancesAsync(attendances);
        if (attendances.Count == 0)
            return bulkSyncInProgress ? ClockResponses.Ok : ClockResponses.Fail;
        _logger.LogInformation("Device-SN-{SN}: successfully saved {Count} attendance records from device {DeviceId}", device.SerialNumber, attendances.Count, device.Id);

        // Hội viên gym (PIN dải 9xxxxxxx đăng ký từ POS): ghi lượt tập, KHÔNG xử lý như chấm công nhân viên.
        if (_gymCheckInService != null)
        {
            try
            {
                var memberPins = await _gymCheckInService.GetMemberPinsAsync(device, attendances.Select(a => a.PIN).ToList());
                // Dải 9xxxxxxx luôn là hội viên (kể cả người dùng «mồ côi» trên máy) — không bao giờ tính công.
                bool IsMember(Attendance a) => memberPins.Contains(a.PIN) || PosGymMemberDevice.IsMemberPin(a.PIN);
                if (memberPins.Count > 0 || attendances.Any(IsMember))
                {
                    var gymPunches = attendances.Where(IsMember).ToList();
                    if (gymPunches.Count > 0)
                    {
                        await _gymCheckInService.ProcessPunchesAsync(device, gymPunches);
                        attendances = attendances.Where(a => !IsMember(a)).ToList();
                        _logger.LogInformation("Device-SN-{SN}: {Count} gym member check-ins", device.SerialNumber, gymPunches.Count);
                        if (attendances.Count == 0)
                            return ClockResponses.Ok;
                    }
                }
            }
            catch (Exception ex)
            {
                _logger.LogError(ex, "Device-SN-{SN}: gym check-in processing failed", device.SerialNumber);
            }
        }

        // Luôn tạo phiếu phạt (đi trễ / về sớm / tái phạm) — kể cả khi đồng bộ log hàng loạt.
        try
        {
            await _attendanceService.UpdateShiftAttendancesAsync(attendances, device);
        }
        catch (Exception ex)
        {
            _logger.LogError(ex, "Device-SN-{SN}: failed to process penalty tickets for {Count} attendance rows",
                device.SerialNumber, attendances.Count);
        }

        var recentOnly = RecentOnly(attendances, RealtimeCutoffFor(device));

        if (!bulkSyncInProgress)
        {
            if (_googleSheetService != null)
            {
                try
                {
                    await _googleSheetService.PushAttendancesAsync(attendances, device);
                }
                catch (Exception ex)
                {
                    _logger.LogError(ex, "Device-SN-{SN}: failed to push attendance to Google Sheet", device.SerialNumber);
                }
            }

            if (device.DeviceType == DeviceType.Meal && _mealRecordService != null)
            {
                try
                {
                    await _mealRecordService.ProcessMealAttendancesAsync(attendances, device);
                }
                catch (Exception ex)
                {
                    _logger.LogError(ex, "Device-SN-{SN}: failed to process meal records", device.SerialNumber);
                }
            }
        }
        else
        {
            _logger.LogInformation(
                "Device-SN-{SN}: bulk sync — skipped sheets/shift for {Count} records (recent notify still allowed)",
                device.SerialNumber, attendances.Count);
        }

        // Luôn thông báo lần chấm gần đây — kể cả khi SyncAttendances kẹt ở Sent (tránh mất push khi đồng bộ log).
        if (_notificationService != null)
        {
            if (recentOnly.Count > 0)
            {
                try
                {
                    await _notificationService.NotifyNewAttendancesAsync(recentOnly, device);
                }
                catch (Exception ex)
                {
                    _logger.LogError(ex, "Device-SN-{SN}: failed to send real-time notification", device.SerialNumber);
                }
            }
            else if (attendances.Count > 0)
            {
                _logger.LogInformation(
                    "Device-SN-{SN}: skipped notifications for {Count} historical attendance rows (older than {Minutes} min)",
                    device.SerialNumber, attendances.Count, RealtimeNotifyWindow.TotalMinutes);
            }
        }

        return ClockResponses.Ok;
    }

    private async Task<bool> IsAttendanceBulkSyncInProgressAsync(Guid deviceId)
    {
        var pending = await _deviceCmdService.GetPendingCommandsAsync(deviceId);
        return pending.Any(c => c.CommandType == DeviceCommandTypes.SyncAttendances);
    }

    private async Task CompleteSyncAttendanceCommandsAsync(Guid deviceId)
    {
        try
        {
            var pending = await _deviceCmdService.GetPendingCommandsAsync(deviceId);
            foreach (var cmd in pending.Where(c => c.CommandType == DeviceCommandTypes.SyncAttendances))
            {
                await _deviceCmdService.UpdateCommandStatusAsync(cmd.Id, CommandStatus.Success);
                _logger.LogInformation("Completed SyncAttendances command {CommandId} for device {DeviceId}", cmd.Id, deviceId);
            }
        }
        catch (Exception ex)
        {
            _logger.LogError(ex, "Error completing SyncAttendances commands for device {DeviceId}", deviceId);
        }
    }
}
