using Microsoft.AspNetCore.SignalR;
using Microsoft.EntityFrameworkCore;
using Microsoft.Extensions.DependencyInjection;
using ZKTecoADMS.Api.Hubs;
using ZKTecoADMS.Application.Helpers;
using ZKTecoADMS.Application.Interfaces;
using ZKTecoADMS.Application.Notifications;
using ZKTecoADMS.Domain.Entities;
using ZKTecoADMS.Domain.Enums;
using ZKTecoADMS.Domain.Repositories;
using ZKTecoADMS.Infrastructure;

namespace ZKTecoADMS.Api.Services;

/// <summary>
/// Báo chấm công tức thời: chính nhân viên, quản lý phòng ban / quản lý trực tiếp, và chủ, giám đốc, quản lý thấy được chi nhánh
/// của NHÂN VIÊN đó (<see cref="AttendanceAudience"/>). Trước đây mọi quản lý trong cửa hàng đều nhận, kể cả chi nhánh khác.
/// </summary>
public class AttendanceNotificationService : IAttendanceNotificationService
{
    private readonly IHubContext<AttendanceHub> _hubContext;
    private readonly ILogger<AttendanceNotificationService> _logger;
    private readonly IServiceScopeFactory _serviceScopeFactory;

    public AttendanceNotificationService(
        IHubContext<AttendanceHub> hubContext,
        ILogger<AttendanceNotificationService> logger,
        IServiceScopeFactory serviceScopeFactory)
    {
        _hubContext = hubContext;
        _logger = logger;
        _serviceScopeFactory = serviceScopeFactory;
    }

    /// <summary>
    /// Đồng bộ lịch sử từ máy không được tạo thông báo. Chỉ lần chấm trong 24 giờ gần nhất.
    /// </summary>
    private static bool IsLivePunch(DateTime attendanceTime)
    {
        var cutoffUtc = DateTime.UtcNow.AddHours(-24);
        if (attendanceTime.Kind == DateTimeKind.Utc)
            return attendanceTime >= cutoffUtc;
        if (attendanceTime.Kind == DateTimeKind.Local)
            return attendanceTime.ToUniversalTime() >= cutoffUtc;
        // Giờ tường (thường là giờ VN, Kind = Unspecified).
        return attendanceTime >= DateTime.UtcNow.AddHours(7).AddHours(-24)
               || attendanceTime >= cutoffUtc;
    }

    /// <summary>Lô máy đẩy lên: quản lý nhận riêng chừng này lượt mới nhất, phần còn lại gộp một dòng.</summary>
    internal const int IndividualRows = 5;

    /// <summary>Chỉ tra vào / ra, ca, trễ cho chừng này lượt mới nhất của lô (mỗi lượt vài truy vấn, máy đang chờ trả lời).</summary>
    private const int DetailedPunches = 30;

    private sealed record Punch(Attendance Attendance, DeviceUser? User, string? Name);

    public async Task NotifyNewAttendanceAsync(
        Attendance attendance,
        Device device,
        DeviceUser? user,
        string? employeeNameOverride = null,
        string? branchLabel = null)
    {
        try
        {
            if (!IsLivePunch(attendance.AttendanceTime))
                return;

            using var scope = _serviceScopeFactory.CreateScope();
            await DeliverAsync(scope, device, [new Punch(attendance, user, employeeNameOverride)], branchLabel);
        }
        catch (Exception ex)
        {
            _logger.LogError(ex, "Failed to send attendance notification");
        }
    }

