using System.Collections.Concurrent;
using System.Text;
using Microsoft.Extensions.Logging;
using ZKTecoADMS.Application.Constants;
using ZKTecoADMS.Application.Interfaces;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Domain.Enums;

namespace ZKTecoADMS.Application.Queries.IClock.GetRequest;

public class GetRequestHandler(
    IDeviceService deviceService,
    IDeviceCmdService deviceCmdService,
    IRepository<Attendance> attendanceRepository,
    IRepository<DeviceInfo> deviceInfoRepository,
    ILogger<GetRequestHandler> logger
    ) : ICommandHandler<GetRequestQuery, string>
{
    private static readonly ConcurrentDictionary<string, DateTime> LastManualSyncConfigPushUtc = new();

    /// <summary>Lệnh đặt giờ (CommandId) đã được gửi kèm cấu hình TimeZone trước — mỗi lệnh chỉ một lần.</summary>
    private static readonly ConcurrentDictionary<long, DateTime> TimeZoneConfigPushedFor = new();

    public async Task<string> Handle(GetRequestQuery request, CancellationToken cancellationToken)
    {
        var sn = request.SN;

        var device = await deviceService.GetDeviceBySerialNumberAsync(sn);
        if (device == null)
        {
            logger.LogWarning("[GetRequest] Device not found for SN: {SN}", sn);
            return ClockResponses.Ok;
        }

        if (!device.StoreId.HasValue)
        {
            logger.LogInformation("[GetRequest] Device {SN} not linked to any store. No commands.", sn);
            return ClockResponses.Ok;
        }

        logger.LogDebug("[GetRequest] Device found: SN={SN}, DeviceId={DeviceId}", sn, device.Id);

        if (!string.IsNullOrEmpty(request.Info))
        {
            await UpdateDeviceInfoAsync(device.Id, request.Info);
        }

        // Máy hỏi lệnh 5 giây một lần, và gần như lần nào cũng không có gì chờ. Không có lệnh Created / Sent nào thì
        // mọi bước bên dưới đều không làm gì — trả OK ngay sau MỘT truy vấn. Trước đây mỗi lần hỏi còn đếm lại toàn
        // bộ log chấm công của máy (COUNT tăng theo số dòng) và đọc bảng lệnh thêm ba lần.
        var pendingNow = (await deviceCmdService.GetPendingCommandsAsync(device.Id)).ToList();
        if (pendingNow.Count == 0)
            return ClockResponses.Ok;

        await AutoCompleteStaleSyncAttendancesAsync(device.Id, sn, pendingNow);
        await AutoCompleteStampSyncMarkersAsync(device.Id, sn);

        var commands = await deviceCmdService.GetCreatedCommandsAsync(device.Id);
        var deviceCommands = commands.ToList();

        logger.LogDebug("[GetRequest] Device {SN} (ID: {DeviceId}) - Found {Count} pending commands", sn, device.Id, deviceCommands.Count);

        if (deviceCommands.Count > 0)
        {
            // Đặt giờ: gửi lại cấu hình (có TimeZone= mới) TRƯỚC lệnh SET OPTION DateTime.
            // Máy tự chỉnh đồng hồ ở mỗi lần hỏi theo header Date (giờ GMT) + TimeZone nó nhận lúc
            // bắt tay. Đổi múi (VD Việt Nam → Pháp) mà máy vẫn giữ TimeZone=7 thì giờ vừa đặt bị
            // kéo về giờ Việt Nam sau vài giây (đã thấy thật 11/12/2026: Return=0 mà đồng hồ không đổi).
            var setTime = deviceCommands.FirstOrDefault(c => c.CommandType == DeviceCommandTypes.SetDeviceTime);
            if (setTime != null && TimeZoneConfigPushedFor.TryAdd(setTime.CommandId, DateTime.UtcNow))
            {
                foreach (var old in TimeZoneConfigPushedFor.Where(kv => DateTime.UtcNow - kv.Value > TimeSpan.FromHours(1)))
                    TimeZoneConfigPushedFor.TryRemove(old.Key, out _);

                var attStamp = await AttendanceLogStampResolver.ResolveAsync(
                    attendanceRepository, device.Id, fullSyncRequested: false, cancellationToken);
                var tzProfile = (await deviceInfoRepository.GetSingleAsync(di => di.DeviceId == device.Id))?.EngineProfile;
                logger.LogWarning(
                    "[GetRequest] Device {SN}: gửi cấu hình TimeZone={Tz} ({Label}) trước lệnh đặt giờ {CmdId}",
                    sn, DeviceTimeZone.OptionValue(device.TimeZoneMinutes),
                    DeviceTimeZone.Label(device.TimeZoneMinutes), setTime.CommandId);
                return PushDeviceConfigBuilder.BuildGetOptionResponse(sn, attStamp, "9999", "9999", "9999",
                    AdmsEngineProfiles.UsesDigitTransFlag(tzProfile), device.TimeZoneMinutes);
            }

            var hasStampMarker =deviceCommands.Any(c =>
                AdmsEngineProfiles.ShouldSkipDeviceDelivery(c.CommandType, c.Command));
            if (hasStampMarker)
            {
                var stampFirst = await TryBuildManualSyncPushConfigAsync(
                    device.Id, sn, device.TimeZoneMinutes, cancellationToken);
                if (stampFirst != null)
                {
                    logger.LogInformation(
                        "[GetRequest] Device {SN}: OPERLOGStamp=0 before QUERY (faster FP upload)",
                        sn);
                    return stampFirst;
                }
            }

            // Lệnh chỉ có nghĩa ngay lúc bấm: mở / đóng cửa quá 2 phút, đăng ký vân tay / khuôn mặt quá 10 phút → bỏ (Failed).
            // Trước đây không bao giờ hết hạn: máy mất mạng lúc lễ tân bấm «Mở cửa», có mạng lại sau nhiều giờ thì cửa tự
            // mở khi không có ai; lệnh đăng ký treo còn chặn «Tải chấm công».
            var nowUtc = DateTime.UtcNow;
            var expired = deviceCommands.Where(c =>
                    (c.CommandType is DeviceCommandTypes.OpenDoor or DeviceCommandTypes.CloseDoor
                        && c.CreatedAt < nowUtc.AddMinutes(-2))
                    || (c.CommandType is DeviceCommandTypes.EnrollFingerprint or DeviceCommandTypes.EnrollFace
                        && c.CreatedAt < nowUtc.AddMinutes(-10)))
                .ToList();
            foreach (var stale in expired)
            {
                await deviceCmdService.UpdateCommandStatusAsync(stale.Id, CommandStatus.Failed);
                logger.LogWarning("[GetRequest] Device {SN}: bỏ lệnh {Type} quá hạn (tạo {CreatedAt:u})",
                    sn, stale.CommandType, stale.CreatedAt);
            }
            if (expired.Count > 0)
                deviceCommands = deviceCommands.Except(expired).ToList();

            var deliverable = deviceCommands
                .Where(c => !AdmsEngineProfiles.ShouldSkipDeviceDelivery(c.CommandType, c.Command))
                .OrderByDescending(c => c.Priority)
                .ThenBy(c => c.CreatedAt)
                .ToList();

            var serializePush = deliverable.Count > 0 && deliverable[0].CommandType is
                DeviceCommandTypes.PushFingerprint
                or DeviceCommandTypes.PushFace
                or DeviceCommandTypes.PushUserPic
                or DeviceCommandTypes.AddDeviceUser
                or DeviceCommandTypes.UpdateDeviceUser;

            var toSend = serializePush ? deliverable.Take(1) : deliverable.AsEnumerable();

            var response = new StringBuilder();
            foreach (var command in toSend)
            {
                var cmd = ClockCommandBuilder.FormatWireCommand(command.CommandId, command.Command, command.CommandType);
                // Match agap.top wire: CRLF between command lines (AppendLine is LF-only on Linux).
                response.Append(cmd).Append("\r\n");

                logger.LogInformation("[GetRequest] Sending command to device {SN}: {Cmd}", sn, cmd);

                await deviceCmdService.UpdateCommandStatusAsync(command.Id, CommandStatus.Sent);
            }

            if (response.Length > 0)
                return response.ToString();
        }

        // Máy getrequest-only: nhúng GET OPTION với Stamp=0 khi Sync user/ATT pending.
        var pushConfig = await TryBuildManualSyncPushConfigAsync(
            device.Id, sn, device.TimeZoneMinutes, cancellationToken);
        if (pushConfig != null)
        {
            logger.LogInformation(
                "[GetRequest] Device {SN}: pushing GET OPTION for manual stamp sync",
                sn);
            return pushConfig;
        }

        return ClockResponses.Ok;
    }

    /// <summary>
    /// Máy chỉ poll getrequest (không GET cdata) — ép ATTLOGStamp/OPERLOGStamp=0 khi đồng bộ thủ công.
    /// </summary>
    private async Task<string?> TryBuildManualSyncPushConfigAsync(
        Guid deviceId,
        string sn,
        int? timeZoneMinutes,
        CancellationToken cancellationToken)
    {
        var pending = (await deviceCmdService.GetPendingCommandsAsync(deviceId)).ToList();

        // Stamp=0 storms interrupt remote enroll UI (face/FP) on Android/ZAM devices.
        if (pending.Any(c =>
                (c.CommandType is DeviceCommandTypes.EnrollFace
                    or DeviceCommandTypes.EnrollFingerprint)
                && (c.Status == CommandStatus.Created || c.Status == CommandStatus.Sent)))
        {
            return null;
        }

        var syncAtt = pending.Any(c => c.CommandType == DeviceCommandTypes.SyncAttendances);
        var syncUsers = pending.Any(c => c.CommandType == DeviceCommandTypes.SyncDeviceUsers);
        var syncBio = pending.Any(c =>
            c.CommandType is DeviceCommandTypes.SyncFingerprints or DeviceCommandTypes.SyncFaces);
        if (!syncAtt && !syncUsers && !syncBio)
            return null;

        if (LastManualSyncConfigPushUtc.TryGetValue(sn, out var lastPush)
            && DateTime.UtcNow - lastPush < TimeSpan.FromSeconds(8))
        {
            return null;
        }

        LastManualSyncConfigPushUtc[sn] = DateTime.UtcNow;

        var attStamp = syncAtt
            ? "0"
            : await AttendanceLogStampResolver.ResolveAsync(
                attendanceRepository, deviceId, fullSyncRequested: false, cancellationToken);
        var operStamp = (syncUsers || syncBio) ? "0" : "9999";
        var bioStamp = syncBio ? "0" : "9999";
        var photoStamp = syncBio ? "0" : "9999";

        logger.LogInformation(
            "[GetRequest] Stamp config for {SN}: SyncUsers={Users} SyncAtt={Att} SyncBio={Bio} OPERLOGStamp={Op} ATTLOGStamp={AttStamp} BIODATAStamp={BioStamp} PhotoStamp={Photo}",
            sn, syncUsers, syncAtt, syncBio, operStamp, attStamp, bioStamp, photoStamp);

        var profile = (await deviceInfoRepository.GetSingleAsync(di => di.DeviceId == deviceId))?.EngineProfile;
        return PushDeviceConfigBuilder.BuildGetOptionResponse(sn, attStamp, operStamp, bioStamp, photoStamp,
            AdmsEngineProfiles.UsesDigitTransFlag(profile), timeZoneMinutes);
    }

    /// <summary>
    /// Stamp sync markers stay Created (not delivered). Complete after window so stamp=0
    /// has time to pull OPERLOG/ATTLOG; longer than before because getrequest-only devices are slow.
    /// Also clear stuck Sent Sync* (legacy DATA QUERY) — Status=Sent forever keeps OPERLOGStamp=0
    /// and prevents face enroll UI from staying on screen.
    /// </summary>
    private async Task AutoCompleteStampSyncMarkersAsync(Guid deviceId, string sn)
    {
        var pending = await deviceCmdService.GetPendingCommandsAsync(deviceId);
        var cutoff = DateTime.UtcNow.AddMinutes(-10);
        var stuckCutoff = DateTime.UtcNow.AddMinutes(-2);
        foreach (var cmd in pending.Where(c =>
                     c.CommandType is DeviceCommandTypes.SyncDeviceUsers
                         or DeviceCommandTypes.SyncAttendances
                         or DeviceCommandTypes.SyncFingerprints
                         or DeviceCommandTypes.SyncFaces))
        {
            var created = cmd.CreatedAt;
            var anchor = cmd.SentAt ?? created;
            if (anchor.Kind == DateTimeKind.Unspecified)
                anchor = DateTime.SpecifyKind(anchor, DateTimeKind.Utc);
            var utc = anchor.ToUniversalTime();

            var isMarker = AdmsEngineProfiles.ShouldSkipDeviceDelivery(cmd.CommandType, cmd.Command);
            var isStuckSentQuery = cmd.Status == CommandStatus.Sent && !isMarker;

            if (isMarker && utc > cutoff)
                continue;
            if (isStuckSentQuery && utc > stuckCutoff)
                continue;
            if (!isMarker && !isStuckSentQuery)
                continue;

            // QUERY FINGERTMP/FACE: ACK ≠ đã có file trên server. Đánh Failed, không giả Success.
            var done = isStuckSentQuery
                && cmd.CommandType is DeviceCommandTypes.SyncFingerprints
                    or DeviceCommandTypes.SyncFaces
                ? CommandStatus.Failed
                : CommandStatus.Success;
            await deviceCmdService.UpdateCommandStatusAsync(cmd.Id, done);
            logger.LogInformation(
                "[GetRequest] Auto-completed sync {Type} {CommandId} for {SN} (marker={Marker}, stuckSent={Stuck})",
                cmd.CommandType, cmd.Id, sn, isMarker, isStuckSentQuery);
        }
    }

    private async Task AutoCompleteStaleSyncAttendancesAsync(
        Guid deviceId, string sn, IReadOnlyCollection<DeviceCommand> pending)
    {
        var candidates = pending.Where(c =>
                c.CommandType == DeviceCommandTypes.SyncAttendances
                && c.Status == CommandStatus.Sent
                && c.SentAt.HasValue
                && !AdmsEngineProfiles.ShouldSkipDeviceDelivery(c.CommandType, c.Command))
            .ToList();
        // Chỉ đếm log chấm công khi thật sự có lệnh đồng bộ đang chờ hoàn tất.
        if (candidates.Count == 0) return;

        var serverCount = await attendanceRepository.CountAsync(a => a.DeviceId == deviceId);
        var deviceInfo = await deviceInfoRepository.GetSingleAsync(di => di.DeviceId == deviceId);
        var localCount = deviceInfo?.AttendanceCount ?? 0;

        foreach (var cmd in candidates)
        {
            if (!AttendanceBulkSyncTracker.ShouldAutoCompleteStaleSync(
                    deviceId, cmd.SentAt!.Value, localCount, serverCount))
            {
                continue;
            }

            await deviceCmdService.UpdateCommandStatusAsync(cmd.Id, CommandStatus.Success);
            logger.LogInformation(
                "[GetRequest] Auto-completed SyncAttendances {CommandId} for {SN} (server={Server}, machine={Machine})",
                cmd.Id, sn, serverCount, localCount);
        }
    }

    private async Task UpdateDeviceInfoAsync(Guid deviceId, string info)
    {
        var deviceInfo = await deviceInfoRepository.GetSingleAsync(di => di.DeviceId == deviceId) ?? new DeviceInfo
        {
            DeviceId = deviceId
        };

        var infoParts = info.Split(',', StringSplitOptions.None);

        if (infoParts.Length > 0 && !string.IsNullOrWhiteSpace(infoParts[0]))
        {
            deviceInfo.FirmwareVersion = infoParts[0].Trim();
        }

        if (infoParts.Length > 1 && int.TryParse(infoParts[1], out var enrolledUsers))
        {
            deviceInfo.EnrolledUserCount = enrolledUsers;
        }

        if (infoParts.Length > 2 && int.TryParse(infoParts[2], out var fingerprintCount))
        {
            deviceInfo.FingerprintCount = fingerprintCount;
        }

        if (infoParts.Length > 3 && int.TryParse(infoParts[3], out var attendanceCount))
        {
            deviceInfo.AttendanceCount = attendanceCount;
        }

        if (infoParts.Length > 4 && !string.IsNullOrWhiteSpace(infoParts[4]))
        {
            deviceInfo.DeviceIp = infoParts[4].Trim();
        }

        if (infoParts.Length > 5 && !string.IsNullOrWhiteSpace(infoParts[5]))
        {
            deviceInfo.FingerprintVersion = infoParts[5].Trim();
        }

        if (infoParts.Length > 6 && !string.IsNullOrWhiteSpace(infoParts[6]))
        {
            deviceInfo.FaceVersion = infoParts[6].Trim();
        }

        if (infoParts.Length > 7 && !string.IsNullOrWhiteSpace(infoParts[7]))
        {
            deviceInfo.FaceTemplateCount = infoParts[7].Trim();
        }

        if (infoParts.Length > 8 && !string.IsNullOrWhiteSpace(infoParts[8]))
        {
            deviceInfo.DevSupportData = infoParts[8].Trim();
        }

        await deviceInfoRepository.AddOrUpdateAsync(deviceInfo);
    }
}
