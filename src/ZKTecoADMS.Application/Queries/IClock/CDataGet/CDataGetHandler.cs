using System.Text;
using Microsoft.Extensions.Logging;
using ZKTecoADMS.Application.Constants;
using ZKTecoADMS.Application.Interfaces;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Domain.Enums;

namespace ZKTecoADMS.Application.Queries.IClock.CDataGet;

public class CDataGetHandler(
    IDeviceService deviceService,
    IRepository<Attendance> attendanceRepository,
    IRepository<DeviceInfo> deviceInfoRepository,
    IDeviceCmdService deviceCmdService,
    IDeviceCapabilityService capabilityService,
    ILogger<CDataGetHandler> logger
    ) : IQueryHandler<CDataGetQuery, string>
{
    public async Task<string> Handle(CDataGetQuery request, CancellationToken cancellationToken)
    {
        var sn = request.SN;
        
        var device = await deviceService.GetDeviceBySerialNumberAsync(sn);

        if (device == null)
        {
            return ClockResponses.Fail;
        }

        // Ghi PushVersion từ handshake (máy LX35 không gửi INFO/options) → nhận đúng nhóm máy.
        if (!string.IsNullOrWhiteSpace(request.PushVer))
        {
            var info = await deviceInfoRepository.GetSingleAsync(di => di.DeviceId == device.Id);
            if (info != null && !string.Equals(info.PushVersion, request.PushVer, StringComparison.Ordinal))
            {
                await capabilityService.ApplyIdentityFromOptionsAsync(
                    device.Id, null, null, request.PushVer, null, null, cancellationToken);
                logger.LogInformation("[CDataGet] {SN} pushver={PushVer} recorded", sn, request.PushVer);
            }
        }

        // Máy hỏi giờ (do bắt tay có SyncTime=1) → trả giờ ĐỊA PHƯƠNG nơi đặt máy.
        // KHÔNG dùng DateTime.Now: container API chạy UTC (Dockerfile / compose không đặt TZ), nên
        // DateTime.Now gắn nhãn «+07:00» làm máy tự đặt lùi 7 tiếng.
        if (request.type != null && request.type == "time")
        {
            var deviceTime = DeviceTimeZone.FormatDeviceTime(device.TimeZoneMinutes);
            logger.LogInformation(
                "[CDataGet] {SN} hỏi giờ → {Time} ({Zone})",
                sn, deviceTime, DeviceTimeZone.Label(device.TimeZoneMinutes));
            return deviceTime;
        }

        // Thiết bị chưa liên kết cửa hàng → trả config cơ bản để máy xác nhận đã kết nối server
        if (!device.StoreId.HasValue)
        {
            logger.LogInformation("[CDataGet] Device {SN} connected but not linked to any store. Returning basic config.", sn);
            return $"GET OPTION FROM: {sn}\r\n" +
                   "ATTLOGStamp=9999\r\n" +
                   "OPERLOGStamp=9999\r\n" +
                   "ErrorDelay=30\r\n" +
                   "Delay=5\r\n" +
                   "TransTimes=00:00;14:05\r\n" +
                   "TransInterval=30\r\n" +
                   "TransFlag=AttLog\tOpLog\tEnrollUser\tChgUser\tEnrollFP\tChgFP\r\n" +
                   "Realtime=1\r\n" +
                   // Firmware đọc TimeZone dạng số nguyên giờ; «+07:00» có thể bị hiểu thành 0.
                   $"TimeZone={DeviceTimeZone.OptionValue(device.TimeZoneMinutes)}\r\n" +
                   "Timeout=20\r\n" +
                   "SyncTime=1\r\n" +
                   "ServerVer=2.0.4\r\n" +
                   "Encrypt=0";
        }

        // Heartbeat đã được cập nhật bởi DeviceActiveCheckBehaviour, không cần gọi lại

        // Nếu là PUSH device (có pushver), đảm bảo DeviceInfo tồn tại
        // DeviceInfo đầy đủ sẽ được cập nhật khi device POST table=options
        if (!string.IsNullOrEmpty(request.PushVer))
        {
            var existingInfo = await deviceInfoRepository.GetSingleAsync(di => di.DeviceId == device.Id);
            if (existingInfo == null)
            {
                var newInfo = new DeviceInfo
                {
                    DeviceId = device.Id,
                    FirmwareVersion = $"PUSH v{request.PushVer}"
                };
                await deviceInfoRepository.AddOrUpdateAsync(newInfo);
                logger.LogInformation("[CDataGet] Created initial DeviceInfo for PUSH device {SN}, pushver={PushVer}", sn, request.PushVer);
            }
        }

        // Kiểm tra xem có pending commands không (Created hoặc Sent)
        var pendingCommands = await deviceCmdService.GetPendingCommandsAsync(device.Id);
        var pendingList = pendingCommands.ToList();
        
        logger.LogInformation("[CDataGet] Device {SN} - Found {Count} pending commands (Created/Sent)", sn, pendingList.Count);
        foreach (var cmd in pendingList)
        {
            logger.LogInformation("[CDataGet] Pending command: Type={Type}, Status={Status}", cmd.CommandType, cmd.Status);
        }
        
        // Kiểm tra xem có pending SyncDeviceUsers command không
        var hasSyncUsersCommand = pendingList.Any(c => c.CommandType == DeviceCommandTypes.SyncDeviceUsers);

        // Kiểm tra xem có pending SyncAttendances command không
        var hasSyncAttendancesCommand = pendingList.Any(c => c.CommandType == DeviceCommandTypes.SyncAttendances);

        // Kiểm tra xem có pending SyncFingerprints command không
        var hasSyncFingerprintsCommand = pendingList.Any(c => c.CommandType == DeviceCommandTypes.SyncFingerprints);
        var hasSyncFacesCommand = pendingList.Any(c => c.CommandType == DeviceCommandTypes.SyncFaces);
        var hasSyncBioCommand = hasSyncFingerprintsCommand || hasSyncFacesCommand;

        // Remote enroll UI on device is interrupted by OPERLOG/BIODATA Stamp=0 storms.
        var enrollInProgress = pendingList.Any(c =>
            c.CommandType is DeviceCommandTypes.EnrollFace or DeviceCommandTypes.EnrollFingerprint
            && (c.Status == CommandStatus.Created || c.Status == CommandStatus.Sent));
        if (enrollInProgress)
        {
            hasSyncUsersCommand = false;
            hasSyncFingerprintsCommand = false;
            hasSyncFacesCommand = false;
            hasSyncBioCommand = false;
            hasSyncAttendancesCommand = false;
            logger.LogInformation(
                "[CDataGet] Device {SN} - enroll pending, suppressing stamp=0 so device can show enroll UI",
                sn);
        }
        
        // ATTLOGStamp=0 chỉ khi admin đã xếp lệnh SyncAttendances; còn lại chỉ chấm mới.
        var ATTLOGStamp = await AttendanceLogStampResolver.ResolveAsync(
            attendanceRepository,
            device.Id,
            hasSyncAttendancesCommand,
            cancellationToken);
        if (hasSyncAttendancesCommand)
        {
            logger.LogInformation(
                "[CDataGet] Device {SN} - manual SyncAttendances pending, ATTLOGStamp=0",
                sn);
        }
        
        // QUAN TRỌNG: OPERLOGStamp
        // - Nếu có lệnh SyncDeviceUsers, set OPERLOGStamp=0 để máy gửi lại toàn bộ user
        var operLogStamp = (hasSyncUsersCommand || hasSyncBioCommand) ? "0" : "9999";
        
        // QUAN TRỌNG: BIODATAStamp
        // - Nếu có lệnh SyncFingerprints, set BIODATAStamp=0 để máy gửi lại toàn bộ biometric
        // - Nếu không, set BIODATAStamp=9999 để không sync biometric
        var bioDataStamp = hasSyncBioCommand ? "0" : "9999";
        var photoStamp = hasSyncBioCommand ? "0" : "9999";
        
        if (hasSyncBioCommand)
        {
            logger.LogInformation(
                "[CDataGet] Device {SN} - bio sync pending, BIODATAStamp=0 PhotoStamp=0 (fp={Fp} face={Face})",
                sn, hasSyncFingerprintsCommand, hasSyncFacesCommand);
        }
        
        logger.LogInformation("[CDataGet] Device {SN} - hasSyncUsersCommand={HasSyncUsers}, hasSyncAttendancesCommand={HasSyncAtt}, hasSyncFingerprintsCommand={HasSyncFP}, ATTLOGStamp={AttStamp}, OPERLOGStamp={OpStamp}, BIODATAStamp={BioStamp}, PhotoStamp={Photo}", 
            sn, hasSyncUsersCommand, hasSyncAttendancesCommand, hasSyncFingerprintsCommand, ATTLOGStamp, operLogStamp, bioDataStamp, photoStamp);

        // Align with agap.top so SenseFace/ZAM polls /iclock/getrequest (AC_UNLOCK path).
        var profile = (await deviceInfoRepository.GetSingleAsync(di => di.DeviceId == device.Id))?.EngineProfile;
        var response = PushDeviceConfigBuilder.BuildGetOptionResponse(
            sn, ATTLOGStamp, operLogStamp, bioDataStamp, photoStamp,
            AdmsEngineProfiles.UsesDigitTransFlag(profile),
            device.TimeZoneMinutes);

        // KHÔNG đánh dấu Success sớm cho SyncDeviceUsers/SyncAttendances — máy cần nhiều lần poll
        // với OPERLOGStamp=0 / ATTLOGStamp=0 cho đến khi POST dữ liệu (OperLogStrategy / PostAttendancesStrategy).
        
        // Auto-complete stale SyncFingerprints commands (Sent > 2 minutes ago)
        // V8 firmware devices don't POST biometric data via ADMS, so the command stays Sent forever
        foreach (var cmd in pendingList.Where(c =>
                     (c.CommandType == DeviceCommandTypes.SyncFingerprints
                      || c.CommandType == DeviceCommandTypes.SyncFaces)
            && c.Status == CommandStatus.Sent && c.SentAt.HasValue
            && c.SentAt.Value < DateTime.Now.AddMinutes(-2)))
        {
            await deviceCmdService.UpdateCommandStatusAsync(cmd.Id, CommandStatus.Failed);
            logger.LogInformation("[CDataGet] Auto-failed stale SyncFingerprints/Faces for device {SN} (sent at {SentAt}) — ACK ≠ đã có file", sn, cmd.SentAt);
        }

        var (serverAttCount, localAttCount) = await GetAttendanceCountsAsync(device.Id, cancellationToken);

        // SyncAttendances: chỉ đóng khi server đã gần đủ máy hoặc máy im lặng đủ lâu.
        foreach (var cmd in pendingList.Where(c => c.CommandType == DeviceCommandTypes.SyncAttendances
            && c.Status == CommandStatus.Sent && c.SentAt.HasValue))
        {
            if (!AttendanceBulkSyncTracker.ShouldAutoCompleteStaleSync(
                    device.Id, cmd.SentAt!.Value, localAttCount, serverAttCount))
            {
                continue;
            }

            await deviceCmdService.UpdateCommandStatusAsync(cmd.Id, CommandStatus.Success);
            logger.LogInformation(
                "[CDataGet] Auto-completed SyncAttendances for {SN} (sent {SentAt}, server={Server}, machine={Machine})",
                sn, cmd.SentAt, serverAttCount, localAttCount);
        }

        foreach (var cmd in pendingList.Where(c => c.CommandType == DeviceCommandTypes.SyncDeviceUsers
            && c.Status == CommandStatus.Sent && c.SentAt.HasValue
            && c.SentAt.Value < DateTime.Now.AddMinutes(-10)))
        {
            await deviceCmdService.UpdateCommandStatusAsync(cmd.Id, CommandStatus.Success);
            logger.LogInformation("[CDataGet] Auto-completed stale SyncDeviceUsers command for device {SN} (sent at {SentAt})", sn, cmd.SentAt);
        }

        foreach (var cmd in pendingList.Where(c =>
                     AdmsEngineProfiles.ShouldSkipDeviceDelivery(c.CommandType, c.Command)
                     && (c.CommandType == DeviceCommandTypes.SyncDeviceUsers
                         || c.CommandType == DeviceCommandTypes.SyncAttendances)
                     && c.CreatedAt < DateTime.UtcNow.AddMinutes(-10)))
        {
            await deviceCmdService.UpdateCommandStatusAsync(cmd.Id, CommandStatus.Success);
            logger.LogInformation(
                "[CDataGet] Auto-completed stamp-sync {Type} for {SN} (created {CreatedAt})",
                cmd.CommandType, sn, cmd.CreatedAt);
        }

        // Gửi lệnh sync/check qua cdata (máy PUSH thường không gọi getrequest)
        // Stamp markers stay Created (not delivered) so Stamp=0 keeps pulling until auto-complete.
        var syncInlineCommands = pendingList
            .Where(c => c.Status == CommandStatus.Created
                && !AdmsEngineProfiles.ShouldSkipDeviceDelivery(c.CommandType, c.Command)
                && (c.CommandType == DeviceCommandTypes.SyncDeviceUsers
                    || c.CommandType == DeviceCommandTypes.SyncAttendances))
            .OrderByDescending(c => c.Priority)
            .ToList();

        // OpenDoor/CloseDoor: chỉ giao qua getrequest/ping (agap dialect).
        // Nhúng vào options=all → máy bỏ qua nhưng Status=Sent → ping không còn gì để gửi.
        var inlineCommands = pendingList
            .Where(c => c.Status == CommandStatus.Created
                && !AdmsEngineProfiles.ShouldSkipDeviceDelivery(c.CommandType, c.Command)
                && c.CommandType != DeviceCommandTypes.SyncDeviceUsers
                && c.CommandType != DeviceCommandTypes.SyncAttendances
                && c.CommandType != DeviceCommandTypes.SyncFingerprints
                && c.CommandType != DeviceCommandTypes.SyncFaces
                && c.CommandType != DeviceCommandTypes.PushFingerprint
                && c.CommandType != DeviceCommandTypes.PushFace
                && c.CommandType != DeviceCommandTypes.PushUserPic
                && c.CommandType != DeviceCommandTypes.AddDeviceUser
                && c.CommandType != DeviceCommandTypes.UpdateDeviceUser
                && c.CommandType != DeviceCommandTypes.OpenDoor
                && c.CommandType != DeviceCommandTypes.CloseDoor
                && c.CommandType != DeviceCommandTypes.EnrollFace)
            .OrderByDescending(c => c.Priority)
            .ToList();

        if (syncInlineCommands.Count > 0 || inlineCommands.Count > 0)
        {
            var sb = new StringBuilder(response);
            foreach (var cmd in syncInlineCommands)
            {
                sb.Append($"\r\n{ClockCommandBuilder.FormatWireCommand(cmd.CommandId, cmd.Command, cmd.CommandType)}");
                await deviceCmdService.UpdateCommandStatusAsync(cmd.Id, CommandStatus.Sent);
                logger.LogInformation("[CDataGet] Embedded SYNC command for {SN}: Type={Type}, Cmd={Cmd}", sn, cmd.CommandType, cmd.Command);
            }
            foreach (var cmd in inlineCommands)
            {
                sb.Append($"\r\n{ClockCommandBuilder.FormatWireCommand(cmd.CommandId, cmd.Command, cmd.CommandType)}");
                
                var waitForDeviceAck = cmd.CommandType == DeviceCommandTypes.EnrollFingerprint
                    || cmd.CommandType == DeviceCommandTypes.EnrollFace
                    || cmd.CommandType == DeviceCommandTypes.OpenDoor
                    || cmd.CommandType == DeviceCommandTypes.CloseDoor;
                var newStatus = waitForDeviceAck ? CommandStatus.Sent : CommandStatus.Success;
                await deviceCmdService.UpdateCommandStatusAsync(cmd.Id, newStatus);
                logger.LogInformation("[CDataGet] Embedded inline command for {SN}: Type={Type}, Status={Status}, Cmd={Cmd}", sn, cmd.CommandType, newStatus, cmd.Command);
            }
            response = sb.ToString();
        }

        return response;
    }

    private async Task<(int ServerCount, int LocalCount)> GetAttendanceCountsAsync(
        Guid deviceId,
        CancellationToken cancellationToken)
    {
        var serverCount = await attendanceRepository.CountAsync(
            a => a.DeviceId == deviceId,
            cancellationToken);
        var deviceInfo = await deviceInfoRepository.GetSingleAsync(
            di => di.DeviceId == deviceId,
            cancellationToken: cancellationToken);
        return (serverCount, deviceInfo?.AttendanceCount ?? 0);
    }
}