    public async Task NotifyNewAttendancesAsync(IEnumerable<Attendance> attendances, Device device)
    {
        try
        {
            var attendanceList = attendances.Where(a => IsLivePunch(a.AttendanceTime))
                .OrderByDescending(a => a.AttendanceTime).ToList();
            if (attendanceList.Count == 0) return;
            var pins = attendanceList.Select(a => a.PIN).Where(p => !string.IsNullOrEmpty(p)).Distinct().ToList();

            using var scope = _serviceScopeFactory.CreateScope();
            var userRepository = scope.ServiceProvider.GetRequiredService<IRepository<DeviceUser>>();
            var deviceId = device.Id;
            var users = await userRepository.GetAllAsync(
                u => u.DeviceId == deviceId && pins.Contains(u.Pin),
                includeProperties: new[] { "Employee" }
            );
            var userDict = users.GroupBy(u => u.Pin).ToDictionary(g => g.Key, g => g.First());

            await DeliverAsync(scope, device, attendanceList
                .Select(a => new Punch(a, string.IsNullOrEmpty(a.PIN) ? null : userDict.GetValueOrDefault(a.PIN), null))
                .ToList(), null);
        }
        catch (Exception ex)
        {
            _logger.LogError(ex, "Failed to send batch attendance notifications");
        }
    }

    /// <summary>
    /// Lưu và báo các lượt chấm (mới nhất trước). Mỗi nhân viên nhận đủ lượt của mình; quản lý nhận riêng
    /// <see cref="IndividualRows"/> lượt mới nhất, các lượt còn lại gộp thành một dòng «N lượt chấm công khác».
    /// Trước đây máy đẩy một lô nhiều hơn 5 lượt thì phần sau không báo cho ai, kể cả chính người chấm.
    /// </summary>
    private async Task DeliverAsync(IServiceScope scope, Device device, List<Punch> punches, string? placeLabel)
    {
        var db = scope.ServiceProvider.GetRequiredService<ZKTecoDbContext>();
        var notificationRepo = scope.ServiceProvider.GetRequiredService<IRepository<Notification>>();
        var audience = await AttendanceAudience.LoadAsync(db, device,
            punches.Select(p => p.User?.Employee).ToList(), _logger);
        var now = DateTime.UtcNow;
        var places = new Dictionary<Guid, string?>();
        var own = new List<Notification>();                                   // lượt của chính người nhận
        var others = new Dictionary<Guid, List<(Notification Row, bool Muted)>>(); // lượt của người khác
        var rest = new Dictionary<Guid, List<(Punch Punch, bool Muted)>>();

        for (var i = 0; i < punches.Count; i++)
        {
            var punch = punches[i];
            var employee = punch.User?.Employee;
            var targets = audience.For(employee);
            if (targets.Count == 0)
            {
                _logger.LogDebug("Không có người nhận thông báo chấm công cho PIN {PIN}", punch.Attendance.PIN);
                continue;
            }
            var branchKey = employee?.BranchId ?? Guid.Empty;
            if (!places.TryGetValue(branchKey, out var place))
                places[branchKey] = place = placeLabel ?? await ResolveBranchLabelAsync(scope, device, employee);

            var self = employee?.ApplicationUserId;
            var shown = targets.Where(t => t.UserId == self
                || others.GetValueOrDefault(t.UserId)?.Count is null or < IndividualRows).ToList();
            foreach (var t in targets.Except(shown))
            {
                if (!rest.TryGetValue(t.UserId, out var more)) rest[t.UserId] = more = [];
                more.Add((punch, t.Muted));
            }
            if (shown.Count == 0) continue;

            // Lượt mới nhất đứng đầu lô → lùi dần từng mili giây để danh sách thông báo giữ đúng thứ tự.
            var rows = await SendPunchAsync(punch, device, shown, place, now.AddMilliseconds(-i), detailed: i < DetailedPunches);
            foreach (var row in rows)
            {
                if (row.TargetUserId == self) { own.Add(row); continue; }
                if (!others.TryGetValue(row.TargetUserId!.Value, out var list)) others[row.TargetUserId!.Value] = list = [];
                list.Add((row, row.IsRead));
            }
        }

        var summaries = rest.Select(r => SummaryRow(r.Key, device, r.Value.Select(x => x.Punch).ToList(),
            now.AddMilliseconds(-punches.Count), r.Value.All(x => x.Muted))).ToList();
        var all = own.Concat(others.Values.SelectMany(v => v.Select(x => x.Row))).Concat(summaries).ToList();
        if (all.Count == 0) return;
        await notificationRepo.AddRangeAsync(all);

        // Người đã tắt loại chấm công: chỉ lưu (đã đọc), không báo.
        var loud = all.Where(n => !n.IsRead).ToList();
        foreach (var n in loud)
        {
            try
            {
                var dto = NotificationDtoMapper.ToSignalRPayload(n, NotificationPushFormatter.Format(n));
                await _hubContext.Clients.Group($"user_{n.TargetUserId}").SendAsync("NewNotification", dto);
            }
            catch (Exception perUserEx)
            {
                _logger.LogError(perUserEx, "Failed to push attendance notification {NotificationId} to user {UserId}",
                    n.Id, n.TargetUserId);
            }
        }

        if (loud.Count > 0 && (device.StoreId is not Guid sid
                || await ZKTecoADMS.Infrastructure.Helpers.StorePackageHelper.CanSendFcmAsync(db, sid, "attendance")))
        {
            var byUser = loud.GroupBy(n => n.TargetUserId!.Value).ToDictionary(g => g.Key, g => g.ToList());
            var extra = rest.ToDictionary(r => r.Key, r => r.Value.Count);
            // Không chờ Google: máy chấm công đang đợi trả lời, lô nhiều người có thể mất hàng chục giây.
            _ = Task.Run(() => SendBatchedFcmPushesAsync(byUser, extra, device));
        }

        _logger.LogInformation("Đã báo {Count} lượt chấm công từ {DeviceName} cho {Users} người",
            punches.Count, device.DeviceName, all.Select(n => n.TargetUserId).Distinct().Count());
    }

