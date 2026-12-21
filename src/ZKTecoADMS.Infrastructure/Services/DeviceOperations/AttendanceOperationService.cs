using System.Globalization;
using Microsoft.Extensions.Logging;
using ZKTecoADMS.Application.Interfaces;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Domain.Enums;
using ZKTecoADMS.Domain.Repositories;

namespace ZKTecoADMS.Core.Services.DeviceOperations;

/// <summary>
/// Service for parsing and processing attendance data from device attendance logs.
/// </summary>
public class AttendanceOperationService(
    ILogger<AttendanceOperationService> logger,
    IRepository<Attendance> attendanceRepository,
    IDeviceUserService employeeService) : IAttendanceOperationService
{
    // Field indices based on TFT protocol
    // Format: [PIN]\t[Punch date/time]\t[Attendance State]\t[Verify Mode]\t[Workcode]\t[Reserved 1]\t[Reserved 2]
    private const int PIN_INDEX = 0;
    private const int PUNCH_DATETIME_INDEX = 1;
    private const int ATTENDANCE_STATE_INDEX = 2;
    private const int VERIFY_MODE_INDEX = 3;
    private const int WORKCODE_INDEX = 4;
    private const int MIN_FIELD_COUNT = 4; // Minimum required fields
    private const int EXPECTED_FIELD_COUNT = 7;
    private const string DATETIME_FORMAT = "yyyy-MM-dd HH:mm:ss";

    /// <summary>
    /// Parses and processes attendance data from device log format.
    /// </summary>
    public async Task<List<Attendance>> ProcessAttendancesFromDeviceAsync(Device device, string body)
    {
        var attendanceLines = ExtractAttendanceLines(body);
        logger.LogInformation("Device SN-{SN}: processed {Count} attendance lines from device {DeviceName}",
            device.SerialNumber, attendanceLines.Count, device.DeviceName);

        var attendances = await ProcessAttendanceLinesAsync(device, attendanceLines);
        logger.LogInformation("Device SN-{SN}: parsed {Count} attendance records from device {DeviceName}",
            device.SerialNumber, attendances.Count, device.DeviceName);

        return attendances;
    }

    private static List<string> ExtractAttendanceLines(string body)
    {
        return body.Split(['\n', '\r'], StringSplitOptions.RemoveEmptyEntries)
                   .Where(line => !string.IsNullOrWhiteSpace(line))
                   .ToList();
    }

    private static string BatchDedupeKey(string pin, DateTime attendanceTime) =>
        $"{pin}|{attendanceTime:yyyy-MM-dd HH:mm:ss}";

    private async Task<List<Attendance>> ProcessAttendanceLinesAsync(Device device, List<string> lines)
    {
        var attendances = new List<Attendance>();
        var batchKeys = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        var duplicateCount = 0;
        var inBatchDupCount = 0;
        var parseFailCount = 0;
        var invalidFieldCount = 0;

        // Trước đây mỗi dòng 2–3 truy vấn (kiểm trùng + tra người dùng theo PIN) → máy gửi lại vài nghìn dòng là
        // vài nghìn lượt hỏi DB trong một request. Nạp sẵn: lần chấm đã có trong khoảng thời gian của lô (một truy vấn,
        // khi lô không trải quá 45 ngày) và người dùng theo từng PIN (một lần mỗi PIN).
        _existingKeys = null;
        _pinCache = new Dictionary<string, DeviceUser?>(StringComparer.Ordinal);
        var times = new List<DateTime>();
        foreach (var line in lines)
        {
            var f = SplitLineIntoFields(line);
            if (f.Length < MIN_FIELD_COUNT) continue;
            if (DateTime.TryParseExact(f[PUNCH_DATETIME_INDEX].Trim(), DATETIME_FORMAT, CultureInfo.InvariantCulture,
                    DateTimeStyles.None, out var t) && t.Year >= 2015)
                times.Add(t);
        }
        if (times.Count > 1)
        {
            var minT = times.Min();
            var maxT = times.Max();
            if ((maxT - minT).TotalDays <= 45)
            {
                var existing = await attendanceRepository.GetAllAsync(
                    a => a.DeviceId == device.Id && a.AttendanceTime >= minT && a.AttendanceTime <= maxT);
                _existingKeys = existing.Select(a => BatchDedupeKey(a.PIN, a.AttendanceTime))
                    .ToHashSet(StringComparer.OrdinalIgnoreCase);
            }
        }

        foreach (var line in lines)
        {
            try
            {
                var fields = SplitLineIntoFields(line);
                if (!ValidateFieldCount(fields, line))
                {
                    invalidFieldCount++;
                    continue;
                }

                var attendance = await TryProcessAttendanceLineAsync(device, line, fields, batchKeys);
                if (attendance != null)
                {
                    attendances.Add(attendance);
                }
                else if (fields.Length >= MIN_FIELD_COUNT)
                {
                    var data = ParseAttendanceFields(fields);
                    if (data == null)
                        parseFailCount++;
                    else if (!batchKeys.Contains(BatchDedupeKey(data.PIN, data.AttendanceTime))
                             && await IsDuplicateAttendanceAsync(device.Id, data))
                        duplicateCount++;
                    else
                        inBatchDupCount++;
                }
            }
            catch (Exception ex)
            {
                logger.LogError(ex, "Unexpected error processing attendance line from device {DeviceId}: {Line}",
                    device.Id, line);
            }
        }

        logger.LogWarning(
            "Device {DeviceId}: Processed {Total} lines -> {Valid} valid, {Dup} db-dup, {InBatch} in-batch-dup, {ParseFail} parse failures, {FieldFail} field failures",
            device.Id, lines.Count, attendances.Count, duplicateCount, inBatchDupCount, parseFailCount, invalidFieldCount);

        return attendances;
    }

    private async Task<Attendance?> TryProcessAttendanceLineAsync(
        Device device,
        string line,
        string[] fields,
        HashSet<string> batchKeys)
    {
        if (!ValidateFieldCount(fields, line))
        {
            return null;
        }

        var attendanceData = ParseAttendanceFields(fields);
        if (attendanceData == null)
        {
            logger.LogWarning("Failed to parse attendance data from line: {Line}", line);
            return null;
        }

        var batchKey = BatchDedupeKey(attendanceData.PIN, attendanceData.AttendanceTime);
        if (!batchKeys.Add(batchKey))
        {
            logger.LogWarning(
                "Duplicate line in same ATTLOG batch skipped for PIN {PIN} at {Time} on device {DeviceId}",
                attendanceData.PIN, attendanceData.AttendanceTime, device.Id);
            return null;
        }

        if (await IsDuplicateAttendanceAsync(device.Id, attendanceData))
        {
            logger.LogWarning("Duplicate attendance record skipped for PIN {PIN} at {Time} on device {DeviceId}",
                attendanceData.PIN, attendanceData.AttendanceTime, device.Id);
            return null;
        }

        return await CreateAttendanceRecordAsync(device.Id, attendanceData);
    }

    private static string[] SplitLineIntoFields(string line)
    {
        if (line.Contains('\t'))
        {
            return line.Split('\t', StringSplitOptions.None);
        }

        // Một số firmware PUSH: "PIN yyyy-MM-dd HH:mm:ss state verify ..."
        var parts = line.Split(' ', StringSplitOptions.RemoveEmptyEntries);
        if (parts.Length >= 5
            && parts[1].Length == 10
            && parts[1][4] == '-'
            && parts[2].Length >= 8
            && parts[2][2] == ':')
        {
            return
            [
                parts[0],
                $"{parts[1]} {parts[2]}",
                parts[3],
                parts.Length > 4 ? parts[4] : "0",
                parts.Length > 5 ? parts[5] : "0"
            ];
        }

        return parts;
    }

    private bool ValidateFieldCount(string[] fields, string line)
    {
        if (fields.Length < MIN_FIELD_COUNT)
        {
            logger.LogWarning(
                "Invalid attendance record format. Expected at least {Min} fields but got {Actual}. Line: {Line}",
                MIN_FIELD_COUNT, fields.Length, line);
            // Log hex representation of the first 50 chars for debugging tab characters
            var hex = string.Join(" ", line.Take(60).Select(c => $"{(int)c:X2}({c})"));
            logger.LogWarning("Line hex dump (first 60 chars): {Hex}", hex);
            return false;
        }

        if (fields.Length < EXPECTED_FIELD_COUNT)
        {
            logger.LogDebug(
                "Attendance record has fewer fields than expected. Expected {Expected} but got {Actual}",
                EXPECTED_FIELD_COUNT, fields.Length);
        }

        return true;
    }

    private HashSet<string>? _existingKeys;
    private Dictionary<string, DeviceUser?>? _pinCache;

    private async Task<bool> IsDuplicateAttendanceAsync(Guid deviceId, AttendanceData attendanceData)
    {
        if (_existingKeys != null)
            return _existingKeys.Contains(BatchDedupeKey(attendanceData.PIN, attendanceData.AttendanceTime));
        return await attendanceRepository.ExistsAsync(a => 
            a.DeviceId == deviceId && 
            a.PIN == attendanceData.PIN && 
            a.AttendanceTime == attendanceData.AttendanceTime);
    }

    private async Task<Attendance> CreateAttendanceRecordAsync(Guid deviceId, AttendanceData attendanceData)
    {
        DeviceUser? employee;
        if (_pinCache != null && _pinCache.TryGetValue(attendanceData.PIN, out var cached))
            employee = cached;
        else
        {
            employee = await employeeService.GetDeviceUserByPinAsync(deviceId, attendanceData.PIN);
            _pinCache?.TryAdd(attendanceData.PIN, employee);
        }

        return new Attendance
        {
            Id = Guid.NewGuid(),
            DeviceId = deviceId,
            PIN = attendanceData.PIN,
            AttendanceTime = attendanceData.AttendanceTime,
            AttendanceState = attendanceData.AttendanceState,
            VerifyMode = attendanceData.VerifyMode,
            WorkCode = attendanceData.WorkCode,
            // Navigation Employee → DeviceUser (FK AttendanceLogs.EmployeeId → DeviceUsers.Id).
            EmployeeId = employee?.Id
        };
    }

    private AttendanceData? ParseAttendanceFields(string[] fields)
    {
        try
        {
            var pin = ExtractPin(fields);
            var attendanceTime = ParseAttendanceTime(fields);
            var attendanceState = ParseAttendanceState(fields);
            var verifyMode = ParseVerifyMode(fields);
            var workCode = ExtractWorkCode(fields);

            if (attendanceTime == null || attendanceState == null)
            {
                return null;
            }

            return new AttendanceData
            {
                PIN = pin,
                AttendanceTime = attendanceTime.Value,
                AttendanceState = attendanceState.Value,
                VerifyMode = verifyMode,
                WorkCode = workCode
            };
        }
        catch (Exception ex)
        {
            logger.LogError(ex, "Error parsing attendance fields");
            return null;
        }
    }

    private static string ExtractPin(string[] fields)
    {
        return fields[PIN_INDEX].Trim();
    }

    private DateTime? ParseAttendanceTime(string[] fields)
    {
        var dateTimeString = fields[PUNCH_DATETIME_INDEX].Trim();

        if (DateTime.TryParseExact(
            dateTimeString,
            DATETIME_FORMAT,
            CultureInfo.InvariantCulture,
            DateTimeStyles.None,
            out var attendanceTime))
        {
            // Máy mất pin đồng hồ gửi năm 2000 / 2099 → bỏ: trước đây vẫn ghi và tạo phiếu phạt cho năm 2000, khoảng
            // ngày khi nạp dữ liệu phình ra hàng chục năm. Giờ máy là giờ VN (UTC+7), cho lệch tối đa 1 ngày.
            if (attendanceTime.Year < 2015 || attendanceTime > DateTime.UtcNow.AddHours(7).AddDays(1))
            {
                logger.LogWarning("Bỏ lần chấm giờ không hợp lệ (đồng hồ máy sai?): {DateTime}", dateTimeString);
                return null;
            }
            return attendanceTime;
        }

        logger.LogWarning("Failed to parse datetime: {DateTime}. Expected format: {Format}",
            dateTimeString, DATETIME_FORMAT);
        return null;
    }

    private AttendanceStates? ParseAttendanceState(string[] fields)
    {
        var stateString = fields[ATTENDANCE_STATE_INDEX].Trim();

        if (int.TryParse(stateString, out var stateValue))
        {
            return MapAttendanceState(stateValue);
        }

        logger.LogWarning("Failed to parse attendance state: {State}", stateString);
        return null;
    }

    private VerifyModes ParseVerifyMode(string[] fields)
    {
        if (fields.Length <= VERIFY_MODE_INDEX)
        {
            return VerifyModes.Unknown;
        }

        var verifyModeString = fields[VERIFY_MODE_INDEX].Trim();

        if (int.TryParse(verifyModeString, out var verifyModeValue))
        {
            return MapVerifyMode(verifyModeValue);
        }

        logger.LogDebug("Failed to parse verify mode: {VerifyMode}. Using Unknown", verifyModeString);
        return VerifyModes.Unknown;
    }

    private static string? ExtractWorkCode(string[] fields)
    {
        if (fields.Length <= WORKCODE_INDEX)
        {
            return null;
        }

        var workCode = fields[WORKCODE_INDEX].Trim();
        return string.IsNullOrWhiteSpace(workCode) ? null : workCode;
    }

    /// <summary>
    /// Maps device attendance state values to our enum.
    /// ZKTeco: 0=Check In, 1=Check Out, 2=Break Out, 3=Break In, 4=Meal Out, 5=Meal In.
    /// Break/Meal không dùng trong nghiệp vụ ca (dễ làm trống tổng hợp theo ca) —
    /// ghi như CheckIn. Chỉ giữ CheckIn / CheckOut từ máy.
    /// </summary>
    private static AttendanceStates MapAttendanceState(int stateValue)
    {
        return stateValue switch
        {
            1 => AttendanceStates.CheckOut,
            // 0 CheckIn; 2–5 Break/Meal → CheckIn
            _ => AttendanceStates.CheckIn,
        };
    }

    /// <summary>
    /// Maps device verify mode values to our enum.
    /// Based on ZKTeco device protocol verification methods.
    /// </summary>
    private static VerifyModes MapVerifyMode(int modeValue)
    {
        return modeValue switch
        {
            0 => VerifyModes.Password,
            1 => VerifyModes.Finger,
            2 => VerifyModes.Badge,
            3 => VerifyModes.PIN,
            4 => VerifyModes.PINAndFingerprint,
            5 => VerifyModes.FingerAndPassword,
            6 => VerifyModes.BadgeAndFinger,
            7 => VerifyModes.BadgeAndPassword,
            8 => VerifyModes.BadgeAndPasswordAndFinger,
            9 => VerifyModes.PINAndPasswordAndFinger,
            15 => VerifyModes.Face,
            _ => VerifyModes.Unknown
        };
    }

    /// <summary>
    /// Internal data transfer object for parsed attendance data
    /// </summary>
    private class AttendanceData
    {
        public required string PIN { get; set; }
        public DateTime AttendanceTime { get; set; }
        public AttendanceStates AttendanceState { get; set; }
        public VerifyModes VerifyMode { get; set; }
        public string? WorkCode { get; set; }
    }
}