    /// <summary>Một dòng cho các lượt vượt quá số báo riêng: «3 lượt chấm công khác» / «An 08:01 · Bình 08:02 · …».</summary>
    private static Notification SummaryRow(Guid userId, Device device, List<Punch> punches, DateTime at, bool muted)
    {
        var names = punches.Take(8).Select(p =>
            $"{PunchName(p)} {VnTimeHelper.AttendanceWallClock(p.Attendance.AttendanceTime):HH:mm}");
        var more = punches.Count > 8 ? $" · và {punches.Count - 8} lượt nữa" : "";
        return new Notification
        {
            Id = Guid.NewGuid(),
            TargetUserId = userId,
            Type = NotificationType.Info,
            Title = "Chấm công",
            Message = $"{punches.Count} lượt chấm công khác\n{string.Join(" · ", names)}{more}",
            Timestamp = at,
            IsRead = muted,
            RelatedEntityType = "Attendance",
            RelatedUrl = "/attendance",
            CategoryCode = "attendance",
            StoreId = device.StoreId,
        };
    }

    private static string PunchName(Punch p)
    {
        var name = p.User?.Employee == null ? null : $"{p.User.Employee.LastName} {p.User.Employee.FirstName}".Trim();
        return !string.IsNullOrEmpty(name) ? name : p.User?.Name ?? p.Name ?? p.Attendance.PIN ?? "Nhân viên";
    }

    /// <summary>Phát sự kiện chấm công tới màn đang mở và dựng thông báo của từng người (chưa lưu).</summary>
    private async Task<List<Notification>> SendPunchAsync(
        Punch punch, Device device, List<AttendanceAudience.Target> targets, string? place, DateTime at, bool detailed)
    {
        var (attendance, user, _) = punch;
        var name = PunchName(punch);
        var live = new AttendanceNotification(
            Id: attendance.Id,
            DeviceId: device.Id.ToString(),
            DeviceName: device.DeviceName ?? device.SerialNumber,
            Pin: attendance.PIN,
            UserId: attendance.PIN,
            EmployeeCode: user?.Employee?.EmployeeCode,
            UserName: name,
            DeviceUserName: user?.Name,
            Privilege: (int)(user?.Privilege ?? 0),
            AttendanceTime: attendance.AttendanceTime,
            AttendanceState: (int)attendance.AttendanceState,
            VerifyMode: (int)attendance.VerifyMode,
            WorkCode: attendance.WorkCode
        );
        var groups = targets.Where(t => !t.Muted).Select(t => $"user_{t.UserId}").ToList();
        if (groups.Count > 0)
            await _hubContext.Clients.Groups(groups).SendAsync("NewAttendance", live);

        var info = detailed ? await ResolvePunchInfoAsync(attendance, device, user) : default;
        var message = NotificationPushFormatter.BuildAttendanceStoredMessage(
            name, attendance.AttendanceTime, device.DeviceName ?? device.SerialNumber, place,
            info.ShiftName, info.LateMinutes > 0 ? info.LateMinutes : null,
            info.Direction, info.EarlyMinutes > 0 ? info.EarlyMinutes : null);
        return targets.Select(t => new Notification
        {
            Id = Guid.NewGuid(),
            TargetUserId = t.UserId,
            Type = NotificationType.Info,
            Title = "Chấm công",
            Message = message,
            Timestamp = at,
            IsRead = t.Muted,
            RelatedEntityId = attendance.Id,
            RelatedEntityType = "Attendance",
            RelatedUrl = "/attendance",
            CategoryCode = "attendance",
            StoreId = device.StoreId
        }).ToList();
    }

    /// <summary>
    /// Một FCM / user thay vì từng lần chấm — Android không còn đếm "5,6,7… thông báo mới".
    /// DB + SignalR vẫn giữ từng dòng; payload mang notificationId mới nhất trong batch.
    /// </summary>
    private async Task SendBatchedFcmPushesAsync(
        Dictionary<Guid, List<Notification>> byUser,
        Dictionary<Guid, int> extra,
        Device device)
    {
        if (byUser.Count == 0) return;

        try
        {
            using var pushScope = _serviceScopeFactory.CreateScope();
            var push = pushScope.ServiceProvider.GetService<ZKTecoADMS.Infrastructure.Services.Push.IPushNotificationService>();
            if (push == null) return;

            var deviceLabel = device.DeviceName ?? device.SerialNumber;

            foreach (var (userId, list) in byUser)
            {
                if (list.Count == 0) continue;

                // Dòng gộp («N lượt chấm công khác») không gắn lượt nào: tính vào tổng, không kể tên lại.
                var single = list.Where(n => n.RelatedEntityId.HasValue).ToList();
                if (single.Count == 0) single = list;
                var total = single.Count + extra.GetValueOrDefault(userId);
                var latest = single[0];
                var display = NotificationPushFormatter.FormatAttendanceBatch(single, deviceLabel, total);
                var body = display.Body;

                var pushData = NotificationDtoMapper.ToFcmData(latest, new Dictionary<string, string>
                {
                    ["batchCount"] = total.ToString(),
                    ["attendanceId"] = latest.RelatedEntityId?.ToString() ?? string.Empty,
                }, display: display);

                await push.PushToUserAsync(
                    userId, display.Title, body,
                    actionUrl: "/attendance",
                    data: pushData,
                    androidTag: "sbox_attendance");
            }
        }
        catch (Exception pushEx)
        {
            _logger.LogWarning(pushEx, "FCM batched push for attendance failed (non-fatal)");
        }
    }

    /// Chi nhánh / địa điểm hiển thị trên push chấm công: vị trí ghi trên máy, không có thì chi nhánh của nhân viên
    /// (cửa hàng từ hai chi nhánh), rồi tên cửa hàng.
    private static async Task<string?> ResolveBranchLabelAsync(IServiceScope scope, Device device, Employee? employee)
    {
        if (!string.IsNullOrWhiteSpace(device.Location))
            return device.Location.Trim();

        if (device.StoreId is Guid sid && employee != null
            && await ZKTecoADMS.Infrastructure.Services.NotifyRecipients.BranchLabelAsync(
                scope.ServiceProvider.GetRequiredService<ZKTecoDbContext>(), sid, employee.BranchId) is string branch)
            return branch;

        if (!string.IsNullOrWhiteSpace(device.Store?.Name))
            return device.Store!.Name.Trim();

        if (!device.StoreId.HasValue)
            return null;

        var storeRepo = scope.ServiceProvider.GetService<IRepository<Store>>();
        if (storeRepo == null)
            return null;

        var store = await storeRepo.GetByIdAsync(device.StoreId.Value);
        return string.IsNullOrWhiteSpace(store?.Name) ? null : store!.Name.Trim();
    }

    /// <summary>Hai lần chấm cách nhau không quá chừng này coi là quẹt trùng (cùng một lượt vào / ra).</summary>
    internal static readonly TimeSpan DuplicatePunchWindow = TimeSpan.FromMinutes(3);

    /// <summary>
    /// «Vào» / «Ra» của lượt chấm. Máy / app ghi rõ chấm ra → «Ra»; đi đường theo loại. Còn lại (đa số máy
    /// chấm công gửi mọi lần là «vào») suy theo thứ tự trong ngày công: lượt 1, 3, … là vào, 2, 4, … là ra;
    /// quẹt trùng trong <see cref="DuplicatePunchWindow"/> giữ hướng của lượt trước.
    /// </summary>
    internal static string PunchDirection(AttendanceStates state, IReadOnlyList<DateTime> earlierSameDay, DateTime punch)
    {
        switch (state)
        {
            case AttendanceStates.CheckOut: return "Ra";
            case AttendanceStates.TravelStart: return "Bắt đầu đi";
            case AttendanceStates.TravelArrive: return "Đến nơi";
        }
        var kept = new List<DateTime>();
        foreach (var t in earlierSameDay.OrderBy(t => t))
            if (kept.Count == 0 || t - kept[^1] > DuplicatePunchWindow)
                kept.Add(t);
        var index = kept.Count > 0 && punch - kept[^1] <= DuplicatePunchWindow ? kept.Count - 1 : kept.Count;
        return index % 2 == 0 ? "Vào" : "Ra";
    }

    /// <summary>
    /// Vào / ra + ca + phút trễ (lượt vào) / về sớm (lượt ra) để đưa vào thông báo. Ca chỉ lấy từ thiết lập lương
    /// (giống bảng công, báo cáo, phạt); trễ tính đủ phút khi quá ân hạn. Chưa gán ca / chế độ chấm không theo ca
    /// → chỉ hiện vào / ra. Trước đây so mọi lượt với giờ vào ca: lượt chấm ra 17:00 hiện «Trễ 540 phút».
    /// </summary>
    private async Task<(string? Direction, string? ShiftName, int LateMinutes, int EarlyMinutes)> ResolvePunchInfoAsync(
        Attendance attendance,
        Device device,
        DeviceUser? user)
    {
        string? direction = null;
        try
        {
            using var scope = _serviceScopeFactory.CreateScope();
            var db = scope.ServiceProvider.GetService<ZKTecoDbContext>();
            if (db == null) return (null, null, 0, 0);

            var dayEnd = TimeSpan.Zero;
            if (device.StoreId.HasValue)
            {
                var dayEndRaw = await db.AppSettings.AsNoTracking()
                    .Where(s => s.StoreId == device.StoreId && s.Key == "day_end_time" && s.Deleted == null)
                    .Select(s => s.Value)
                    .FirstOrDefaultAsync();
                if (!string.IsNullOrWhiteSpace(dayEndRaw) && TimeSpan.TryParse(dayEndRaw, out var parsed))
                    dayEnd = parsed;
            }

            var punchLocal = VnTimeHelper.AttendanceWallClock(attendance.AttendanceTime);
            var punchTod = punchLocal.TimeOfDay;
            var logicalDate = dayEnd > TimeSpan.Zero && punchTod < dayEnd
                ? punchLocal.Date.AddDays(-1)
                : punchLocal.Date;
            // Mốc đầu ngày công theo cùng kiểu giờ đang lưu (giờ tường VN hoặc UTC).
            var dayStart = logicalDate.Add(dayEnd) + (attendance.AttendanceTime - punchLocal);

            var employeeId = user?.EmployeeId;
            var deviceUserIds = employeeId.HasValue
                ? await db.DeviceUsers.AsNoTracking().Where(d => d.EmployeeId == employeeId).Select(d => d.Id).ToListAsync()
                : [];
            var pin = attendance.PIN;
            var earlier = await db.AttendanceLogs.AsNoTracking()
                .Where(a => a.Id != attendance.Id
                    && a.AttendanceTime >= dayStart && a.AttendanceTime <= attendance.AttendanceTime
                    && (a.AttendanceState == AttendanceStates.CheckIn || a.AttendanceState == AttendanceStates.CheckOut)
                    && ((a.EmployeeId != null && deviceUserIds.Contains(a.EmployeeId.Value))
                        || (a.DeviceId == device.Id && a.PIN == pin)))
                .Select(a => a.AttendanceTime)
                .ToListAsync();
            direction = PunchDirection(attendance.AttendanceState, earlier, attendance.AttendanceTime);

            if (!employeeId.HasValue || !device.StoreId.HasValue) return (direction, null, 0, 0);

            // Chế độ chấm không theo giờ ca (chấm 2 lần / bất kỳ / ca nguyên ngày): không hiện trễ / sớm.
            var mode = await db.EmployeeBenefits.AsNoTracking()
                .Where(eb => eb.EmployeeId == employeeId && eb.EffectiveDate <= punchLocal)
                .OrderByDescending(eb => eb.EffectiveDate)
                .Select(eb => eb.Benefit!.AttendanceMode)
                .FirstOrDefaultAsync();
            if (mode is "free2" or "any" or "fullday") return (direction, null, 0, 0);

            var resolver = await ZKTecoADMS.Api.Controllers.Reports.ShiftAssignmentResolver.LoadAsync(
                db, device.StoreId.Value, [employeeId.Value]);
            var assigned = resolver.AssignedFor(employeeId.Value);
            if (assigned.Count == 0) return (direction, null, 0, 0);

            if (direction == "Ra")
            {
                var outFit = ShiftMatchHelper.FindBestForCheckOut(assigned, punchTod);
                return outFit == null
                    ? (direction, null, 0, 0)
                    : (direction, outFit.Shift.Name, 0, outFit.EffectiveEarlyOut);
            }
            if (direction != "Vào") return (direction, null, 0, 0);
            var inFit = ShiftMatchHelper.FindBestForCheckIn(assigned, punchTod);
            if (inFit == null) return (direction, null, 0, 0);
            var overtime = (inFit.Shift.ShiftType ?? string.Empty).ToLowerInvariant() is var t
                && (t.Contains("tăng ca") || t.Contains("tang ca") || t.Contains("overtime"));
            return (direction, inFit.Shift.Name, overtime ? 0 : inFit.EffectiveLateIn, 0);
        }
        catch (Exception ex)
        {
            _logger.LogDebug(ex, "ResolvePunchInfoAsync failed (non-fatal)");
            return (direction, null, 0, 0);
        }
    }
}

/// <summary>
/// DTO for real-time attendance notification
/// </summary>
public record AttendanceNotification(
    Guid Id,
    string DeviceId,
    string DeviceName,
    string? Pin,
    string? UserId,  // Alias for Pin (backward compatible)
    string? EmployeeCode,
    string? UserName,
    string? DeviceUserName,
    int Privilege,
    DateTime AttendanceTime,
    int AttendanceState,
    int VerifyMode,
    string? WorkCode
);
